# Observability Stack Docker Compose Deployment

This directory contains the Docker Compose configuration for running the Observability Stack locally.

## Directory Structure

```
docker-compose/
├── docker-compose.yml              # Main orchestration file - defines core services
├── docker-compose.examples.yml     # Example services (included via .env)
├── .env                            # Environment variables (versions, ports, credentials)
├── otel-collector/                 # OpenTelemetry Collector configuration
│   └── config.yaml
├── data-prepper/                   # Data Prepper configuration
│   ├── pipelines.template.yaml
│   └── data-prepper-config.yaml
├── prometheus/                     # Prometheus configuration
│   └── prometheus.yml
├── opensearch-dashboards/          # OpenSearch Dashboards configuration
│   └── opensearch_dashboards.template.yml
└── canary/                         # Canary service (optional example)
    ├── Dockerfile
    └── canary.py
```

The main `docker-compose.yml` file is located in the repository root and references configuration files from this directory's subdirectories. The `docker-compose.examples.yml` file contains example services (weather-agent, canary) and is included via the `INCLUDE_COMPOSE_FILES` variable in `.env`. Each service has its own subdirectory containing its specific configuration files. OpenSearch uses default configuration with environment variables set in docker-compose.yml.

## Quick Start

**Note**: The `.env` file in the repository root contains all configurable parameters including component versions, ports, credentials, and resource limits. You can customize these values before starting the stack.

By default, the stack includes example services (weather-agent and canary) via `INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml` in `.env`. To run only the core stack, comment out this line.

**macOS users**: If you're using Finch instead of Docker, replace `docker compose` with `finch compose` in all commands below.

1. **Start the stack:**
   ```bash
   docker compose up -d
   ```

   This starts all services including examples.

2. **To run only the core stack without examples:**
   
   Edit `.env` and comment out the `INCLUDE_COMPOSE_FILES` line:
   ```env
   # INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml
   ```
   
   Then start the stack:
   ```bash
   docker compose up -d
   ```

2. **Verify services are running:**
   ```bash
   docker-compose ps
   ```

3. **Access the UIs:**
   - OpenSearch Dashboards: http://localhost:5601
   - Prometheus: http://localhost:9090
   - OpenSearch API: http://localhost:9200
   - Travel Planner API (multi-agent): http://localhost:8003
   - Weather Agent API: http://localhost:8000

4. **View telemetry data:**
   
   - View canary logs: `docker-compose logs -f canary`
   - See metrics in Prometheus: http://localhost:9090 (query: `gen_ai_client_token_usage_total`)
   - See traces in OpenSearch Dashboards: http://localhost:5601 (Observability → Trace Analytics)
   
   **Or send your own test data:**
   Configure your agent application to send OTLP data to:
   - gRPC: `http://localhost:4317`
   - HTTP: `http://localhost:4318`

5. **Stop the stack:**
   ```bash
   docker-compose down
   ```

6. **Stop and remove data:**
   ```bash
   docker-compose down -v
   ```

## Development

When making changes to example services or other components, rebuild and restart with:

```bash
docker compose up -d --build
```

This rebuilds any modified containers and restarts them with the new changes.

## Services

### Core Services

- **otel-collector**: Receives OTLP telemetry data (ports 4317, 4318, 8888)
- **data-prepper**: Processes logs and traces before OpenSearch ingestion (ports 21890, 21892)
- **prometheus**: Stores metrics with OTLP receiver enabled (port 9090)
- **opensearch-dashboards-init**: One-time initialization service that creates workspace, index patterns, and saved queries

### Optional Services (local mode)

Included by default via `.env`. Comment out the corresponding `INCLUDE_COMPOSE_*` variable to use a cloud-hosted instance instead.

- **opensearch**: Stores logs and traces with security enabled (port 9200, 9600). Controlled by `INCLUDE_COMPOSE_LOCAL_OPENSEARCH`.
  - Default credentials: admin/My_password_123!@# (configured in .env file)
- **genai-evaluation-index-init**: One-shot job (with the local OpenSearch) that creates the ISM rollover policy, the index template and `otel-v1-genai-evaluation-000001` behind the `otel-v1-genai-evaluation` write alias before Data Prepper starts. Evaluation results (`gen_ai.evaluation.result` log events) are routed there, not to `logs-otel-v1-*`.
- **opensearch-dashboards**: Visualization UI (port 5601). Controlled by `INCLUDE_COMPOSE_LOCAL_OPENSEARCH_DASHBOARDS`.

### Example Services

These services demonstrate how to instrument agent applications and generate test telemetry:

- **travel-planner**: Multi-agent orchestrator that fans out to weather and events agents (port 8003)
  - Demonstrates trace context propagation across services
  - Fault injection at orchestrator and sub-agent levels
  - Graceful degradation on partial failures
- **weather-agent**: Example FastAPI server with OpenTelemetry instrumentation (port 8000)
  - Three tools: current weather, forecast, historical
  - Full Gen-AI semantic convention coverage
  - Fault injection API for debugging scenarios
- **events-agent**: Local events lookup agent (port 8002)
  - Returns events for destination cities
  - Supports fault injection
- **canary**: Periodic test client that invokes travel-planner (no exposed ports)
  - Generates synthetic multi-agent traffic with fault injection
  - Configurable fault distribution (50% normal, 50% various faults)
  - Validates the observability pipeline end-to-end

## Configuration Files

All configuration files are organized by service in subdirectories:

- **.env**: Environment variables for versions, ports, credentials, and resource limits (in repository root)
  - `INCLUDE_COMPOSE_EXAMPLES`: Controls whether example services are included (default: `docker-compose.examples.yml`)
  - `INCLUDE_COMPOSE_LOCAL_OPENSEARCH`: Controls whether local OpenSearch is included (default: `docker-compose.local-opensearch.yml`)
  - `INCLUDE_COMPOSE_LOCAL_OPENSEARCH_DASHBOARDS`: Controls whether local OpenSearch Dashboards is included (default: `docker-compose.local-opensearch-dashboards.yml`)
  - `INSTALL_VISUALIZATION_SAMPLES`: Installs the Flights dataset and bundled visualization samples during dashboard initialization (default quickstart: `true`; container fallback: `false`)
- **docker-compose.yml**: Main service definitions for core observability stack (in repository root)
- **docker-compose.examples.yml**: Example services (weather-agent, canary) included via .env (in repository root)
- **otel-collector/config.yaml**: OpenTelemetry Collector receivers, processors, and exporters
- **data-prepper/pipelines.template.yaml**: Data transformation pipeline template for logs, traces and evaluation results (credentials injected at container startup). The evaluation sink inlines the whole evaluation index template
- **data-prepper/otel-v1-genai-evaluation-index-template.json** / **otel-v1-genai-evaluation-policy.json**: Evaluation index template and ISM rollover policy, installed by `genai-evaluation-index-init` (the same JSON as the AWS installer)
- **data-prepper/data-prepper-config.yaml**: Data Prepper server settings
- **prometheus/prometheus.yml**: Prometheus scrape targets and storage configuration
- **opensearch-dashboards/opensearch_dashboards.template.yml**: Dashboard UI settings template (OpenSearch host is injected at container startup)

OpenSearch uses default configuration with settings provided via environment variables in docker-compose.yml.

### Managing Example Services

The example services (weather-agent and canary) are defined in `docker-compose.examples.yml` and included via the `.env` file:

```env
INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml
```

**To disable example services:**
1. Edit `.env` and comment out the line:
   ```env
   # INCLUDE_COMPOSE_EXAMPLES=docker-compose.examples.yml
   ```
2. Restart the stack:
   ```bash
   docker compose down
   docker compose up -d
   ```

**To re-enable example services:**
1. Uncomment the line in `.env`
2. Restart the stack

### Customizing Configuration

**To change versions, ports, or credentials**: Edit the `.env` file in the repository root and restart services:
```bash
docker-compose down
docker compose up -d
```

**To modify service behavior**: Edit the configuration file in its respective subdirectory and restart the service:
```bash
docker-compose restart <service-name>
```

**To customize example services**: Edit the `.env` file:
- `WEATHER_AGENT_PORT`: Port for weather-agent API (default: 8000)
- `CANARY_INTERVAL`: Seconds between canary invocations (default: 30)
- `FAULT_WEIGHTS`: JSON object controlling fault injection distribution
- `WEATHER_AGENT_MEMORY_LIMIT`: Memory limit for weather-agent (default: 200M)
- `CANARY_MEMORY_LIMIT`: Memory limit for canary (default: 100M)

**To modify weather-agent or canary code**: After editing code in `examples/plain-agents/weather-agent/` or `docker-compose/canary/canary.py`:
```bash
# Rebuild the service with no cache
docker compose build --no-cache example-weather-agent
# Or for canary
docker compose build --no-cache example-canary

# Restart the service
docker compose up -d example-weather-agent
# Or rebuild and restart in one command
docker compose up -d --build example-weather-agent example-canary
```

The docker-compose.yml file mounts these configurations into the containers.

## Data Retention

- **Logs, Traces and Evaluations**: Managed by ISM (Index State Management) policies. Indices roll over every 24 hours (or at 50GB) and are automatically deleted after `ISM_RETENTION_DAYS` (default: 7 days). Configure in `.env`.
- **Date-named daily indices** written by senders outside the stack (`uxmapp_confidential-2026.12.14`, `ss4o_metrics-otel-…`): these cannot roll over, so each family listed in `DAILY_INDEX_RETENTION` (`<prefix>*=<days>`, comma separated) gets a delete-only policy. Families not listed are never deleted.
- **Metrics**: 30 days (configured via `PROMETHEUS_RETENTION` in `.env`)

To change OpenSearch index retention:
```env
# .env — number of days to keep log/trace/service-map/evaluation indices (0 = never delete)
ISM_RETENTION_DAYS=7
```

The `opensearch-dashboards-init` job also attaches the `DAILY_INDEX_RETENTION` policies to indices
that already exist (ISM's `ism_template` only covers indices created after the policy). The first run
after adding a family or shortening its retention therefore deletes every index of it older than the
retention. Snapshot the host and preview it first; the dry run lists each index it would delete:

```bash
docker compose run --rm --no-deps opensearch-dashboards-init \
  sh -c "pip install -q requests pyyaml && python -u /init.py housekeeping --dry-run"
```

### Spans, logs and service map that never roll over

Data Prepper writes spans, logs and the service map through the write aliases `otel-v1-apm-span`,
`logs-otel-v1` and `otel-v2-apm-service-map`. Their policies start with a rollover, which needs the
index setting `plugins.index_state_management.rollover_alias`; Data Prepper's templates do not set
it, so the init job adds a small `<alias>-rollover-alias` template and sets it on the current write
index. This deletes nothing.

A write index created before its policy existed (ISM's `ism_template` only covers new indices) is not
managed at all: it grows forever and is never deleted. The init job only reports it. To start a new,
managed write index next to it, run the rollover by hand. The old index is kept as it is, with all
its data, and stays searchable; the new indices roll over daily and are deleted after
`ISM_RETENTION_DAYS`:

```bash
docker compose run --rm --no-deps opensearch-dashboards-init \
  sh -c "pip install -q requests pyyaml && python -u /init.py rollover --dry-run"   # then without --dry-run
```

### Metrics (Cortex) on a busy host

Cortex keeps every active series in memory, roughly 4-6 KiB each. A host with about 2500 UXM endpoints
holds 500-600k series; about 4000 endpoints means about 1M. For such a host:

```env
PROMETHEUS_MEMORY_LIMIT=6G        # container limit
PROMETHEUS_GOMEMLIMIT=5GiB        # Go soft limit, about 85% of the above: GC works harder instead of an OOM kill
PROMETHEUS_OUT_OF_ORDER_WINDOW=24h
```

UXM agents on laptops upload buffered metrics hours late. Without an out-of-order window Cortex
refuses anything older than its head block (about an hour) as "out of bounds" and the collector drops
it (`Exporting failed. Dropping data.`). The window costs some extra memory for late samples.

### Shard limit on a single node

OpenSearch allows `cluster.max_shards_per_node` (1000) shards per node, unassigned replicas included.
At the limit it refuses to create indices, so new daily indices are rejected and their data is lost,
and Dashboards cannot create its saved-objects index during an upgrade. On a single-node cluster
the init job therefore sets `number_of_replicas: 0` on existing indices, as the cluster default and for ISM's own history indices
(`SINGLE_NODE_ZERO_REPLICAS=true`); this changes a setting only and deletes nothing. The
`OpenSearchShardsNearLimit` alert fires at 85%, early enough to decide what to do before the limit.
Preview the change with:

```bash
docker compose run --rm --no-deps opensearch-dashboards-init \
  sh -c "pip install -q requests pyyaml && python -u /init.py housekeeping --dry-run"
```

## uxmapp OpenSearch objects (uxmapp-init)

Our own templates, pipelines and ISM policies live as JSON files in
`docker-compose/opensearch-dashboards/init/uxmapp/`, one object per file, named after the object:

| Folder | Installed with | Now |
|---|---|---|
| `component_templates/` | `PUT _component_template/<name>` | `otel-derived-source@mappings`, `semconv-resource-to-ecs-derived-source@mappings` |
| `index_templates/` | `PUT _index_template/<name>` | `uxmapp_metrics` (data stream, derived source, built from the two components) |
| `ingest_pipelines/` | `PUT _ingest/pipeline/<name>` | `warranty_summary_pipeline` |
| `ism_policies/` | `PUT _plugins/_ism/policies/<name>` | `uxmapp_metrics_lifecycle` (rollover 7d/50GB, delete 90d after rollover), `security_auditlog_workflow` (delete after 7d) |

The `uxmapp-init` service runs `init-uxmapp.py` on every `docker compose up`, so new and upgraded
servers get the same objects. It writes an object only when it is missing or differs from its file,
deletes nothing, and attaches no policy to existing indices (`ism_template` covers new indices only).
To add an object, export it from a server that has it right and drop the JSON in the matching folder
(without server-side fields such as `last_updated_time`). Preview:

```bash
docker compose run --rm --no-deps uxmapp-init sh -c "pip install -q requests && python -u /init-uxmapp.py --dry-run"
```

## Per-host settings and updating a host

Keep a host's own settings out of tracked files so that updating it stays a plain pull:

- **`.env`**: only the values that must differ per host (passwords, API keys, `TLS_PUBLIC_HOSTNAMES`,
  `TLS_PUBLIC_IPS`, `INCLUDE_COMPOSE_*` choices). `.env` is tracked, so never commit a host's copy.
- **`docker-compose.override.yml`** (gitignored, loaded automatically by `docker compose`): service
  changes such as OpenSearch heap and memory limit. Start from `docker-compose.override.example.yml`.

Update a host:

```bash
cd /opt/observability-stack
git stash push .env            # the host's secrets
git pull
git stash pop                  # resolve any conflict in .env by keeping the host's values
docker compose config -q       # validates the merged configuration
docker compose pull && docker compose up -d
```

Snapshot the host first, and check `docker compose ps` afterwards for containers that are not healthy.

## Resource Requirements

**Minimum:**
- 4GB RAM
- 10GB disk space

**Recommended:**
- 8GB RAM
- 20GB disk space

## Troubleshooting

**Services won't start:**
```bash
docker-compose logs <service-name>
```

**Check OpenSearch health:**
```bash
curl https://localhost:9200/_cluster/health?pretty
```

**Check if data is being ingested:**
```bash
curl https://localhost:9200/_cat/indices?v
```

**Reset everything:**
```bash
docker-compose down -v
docker compose up -d
```

## Using a Cloud OpenSearch Cluster

By default the stack runs a local OpenSearch node and OpenSearch Dashboards container. You can replace either or both with a cloud-hosted cluster.

### Switch to cloud OpenSearch (keep local Dashboards)

1. Comment out the local OpenSearch include in `.env`:
   ```env
   # INCLUDE_COMPOSE_LOCAL_OPENSEARCH=docker-compose.local-opensearch.yml
   ```

2. Point to your cloud cluster in `.env`:
   ```env
   OPENSEARCH_HOST=your-cluster.example.com
   OPENSEARCH_PORT=9200
   OPENSEARCH_PROTOCOL=https
   OPENSEARCH_USER=admin
   OPENSEARCH_PASSWORD=your-password
   ```

3. Restart the stack:
   ```bash
   docker compose down
   docker compose up -d
   ```

The local `opensearch-dashboards` container will connect to the cloud cluster. Its `opensearch.hosts` is injected at startup from the environment variables above via template substitution.

### Switch to cloud OpenSearch Dashboards

If your cloud provider also hosts a Dashboards instance, comment out the local Dashboards include as well:

```env
# INCLUDE_COMPOSE_LOCAL_OPENSEARCH_DASHBOARDS=docker-compose.local-opensearch-dashboards.yml
```

Then access your cloud Dashboards URL directly — no local container needed.

### Caveats

- **TLS**: Ensure `OPENSEARCH_PROTOCOL=https` matches your cluster's actual scheme. Some clusters behind a load balancer may use `http`.
- **Authentication**: Cloud clusters may require different auth mechanisms (API keys, IAM). Update `OPENSEARCH_USER` and `OPENSEARCH_PASSWORD` accordingly.
- **Network reachability**: The `otel-collector` and `data-prepper` containers must be able to reach `OPENSEARCH_HOST:OPENSEARCH_PORT` from inside Docker. If your cluster is VPC-restricted, ensure the host machine has the necessary network access.
- **Certificate verification**: This project disables TLS certificate verification everywhere HTTPS is used — this applies to all components:
  - **Data Prepper** → OpenSearch: `insecure: true` in `pipelines.template.yaml`
  - **OpenSearch Dashboards** → OpenSearch: `opensearch.ssl.verificationMode: none` in `opensearch_dashboards.template.yml`
  - **Init script** → OpenSearch Dashboards: `verify=False` in `init-opensearch-dashboards.py`
  - **install.sh health checks**: `curl -k` for both OpenSearch and OpenSearch Dashboards

  For production environments with valid certificates, enable verification in each of these places.

## Security Warning

⚠️ **This configuration is for development only!**

Security considerations:
- OpenSearch has security enabled with default credentials (admin/admin)
- SSL certificate verification is disabled for development ease
- Permissive CORS settings
- No network isolation between services

For production use:
- Change default passwords
- Enable proper SSL/TLS with valid certificates
- Configure proper authentication and authorization
- Implement network policies
- Review and harden all security settings

Never use this configuration in production without proper hardening.

## Next Steps

- See the main README.md for instrumentation examples
- Check the examples/ directory for code samples
- Visit OpenSearch Dashboards to create visualizations
- Configure your agent applications to send OTLP data
