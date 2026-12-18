#!/bin/zsh
# Installs Plateau's root helper as a launchd daemon.
#
# Installing the helper does NOT enable any hardware write: with no policy file it refuses every
# write. Enabling a mechanism is a separate, deliberate step (docs/SAFETY.md).
#
# Changes made (all reverted by uninstall-helper.sh):
#   /Library/PrivilegedHelperTools/com.plateau.helper   (root:wheel 755)
#   /Library/LaunchDaemons/com.plateau.helper.plist     (root:wheel 644)
#   /Library/Application Support/Plateau/               (root:wheel 755; state file written on first change)
#   /var/run/com.plateau.helper.sock                     (created by the daemon)
#   /var/log/com.plateau.helper.log
set -euo pipefail
cd "$(dirname "$0")/.."

LABEL=com.plateau.helper
BIN=build/com.plateau.helper
DEST=/Library/PrivilegedHelperTools/com.plateau.helper
PLIST=/Library/LaunchDaemons/com.plateau.helper.plist
SOCK=/var/run/com.plateau.helper.sock
POLICY="/Library/Application Support/Plateau/helper-policy.json"

[[ -x $BIN ]] || { echo "Build first: make helper"; exit 1; }
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo scripts/install-helper.sh"; exit 1; }

# Copy the build to a private place first, so the file checked is the file installed.
STAGE=$(mktemp -d /var/tmp/plateau-install.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
install -o root -g wheel -m 755 "$BIN" "$STAGE/com.plateau.helper"
SUM=$(shasum -a 256 "$STAGE/com.plateau.helper" | awk '{print $1}')

echo "This installs a root launchd daemon. Hardware writes stay disabled until you create a policy file."
echo "Helper SHA-256: $SUM"
echo "Compare it with the checksum from your own 'make helper' (shasum -a 256 build/com.plateau.helper)."
if [[ -e $POLICY ]]; then
  echo "NOTE: a policy file already exists and will be used:"
  cat "$POLICY"
fi
read "reply?Continue? [y/N] "
[[ $reply == [yY] ]] || { echo "Cancelled."; exit 0; }

# Stop a running copy first (its SIGTERM handler rolls back), and wait for it to be gone,
# so the binary is never replaced under a running daemon and bootstrap doesn't race bootout.
if launchctl print system/$LABEL >/dev/null 2>&1; then
  launchctl bootout system/$LABEL || true
  for _ in {1..20}; do launchctl print system/$LABEL >/dev/null 2>&1 || break; sleep 0.5; done
  if launchctl print system/$LABEL >/dev/null 2>&1; then
    echo "The running helper did not stop; nothing was changed. Check: sudo launchctl print system/$LABEL"
    exit 1
  fi
fi

install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$STAGE/com.plateau.helper" "$DEST"
install -o root -g wheel -m 644 scripts/com.plateau.helper.plist "$PLIST"
install -d -o root -g wheel -m 755 "/Library/Application Support/Plateau"

if ! launchctl bootstrap system "$PLIST"; then
  echo "launchd didn't start the helper. Its files are installed; nothing was written to the hardware."
  echo "Look at: sudo launchctl print system/$LABEL   To remove everything: sudo scripts/uninstall-helper.sh"
  exit 1
fi

# Wait for the daemon's socket; report plainly if it doesn't come up.
for _ in {1..20}; do [[ -S $SOCK ]] && break; sleep 0.5; done
if [[ ! -S $SOCK ]]; then
  echo "Installed, but the helper's socket didn't appear within 10 s."
  echo "Look at: /var/log/com.plateau.helper.log and 'sudo launchctl print system/$LABEL'."
  echo "To remove everything: sudo scripts/uninstall-helper.sh"
  exit 1
fi

"$DEST" --policy
echo "Installed and running. Log: /var/log/com.plateau.helper.log"
