#!/usr/bin/env bash
# Stops and removes the wslc infrastructure containers created by start-infra-wslc.sh.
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
  WSLC="wslc.exe"
elif [[ -x "/mnt/c/Program Files/WSL/wslc.exe" ]]; then
  WSLC="/mnt/c/Program Files/WSL/wslc.exe"
elif [[ -x "/c/Program Files/WSL/wslc.exe" ]]; then
  WSLC="/c/Program Files/WSL/wslc.exe"
else
  echo "Error: wslc.exe not found in PATH." >&2
  exit 1
fi

for name in kafka-ui keycloak kafka postgres; do
  "$WSLC" container stop "$name" >/dev/null 2>&1 || true
  if "$WSLC" container rm -f "$name" >/dev/null 2>&1; then
    echo "Removed $name"
  fi
done

"$WSLC" network rm ecommerce-infra >/dev/null 2>&1 || true

if [[ "$REMOVE_VOLUMES" == true ]]; then
  if "$WSLC" volume rm ecommerce-pgdata >/dev/null 2>&1; then
    echo "Removed volume ecommerce-pgdata"
  fi
fi
