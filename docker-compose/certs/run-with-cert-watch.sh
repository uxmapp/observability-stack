#!/bin/sh
# run-with-cert-watch.sh <file>[,<file>...] -- <command> [args...]
# run-with-cert-watch.sh --check-ports <port>[,<port>...]
#
# For services that cannot hot reload TLS files (OpenSearch Dashboards, Data Prepper): runs the
# command, checks the files every CERT_WATCH_INTERVAL seconds (default 300) and, when one of them
# changed, stops the command and exits. The container's restart policy then starts it again with
# the new certificate, so only this one container restarts on renewal.
#
# Liveness (optional): with LIVENESS_PORTS=<port>[,<port>...] set, it also checks every
# LIVENESS_INTERVAL seconds (default 30), after a LIVENESS_GRACE start-up period (default 300),
# that each port is listening. After LIVENESS_FAILURES failed checks in a row (default 3) it stops
# the command and exits 1, so the restart policy starts it again. Data Prepper needs this: when it
# starts before OpenSearch is ready, its pipelines can halt and close the OTLP port while the JVM
# keeps running, and the container stays "Up" with nothing listening.
#
# --check-ports exits 0 when every given port is listening (for a compose healthcheck).
set -eu

# listening <port>: true when a TCP socket in this network namespace listens on <port>
listening() {
  hex=$(printf ':%04X' "$1")
  cat /proc/net/tcp /proc/net/tcp6 2>/dev/null |
    awk -v p="$hex" '$4 == "0A" && toupper(substr($2, length($2) - 4)) == p { found = 1 } END { exit !found }'
}

all_listening() {
  for p in $(echo "$1" | tr ',' ' '); do
    listening "$p" || return 1
  done
}

if [ "${1:-}" = "--check-ports" ]; then
  all_listening "$2"
  exit $?
fi

files=$1
shift
[ "${1:-}" = "--" ] && shift

sum() {
  for f in $(echo "$files" | tr ',' ' '); do
    cksum "$f" 2>/dev/null || echo "missing $f"
  done
}

cert_interval=${CERT_WATCH_INTERVAL:-300}
ports=${LIVENESS_PORTS:-}
live_interval=${LIVENESS_INTERVAL:-30}
live_grace=${LIVENESS_GRACE:-300}
live_max=${LIVENESS_FAILURES:-3}
tick=$cert_interval
[ -n "$ports" ] && [ "$live_interval" -lt "$tick" ] && tick=$live_interval

"$@" &
child=$!
trap 'kill -TERM "$child" 2>/dev/null; wait "$child"; exit 0' TERM INT

stop_child() {
  kill -TERM "$child" 2>/dev/null || true
  wait "$child" || true
}

before=$(sum)
elapsed=0
since_cert=0
failures=0
while kill -0 "$child" 2>/dev/null; do
  sleep "$tick" &
  wait $! || true
  kill -0 "$child" 2>/dev/null || break
  elapsed=$((elapsed + tick))
  since_cert=$((since_cert + tick))

  if [ "$since_cert" -ge "$cert_interval" ]; then
    since_cert=0
    if [ "$(sum)" != "$before" ]; then
      echo "[cert-watch] certificate changed, restarting to load it"
      stop_child
      exit 0
    fi
  fi

  if [ -n "$ports" ] && [ "$elapsed" -ge "$live_grace" ]; then
    if all_listening "$ports"; then
      failures=0
    else
      failures=$((failures + 1))
      echo "[cert-watch] liveness: port(s) $ports not listening ($failures/$live_max)"
      if [ "$failures" -ge "$live_max" ]; then
        echo "[cert-watch] liveness: giving up, restarting the container"
        stop_child
        exit 1
      fi
    fi
  fi
done

# the command exited on its own: pass its exit code on
wait "$child"
