#!/usr/bin/env bash
# Stops the Angular UI, all Spring Boot services, and the wslc infrastructure containers.
# Usage: ./stop-all-wslc.sh [-v|--volumes]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

VOLUME_FLAG=""
for arg in "$@"; do
  case "$arg" in
    -v|--volumes)
      VOLUME_FLAG="-v"
      ;;
    *)
      echo "Usage: $0 [-v|--volumes]" >&2
      exit 1
      ;;
  esac
done

UI_PIDFILE=".local/pids/ecommerce-ui.pid"
if [[ -f "$UI_PIDFILE" ]]; then
  ui_pid="$(cat "$UI_PIDFILE")"
  if kill -0 "$ui_pid" 2>/dev/null; then
    kill "$ui_pid" && echo "Stopped ecommerce-ui"
  fi
  rm -f "$UI_PIDFILE"
fi

./stop-services.sh

if [[ -n "$VOLUME_FLAG" ]]; then
  ./stop-infra-wslc.sh "$VOLUME_FLAG"
else
  ./stop-infra-wslc.sh
fi
