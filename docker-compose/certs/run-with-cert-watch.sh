#!/bin/sh
# run-with-cert-watch.sh <file>[,<file>...] -- <command> [args...]
#
# For services that cannot hot reload TLS files (OpenSearch Dashboards, Data Prepper): runs the
# command, checks the files every CERT_WATCH_INTERVAL seconds (default 300) and, when one of them
# changed, stops the command and exits. The container's restart policy then starts it again with
# the new certificate, so only this one container restarts on renewal.
set -eu

files=$1
shift
[ "${1:-}" = "--" ] && shift

sum() {
  for f in $(echo "$files" | tr ',' ' '); do
    cksum "$f" 2>/dev/null || echo "missing $f"
  done
}

"$@" &
child=$!
trap 'kill -TERM "$child" 2>/dev/null; wait "$child"; exit 0' TERM INT

before=$(sum)
while kill -0 "$child" 2>/dev/null; do
  sleep "${CERT_WATCH_INTERVAL:-300}" &
  wait $! || true
  kill -0 "$child" 2>/dev/null || break
  if [ "$(sum)" != "$before" ]; then
    echo "[cert-watch] certificate changed, restarting to load it"
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" || true
    exit 0
  fi
done

# the command exited on its own: pass its exit code on
wait "$child"
