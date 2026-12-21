#!/bin/sh
# Creates and renews the stack's TLS material. Idempotent: run it as often as you like.
#
#   ca/            private root CA (root-ca.key never leaves this directory)
#   opensearch/    node (transport), http (REST :9200) and admin certificates
#   otlp/          one server certificate shared by otel-collector and data-prepper
#   dashboards/    OpenSearch Dashboards :5601 certificate (selfsigned | custom | letsencrypt)
#   clients/       root-ca.pem only, for anything that needs to trust the stack
#
# A leaf certificate is (re)issued when it is missing, expires within TLS_RENEW_BEFORE_DAYS,
# no longer chains to the CA, or its names changed. New files are moved into place atomically,
# so OpenSearch / the collector hot reload them and Dashboards / Data Prepper restart themselves
# (see run-with-cert-watch.sh). The CA itself is only created once.
set -eu

CERTS_DIR=${CERTS_DIR:-/certs}
CA_DAYS=${TLS_CA_DAYS:-3650}
LEAF_DAYS=${TLS_LEAF_DAYS:-825}
RENEW_BEFORE_DAYS=${TLS_RENEW_BEFORE_DAYS:-30}
PUBLIC_HOSTNAMES=${TLS_PUBLIC_HOSTNAMES:-}
PUBLIC_IPS=${TLS_PUBLIC_IPS:-}
OSD_MODE=${OSD_TLS_MODE:-selfsigned}
OWNER=${TLS_FILE_OWNER:-1000:1000}
SYSTEM_CA_BUNDLE=${SYSTEM_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}

# Subjects are a single CN on purpose: OpenSearch takes nodes_dn / admin_dn from environment
# variables, where a comma would split the DN into a list.
NODE_DN=${OPENSEARCH_NODE_DN:-CN=opensearch-node}
ADMIN_DN=${OPENSEARCH_ADMIN_DN:-CN=opensearch-admin}

CA_KEY="$CERTS_DIR/ca/root-ca.key"
CA_CERT="$CERTS_DIR/ca/root-ca.pem"
changed=0

log() { echo "[certs] $*"; }

# "a,b" "c" -> "DNS:a,DNS:b,DNS:c" ; IPs get the IP: prefix
san_list() {
  out=""
  for n in $(echo "$1" | tr ',' ' '); do
    [ -n "$n" ] || continue
    case "$n" in
      *[!0-9.]*) entry="DNS:$n" ;;
      *) entry="IP:$n" ;;
    esac
    out="${out:+$out,}$entry"
  done
  echo "$out"
}

ensure_ca() {
  mkdir -p "$CERTS_DIR/ca"
  chmod 700 "$CERTS_DIR/ca"
  if [ -s "$CA_KEY" ] && [ -s "$CA_CERT" ]; then
    return
  fi
  log "creating private root CA (${CA_DAYS} days)"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out "$CA_KEY.tmp" 2>/dev/null
  openssl req -x509 -new -key "$CA_KEY.tmp" -sha256 -days "$CA_DAYS" \
    -subj "/CN=observability-stack-root-ca" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -out "$CA_CERT.tmp"
  chmod 600 "$CA_KEY.tmp"
  mv "$CA_KEY.tmp" "$CA_KEY"
  mv "$CA_CERT.tmp" "$CA_CERT"
  changed=1
}

# needs_issue <cert> <key> <san-string>: 0 when the certificate must be (re)issued
needs_issue() {
  cert=$1
  key=$2
  sans=$3
  [ -s "$cert" ] || return 0
  [ -s "$key" ] || return 0
  openssl x509 -in "$cert" -noout -checkend $((RENEW_BEFORE_DAYS * 86400)) >/dev/null || return 0
  openssl verify -CAfile "$CA_CERT" "$cert" >/dev/null 2>&1 || return 0
  [ "$(cat "$cert.sans" 2>/dev/null)" = "$sans" ] || return 0
  return 1
}

# issue <cert> <key> <subject> <eku> <sans>  ->  certificate + PKCS#8 private key
issue() {
  cert=$1 key=$2 subject=$3 eku=$4 sans=$5
  mkdir -p "$(dirname "$cert")"
  needs_issue "$cert" "$key" "$sans" || return 0
  log "issuing $cert ($subject${sans:+; $sans})"
  ext=$(mktemp)
  {
    echo "basicConstraints=critical,CA:FALSE"
    echo "keyUsage=critical,digitalSignature,keyEncipherment"
    echo "extendedKeyUsage=$eku"
    [ -z "$sans" ] || echo "subjectAltName=$sans"
  } >"$ext"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$key.tmp" 2>/dev/null
  openssl req -new -key "$key.tmp" -subj "/${subject}" -out "$cert.csr"
  openssl x509 -req -in "$cert.csr" -CA "$CA_CERT" -CAkey "$CA_KEY" -CAcreateserial \
    -CAserial "$CERTS_DIR/ca/root-ca.srl" -days "$LEAF_DAYS" -sha256 -extfile "$ext" \
    -out "$cert.tmp" 2>/dev/null
  rm -f "$cert.csr" "$ext"
  # key first, then certificate: a watcher that fires in between sees the old pair at worst
  mv "$key.tmp" "$key"
  mv "$cert.tmp" "$cert"
  echo "$sans" >"$cert.sans"
  changed=1
}

# install_pair <src-cert> <src-key> <dst-dir>: copy a certificate/key we did not issue (custom or
# Let's Encrypt) to <dst-dir>/cert.pem + key.pem, converting the key to PKCS#8. Only touches the
# destination when the content differs, so watchers do not restart for nothing.
install_pair() {
  src_cert=$1 src_key=$2 dst=$3
  mkdir -p "$dst"
  openssl x509 -in "$src_cert" -noout >/dev/null
  openssl pkey -in "$src_key" -out "$dst/key.pem.tmp"
  if cmp -s "$src_cert" "$dst/cert.pem" && cmp -s "$dst/key.pem.tmp" "$dst/key.pem"; then
    rm -f "$dst/key.pem.tmp"
    return 0
  fi
  log "installing $src_cert -> $dst/cert.pem"
  cp "$src_cert" "$dst/cert.pem.tmp"
  mv "$dst/key.pem.tmp" "$dst/key.pem"
  mv "$dst/cert.pem.tmp" "$dst/cert.pem"
  rm -f "$dst/cert.pem.sans"
  changed=1
}

dashboards_cert() {
  dst="$CERTS_DIR/dashboards"
  case "$OSD_MODE" in
    selfsigned)
      issue "$dst/cert.pem" "$dst/key.pem" "CN=opensearch-dashboards" "serverAuth" \
        "$(san_list "opensearch-dashboards,localhost,127.0.0.1,$PUBLIC_HOSTNAMES,$PUBLIC_IPS")"
      ;;
    custom)
      src="$CERTS_DIR/custom/dashboards"
      if [ ! -s "$src/cert.pem" ] || [ ! -s "$src/key.pem" ]; then
        log "ERROR: OSD_TLS_MODE=custom needs $src/cert.pem (full chain) and $src/key.pem"
        exit 1
      fi
      install_pair "$src/cert.pem" "$src/key.pem" "$dst"
      ;;
    letsencrypt)
      host=$(echo "$PUBLIC_HOSTNAMES" | cut -d, -f1)
      live="$CERTS_DIR/letsencrypt/live/$host"
      if [ -n "$host" ] && [ -s "$live/fullchain.pem" ] && [ -s "$live/privkey.pem" ]; then
        install_pair "$live/fullchain.pem" "$live/privkey.pem" "$dst"
      elif [ ! -s "$dst/cert.pem" ]; then
        # first start: serve a private-CA certificate until certbot has obtained the real one
        log "no Let's Encrypt certificate for '${host:-<TLS_PUBLIC_HOSTNAMES unset>}' yet; using a temporary private-CA certificate"
        issue "$dst/cert.pem" "$dst/key.pem" "CN=opensearch-dashboards" "serverAuth" \
          "$(san_list "opensearch-dashboards,localhost,127.0.0.1,$PUBLIC_HOSTNAMES,$PUBLIC_IPS")"
      fi
      ;;
    *)
      log "ERROR: OSD_TLS_MODE must be selfsigned, custom or letsencrypt (got '$OSD_MODE')"
      exit 1
      ;;
  esac
}

# root-ca.pem = the private CA only. ca-bundle.pem = the private CA plus the public CAs, for
# clients that may also talk to endpoints with publicly trusted certificates (a managed OpenSearch,
# a Let's Encrypt Dashboards), because setting a custom CA replaces the system trust store.
publish_ca() {
  bundle=$(mktemp)
  cat "$CA_CERT" >"$bundle"
  [ -s "$SYSTEM_CA_BUNDLE" ] && cat "$SYSTEM_CA_BUNDLE" >>"$bundle"
  for d in opensearch otlp dashboards clients; do
    mkdir -p "$CERTS_DIR/$d"
    if ! cmp -s "$CA_CERT" "$CERTS_DIR/$d/root-ca.pem"; then
      cp "$CA_CERT" "$CERTS_DIR/$d/root-ca.pem.tmp"
      mv "$CERTS_DIR/$d/root-ca.pem.tmp" "$CERTS_DIR/$d/root-ca.pem"
    fi
    if ! cmp -s "$bundle" "$CERTS_DIR/$d/ca-bundle.pem"; then
      cp "$bundle" "$CERTS_DIR/$d/ca-bundle.pem.tmp"
      mv "$CERTS_DIR/$d/ca-bundle.pem.tmp" "$CERTS_DIR/$d/ca-bundle.pem"
    fi
  done
  rm -f "$bundle"
}

run_once() {
  changed=0
  ensure_ca
  publish_ca

  os="$CERTS_DIR/opensearch"
  # transport (node-to-node): nodes authenticate each other, so both server and client usage
  issue "$os/node.pem" "$os/node-key.pem" "$NODE_DN" "serverAuth,clientAuth" "$(san_list "opensearch,localhost")"
  # REST :9200, reachable as opensearch (in the network), localhost and the public names
  issue "$os/http.pem" "$os/http-key.pem" "CN=opensearch" "serverAuth" \
    "$(san_list "opensearch,localhost,127.0.0.1,$PUBLIC_HOSTNAMES,$PUBLIC_IPS")"
  # superuser certificate for securityadmin.sh
  issue "$os/admin.pem" "$os/admin-key.pem" "$ADMIN_DN" "clientAuth" ""
  # OTLP receivers: one certificate for both otel-collector and data-prepper
  issue "$CERTS_DIR/otlp/cert.pem" "$CERTS_DIR/otlp/key.pem" "CN=otlp" "serverAuth" \
    "$(san_list "otel-collector,data-prepper,localhost,127.0.0.1,$PUBLIC_HOSTNAMES,$PUBLIC_IPS")"
  dashboards_cert

  # OpenSearch and Dashboards run as 1000:1000. Private keys are 0640 owned by 1000:1000, so
  # other containers that need a key (otel-collector, data-prepper) get group 1000 via group_add
  # instead of the key being world-readable.
  chown -R "$OWNER" "$os" "$CERTS_DIR/otlp" "$CERTS_DIR/dashboards" "$CERTS_DIR/clients"
  find "$os" "$CERTS_DIR/otlp" "$CERTS_DIR/dashboards" -name '*key.pem' -exec chmod 640 {} +
  find "$os" "$CERTS_DIR/otlp" "$CERTS_DIR/dashboards" "$CERTS_DIR/clients" -name '*.pem' ! -name '*key.pem' -exec chmod 644 {} +
  chmod 755 "$os" "$CERTS_DIR/otlp" "$CERTS_DIR/dashboards" "$CERTS_DIR/clients"

  [ "$changed" = 1 ] && log "certificates updated" || log "certificates up to date"
}

# Seconds until the next check: short while a Let's Encrypt certificate is still awaited.
next_check_interval() {
  if [ "$OSD_MODE" = letsencrypt ]; then
    host=$(echo "$PUBLIC_HOSTNAMES" | cut -d, -f1)
    if [ -n "$host" ] && [ ! -s "$CERTS_DIR/letsencrypt/live/$host/fullchain.pem" ]; then
      echo "${TLS_FIRST_CERT_INTERVAL:-60}"
      return
    fi
  fi
  echo "${TLS_CHECK_INTERVAL:-3600}"
}

case "${1:-once}" in
  once)
    run_once
    ;;
  loop)
    # long-running mode for the certs service: check on start, then every TLS_CHECK_INTERVAL.
    # While Dashboards still serves the temporary certificate waiting for certbot's first Let's
    # Encrypt certificate, check every TLS_FIRST_CERT_INTERVAL instead, so it is installed within a
    # minute of being issued rather than up to an hour later.
    rm -f "$CERTS_DIR/.ready"
    run_once
    touch "$CERTS_DIR/.ready"
    while sleep "$(next_check_interval)"; do
      run_once || log "WARNING: check failed, retrying in $(next_check_interval)s"
    done
    ;;
  *)
    echo "usage: $0 [once|loop]" >&2
    exit 2
    ;;
esac
