#!/bin/zsh -f
# Tests plateau-admin.sh's argument checks with --dry-run, and install-helper.sh's option checks.
# Needs no root and runs nothing as root: every case either prints what it would run or refuses.
#   zsh -f scripts/test-admin.sh        (make test runs it)
set -u
SRC=${0:A:h}
PASSED=0

fail() { print -r -- "FAIL: $1"; print -r -- "--- output ---"; print -r -- "$2"; exit 1; }

# The scripts are copied into a scratch folder whose path has a space and an apostrophe, like a
# downloaded copy of Plateau might.
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/plateau-admin-test.XXXXXX")
trap 'rm -rf -- "$SCRATCH"' EXIT
DIR="$SCRATCH/My Mac's Plateau"
mkdir -p "$DIR"
cp "$SRC/plateau-admin.sh" "$SRC/install-helper.sh" "$SRC/uninstall-helper.sh" "$DIR/"
DIR=${DIR:A}   # as the script sees itself (/var is /private/var)
ADMIN="$DIR/plateau-admin.sh"
SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

# expect <name> <expected exit line> <expected "would run" line, or "" for none> -- <arguments...>
expect() {
  local name=$1 exitline=$2 would=$3; shift 4
  local out st last
  out=$(/bin/zsh -f "$ADMIN" --dry-run "$@" 2>&1); st=$?
  (( st == 0 )) || fail "$name: exit status $st, not 0" "$out"
  last=${${(f)out}[-1]}
  [[ $last == "$exitline" ]] || fail "$name: last line is '$last', not '$exitline'" "$out"
  if [[ -n $would ]]; then
    [[ $out == *"$would"* ]] || fail "$name: no line '$would'" "$out"
  else
    [[ $out != *"would run:"* ]] || fail "$name: runs something" "$out"
  fi
  (( PASSED++ ))
}

expect "install" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/install-helper.sh --yes --consent --from $DIR $SHA" -- install $SHA
expect "remove" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/uninstall-helper.sh" -- remove
expect "remove --accept-leftovers" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/uninstall-helper.sh --accept-leftovers" -- remove --accept-leftovers
expect "remove --forget" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/uninstall-helper.sh --forget" -- remove --forget
expect "remove --accept-leftovers --forget" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/uninstall-helper.sh --accept-leftovers --forget" -- remove --accept-leftovers --forget
expect "remove --forget --accept-leftovers" "plateau-admin-exit: 0" "would run: /bin/zsh -f $DIR/uninstall-helper.sh --accept-leftovers --forget" -- remove --forget --accept-leftovers
expect "start" "plateau-admin-exit: 0" "would run: launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist" -- start

expect "install without a checksum" "plateau-admin-exit: 2" "" -- install
expect "install with 63 hex characters" "plateau-admin-exit: 2" "" -- install ${SHA[1,63]}
expect "install with uppercase hex" "plateau-admin-exit: 2" "" -- install ${(U)SHA}
expect "install with shell text" "plateau-admin-exit: 2" "" -- install 'abc;rm -rf /'
expect "install with an extra argument" "plateau-admin-exit: 2" "" -- install $SHA extra
expect "remove --purge-logs" "plateau-admin-exit: 2" "" -- remove --purge-logs
expect "remove --user-data" "plateau-admin-exit: 2" "" -- remove --user-data
expect "remove --bogus" "plateau-admin-exit: 2" "" -- remove --bogus
expect "remove --forget twice" "plateau-admin-exit: 2" "" -- remove --forget --forget
expect "remove with three flags" "plateau-admin-exit: 2" "" -- remove --accept-leftovers --forget --forget
expect "start extra" "plateau-admin-exit: 2" "" -- start extra
expect "unknown action" "plateau-admin-exit: 2" "" -- frobnicate
expect "no action" "plateau-admin-exit: 2" "" --

# Without --dry-run and without root, it refuses, still with the exit line last and status 0.
out=$(/bin/zsh -f "$ADMIN" start 2>&1); st=$?
(( st == 0 )) && [[ ${${(f)out}[-1]} == "plateau-admin-exit: 1" && $out == *"must run as root"* ]] \
  || fail "not root: refuses" "$out"
(( PASSED++ ))

# install-helper.sh checks its options before the root check.
for bad in "--from" "--bogus $SHA" "--yes --from" "--consent --from"; do
  out=$(/bin/zsh -f "$DIR/install-helper.sh" ${=bad} 2>&1); st=$?
  (( st == 1 )) && [[ $out == *"Usage"* ]] || fail "install-helper.sh $bad: usage and exit 1" "$out"
  (( PASSED++ ))
done

# The scripts run as root from a sudo PATH: each pins PATH before running anything (SAFETY §5a).
for script in install-helper.sh uninstall-helper.sh plateau-admin.sh; do
  grep -q '^PATH=/usr/bin:/bin:/usr/sbin:/sbin' "$SRC/$script" || fail "$script pins PATH" ""
  (( PASSED++ ))
done
# Kiln review: no claim that writes wait for a policy file the person creates (--consent writes it).
! grep -q 'until you create a policy file' "$SRC/install-helper.sh" || fail "install-helper.sh's message matches --consent" ""
(( PASSED++ ))
# Kiln review: the recovery hint names the helper beside the script (the app bundle has no build/).
grep -qF 'com.plateau.helper\" --reset' "$SRC/uninstall-helper.sh" || fail "uninstall-helper.sh names the helper beside it" ""
(( PASSED++ ))

# Security audit H1: the lock files moved into locks/. An update removes the two under their old
# names (the old helper is stopped by then), after the folder's owner and mode are set.
grep -qF 'rm -f -- "$SUPPORT/helper-state.json.lock" "$SUPPORT/helper-running.lock"' "$SRC/install-helper.sh" \
  || fail "install-helper.sh removes the lock files under their old names" ""
(( PASSED++ ))
(( $(grep -nF 'chown root:wheel "$SUPPORT"' "$SRC/install-helper.sh" | head -1 | cut -d: -f1) \
   < $(grep -nF 'rm -f -- "$SUPPORT/helper-state.json.lock"' "$SRC/install-helper.sh" | head -1 | cut -d: -f1) )) 2>/dev/null \
  || fail "install-helper.sh removes them only after the folder is root's" ""
(( PASSED++ ))

print "admin script: $PASSED cases passed"
