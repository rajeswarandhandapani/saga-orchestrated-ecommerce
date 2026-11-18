#!/usr/bin/env bash
# Stops and removes the infrastructure containers created by start-infra-wslc.sh (wslc.exe, podman, or docker).
# Usage: ./stop-infra-wslc.sh [-v|--volumes]
set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

REMOVE_VOLUMES=false
for arg in "$@"; do
  case "$arg" in
    -v|--volumes)
      REMOVE_VOLUMES=true
      ;;
    *)
      echo "Usage: $0 [-v|--volumes]" >&2
      exit 1
      ;;
  esac
done

if command -v wslc.exe >/dev/null 2>&1; then
  CONTAINER_CLI="wslc.exe"
elif [[ -x "/mnt/c/Program Files/WSL/wslc.exe" ]]; then
  CONTAINER_CLI="/mnt/c/Program Files/WSL/wslc.exe"
elif [[ -x "/c/Program Files/WSL/wslc.exe" ]]; then
  CONTAINER_CLI="/c/Program Files/WSL/wslc.exe"
elif command -v podman >/dev/null 2>&1; then
  CONTAINER_CLI="podman"
elif command -v docker >/dev/null 2>&1; then
  CONTAINER_CLI="docker"
else
  echo "Error: No supported container runtime found (tried wslc.exe, podman, docker)." >&2
  exit 1
fi

for name in kafka-ui keycloak kafka postgres; do
  "$CONTAINER_CLI" container stop "$name" >/dev/null 2>&1 || true
  if "$CONTAINER_CLI" container rm -f "$name" >/dev/null 2>&1; then
    echo "Removed $name"
  fi
done

"$CONTAINER_CLI" network rm ecommerce-infra >/dev/null 2>&1 || true

if [[ "$REMOVE_VOLUMES" == true ]]; then
  if "$CONTAINER_CLI" volume rm ecommerce-pgdata >/dev/null 2>&1; then
    echo "Removed volume ecommerce-pgdata"
  fi
fi
