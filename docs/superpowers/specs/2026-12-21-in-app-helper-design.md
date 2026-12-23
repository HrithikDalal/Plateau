# In-app helper: install, checks and switches without Terminal

Date: 2026-12-21. Status: draft for the owner's approval.

## Intent

Today a person who wants charge control has to use Terminal four times: build the helper, install it
with `sudo`, run each feature's safety check with `sudo`, and write the policy file with `sudo tee`.
The owner wants friends to use Plateau with **no Terminal step at all**, and without an Apple
Developer ID. Plateau stays a free, MIT-licensed app downloaded from GitHub releases, ad-hoc signed
and not notarized.

Success: a friend downloads the zip, opens Plateau, clicks **Install helper**, types their password
in macOS's own prompt, then clicks **Check on this Mac** next to each feature they want. Each feature
switches on only if its check passes on that Mac.

## Goals

- Install, update and remove the helper from the app.
- Run each feature's safety check from the app, with live progress and a way to stop it.
- Switch a feature on only after its check passes on this Mac and macOS build; switch it off from the
  app at any time.
- Keep every safety property the Terminal route has (SAFETY.md §2–§5).

## Non-goals

- Apple's SMAppService. Without a Developer ID, macOS ties a registered daemon to the app's exact
  signature, which changes with every ad-hoc build, so updates would break it. Not pursued.
- Notarization, or any Developer ID or paid signing.
- Removing the Terminal route. It stays documented for developers.

## Anti-goals (a failure even if it works)

- Any program being able to switch on hardware writes **without the owner's password**. Today only
  root can write the policy file. That must stay true.
- A check started from the app leaving the charger off, or macOS's limit changed, after it ends,
  crashes or is stopped.
- The app hiding what it's about to do as root. Every password prompt names the action.
- Asking for the password when nothing needs root.

## Constraints

- The helper protocol, the socket's permissions, the policy file's rules (root-owned, not writable by
  others, `verifiedOn` stamp) and the rollback record stay as they are.
- The checks keep their current pass rules and exit codes (SAFETY §4, §4b). The `--verify-` checks
  refuse to run beside the helper service, so the service is stopped for the check and started again
  afterwards.
- No new network access, no new dependencies, Command Line Tools build only.

## Approaches considered

| Approach | Trade-off | Decision |
|---|---|---|
| **A. AppleScript admin prompt** (`osascript` with `do shell script … with administrator privileges`) runs one fixed root script from the app bundle | Works without a Developer ID. Uses macOS's standard password dialog. One prompt per action. AppleScript's admin mode is old but supported | **Chosen** |
| B. Ask the running helper (already root) over its socket to run checks and write the policy | No password after the first install | Rejected: any program in the admin group can talk to the socket without a password, so it could switch on hardware writes. Breaks the first anti-goal |
| C. SMAppService | Native, no Terminal | Rejected: see non-goals |
| D. `AuthorizationExecuteWithPrivileges` | Native prompt | Rejected: deprecated since macOS 10.7 |

## Design

### What the app carries

`Plateau.app/Contents/Resources/Helper/` holds the helper binary, its launchd file, and the scripts:
`install-helper.sh`, `uninstall-helper.sh`, and a new **`plateau-admin.sh`**. The Makefile builds the
helper first, then builds the app with the helper's SHA-256 compiled in (`AppBuildInfo`). The release
zip therefore carries everything; nobody builds anything.

### One root entry point

Every root action runs as `plateau-admin.sh <action> [feature]` through one AppleScript admin prompt.
Actions are a fixed list; the feature is one of `macOSChargeLimit`, `adapterControl`, `powerMetrics`,
`powerMode`, `magsafeLED`. No free text reaches the shell: the app quotes only its own bundle path and
the stop-file path.

| Action | What it does as root |
|---|---|
| `install` / `update` | Copies the bundled helper to a root-owned staging folder, checks its SHA-256 against the value the app passed, then runs the existing install steps without the "Continue?" question (`install-helper.sh --yes --from <dir>`). Keeps the policy file |
| `remove` | `uninstall-helper.sh --yes` (same stops and checks as today) |
| `check <feature>` | Stops the service, runs the check from a root-owned copy, and on PASS switches the feature on. Then starts the service again, whatever happened, and removes the copy |
| `confirm-led` | Switches `magsafeLED` on after the owner confirmed the colours in the app (below) |
| `off <feature>` | Switches one feature off |
| `all-off` | Removes the policy file: every write off, the helper kept |

### Switching on is tied to a real pass

A new root-only helper command, `--enable <feature>`, writes the policy key, `evidence` and
`verifiedOn` (this Mac's stamp) atomically, as root:wheel 644. It refuses unless that same root run's
check passed: each check writes a result record, `/Library/Application Support/Plateau/checks/<feature>.json`
(root-owned; result, stamp, time, helper source). `--enable` accepts only a PASS record for this Mac's
stamp, from the last 10 minutes. `--disable <feature>` needs no record. So even with the password,
nothing switches on without a pass on this Mac.

The checks per feature:

| Feature | Check | Needs the service stopped |
|---|---|---|
| `macOSChargeLimit` | `--verify-macos-limit` (SAFETY §4b) | Yes |
| `adapterControl` | `--verify-adapter` (SAFETY §4) | Yes |
| `powerMetrics` | `--power-sample`; PASS if CPU and GPU readings were parsed | No |
| `powerMode` | New `--verify-power-mode`: set Low Power on the charger, read it back with `pmset -g`, put the original back, read that back. PASS if both reads match | No |
| `magsafeLED` | `--verify-led` shows green, orange and off. The app shows which colour should be on right now, then asks "Did the light match all three?". Yes runs `confirm-led` (a second password prompt); No leaves it off | Yes |

Each check's preconditions (for example battery at 80–85% and not charging for `macOSChargeLimit`)
are shown next to its button. The button is disabled, with the reason, until they're met. The check
itself still enforces them.

### Live progress and stopping

`do shell script` returns only at the end, so progress goes through a file. The check appends its
lines to `/Library/Application Support/Plateau/check-progress.log` (root-owned, readable by everyone,
reset at each start; numbers only, like the existing `verify-*.log`). The app tails it and shows the
lines in a panel. **Stop** creates a stop file in the user's own Application Support folder, whose
path the app passes as an argument. The root check polls it and stops the way Ctrl-C does today:
restore first, then exit 130. A root process only reads this file's existence, nothing in it.

The osascript process runs in the background. Quitting Plateau during a check asks first, and the
check carries on to its end and restores, as it does in Terminal when the window stays open.

### The app while a check runs

- The helper link knows the service is stopped on purpose ("Checking … on this Mac"). There are no
  "helper not connected" warnings, and the app writes nothing.
- The app holds an idle-sleep assertion for the check's length, as the checks do themselves.
- Afterwards the app reloads the helper's status and shows the result: PASS (feature on), or the
  result's plain-words meaning with SAFETY.md's advice.

### Screens

**Hardware & Safety** gains two sections.

1. **Helper.** Status (not installed, running, from different code, stopped). One button:
   **Install helper**, **Update helper** or **Remove helper**. Removing asks for confirmation first.
2. **Charge control on this Mac.** One row per feature: what it does, its state ("Off, not checked",
   "On, checked 21 Dec", "Off after a macOS update: check again"), and **Check on this Mac** or
   **Turn off**. Below: **Turn off all changes**.

The popover's "Needs helper" tile captions link to this page.

### Security notes for SAFETY.md

- The password prompt is the gate, as `sudo` is today. Each prompt names the action, through the
  AppleScript prompt text.
- The scripts run as root from inside the app bundle, which the logged-in user can change. That's the
  same trust as running `sudo scripts/…` from the project folder today (SAFETY §5 already says so).
  The SHA-256 check stops a different helper binary being installed, not a changed script.
- The socket gains no new commands; enabling stays a password-only, root-only action.

## Delivery

Two stages. Each gets tests, a review, and a live run by the owner, who enters the password.

1. **Helper buttons:** the bundle contents, `plateau-admin.sh install|update|remove`, the
   install script's `--yes` and `--from`, the Helper section, then README and SAFETY updates. Live run:
   install or update from the app on the owner's Mac.
2. **Checks and switches:** the result records, `--enable`, `--disable`, `--verify-power-mode`, the
   progress file, stopping, the feature rows, then README (Terminal steps move to the developer section)
   and SAFETY. Live runs: one check the owner chooses, `all-off`, and turning everything back on.

## Calls made after the builder check (the owner may overrule any)

1. **A check that ends badly is cleaned up in the same root run.**
   - On RESTORE FAILED (exit 3), `plateau-admin.sh` runs `--reset` from the same copy, keeps that copy
     until `--record` says "none", and only then starts the service again.
   - On exits 4 and 5, or if the check was killed, the service's start-up rollback switches the charger
     back on. The app then offers **Undo Plateau's change** for macOS's limit. That button exists today
     and works through the helper, so it needs no password.
   - A new `reset` action ("Undo every change", with its own prompt) is the fallback.
2. **Checks run only with the matching helper.**
   - A check is offered only when the installed helper is the one the app carries; otherwise the button
     says "Update the helper first".
   - The check runs the bundled copy, after its SHA-256 check. `--enable` accepts a record only if its
     helper source matches the installed helper's.
   - An update doesn't switch features off: `verifiedOn` keeps naming the Mac and macOS build, as today.
3. **`--verify-power-mode` tests both power sources.** It sets a value different from the current one
   on each (`-c` and `-b`), reads it back, and puts the original back.
   - Energy Mode isn't in the rollback record. A crash mid-check could leave it changed, which is
     harmless and fixable in System Settings. Accepted, and SAFETY says so.
4. **Turning off undoes first.**
   - `off <feature>` and `all-off` run `--reset` first, so a lifted macOS limit, the charger switch or
     the light go back before writes stop. Today's `rm` of the policy doesn't do that.
   - A check can't start while Plateau has a discharge, Top up or calibration running, or while
     `--record` lists any change. The button says why.
5. **`lowPowerMode` and `chargeInhibit` stay Terminal-only.** Neither has a check: on this macOS Low
   Power is `powermode 1`, and there's no pause key. `--enable` and `--disable` merge into the existing
   policy, keeping every other key and its evidence. (Superseded: both switches have left the helper,
   `lowPowerMode` on 2026-12-22 and `chargeInhibit` on 2026-12-23. A policy that names either loads with
   that key ignored.)
6. **The LED check gets a verdict.** `--verify-led` writes a record only if all three colours were
   written and read back, and the original byte was read back at the end. `confirm-led` refuses without
   that record.
7. **When removal is refused, the app explains rather than overriding.**
   - The app offers **Start the helper again** (its own prompt), so nothing is left stopped.
   - Exit 3 (only macOS's limit or the light couldn't be put back) offers **Remove anyway** with the
     advice to check System Settings → Battery.
   - Exit 4 (the charger key reads "off" with nothing recorded) gets advice and a link to open an issue,
     with no override.
   - The username for `--user-data` is passed as an argument, because `SUDO_USER` isn't set under the
     AppleScript prompt.

## Left to the builder

- The exact Swift types for the admin runner, the progress tailer and the check state machine, which
  must be testable with a fake runner.
- How the shell scripts are tested: dry-run modes and a temporary root under `--test-root` are both
  acceptable, as long as no test touches `/Library`.
- The wording on screens, following docs/design-language.md.
