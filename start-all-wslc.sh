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

get_javac_major() {
  local javac_bin=""
  if [[ -n "${JAVA_HOME:-}" ]]; then
    if [[ -x "$JAVA_HOME/bin/javac" ]]; then
      javac_bin="$JAVA_HOME/bin/javac"
    elif [[ -x "$JAVA_HOME/bin/javac.exe" ]]; then
      javac_bin="$JAVA_HOME/bin/javac.exe"
    fi
  fi
  if [[ -z "$javac_bin" ]]; then
    javac_bin="$(command -v javac || command -v javac.exe || true)"
  fi
  [[ -n "$javac_bin" ]] || return 1
  "$javac_bin" -version 2>&1 | sed -nE 's/.*javac[[:space:]]+(1\.)?([0-9]+).*/\2/p' | head -n1
}

JAVA_MAJOR="$(get_javac_major || true)"
if [[ -z "$JAVA_MAJOR" || "$JAVA_MAJOR" -lt 25 ]]; then
  for dir in \
    "$HOME/.jdks/"*25* \
    "$HOME/.sdkman/candidates/java/"*25* \
    /Library/Java/JavaVirtualMachines/*25*/Contents/Home \
    "$HOME/Library/Java/JavaVirtualMachines/"*25*/Contents/Home \
    /usr/lib/jvm/*25* \
    "/c/Program Files/Java/jdk-25"* \
    "/c/Program Files/Eclipse Adoptium/jdk-25"* \
    "/c/Program Files/Microsoft/jdk-25"* \
    "/c/Program Files/Zulu/zulu-25"* \
    "/c/Program Files/Amazon Corretto/jdk25"* \
    "/c/Program Files/BellSoft/"*25* \
    "$HOME/AppData/Local/Programs/Eclipse Adoptium/jdk-25"* \
    "/mnt/c/Program Files/Java/jdk-25"* \
    "/mnt/c/Program Files/Eclipse Adoptium/jdk-25"* \
    "/mnt/c/Program Files/Microsoft/jdk-25"* \
    "/mnt/c/Program Files/Zulu/zulu-25"* \
    "/mnt/c/Program Files/Amazon Corretto/jdk25"* \
    "/mnt/c/Program Files/BellSoft/"*25*; do
    if [[ -d "$dir" && ( -x "$dir/bin/javac" || -x "$dir/bin/javac.exe" ) ]]; then
      if command -v cygpath >/dev/null 2>&1; then
        export JAVA_HOME="$(cygpath -w "$dir")"
      else
        export JAVA_HOME="$dir"
      fi
      export PATH="$dir/bin:$PATH"
      echo "Using JDK 25 at $JAVA_HOME"
      JAVA_MAJOR="$(get_javac_major || true)"
      break
    fi
  done
fi

echo "=== [1/3] Starting infrastructure via wslc ==="
./start-infra-wslc.sh

echo
echo "=== [2/3] Starting Spring Boot services ==="
if [[ -n "$SKIP_BUILD" ]]; then
  ./start-services.sh --skip-build
elif [[ -n "$JAVA_MAJOR" && "$JAVA_MAJOR" -lt 25 ]]; then
  echo "JDK 25 not found (active JDK is $JAVA_MAJOR); building with -Djava.version=$JAVA_MAJOR..."
  mvn -B -ntp -q package -DskipTests "-Djava.version=$JAVA_MAJOR"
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
