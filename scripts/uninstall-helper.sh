#!/bin/bash
# Removes the Brisa daemon and CLI. Fans are returned to macOS when the daemon stops.
#   sudo ./scripts/uninstall-helper.sh [--purge]   (--purge also deletes the configuration)
set -euo pipefail

LABEL="io.brisa.daemon"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

launchctl bootout "system/${LABEL}" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/${LABEL}.plist" \
      "/Library/PrivilegedHelperTools/${LABEL}" \
      /usr/local/bin/brisa \
      /var/run/brisad.sock

for arg in "$@"; do
  if [[ "$arg" == "--purge" ]]; then
    rm -rf "/Library/Application Support/Brisa" /var/log/brisad.log
  fi
done

echo "✓ Brisa helper removed. Fans are under macOS control."
