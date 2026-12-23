# One-password setup: install, check and switch on with a single password

Date: 2026-12-22. Status: draft for the owner's approval (the limit-check form decided 2026-12-22). Replaces stage 2 ("checks and switches") of
`2026-12-21-in-app-helper-design.md`. Stage 1 of that design (install, update and remove from the app)
is built and stays as it is.

## Intent

The owner's requirement, in their words: someone installing Plateau "don't have to do any of these
steps manually and all this part of our installation and 1 time password process". Today, after
the first-launch popup installs the helper, every hardware write is still off. Turning charge control
on means running each safety check with `sudo` in Terminal and writing a root-owned policy file by
hand. On 2026-12-22 the owner hit this themselves: removing the helper deleted the policy, and putting
it back took a hand-written `sudo` command.

Success: a friend downloads the zip, opens Plateau, clicks **Install helper** in the popup and types
their password once. From then on Plateau checks each feature on that Mac when the conditions for its
check are right, switches on what passes, and shows the person what it's doing. They never open
Terminal, never type the password again for setup, and a reinstall or macOS update doesn't need them
to do anything either.

## Goals

- **One password, at install.** It installs the helper and records the person's consent to the checks.
  No later step in setup asks for it again: not the checks, not switching on, not re-checking after a
  macOS update, not a reinstall.
- **Checks run by the helper itself.** It's already root, so it runs each check in its own process, at
  the app's request, when the check's conditions are met.
- **A feature is switched on only by its own pass on this Mac and macOS build.** The helper writes the
  policy entry itself, with evidence and the `verifiedOn` stamp, after the pass.
- **Visible.** A check never starts without the app showing it, with progress and **Stop**.
- **Kept across removal.** Removing the helper keeps the checks' results; installing again uses them if
  their stamps still match. "Remove and forget the checks" deletes them.
- **Keep every safety property of the checks:** their preconditions, pass rules, restore-first stop, and
  the rollback record (SAFETY.md §2–§5).

## Non-goals

- Apple's SMAppService, notarization or a Developer ID (as before).
- Checks that need eyes on every Mac. The MagSafe light still needs the person to say what they saw
  (one click in the app, no password).
- `lowPowerMode` and `chargeInhibit`: they have no check (no pause key on these Macs; Low Power is
  `powermode`). They stay off, and Terminal-only for developers. (Both have since left the helper:
  `lowPowerMode` on 2026-12-22, `chargeInhibit` on 2026-12-23. A policy that names either loads with the
  key ignored.)
- Removing the Terminal route. `--verify-*`, `--policy` and a hand-written policy keep working, for
  developers; the README moves them to "For developers".

## Anti-goals (a failure even if it works)

- **A hardware write switched on without its own check passing on this Mac and macOS build.** This
  replaces the 2026-12-21 anti-goal "no program can switch on writes without the password", which this
  design gives up on purpose (see Security).
- **A check the person didn't agree to.** Consent is given once, at install, in words that say what the
  checks do. A program that can talk to the helper can't add a feature to that consent.
- **A check that runs unseen.** The helper runs a check only when the app asks; the app asks only while
  it's running, and shows it.
- **A check that ends with the charger off or macOS's limit changed**, whether it passed, failed, was
  stopped, or the helper crashed.
- **A second password prompt for anything in setup.**

## Constraints

- Command Line Tools build, no new dependencies, no network.
- The policy file's rules stay: root-owned, not writable by group or others, `verifiedOn` stamp per
  mechanism. The helper writes it; nothing else changes about how it's read.
- The checks' pass rules and exit meanings stay (SAFETY §4, §4b), now also callable inside the
  daemon. The CLI `--verify-*` modes stay, for developers.
- Socket access stays root or admin group (`HelperSocketServer.isAuthorized`).
- Protocol version goes up by one. An app and helper on different protocol versions already show
  "Update helper"; that path is unchanged.

## Approaches considered

| Approach | Trade-off | Decision |
|---|---|---|
| A. One root script at install runs both checks and writes the policy | One prompt, but the install would take up to 20 minutes and needs the Mac plugged in, charged and (for the limit check) at its limit at that moment. If not, the features stay off and trying again needs a second password | Rejected: breaks "one password" whenever the moment isn't right |
| **B. The password installs the helper and records consent; the helper runs the checks itself later, at the app's request, and writes the policy on a pass** | One password ever. Checks wait for the right moment. Costs a protocol change and a new safety argument for the socket | **Chosen by the owner, 2026-12-22** |
| C. Keep a password per check (the 2026-12-21 stage 2) | Strongest gate, but three or more prompts per Mac and again after every macOS update | Rejected: not what the owner wants |

## Design

### Consent, at install

`plateau-admin.sh install` (and `update`) writes `/Library/Application Support/Plateau/setup-consent.json`,
root:wheel 644, listing the features the person agreed to have checked and switched on:
`macOSChargeLimit`, `adapterControl`, `powerMetrics`, `powerMode`, `magsafeLED`. The list is fixed in
the script, not taken from the app. The macOS password prompt text and the first-launch popup say
what that means (wording below). Missing consent file → the helper runs no check (a helper installed
from Terminal, for example).

### The helper runs checks

New socket requests (protocol +1):

| Request | Who can send it | What the helper does |
|---|---|---|
| `runCheck(feature)` | the app (any admin-group client) | Refuses unless: the feature is in the consent file; no other check is running; `--record` lists no outstanding change; the feature's last check didn't start in the last 60 minutes (unless the stamp changed). Then it pauses its own control loop, runs the check in-process, and on PASS writes the policy entry |
| `stopCheck` | the app | Stops the running check the way Ctrl-C does today: restore first, then end as "stopped" |
| `checkStatus` | the app | The running check (feature, started, progress lines so far) and each feature's last result: passed / failed (and why, in words) / refused (and which condition) / stale (stamp changed) / never run / switched off by you |
| `switchOff(feature)` | the app | Undoes that mechanism's change first (as `--reset` does for it), then turns the policy entry off and marks it "switched off by you", so it isn't checked again until `runCheck` is sent for it |
| `confirmLED(yes)` | the app | Switches `magsafeLED` on only if the helper's LED sequence ran in the last 10 minutes and every colour was written and read back, and the original byte read back at the end |

While a check runs the helper holds an idle-sleep assertion, applies no requested state, and answers
`status` with "checking". The app treats that as "the helper is busy on purpose": no lost-contact
warnings, no writes, and no discharge, Top up or calibration can start.

Each result is also written to `/Library/Application Support/Plateau/checks/<feature>.json` (root:wheel
644: result, stamp, time, helper source, the progress lines), which `checkStatus` reads and which a
reinstall keeps.

### Writing the policy

On PASS the helper merges one entry into `helper-policy.json`: the mechanism `true`, its `evidence`
("checked by Plateau on this Mac, <date>, PASS"), and `verifiedOn` = this Mac's stamp. It writes a
temporary file as root:wheel 644 and renames it into place, keeping every other key. Then it reloads
the policy as it does at start-up. Today's `restrict(to:)` rule stays: a stamp that no longer matches
(a macOS update) loads as off, and the feature shows "macOS was updated: checking again".

### When the app asks for a check

The app's setup scheduler asks for one check at a time, only while Plateau is running, in this order:
`powerMetrics`, `powerMode` (no conditions), then `adapterControl` and `macOSChargeLimit` when their
conditions are met and have held for 2 minutes:

| Feature | Conditions (the helper checks them again) | Time | What the person notices |
|---|---|---|---|
| `powerMetrics` | none | seconds | nothing |
| `powerMode` | none (new `--verify-power-mode`: sets a different Energy Mode on each power source, reads it back, puts the original back) | seconds | nothing |
| `adapterControl` | plugged in, battery ≥ 30%, no other battery app controlling the charger | 1–5 min | the charger icon shows not charging for a minute or two |
| `macOSChargeLimit` | limit on: at the limit, plugged in, not charging. No limit: plugged in, charging, at 85% or above (see "macOS's limit check, in two forms") | 3–15 min | the limit is raised 10 points and put back (the battery may charge a little), or set to 80% and removed (charging pauses for a few minutes) |
| `magsafeLED` | MagSafe connected, the person present | under a minute | the app asks "Watch the MagSafe light", runs the sequence, then asks "Did it go green, orange, then off?" |

It never asks while a discharge, Top up, calibration or schedule task is running, or while the helper
reports an outstanding change. A check that's refused for a condition is retried when the condition
changes. A failed check isn't retried automatically; the row offers **Check again**.

### Screens

- **First-launch popup** (built 2026-12-22): new copy. Title stays "Set up the charge controller".
  Body: "Plateau can watch your battery on its own. To control charging it installs a small helper that
  runs as administrator; macOS asks for your password once. Afterwards Plateau tests each feature on
  this Mac when it can (for example, it switches the charger off for a minute and back on) and turns on
  the ones that pass. You'll see each test as it runs, and you can stop it." Buttons unchanged.
- **macOS password prompt text** for install: "Plateau wants to install its helper. It will test each
  charging feature on this Mac and switch on the ones that pass."
- **Hardware & Safety → "Setting up on this Mac"**, under the Helper section: one row per feature with
  its state in words ("Waiting: plug in the charger", "Checking… 2 of 5 minutes" with **Stop**, "On,
  checked 22 Dec", "Didn't pass: <why>" with **Check again**, "Off: you switched it off" with **Check
  and switch on**, "macOS was updated: checking again"). Each "on" row has **Switch off**.
- **Popover**: while a check runs, a one-line banner "Checking charger control on this Mac" with
  **Stop**, in the same place as the existing mode banner.
- **Notifications** (existing dispatcher): "Charger control is on: it passed its check on this Mac", or
  "Charger control didn't pass its check: see Hardware & Safety".

### Removing and reinstalling

`uninstall-helper.sh` keeps `helper-policy.json`, `setup-consent.json` and `checks/` by default; with
no helper, nothing reads them. **Remove helper**'s confirmation says so and offers **Remove and forget
the checks**, which passes `--forget` and deletes them. Installing again loads the kept policy with the
usual stamp rule, so the same features come back on without a check, unless macOS changed since.

### Existing installs

An app with this design and an older helper shows "Update helper" (protocol mismatch). The update is
one password and writes the consent file; an existing hand-written policy is kept as it is.

## Security

What changes: on 2026-12-21 switching a hardware write on needed root, so the password. Here it needs
(1) the person's consent, recorded by root at install, and (2) a pass of that feature's check, run by
the helper on this Mac. Any program in the admin group can talk to the socket, so such a program can:

- ask for a consented check to run. Effect: what the check does (charger off up to 5 minutes, macOS's
  limit raised up to 15 minutes), restored at the end. Limited to one start per feature per hour.
  Today, once `adapterControl` is on, the same program can already switch the charger off with `apply`.
- switch features off. That only makes the Mac do less.
- claim the LED looked right. Effect: a cosmetic write switched on whose write and read-back passed.

It can't switch on a feature that failed or wasn't checked, add a feature to the consent, change the
policy's stamp, or skip a check's preconditions or restore. SAFETY.md gets a section saying exactly
this, replacing "only root can switch writes on".

## macOS's limit check, in two forms (owner's choice, 2026-12-22)

Today's check raises macOS's limit by 10 points and puts it back; it needs a limit already on. Most new
Macs have none (they charge to 100%, with Optimized Charging), and on Macs without a pause key that
limit is the feature that matters most. The owner chose a second form so nobody has to switch it on
by hand. The helper picks the form from what macOS reports when the check starts:

- **Limit on (today's form, unchanged):** battery between the limit and 5 points above it, plugged in,
  not charging, limit 90% or below. Raise by 10, expect charging to start; put it back, expect it to
  stop.
- **No limit (new form):** plugged in, charging (at least 100 mA in), battery at 85% or above. Set an
  80% limit, expect charging to stop; remove the limit, expect charging to start again. PASS needs both
  responses, read from fresh gauge readings as today's check does. Restoring means "no limit" again,
  read back from macOS; the same restore-first stop, rollback record and follow-to-the-end rule apply.
  On a Mac charging normally this is met within the first day, usually within an hour of plugging in.

The new form's pass rules are unproven. Before any automatic use it must pass a supervised run on the
owner's Mac, with the owner present and macOS's limit switched off in System Settings for the run, and
its results go in SAFETY.md as the existing checks' did. Until then the scheduler offers only the
limit-on form.

## Calls made after the builder check (the owner may overrule any)

1. **Plateau's own held macOS limit doesn't block a check.** Today `hasOutstandingChanges` is true
   while Plateau holds a limit it set (`.macOSLimit` stays in the rollback record by design), and both
   checks refuse then. That would block the charger check and every re-check after a macOS update.
   So: the charger and LED checks ignore a recorded macOS-limit change (they don't touch the limit);
   the limit check starts from the limit as it is and keeps the person's original in the rollback
   record, restoring to the limit it found. Any other outstanding change still refuses.
2. **Switching a feature off doesn't withdraw consent.** "Check and switch on" sends `runCheck` with
   no password, so any admin-group program could do the same and switch a feature back on, but only
   through a pass. Accepted, and SAFETY.md says so; a password here would break "one password".
3. **A limit check's restore is followed to the end.** If macOS hasn't taken the original limit when
   the check ends (today's exits 4 and 5), the helper keeps re-applying and watching it, past the
   10-minute cap and after the app quits, until macOS reports it. The app shows "Putting your limit
   back" meanwhile. That's an undo, not a new change, so it may run unseen. A limit change made by a
   check is marked in the rollback record, so a helper that crashed mid-check restores it at start-up
   (the daemon otherwise leaves macOS's limit alone at start-up).
4. **Each check has a version.** A pass records the check's version as well as the stamp. Updating to
   a helper whose check for a feature changed its pass rule makes that feature re-check by itself (no
   password); every other pass is kept across updates and reinstalls.

## Delivery

1. **Helper (code and tests with fakes):** the checks callable in-process, the five socket requests,
   policy writing, check records, the consent file in `plateau-admin.sh`, `uninstall-helper.sh
   --forget`, `--verify-power-mode`. No hardware touched by tests.
2. **App:** the scheduler, the setup rows, the popover banner, notifications, the new popup and prompt
   wording, LED confirmation, then README (Terminal steps move to "For developers") and SAFETY.md.
3. **Supervised run of the no-limit check** on the owner's Mac (owner present, macOS's limit off for
   the run), from Terminal with `--verify-macos-limit --i-understand` as the existing checks were
   proven. Its result decides whether the scheduler may use that form.
4. **Live run on the owner's Mac** (owner present): update the helper (one password), watch each check
   run and switch on, stop one midway, switch one off and back on, remove and reinstall and see the
   features come back without a check.

## Left to the builder

- The types for the in-process check runner and the scheduler, testable with fakes.
- How progress lines are kept in memory and how many `checkStatus` returns.
- The exact copy on screens, following docs/design-language.md, keeping the meanings above.
