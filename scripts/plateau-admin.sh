#!/bin/zsh -f
# Plateau's one root entry point for the app. The Hardware & Safety page runs it through macOS's
# password prompt (osascript: do shell script … with administrator privileges), from the app bundle's
# Contents/Resources/Helper folder, with a clean environment.
#
#   plateau-admin.sh [--dry-run] install <sha256>           install or update the helper carried
#                                                            beside this script (install-helper.sh),
#                                                            recording consent to the setup checks
#   plateau-admin.sh [--dry-run] remove [--accept-leftovers] [--forget]
#                                                            remove the helper (uninstall-helper.sh);
#                                                            --forget also removes the checks' results
#   plateau-admin.sh [--dry-run] start                       start an installed helper that's stopped, or
#                                                            restart one launchd has but that doesn't answer
#
# Nothing else is accepted: the app passes only a fixed action, the 64-hex checksum it was built
# with, and the fixed flags --accept-leftovers and --forget. --dry-run prints what would run and needs no root.
#
# Output: everything the action prints (errors included), then a last line "plateau-admin-exit: N",
# where N is the action's exit status (2 for a usage error). The script itself always exits 0,
# because a non-zero exit makes AppleScript drop the output (seen on macOS 27.3).
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -u
exec 2>&1

HERE=${0:A:h}
LABEL=com.plateau.helper
PLIST=/Library/LaunchDaemons/com.plateau.helper.plist
SOCK=/var/run/com.plateau.helper.sock

finish() { print -r -- "plateau-admin-exit: $1"; exit 0; }
usage() {
  print -r -- "Usage: plateau-admin.sh [--dry-run] install <sha256> | remove [--accept-leftovers] [--forget] | start"
  finish 2
}

DRY=0
if [[ ${1:-} == --dry-run ]]; then DRY=1; shift; fi
(( $# >= 1 )) || usage
ACTION=$1; shift

typeset -a CMD
case $ACTION in
  install)
    (( $# == 1 )) && [[ $1 =~ '^[0-9a-f]{64}$' ]] || usage
    CMD=(/bin/zsh -f "$HERE/install-helper.sh" --yes --consent --from "$HERE" "$1") ;;
  remove)
    LEFTOVERS=0 FORGET=0
    for arg in "$@"; do
      case $arg in
        --accept-leftovers) (( LEFTOVERS )) && usage; LEFTOVERS=1 ;;
        --forget) (( FORGET )) && usage; FORGET=1 ;;
        *) usage ;;
      esac
    done
    CMD=(/bin/zsh -f "$HERE/uninstall-helper.sh")
    (( LEFTOVERS )) && CMD+=(--accept-leftovers)
    (( FORGET )) && CMD+=(--forget) ;;
  start)
    (( $# == 0 )) || usage
    CMD=(launchctl bootstrap system "$PLIST") ;;
  *) usage ;;
esac

if (( DRY )); then
  print -r -- "would run: ${CMD[*]}"
  finish 0
fi

[[ $EUID -eq 0 ]] || { print -r -- "Plateau's admin script must run as root."; finish 1; }

if [[ $ACTION == start ]]; then
  [[ -e $PLIST ]] || { print -r -- "The helper isn't installed: there's nothing to start."; finish 1; }
  rm -f "$SOCK"   # a helper that was killed leaves its socket behind, which would pass for a running one
  # A helper that crashed or hangs is still loaded (KeepAlive), so starting it means restarting it.
  launchctl print system/$LABEL >/dev/null 2>&1 && CMD=(launchctl kickstart -k system/$LABEL)
  "${CMD[@]}" || { print -r -- "launchd didn't start the helper. Look at /var/log/com.plateau.helper.log."; finish 1; }
  for _ in {1..20}; do [[ -S $SOCK ]] && break; sleep 0.5; done
  [[ -S $SOCK ]] || { print -r -- "The helper didn't start. Look at /var/log/com.plateau.helper.log."; finish 1; }
  print -r -- "The helper is running."
  finish 0
fi

"${CMD[@]}"
finish $?
