#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALL_DIR="/tmp/observability-stack-e2e"

rm -rf "$INSTALL_DIR"

cleanup() {
  local rc=$?
  if [ -d "$INSTALL_DIR" ]; then
    # Dump logs before teardown removes the containers (a later CI step would find none)
    if [ "$rc" -ne 0 ]; then
      echo "==> Test failed (exit $rc), container logs:"
      docker compose -f "$INSTALL_DIR/docker-compose.yml" --project-directory "$INSTALL_DIR" logs --no-color --tail=100 2>&1 || true
    fi
    echo "==> Tearing down..."
    docker compose -f "$INSTALL_DIR/docker-compose.yml" --project-directory "$INSTALL_DIR" down -v --remove-orphans 2>/dev/null || true
    # The certs container writes certs/ as root; remove it from a container, as the runner user can't
    docker run --rm -v "$INSTALL_DIR:/install" "alpine:${TLS_ALPINE_VERSION:-3.22}" rm -rf /install/certs 2>/dev/null || true
    rm -rf "$INSTALL_DIR"
  fi
  return "$rc"
}
trap cleanup EXIT

echo "==> Running install.sh..."
# Patch install.sh to read from stdin instead of /dev/tty (no TTY in CI)
# and replace git clone with a local copy so we test the PR's code
PATCHED_SCRIPT=$(mktemp)
sed -e 's|< /dev/tty||g' \
    -e 's|git clone --depth 1 "$REPO_URL" "$INSTALL_DIR" >/dev/null 2>\&1|cp -r "'"$PROJECT_DIR"'/." "$INSTALL_DIR"|' \
    "$PROJECT_DIR/install.sh" > "$PATCHED_SCRIPT"
chmod +x "$PATCHED_SCRIPT"

# Feed answers: install dir, no examples, no otel demo, no custom creds
printf '%s\n' "$INSTALL_DIR" "n" "n" "n" | bash "$PATCHED_SCRIPT" --skip-pull
rm -f "$PATCHED_SCRIPT"

# Read .env values as literal strings; don't source or eval (values aren't shell-safe).
while IFS='=' read -r key value; do
  if [[ $value =~ ^\'(.*)\'$ || $value =~ ^\"(.*)\"$ ]]; then value="${BASH_REMATCH[1]}"; fi
  printf -v "$key" '%s' "$value"
done < <(grep -E '^(OPENSEARCH_USER|OPENSEARCH_PASSWORD|OPENSEARCH_DASHBOARDS_PORT|OTEL_COLLECTOR_PORT_HTTP|PROMETHEUS_PORT)=' "$INSTALL_DIR/.env")

source "$SCRIPT_DIR/checks.sh"
run_checks
run_negative_checks
# The install answered no to the example agents and the OTel Demo, so no
# anomaly detection setups may be seeded.
run_anomaly_detection_checks none
