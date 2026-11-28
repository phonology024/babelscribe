#!/usr/bin/env bash
# Run a build command, again only when macOS' disk image tool says it is busy:
#   retry_resource_busy.sh npx tauri build --ci ...
#
# On GitHub's Macs, making the .dmg now and then fails with "hdiutil: create failed - Resource busy": something else on
# the machine (the virus scanner, Spotlight) has the new volume open for a moment. That, and only that, is tried again,
# at most twice. Every other failure, and a third "busy", ends with the command's own exit code.
set -uo pipefail

retries=2
attempt=0
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

while true; do
  "$@" 2>&1 | tee "$log"
  code=${PIPESTATUS[0]}
  [ "$code" -eq 0 ] && exit 0
  if [ "$attempt" -ge "$retries" ] || ! grep -q "hdiutil: .*Resource busy" "$log"; then
    exit "$code"
  fi
  attempt=$((attempt + 1))
  echo "::warning::hdiutil: Resource busy while making the .dmg; trying again ($attempt of $retries)"
  sleep "${RETRY_WAIT:-30}"
done
