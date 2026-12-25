#!/bin/zsh -f
# Tests plateau-admin.sh's argument checks with --dry-run, install-helper.sh's option checks, and what the
# three scripts do, on stand-ins. Needs no root and runs nothing as root.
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

# The scripts themselves, run against stand-ins: copies in which every system path is inside the scratch
# folder, and launchctl, chown, dscl and sudo are small fakes, so nothing real is read or changed.
(( EUID )) || fail "not as root" "The rest of these tests runs the install scripts: run them as yourself."
WORLDS=0
world() {   # a new empty Mac in $W
  local f
  W="${SCRATCH:A}/w$((++WORLDS))"; A="$W/app"; H="$W/Library/PrivilegedHelperTools/com.plateau.helper"
  P="$W/Library/LaunchDaemons/com.plateau.helper.plist"; S="$W/Library/Application Support/Plateau"
  mkdir -p "$W/bin" "$A" "$W/Library/LaunchDaemons" "$W/Library/Application Support" "$W/var/run" "$W/var/log" "$W/var/tmp" "$W/Home Dir"
  for f in install-helper.sh uninstall-helper.sh plateau-admin.sh com.plateau.helper.plist; do
    sed -E -e "s#/(Library|var/run|var/log|var/tmp)/#$W&#g" -e "s#^PATH=.*#PATH=$W/bin:/usr/bin:/bin#" \
        -e 's/\$EUID -eq 0/0 -eq 0/' "$SRC/$f" > "$A/$f"
    [[ $f == *.plist ]] || { grep -q "^PATH=$W/bin:" "$A/$f" && ! grep -q 'EUID' "$A/$f"; } || fail "$f: a stand-in copy" ""
  done
  # What the fakes do is set by files in $W: loaded, hangs (never stops), deaf (never listens), full (copy fails).
  cat > "$W/bin/launchctl" <<'FAKE'
#!/bin/zsh -f
W=${0:A:h:h}
print -r -- "$1" >> "$W/calls"
listen() { cd "$W/var/run" && rm -f com.plateau.helper.sock && zmodload zsh/net/socket && zsocket -l com.plateau.helper.sock; }
case $1 in
  print) [[ -e $W/loaded ]] ;;
  bootout) [[ -e $W/hangs ]] || rm -f "$W/loaded" ;;
  bootstrap|kickstart) touch "$W/loaded"; [[ -e $W/deaf ]] || listen ;;
esac
FAKE
  cat > "$W/bin/install" <<'FAKE'
#!/bin/zsh -f
W=${0:A:h:h}; typeset -a a
while (( $# )); do case $1 in -o|-g) shift 2 ;; *) a+=("$1"); shift ;; esac; done
[[ -e $W/full && ${a[-1]} == "$W/Library/PrivilegedHelperTools/"* ]] && { print -u2 "No space left on device"; exit 71; }
exec /usr/bin/install "${a[@]}"
FAKE
  print -r -- $'#!/bin/zsh -f\nprint -r -- "sudo $*" >> "${0:A:h:h}/calls"' > "$W/bin/sudo"
  print -r -- $'#!/bin/zsh -f\nprint -r -- "NFSHomeDirectory:\n ${0:A:h:h}/Home Dir"' > "$W/bin/dscl"
  print -r -- $'#!/bin/sh\nexit 0' | tee "$W/bin/chown" > "$W/bin/sleep"
  helper "old"
  chmod +x "$W"/bin/*
}
helper() {  # the helper the app carries: a script that answers --reset with the status in $W/reset
  print -r -- $'#!/bin/zsh -f\n# '"$1"$'\n[[ $1 == --reset && -e "'"$W"$'/reset" ]] && exit $(<"'"$W"$'/reset")\nexit 0' > "$A/com.plateau.helper"
  chmod +x "$A/com.plateau.helper"
  SUM=$(shasum -a 256 "$A/com.plateau.helper" | awk '{print $1}')
}
# run <name> <expected exit line's number> -- <plateau-admin.sh's arguments...>; leaves the output in $out
run() {
  local name=$1 code=$2; shift 3
  out=$(/bin/zsh -f "$A/plateau-admin.sh" "$@" 2>&1 </dev/null)
  [[ ${${(f)out}[-1]} == "plateau-admin-exit: $code" ]] || fail "$name: not exit $code" "$out"
  (( PASSED++ ))
}
yes() { local name=$1; shift; "$@" || fail "$name" "$out"; (( PASSED++ )); }

world; run "first install" 0 -- install $SUM
yes "the helper, its launchd file and the agreement are there" test -x "$H" -a -f "$P" -a -f "$S/setup-consent.json"
yes "no staging folder left" test -z "$(ls -A "$W/var/tmp")"
helper "new"; run "update" 0 -- install $SUM
yes "the new helper is in place" cmp -s "$A/com.plateau.helper" "$H"
helper "newer"; touch "$W/full"; run "update with the disk full" 71 -- install $SUM
yes "the helper from before is still whole" grep -q '^# new$' "$H"
run "start after that" 0 -- start

world; run "install" 0 -- install $SUM; touch "$W/deaf"
run "an update that doesn't start, with the old helper's socket left behind" 1 -- install $SUM
yes "it says so" test "${out/socket didn\'t appear/}" != "$out"

world; run "install" 0 -- install $SUM; touch "$W/deaf"
run "start: loaded, not answering, a dead socket" 1 -- start
rm "$W/deaf"; run "start again" 0 -- start
yes "a loaded helper is restarted" grep -q '^kickstart$' "$W/calls"

world; run "install" 0 -- install $SUM; helper "new"; touch "$W/hangs"
run "update when the old helper won't stop" 1 -- install $SUM
yes "it's untouched" grep -q '^# old$' "$H"
run "remove when the helper won't stop" 1 -- remove
yes "it's untouched" test -f "$H" -a -f "$P"

for code in 1 3 4; do
  world; run "install" 0 -- install $SUM; print $code > "$W/reset"
  run "remove when --reset exits $code" $code -- remove
  yes "nothing is removed" test -f "$H" -a -f "$P"
done
print 3 > "$W/reset"; run "remove anyway" 0 -- remove --accept-leftovers
yes "the helper is gone, the agreement kept" test ! -e "$H" -a ! -e "$P" -a -f "$S/setup-consent.json"
run "remove and forget, with the helper already gone" 0 -- remove --forget
yes "nothing is left" test ! -e "$S"

world; out=$(SUDO_USER=someone /bin/zsh -f "$A/uninstall-helper.sh" --user-data 2>&1)
yes "--user-data with a space in the home folder's name" grep -qF -- "-- $W/Home Dir" "$W/calls"

print "admin script: $PASSED cases passed"
