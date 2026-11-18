#!/usr/bin/env bash
# Infrastructure only, using WSL native containers (wslc.exe) instead of Docker.
# Mirrors infra/compose.yml and start-infra.sh.
set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

if command -v wslc.exe >/dev/null 2>&1; then
  WSLC="wslc.exe"
elif [[ -x "/mnt/c/Program Files/WSL/wslc.exe" ]]; then
  WSLC="/mnt/c/Program Files/WSL/wslc.exe"
elif [[ -x "/c/Program Files/WSL/wslc.exe" ]]; then
  WSLC="/c/Program Files/WSL/wslc.exe"
else
  echo "Error: wslc.exe not found. Update WSL (wsl --update) and ensure wslc.exe is in PATH." >&2
  exit 1
fi

to_win_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -w "$1"
  elif command -v wslpath >/dev/null 2>&1; then
    wslpath -w "$1"
  else
    local dir base
    dir="$(cd "$(dirname "$1")" && pwd -W)"
    base="$(basename "$1")"
    printf '%s/%s\n' "$dir" "$base"
  fi
}

INIT_SQL_REL="infra/postgres/init.sql"
REALM_JSON_REL="infra/keycloak/ecommerce-realm.json"
[[ -f "$INIT_SQL_REL" ]] || { echo "Error: Missing $INIT_SQL_REL" >&2; exit 1; }
[[ -f "$REALM_JSON_REL" ]] || { echo "Error: Missing $REALM_JSON_REL" >&2; exit 1; }

HOST_INIT_SQL="$(to_win_path "$SCRIPT_DIR/$INIT_SQL_REL")"
HOST_REALM_JSON="$(to_win_path "$SCRIPT_DIR/$REALM_JSON_REL")"

NETWORK_NAME="ecommerce-infra"
VOLUME_NAME="ecommerce-pgdata"

if ! "$WSLC" network inspect "$NETWORK_NAME" >/dev/null 2>&1 &&
   ! "$WSLC" network ls 2>/dev/null | grep -Eq "(^|[[:space:]])${NETWORK_NAME}([[:space:]]|$)"; then
  echo "Creating network: $NETWORK_NAME"
  "$WSLC" network create "$NETWORK_NAME" >/dev/null
fi

if ! "$WSLC" volume inspect "$VOLUME_NAME" >/dev/null 2>&1 &&
   ! "$WSLC" volume ls -q 2>/dev/null | grep -Fxq "$VOLUME_NAME"; then
  echo "Creating volume: $VOLUME_NAME"
  "$WSLC" volume create "$VOLUME_NAME" >/dev/null
fi

for name in kafka-ui keycloak kafka postgres; do
  "$WSLC" container rm -f "$name" >/dev/null 2>&1 || true
done

echo "Starting postgres (postgres:18.6)..."
"$WSLC" run -d \
  --name postgres \
  --network "$NETWORK_NAME" \
  -p 5433:5432 \
  -e POSTGRES_USER=postgres \
  -e POSTGRES_PASSWORD=postgres \
  -v "${HOST_INIT_SQL}:/docker-entrypoint-initdb.d/init.sql:ro" \
  -v "${VOLUME_NAME}:/var/lib/postgresql" \
  postgres:18.6 >/dev/null

echo "Starting kafka (apache/kafka:4.3.1)..."
"$WSLC" run -d \
  --name kafka \
  --hostname kafka \
  --network "$NETWORK_NAME" \
  -p 9192:9192 \
  -e KAFKA_NODE_ID=1 \
  -e KAFKA_PROCESS_ROLES=broker,controller \
  -e KAFKA_LISTENERS=INTERNAL://:19092,EXTERNAL://:9192,CONTROLLER://:9093 \
  -e KAFKA_ADVERTISED_LISTENERS=INTERNAL://kafka:19092,EXTERNAL://localhost:9192 \
  -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=INTERNAL:PLAINTEXT,EXTERNAL:PLAINTEXT,CONTROLLER:PLAINTEXT \
  -e KAFKA_INTER_BROKER_LISTENER_NAME=INTERNAL \
  -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
  -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@kafka:9093 \
  -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
  -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
  -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
  -e KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS=0 \
  -e KAFKA_NUM_PARTITIONS=3 \
  apache/kafka:4.3.1 >/dev/null

echo "Starting keycloak (quay.io/keycloak/keycloak:26.8.0)..."
"$WSLC" run -d \
  --name keycloak \
  --network "$NETWORK_NAME" \
  -p 8180:8080 \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin \
  -e KC_BOOTSTRAP_ADMIN_PASSWORD=admin \
  -v "${HOST_REALM_JSON}:/opt/keycloak/data/import/ecommerce-realm.json:ro" \
  quay.io/keycloak/keycloak:26.8.0 \
  start-dev --import-realm --health-enabled=true >/dev/null

printf 'Waiting for postgres '
for _ in {1..75}; do
  if "$WSLC" exec postgres pg_isready -U postgres >/dev/null 2>&1; then
    echo "UP"
    break
  fi
  printf '.'
  sleep 2
done
if ! "$WSLC" exec postgres pg_isready -U postgres >/dev/null 2>&1; then
  echo " FAILED" >&2
  "$WSLC" container logs postgres >&2 || true
  exit 1
fi

printf 'Waiting for kafka '
for _ in {1..75}; do
  if "$WSLC" exec kafka /opt/kafka/bin/kafka-broker-api-versions.sh --bootstrap-server localhost:9192 >/dev/null 2>&1; then
    echo "UP"
    break
  fi
  printf '.'
  sleep 2
done
if ! "$WSLC" exec kafka /opt/kafka/bin/kafka-broker-api-versions.sh --bootstrap-server localhost:9192 >/dev/null 2>&1; then
  echo " FAILED" >&2
  "$WSLC" container logs kafka >&2 || true
  exit 1
fi

echo "Starting kafka-ui (kafbat/kafka-ui:v1.5.0)..."
"$WSLC" run -d \
  --name kafka-ui \
  --network "$NETWORK_NAME" \
  -p 8085:8080 \
  -e KAFKA_CLUSTERS_0_NAME=ecommerce \
  -e KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS=kafka:19092 \
  kafbat/kafka-ui:v1.5.0 >/dev/null

keycloak_ready() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsS http://localhost:8180/realms/ecommerce >/dev/null 2>&1
  else
    "$WSLC" exec keycloak /bin/bash -c "exec 3<>/dev/tcp/127.0.0.1/9000 && printf 'GET /health/ready HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3 && grep -q '\"UP\"' <&3" >/dev/null 2>&1
  fi
}

printf 'Waiting for keycloak '
for _ in {1..150}; do
  if keycloak_ready; then
    echo "UP"
    break
  fi
  printf '.'
  sleep 2
done
if ! keycloak_ready; then
  echo " FAILED" >&2
  "$WSLC" container logs keycloak >&2 || true
  exit 1
fi

echo
echo "Postgres  : localhost:5433"
echo "Kafka     : localhost:9192   (UI: http://localhost:8085)"
echo "Keycloak  : http://localhost:8180  (admin/admin)"
