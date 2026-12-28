#!/bin/zsh -f
# Installs Plateau's root helper as a launchd daemon.
#
#   make helper && shasum -a 256 build/com.plateau.helper     # as yourself: note the checksum
#   sudo scripts/install-helper.sh <that checksum>
#
# Options (the app's Hardware & Safety page uses all three, through plateau-admin.sh):
#   --yes          don't ask "Continue?" (everything else is printed as usual)
#   --consent      record the person's agreement to the setup checks (setup-consent.json): the helper
#                  then checks each feature on this Mac when the app asks, and switches on what passes
#   --from <dir>   install the helper and launchd file from <dir> (the app bundle's
#                  Contents/Resources/Helper) instead of build/ and scripts/
#
# Installing the helper does NOT enable any hardware write: until a policy file exists it refuses every
# write. A feature is switched on only by a pass of its check on this Mac, which the helper runs at the
# app's request and only with --consent. With --consent the helper also switches macOS's Charge Limit on
# as it starts, before its check, and confirms it in use (docs/SAFETY.md §2b).
#
# Changes made (all reverted by uninstall-helper.sh):
#   /Library/PrivilegedHelperTools/com.plateau.helper   (root:wheel 755)
#   /Library/LaunchDaemons/com.plateau.helper.plist     (root:wheel 644)
#   /Library/Application Support/Plateau/               (root:wheel 755; state file written on first change)
#   /Library/Application Support/Plateau/setup-consent.json  (root:wheel 644, with --consent; kept on
#                                                        removal unless uninstall-helper.sh --forget)
#   /var/run/com.plateau.helper.sock                     (created by the daemon, root:admin 660)
#   /var/log/com.plateau.helper.log
set -euo pipefail
# Root runs only what's in the system folders, whatever PATH sudo passed on (SAFETY §5a).
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

usage() {
  echo "Usage: sudo scripts/install-helper.sh [--yes] [--consent] [--from <dir>] <sha256 of the helper>"
  exit 1
}
YES=0 CONSENT=0 FROM=""
while (( $# > 0 )); do
  case $1 in
    --yes) YES=1; shift ;;
    --consent) CONSENT=1; shift ;;
    --from) (( $# >= 2 )) && [[ -n $2 && $2 != --* ]] || usage; FROM=$2; shift 2 ;;
    --*) usage ;;
    *) break ;;
  esac
done
(( $# <= 1 )) || usage

if [[ -n $FROM ]]; then
  [[ -d $FROM ]] || { echo "Not a folder: $FROM"; exit 1; }
  BIN="$FROM/com.plateau.helper"
  PLIST_REF="$FROM/com.plateau.helper.plist"
  BIN_NAME="the helper in this copy of Plateau"
  REMOVE_HINT="To remove everything: Remove helper on Plateau's Hardware & Safety page."
else
  cd "$(dirname "$0")/.."
  BIN=build/com.plateau.helper
  PLIST_REF=scripts/com.plateau.helper.plist
  BIN_NAME=build/com.plateau.helper
  REMOVE_HINT="To remove everything: sudo scripts/uninstall-helper.sh"
fi

LABEL=com.plateau.helper
DEST=/Library/PrivilegedHelperTools/com.plateau.helper
PLIST=/Library/LaunchDaemons/com.plateau.helper.plist
SUPPORT="/Library/Application Support/Plateau"
SOCK=/var/run/com.plateau.helper.sock
POLICY="$SUPPORT/helper-policy.json"
CONSENT_FILE="$SUPPORT/setup-consent.json"
# What --consent agrees to: fixed here, never taken from the app.
CONSENT_FEATURES=(powerMetrics powerMode adapterControl macOSChargeLimit)

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo scripts/install-helper.sh <checksum>"; exit 1; }
EXPECT=${1:-}
[[ $EXPECT =~ ^[0-9a-f]{64}$ ]] || {
  echo "Give the SHA-256 of the helper you built and reviewed:"
  echo "  shasum -a 256 build/com.plateau.helper      (as yourself, not with sudo)"
  echo "  sudo scripts/install-helper.sh <that checksum>"
  exit 1
}
[[ -x $BIN ]] || { [[ -n $FROM ]] && echo "No helper in $FROM. Download Plateau again." || echo "Build first: make helper"; exit 1; }

# Copy the build and the launchd file to a private place first, so what's checked is what's installed.
STAGE=$(mktemp -d /var/tmp/plateau-install.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
install -o root -g wheel -m 755 "$BIN" "$STAGE/com.plateau.helper"
# A downloaded copy of Plateau carries macOS's quarantine flag; the installed helper mustn't.
xattr -c "$STAGE/com.plateau.helper"
# The launchd file is written from this script (the copy in scripts/ must say exactly the same), so
# no key can be added that changes what runs as root (Program, EnvironmentVariables, ...).
cat > "$STAGE/plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.plateau.helper</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Library/PrivilegedHelperTools/com.plateau.helper</string>
        <string>--daemon</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <!-- Time between SIGTERM and SIGKILL. The helper's rollback retries for about 5 s. -->
    <key>ExitTimeOut</key>
    <integer>30</integer>
    <key>StandardErrorPath</key>
    <string>/var/log/com.plateau.helper.log</string>
</dict>
</plist>
PLIST
chown root:wheel "$STAGE/plist"; chmod 644 "$STAGE/plist"
SUM=$(shasum -a 256 "$STAGE/com.plateau.helper" | awk '{print $1}')
if [[ $SUM != "$EXPECT" ]]; then
  echo "Checksum mismatch: $BIN_NAME is $SUM, not $EXPECT. Nothing was installed."
  exit 1
fi

if ! cmp -s "$STAGE/plist" "$PLIST_REF"; then
  echo "$PLIST_REF differs from the copy in this script. Nothing was installed."
  exit 1
fi
plutil -lint -s "$STAGE/plist" || { echo "The launchd file isn't a valid property list. Nothing was installed."; exit 1; }

if (( CONSENT )); then
  echo "This installs a root launchd daemon. Hardware writes stay off until a feature passes its check on this Mac; macOS's Charge Limit works at once (docs/SAFETY.md §2a, §2b)."
else
  echo "This installs a root launchd daemon. Hardware writes stay off until a feature passes its check on this Mac; without --consent no check runs."
fi
echo "Helper: $("$STAGE/com.plateau.helper" --version | head -1)"
echo "SHA-256 $SUM (matches the one you gave)"
echo "launchd file:"; cat "$STAGE/plist"
if [[ -e $POLICY ]]; then
  echo "NOTE: a policy file already exists and will be used:"
  cat "$POLICY"
fi
if (( ! YES )); then
  read "reply?Continue? [y/N] "
  [[ $reply == [yY] ]] || { echo "Cancelled."; exit 0; }
fi

# Stop a running copy first (its SIGTERM handler rolls back), and wait for it to be gone,
# so the binary is never replaced under a running daemon and bootstrap doesn't race bootout.
if launchctl print system/$LABEL >/dev/null 2>&1; then
  launchctl bootout system/$LABEL || true
  for _ in {1..70}; do launchctl print system/$LABEL >/dev/null 2>&1 || break; sleep 0.5; done   # launchd allows 30 s
  if launchctl print system/$LABEL >/dev/null 2>&1; then
    echo "The running helper did not stop; nothing was changed. Check: sudo launchctl print system/$LABEL"
    exit 1
  fi
fi

install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$STAGE/com.plateau.helper" "$DEST"
xattr -c "$DEST"
install -o root -g wheel -m 644 "$STAGE/plist" "$PLIST"
install -d -o root -g wheel -m 755 "$SUPPORT"
chown root:wheel "$SUPPORT"; chmod 755 "$SUPPORT"   # also when it already existed (e.g. from a check)
# The helper's lock files live in $SUPPORT/locks now, a folder only root can enter (the helper makes
# it). The helper from before is stopped by this point, so the two under their old names can go.
rm -f -- "$SUPPORT/helper-state.json.lock" "$SUPPORT/helper-running.lock"
if (( CONSENT )); then
  TMP_CONSENT=$(mktemp "$SUPPORT/.setup-consent.XXXXXX")
  print -r -- "{\"features\":[\"${(j:",":)CONSENT_FEATURES}\"]}" > "$TMP_CONSENT"
  chown root:wheel "$TMP_CONSENT"; chmod 644 "$TMP_CONSENT"
  mv -f "$TMP_CONSENT" "$CONSENT_FILE"
  echo "Recorded your agreement to the setup checks ($CONSENT_FILE): ${CONSENT_FEATURES[*]}"
fi

# What's installed is what was checked.
if [[ $(shasum -a 256 "$DEST" | awk '{print $1}') != "$SUM" ]] || ! cmp -s "$STAGE/plist" "$PLIST"; then
  echo "The installed files don't match what was checked. Not started."
  echo "$REMOVE_HINT"
  exit 1
fi

rm -f "$SOCK"   # one left by a helper that was killed would pass for the new one's, below
if ! launchctl bootstrap system "$PLIST"; then
  echo "launchd didn't start the helper. Its files are installed; nothing was written to the hardware."
  echo "Look at: sudo launchctl print system/$LABEL"
  echo "$REMOVE_HINT"
  exit 1
fi

# Wait for the daemon's socket; report plainly if it doesn't come up.
for _ in {1..20}; do [[ -S $SOCK ]] && break; sleep 0.5; done
if [[ ! -S $SOCK ]]; then
  echo "Installed, but the helper's socket didn't appear within 10 s."
  echo "Look at: /var/log/com.plateau.helper.log and 'sudo launchctl print system/$LABEL'."
  echo "$REMOVE_HINT"
  exit 1
fi

"$DEST" --policy
echo "Installed and running. Log: /var/log/com.plateau.helper.log"
