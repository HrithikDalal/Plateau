#!/bin/zsh -f
# Removes Plateau's root helper after rolling back any hardware change it made.
#
#   sudo scripts/uninstall-helper.sh                     remove helper and state; keep the logs, the policy,
#                                                        the agreement to the setup checks and their results,
#                                                        so installing again switches the same features back on
#   sudo scripts/uninstall-helper.sh --forget            also remove the policy, the agreement and the results
#   sudo scripts/uninstall-helper.sh --purge-logs        also remove the logs (daemon log, verify-*.log)
#   sudo scripts/uninstall-helper.sh --user-data         also remove the app's settings and history
#                                                        for the user who invoked sudo
#   sudo scripts/uninstall-helper.sh --accept-leftovers  go on if only macOS's Charge Limit couldn't be
#                                                        put back (--reset exit 3)
#   sudo scripts/uninstall-helper.sh --accept-charger-warning
#                                                        go on although the charger key reads "off" with
#                                                        nothing recorded (--reset exit 4; see SAFETY §5)
#
# Exit status: 0 removed; 3 not removed, only macOS's Charge Limit couldn't be put back
# (--accept-leftovers goes on); 4 not removed, the charger key reads "off" with nothing recorded
# (--accept-charger-warning goes on); 1 any other failure. The app's Hardware & Safety page reads these.
#
# The rollback also puts macOS's own Charge Limit back as it was, if Plateau changed it.
# If the charger or charging can't be confirmed back at its defaults, nothing is removed: the helper
# binary and its rollback record are what can still restore it (see docs/SAFETY.md §4).
set -uo pipefail
# Root runs only what's in the system folders, whatever PATH sudo passed on (SAFETY §5a).
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo scripts/uninstall-helper.sh"; exit 1; }

LABEL=com.plateau.helper
HELPER=/Library/PrivilegedHelperTools/com.plateau.helper
SUPPORT="/Library/Application Support/Plateau"
LOG=/var/log/com.plateau.helper.log
PURGE_LOGS=0 USER_DATA=0 LEFTOVERS=0 CHARGER_WARNING=0 FORGET=0
for arg in "$@"; do
  case $arg in
    --purge-logs) PURGE_LOGS=1 ;;
    --user-data) USER_DATA=1 ;;
    --accept-leftovers) LEFTOVERS=1 ;;
    --accept-charger-warning) CHARGER_WARNING=1 ;;
    --forget) FORGET=1 ;;
    *) echo "Unknown option: $arg"; exit 2 ;;
  esac
done

# 1. Stop the daemon (its SIGTERM handler rolls back every key it changed) and wait until it's gone.
if launchctl print system/$LABEL >/dev/null 2>&1; then
  launchctl bootout system/$LABEL 2>/dev/null
  for _ in {1..70}; do launchctl print system/$LABEL >/dev/null 2>&1 || break; sleep 0.5; done   # launchd allows 30 s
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
#    --reset exits 0 when nothing is left, 1 when the charger or charging is, 3 when only macOS's Charge
#    Limit is, 4 when the charger key reads "off" with nothing recorded.
STOPPED_NOTE="The helper service is stopped. To start it again: sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist"
if [[ -x $HELPER ]]; then
  "$HELPER" --reset
  RESET=$?
  if (( RESET == 3 && LEFTOVERS )); then
    echo "macOS's Charge Limit couldn't be put back. The charger and charging are at their defaults."
    echo "Set the limit you want in System Settings → Battery → Charging."
  elif (( RESET == 4 && CHARGER_WARNING )); then
    echo "Going on although the charger key reads \"off\" with nothing recorded (see the WARNING above)."
  elif (( RESET != 0 )); then
    echo "Rollback incomplete. Nothing was removed, so the helper and its record can still restore the charger."
    echo "Try again with: sudo $HELPER --reset   (then re-run this script)"
    (( RESET == 3 )) && echo "Only macOS's Charge Limit is left: re-run with --accept-leftovers to remove Plateau anyway."
    (( RESET == 4 )) && echo "The charger key reads \"off\" but nothing is recorded: see docs/SAFETY.md §5. Re-run with --accept-charger-warning to remove Plateau anyway."
    echo "$STOPPED_NOTE"
    (( RESET == 3 || RESET == 4 )) && exit $RESET
    exit 1
  fi
  # Evidence, read-only, before the binary goes: what the record and the charger key say now.
  "$HELPER" --record
  "$HELPER" --read-keys CHIE 2>/dev/null
elif [[ -e "$SUPPORT/helper-state.json" ]] && ! grep -q '"dirty" *: *\[ *\]' "$SUPPORT/helper-state.json"; then
  # Missing binary and a record that doesn't plainly say "nothing changed" (unreadable counts too).
  echo "The rollback record may list changes but the helper binary is missing. Nothing was removed."
  if [[ -x "${0:A:h}/com.plateau.helper" ]]; then
    # Run from the app bundle: its matching helper sits beside this script.
    echo "Run 'sudo \"${0:A:h}/com.plateau.helper\" --reset' first, then re-run this script."
  else
    echo "Run 'sudo build/com.plateau.helper --reset' from the project first, then re-run this script."
  fi
  echo "$STOPPED_NOTE"
  exit 1
fi

# 3. Remove what install-helper.sh created. Logs are evidence: kept unless asked.
rm -f "$HELPER" /Library/LaunchDaemons/com.plateau.helper.plist /var/run/com.plateau.helper.sock
# helper-state.json.lock and helper-running.lock are the locks' names before they moved into locks/.
rm -f "$SUPPORT/helper-state.json" "$SUPPORT/helper-state.json.lock" \
      "$SUPPORT/helper-state.json.corrupt" "$SUPPORT/helper-running.lock" "$SUPPORT"/helper-state.json.tmp-*(N)
rm -rf -- "$SUPPORT/locks"
# The checks' results, the policy they wrote and the agreement stay unless --forget, so installing again
# switches the same features back on without checking them again.
if (( FORGET )); then
  rm -f "$SUPPORT/helper-policy.json" "$SUPPORT"/helper-policy.json.tmp-*(N) "$SUPPORT/setup-consent.json"
  rm -rf -- "$SUPPORT/checks"
fi
if (( PURGE_LOGS )); then
  rm -f "$SUPPORT"/verify-*.log(N) "$LOG"   # (N): no error when there are none
else
  [[ -e $LOG ]] && echo "Kept: $LOG (--purge-logs removes it)."
fi
rmdir "$SUPPORT" 2>/dev/null || (( ! FORGET )) || echo "Kept: $SUPPORT (verification logs; --purge-logs removes them)."
echo "Helper and state removed."
for copy in /var/tmp/plateau-verify*(N); do echo "Not removed (test copy): $copy"; done

remove_user_data() {
  if [[ -z ${SUDO_USER:-} || $SUDO_USER == root ]]; then
    echo "--user-data: run this script with sudo from your own account; app data was not touched."
    return
  fi
  # The whole value after "NFSHomeDirectory: " (a home folder may contain spaces).
  USER_HOME=$(dscl . -read /Users/"$SUDO_USER" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')
  if [[ -z $USER_HOME || $USER_HOME != /* || ! -d $USER_HOME ]]; then
    echo "--user-data: couldn't find $SUDO_USER's home folder; app data was not touched."
    return
  fi
  # As the user, not as root: only what they could delete themselves.
  sudo -u "$SUDO_USER" defaults delete com.plateau.app 2>/dev/null
  sudo -u "$SUDO_USER" defaults delete com.plateau.app.simulation 2>/dev/null
  sudo -u "$SUDO_USER" rm -rf -- "$USER_HOME/Library/Application Support/Plateau"
  echo "App settings and history removed for $SUDO_USER."
}
(( USER_DATA )) && remove_user_data

# The last line says what was kept.
if (( FORGET )); then
  echo "Removed your checks' results and your agreement to them: installing again checks every feature from the start."
else
  echo "Kept your checks' results, so installing again switches the same features back on."
fi
exit 0
