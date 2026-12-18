#!/bin/zsh
# Removes Plateau's root helper after rolling back any hardware change it made.
#
#   sudo scripts/uninstall-helper.sh               remove helper, policy and state; keep verification logs
#   sudo scripts/uninstall-helper.sh --purge-logs  also remove the verification logs (verify-*.log)
#   sudo scripts/uninstall-helper.sh --user-data   also remove the app's settings and history
#                                                  for the user who invoked sudo
#
# The rollback also puts macOS's own Charge Limit back as it was, if Plateau changed it.
# If the rollback fails, nothing is removed: the helper binary and its rollback record are what
# can still restore the charger (see docs/SAFETY.md §4).
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo scripts/uninstall-helper.sh"; exit 1; }

LABEL=com.plateau.helper
HELPER=/Library/PrivilegedHelperTools/com.plateau.helper
SUPPORT="/Library/Application Support/Plateau"
PURGE_LOGS=0 USER_DATA=0
for arg in "$@"; do
  case $arg in
    --purge-logs) PURGE_LOGS=1 ;;
    --user-data) USER_DATA=1 ;;
    *) echo "Unknown option: $arg"; exit 2 ;;
  esac
done

# 1. Stop the daemon (its SIGTERM handler rolls back every key it changed) and wait until it's gone.
if launchctl print system/$LABEL >/dev/null 2>&1; then
  launchctl bootout system/$LABEL 2>/dev/null
  for _ in {1..20}; do launchctl print system/$LABEL >/dev/null 2>&1 || break; sleep 0.5; done
  if launchctl print system/$LABEL >/dev/null 2>&1; then
    echo "The helper did not stop. Nothing was removed. Check: sudo launchctl print system/$LABEL"
    exit 1
  fi
  echo "Daemon stopped."
else
  echo "Daemon was not running."
fi

# 2. Explicit rollback from the on-disk record (covers crashes and --verify runs, and restores macOS's
#    Charge Limit, which stopping the daemon deliberately leaves alone). Stop on failure.
if [[ -x $HELPER ]]; then
  if ! "$HELPER" --reset; then
    echo "Rollback failed. Nothing was removed, so the helper and its record can still restore the charger."
    echo "Try again with: sudo $HELPER --reset   (then re-run this script)"
    exit 1
  fi
elif [[ -s "$SUPPORT/helper-state.json" ]] && grep -q '"dirty" *: *\[ *"' "$SUPPORT/helper-state.json"; then
  echo "The rollback record lists changes but the helper binary is missing. Nothing was removed."
  echo "Reinstall the helper or run 'sudo build/com.plateau.helper --reset' from the project first."
  exit 1
fi

# 3. Remove what install-helper.sh created. Verification logs are evidence: kept unless asked.
rm -f "$HELPER" /Library/LaunchDaemons/com.plateau.helper.plist /var/run/com.plateau.helper.sock /var/log/com.plateau.helper.log
rm -f "$SUPPORT/helper-policy.json" "$SUPPORT/helper-state.json" "$SUPPORT/helper-state.json.lock" \
      "$SUPPORT/helper-state.json.corrupt" "$SUPPORT/helper-running.lock"
if (( PURGE_LOGS )); then rm -f "$SUPPORT"/verify-*.log(N); fi   # (N): no error when there are none
rmdir "$SUPPORT" 2>/dev/null || echo "Kept: $SUPPORT (verification logs; --purge-logs removes them)."
echo "Helper, policy and state removed."
for copy in /var/tmp/plateau-verify*(N); do echo "Not removed (test copy): $copy"; done

if (( USER_DATA )) && [[ -n ${SUDO_USER:-} ]]; then
  USER_HOME=$(dscl . -read /Users/"$SUDO_USER" NFSHomeDirectory | awk '{print $2}')
  sudo -u "$SUDO_USER" defaults delete com.plateau.app 2>/dev/null
  sudo -u "$SUDO_USER" defaults delete com.plateau.app.simulation 2>/dev/null
  rm -rf "$USER_HOME/Library/Application Support/Plateau"
  echo "App settings and history removed for $SUDO_USER."
fi
