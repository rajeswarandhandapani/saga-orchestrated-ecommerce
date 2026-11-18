#!/usr/bin/env bash
# Starts the full stack in strict dependency order without Docker:
#   1. Infra via wslc.exe (postgres, kafka, keycloak, kafka-ui)
#   2. Spring Boot services (discovery -> domain services -> orchestrator -> gateway)
#   3. Angular UI (ecommerce-ui on :4300)
# Usage: ./start-all-wslc.sh [--skip-build]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

SKIP_BUILD=""
for arg in "$@"; do
  case "$arg" in
    --skip-build)
      SKIP_BUILD="--skip-build"
      ;;
    *)
      echo "Usage: $0 [--skip-build]" >&2
      exit 1
      ;;
  esac
done

echo "=== [1/3] Starting infrastructure via wslc ==="
./start-infra-wslc.sh

echo
echo "=== [2/3] Starting Spring Boot services ==="
if [[ -n "$SKIP_BUILD" ]]; then
  ./start-services.sh --skip-build
else
  ./start-services.sh
fi

echo
echo "=== [3/3] Starting Angular UI (ecommerce-ui) ==="
mkdir -p .local/logs .local/pids

if [[ ! -d "ecommerce-ui/node_modules" ]]; then
  echo "Installing ecommerce-ui npm dependencies..."
  (cd ecommerce-ui && npm install)
fi

UI_PIDFILE=".local/pids/ecommerce-ui.pid"
UI_LOG="$SCRIPT_DIR/.local/logs/ecommerce-ui.log"

if [[ -f "$UI_PIDFILE" ]] && kill -0 "$(cat "$UI_PIDFILE")" 2>/dev/null; then
  echo "ecommerce-ui already running (pid $(cat "$UI_PIDFILE"))"
else
  pushd ecommerce-ui >/dev/null
  nohup npm start > "$UI_LOG" 2>&1 &
  echo $! > "$SCRIPT_DIR/$UI_PIDFILE"
  popd >/dev/null

  printf 'Starting %-26s :4300 ' "ecommerce-ui"
  for _ in {1..90}; do
    if curl -fsS "http://localhost:4300" >/dev/null 2>&1; then
      echo "UP"
      break
    fi
    if ! kill -0 "$(cat "$UI_PIDFILE")" 2>/dev/null; then
      break
    fi
    sleep 2
  done
  if ! curl -fsS "http://localhost:4300" >/dev/null 2>&1; then
    echo "FAILED - see .local/logs/ecommerce-ui.log" >&2
    exit 1
  fi
fi

echo
echo "All services UP:"
echo "  Shop UI   : http://localhost:4300"
echo "  Gateway   : http://localhost:9000"
echo "  Eureka    : http://localhost:9761"
echo "  Kafka UI  : http://localhost:8085"
echo "  Keycloak  : http://localhost:8180  (admin/admin)"
echo "  Postgres  : localhost:5433"
echo "Logs        : .local/logs/"
