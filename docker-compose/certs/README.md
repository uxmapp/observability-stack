# TLS certificates

The stack encrypts every endpoint it publishes. A `certs` service creates a private CA and all
certificates on first start, renews them before they expire, and the services pick up renewed
certificates without a full restart.

## What uses which certificate

| Endpoint | Port | Certificate | On renewal |
|---|---|---|---|
| OpenSearch node-to-node (transport) | 9300 (internal) | private CA, `certs/opensearch/node.pem` | hot reload, no restart |
| OpenSearch REST API | 9200 | private CA, `certs/opensearch/http.pem` | hot reload, no restart |
| OpenSearch admin (`securityadmin.sh`) | – | private CA, `certs/opensearch/admin.pem` | – |
| OTel Collector OTLP gRPC / HTTP | 4317 / 4318 | private CA, `certs/otlp/cert.pem` | re-read every hour, no restart |
| Data Prepper OTLP (from the collector) | 21890 | private CA, the same `certs/otlp/cert.pem` | Data Prepper container restarts |
| OpenSearch Dashboards | 5601 | `OSD_TLS_MODE`: private CA, your own, or Let's Encrypt | Dashboards container restarts |

- **Why a private CA and not Let's Encrypt everywhere:** Let's Encrypt no longer issues certificates
  that can be used to authenticate clients. OpenSearch nodes authenticate *each other* with their
  certificates, so node-to-node traffic needs a CA you control. Let's Encrypt is offered only for
  Dashboards, the one endpoint people open in a browser.
- **Clients inside the stack verify certificates** against the CA. Dashboards, Data Prepper, Bento,
  the exporter, Alertmanager and the collector no longer skip verification.
  - The one-shot Python init containers still use `verify=False` (internal traffic only).
- **Containers on the compose network** still send OTLP in plaintext to `otel-collector:4317/4318`,
  for example the bundled example agents and the OTel Demo. The host's ports 4317/4318 forward to
  the collector's TLS receiver, which listens on 14317/14318 inside the container.

## Quick start

1. In `.env`, set the names clients use to reach this host. They become part of the certificates:
   ```env
   TLS_PUBLIC_HOSTNAMES=observability.example.com
   TLS_PUBLIC_IPS=203.0.113.10
   ```
2. Start the stack as usual: `docker compose up -d`. Then check the generated certificates:
   ```bash
   docker compose logs certs
   ```
3. Copy `certs/clients/root-ca.pem` to every machine that talks to the stack. It is public: it
   contains no secret.
4. Test the endpoints:
   ```bash
   curl --cacert certs/clients/root-ca.pem -u admin:'<password>' https://observability.example.com:9200
   curl --cacert certs/clients/root-ca.pem https://observability.example.com:5601/api/status   # selfsigned mode
   ```

## Settings (`.env`)

| Variable | Default | Meaning |
|---|---|---|
| `TLS_PUBLIC_HOSTNAMES` | empty | DNS names added to the 9200, OTLP and 5601 certificates (comma-separated). The first one is the Let's Encrypt name. |
| `TLS_PUBLIC_IPS` | empty | IP addresses added to the same certificates |
| `OSD_TLS_MODE` | `selfsigned` | Dashboards certificate: `selfsigned`, `custom` or `letsencrypt` |
| `OPENSEARCH_DASHBOARDS_PROTOCOL` | `https` | `http` turns TLS off on 5601 |
| `TLS_CERTS_DIR` | `./certs` | where all TLS files live; gitignored |
| `TLS_LEAF_DAYS` | `825` | lifetime of private-CA certificates. The CA itself lasts 10 years. |
| `TLS_RENEW_BEFORE_DAYS` | `30` | renew when a certificate expires within this many days |
| `TLS_CHECK_INTERVAL` | `3600` | seconds between the `certs` service's checks |
| `OTEL_TLS_RELOAD_INTERVAL` | `1h` | how often the collector re-reads its certificate |
| `CERT_WATCH_INTERVAL` | `300` | seconds between Dashboards' and Data Prepper's certificate checks |
| `DATA_PREPPER_LIVENESS_GRACE` | `300` | seconds after start before Data Prepper's OTLP port (21890) must be listening; 3 failed checks 30 s apart restart it |
| `OTEL_COLLECTOR_GRPC_TARGET_PORT` / `_HTTP_TARGET_PORT` | `14317` / `14318` | set to `4317` / `4318` to publish plaintext OTLP instead (not recommended) |
| `LETSENCRYPT_EMAIL`, `LETSENCRYPT_DNS_PROJECT`, `LETSENCRYPT_HTTP_PORT` | empty / empty / `80` | Let's Encrypt only, see below |

## Dashboards certificate modes

- **`selfsigned`** (default): a certificate from the private CA. Browsers warn about it until
  `root-ca.pem` is imported as a trusted root.
- **`custom`**: your own certificate.
  1. Put the full chain in `certs/custom/dashboards/cert.pem` and the key in
     `certs/custom/dashboards/key.pem`. Any PEM key format is fine; it is converted to PKCS#8.
  2. Set `OSD_TLS_MODE=custom`.
  3. To renew, replace the two files. The next check (`TLS_CHECK_INTERVAL`) installs them and
     Dashboards restarts. Run `docker compose restart certs` to install them immediately.
- **`letsencrypt`**: a publicly trusted certificate for the first name in `TLS_PUBLIC_HOSTNAMES`.
  - Set `OSD_TLS_MODE=letsencrypt` and `LETSENCRYPT_EMAIL`.
  - Add **one** of these profiles to `COMPOSE_PROFILES`:
    - `letsencrypt-dns`: DNS-01 challenge through Google Cloud DNS. No inbound port is needed.
      - Credentials come from the VM's service account. It needs `roles/dns.admin` on the
        project that holds the zone, or a custom role with
        `dns.changes.*`, `dns.managedZones.list` and `dns.resourceRecordSets.*`.
      - Set `LETSENCRYPT_DNS_PROJECT` when the zone is in another project.
    - `letsencrypt-http`: HTTP-01 challenge. Port 80 (`LETSENCRYPT_HTTP_PORT`) must be free on the
      host and reachable from the internet.
  - Until the first certificate arrives, Dashboards serves a private-CA certificate. The `certs`
    service checks for it every `TLS_FIRST_CERT_INTERVAL` seconds (default 60) and installs it
    within a minute of certbot obtaining it.
  - Certbot renews twice a day when a certificate is within 30 days of expiry. The `certs` service
    copies the result into place and Dashboards restarts. Certificates live in `certs/letsencrypt/`.

## Sending telemetry over TLS

- Point exporters at `https://<host>:4317` (gRPC) or `https://<host>:4318` (HTTP) and give them the CA:
  ```bash
  export OTEL_EXPORTER_OTLP_ENDPOINT=https://observability.example.com:4318
  export OTEL_EXPORTER_OTLP_CERTIFICATE=/path/to/root-ca.pem
  ```
- OpenTelemetry Collector agents: under `exporters.otlp.tls`, set `ca_file: /path/to/root-ca.pem`.
- **Senders still using `http://` stop working** once the host's ports forward to the TLS
  receiver. Before you switch a host that already receives data, update those senders, or
  temporarily set the target ports to `4317` / `4318`.

## Renewal and hot reload

- **Renewal:** the `certs` service checks every hour. It re-issues a certificate when it:
  - expires within 30 days;
  - no longer matches the CA;
  - is missing a name from `TLS_PUBLIC_HOSTNAMES` / `TLS_PUBLIC_IPS`.

  New files are moved into place in one step, so no service reads a half-written file.
- **OpenSearch** (`plugins.security.ssl.certificates_hot_reload.enabled`) watches `certs/opensearch/`
  and reloads within seconds. Its log shows `http SSL context reloaded`.
  - OpenSearch rejects a new certificate whose **subject or names differ** from the one it runs
    with. This is a security plugin rule.
  - So after changing `TLS_PUBLIC_HOSTNAMES` / `TLS_PUBLIC_IPS`, restart OpenSearch once:
    ```bash
    docker compose restart opensearch
    ```
- **OTel Collector** re-reads its certificate every hour (`reload_interval: 1h`).
- **Data Prepper and Dashboards** cannot reload certificates. A small wrapper
  (`run-with-cert-watch.sh`) checks the files every 5 minutes and restarts **only that container**
  when they change.
- **Force a renewal now:** delete the certificate and restart the `certs` service. For example,
  for the Dashboards certificate:
  ```bash
  rm certs/dashboards/cert.pem
  docker compose restart certs
  ```
  The CA is never replaced automatically.

## Upgrading an existing installation (from the demo certificates)

Older installs used the OpenSearch demo certificates. Their private key ships inside the image,
so anyone can impersonate those servers.

1. Snapshot or back up the host first.
2. Pull the new version and set `TLS_PUBLIC_HOSTNAMES` / `TLS_PUBLIC_IPS` in `.env`.
3. Run `docker compose up -d`. Containers whose configuration changed are recreated.

What stays the same: the data volume, users, roles, the admin password and the security index.
This was tested by switching a cluster with data and an extra user from the demo certificates to
the private CA. Nothing has to be run with `securityadmin.sh`.

What clients notice:
- 9200 presents a new certificate. Clients that verify certificates need `root-ca.pem`.
- 5601 becomes HTTPS.
- 4317/4318 become TLS.

## Files and their protection

```
certs/
  ca/root-ca.key            CA private key: 0600, root only. Back it up; never copy it to clients.
  ca/root-ca.pem            CA certificate
  opensearch/               node, http and admin certificates and keys (mounted into OpenSearch)
  otlp/                     cert.pem / key.pem shared by the collector and Data Prepper
  dashboards/               cert.pem / key.pem served on 5601
  clients/root-ca.pem       the file to give to clients
  */ca-bundle.pem           the private CA plus public CAs, used by clients inside the stack
  custom/dashboards/        your certificate in custom mode
  letsencrypt/              certbot state in letsencrypt mode
```

- Private keys are PKCS#8 (`BEGIN PRIVATE KEY`), mode 0640, owner `1000:1000`.
- The collector (UID 10001) and Data Prepper read them through `group_add: ["1000"]`; they are not
  world-readable.
- Losing `ca/` means generating a new CA: every client then needs the new `root-ca.pem`.

## More than one OpenSearch node

- Every node must trust the same CA, and its node certificate's subject must match
  `plugins.security.nodes_dn` (`CN=opensearch-node`).
- Hostname verification on the transport layer is off, so all nodes in one deployment can share
  `node.pem`.
- For stricter setups, issue one certificate per node from the same CA and add each subject to
  `nodes_dn`.
- Do not use Let's Encrypt certificates for transport: they cannot authenticate clients, so nodes
  could not join each other.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Containers wait on `certs` | Check `docker compose logs certs`. The `certs` service needs internet access once, to install openssl. |
| `certificate verify failed` / `unknown authority` | The client lacks `root-ca.pem`, or uses a name not in `TLS_PUBLIC_HOSTNAMES` / `TLS_PUBLIC_IPS` |
| OpenSearch logs `New certificates do not have valid SANs` | Names changed. Run `docker compose restart opensearch` once. |
| Senders get `connection reset` or `malformed HTTP` on 4317/4318 | They still use `http://`. Switch them to `https://` with the CA, or see "Sending telemetry over TLS". |
| Let's Encrypt never arrives | Check `docker compose logs certbot`: DNS permissions for `letsencrypt-dns`, or port 80 reachability for `letsencrypt-http` |
| No new traces, collector logs `Exporting failed. Dropping data.`, Data Prepper shows `Up` | Data Prepper started before OpenSearch was ready (typical after a host reboot) and its pipelines halted. The liveness check restarts it within about 6 minutes of start. Before this change: `docker compose restart data-prepper` once OpenSearch is healthy. |
| Collector or Data Prepper `permission denied` on `key.pem` | The keys must be group 1000 and mode 0640. Run `docker compose restart certs` to fix ownership. |

Not covered yet: the Helm chart (`charts/`). It still uses its own TLS settings.
