#!/bin/bash
# Installs the Brisa daemon (brisad) as a launchd service and the `brisa` CLI.
#
#   sudo ./scripts/install-helper.sh [DIR]
#
# DIR must contain the `brisad` and `brisa` binaries (default: the release build
# folder, or the directory of this script when run from inside Brisa.app).
set -euo pipefail

LABEL="io.brisa.daemon"
DAEMON_DST="/Library/PrivilegedHelperTools/${LABEL}"
PLIST="/Library/LaunchDaemons/${LABEL}.plist"
CLI_DST="/usr/local/bin/brisa"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0 ${*:-}" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:-}"
if [[ -z "$SRC" ]]; then
  for candidate in "$SCRIPT_DIR/../.build/release" "$SCRIPT_DIR/../MacOS" "$SCRIPT_DIR"; do
    if [[ -x "$candidate/brisad" ]]; then SRC="$candidate"; break; fi
  done
fi
if [[ -z "$SRC" || ! -x "$SRC/brisad" || ! -x "$SRC/brisa" ]]; then
  echo "Cannot find brisad and brisa binaries (looked in: ${SRC:-<none>})." >&2
  echo "Build first: swift build -c release" >&2
  exit 1
fi

echo "→ Installing from $SRC"

# Stop a running copy first (it gives the fans back to macOS on exit).
launchctl bootout "system/${LABEL}" 2>/dev/null || true

install -d -m 755 -o root -g wheel /Library/PrivilegedHelperTools
install -m 755 -o root -g wheel "$SRC/brisad" "$DAEMON_DST"
install -d -m 755 /usr/local/bin
install -m 755 -o root -g wheel "$SRC/brisa" "$CLI_DST"
xattr -d com.apple.quarantine "$DAEMON_DST" "$CLI_DST" 2>/dev/null || true

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${DAEMON_DST}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>/var/log/brisad.log</string>
    <key>StandardErrorPath</key>
    <string>/var/log/brisad.log</string>
</dict>
</plist>
EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"

launchctl bootstrap system "$PLIST"
launchctl enable "system/${LABEL}"
launchctl kickstart -k "system/${LABEL}"

for _ in 1 2 3 4 5 6 7 8 9 10; do
  if [[ -S /var/run/brisad.sock ]]; then
    echo "✓ brisad is running. Try: brisa status"
    exit 0
  fi
  sleep 0.5
done
echo "⚠️  brisad did not start; check /var/log/brisad.log" >&2
exit 1
