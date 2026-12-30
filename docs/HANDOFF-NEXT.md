# Plateau handoff: review fixes, 2026-12-18

Five independent reviewers looked at Plateau (findings: [REVIEW-2026-12-18.md](REVIEW-2026-12-18.md)).
Everything in groups A and B is fixed and tested with fakes, plus the plan and doc fixes (C), the UI
fixes (D) and the small architecture items (E). The larger refactors are deferred (end of this page).
Last night's handoff is kept as [HANDOFF-2026-12-17-night.md](HANDOFF-2026-12-17-night.md).

Rules held throughout: no root, no install, no system-setting change, no hardware or preference write,
no live test. Every policy switch is still off. The other app stayed quit. Your password wasn't asked for.

## The decision to make first

macOS already holds your 80% limit, and keeps holding it with Plateau quit. So the question is whether a
permanent root helper (a launchd daemon running as root) is worth installing for what it adds:

| | Without the helper | With the helper |
|---|---|---|
| Monitoring, health, temperature, history, dashboard, popover | ✅ | ✅ |
| The 80% limit | ✅ held by macOS; change it in System Settings | ✅ also settable from Plateau and from schedules (50–100%) |
| Discharge, automatic discharge | ❌ | ✅ once `adapterControl` is on (check passed) |
| Top up, calibration | ❌ (calibration is refused) | ✅ once `macOSChargeLimit` is on (its check passed 2026-12-21) |
| Low Power Mode rules | ❌ | ✅ once `powerMode` is on (the Energy Mode check; version 2 from protocol 6), since Low Power Mode is Energy Mode's Low Power |
| Pause charging | ❌ | ✅ once `macOSChargeLimit` is on, from 50% (tried live 2026-12-24) |
| Heat protection | ❌ | ✅ once `macOSChargeLimit` is on, on macOS's limit; the charger switch (`adapterControl`) covers under 50% (no live trial yet) |
| Limits below 80% | ❌ | ✅ down to 50% (75% checked 2026-12-23) |
| Sailing, stop on sleep, keep the limit after quitting | ❌ | ❌ removed 2026-12-23: they need a pause key this Mac doesn't have. macOS's limit keeps holding after Plateau quits and lets the battery sit a little under it |
| Root code running all the time | none | about 2,000 lines, reviewed; writes nothing until a switch is on |

**My recommendation:** run the read-only steps and the `--verify-macos-limit` check (steps 0–3), then
install the helper with **every switch off** and let it run for a few days (steps 4–5) before turning
anything on. If you mostly want monitoring and the 80% limit, you can stop after step 2: Plateau is then
a read-only dashboard beside macOS's own limit, and nothing runs as root.

## What changed today (git history: `git log --oneline` in the project)

- **Root helper hardening (afternoon, commits `52dd424` and `3549210`), before its first install.** Recovery that
  retries instead of trying once (SIGTERM, sleep), idle sleep refused while the charger isn't
  confirmed on, the heartbeat fed only by the controlling app's re-send, a socket only root and the
  admin group can open (8 connections, 2 s per request), changes refused while the other app runs, the
  policy and record opened without following links, and scripts that check the checksum, write their
  own launchd file and stop uninstalling when the charger key reads "off" with nothing recorded.
  SAFETY §2, §3 and §5 have the details; the recovery card below has what to do.
  **Decisions for you to review:** the helper now refuses *idle* sleep while the charger can't be
  confirmed on (a stuck charger keeps the Mac awake rather than draining asleep); it never switches on
  a charger key its record doesn't list (it reports it instead, and uninstall stops on it unless you
  pass `--accept-charger-warning`); and changes are refused while the other app runs.

- **Version control.** A local git repository with a baseline commit of last night's state, then one
  commit per group. The build compiles the git tree hash of `Sources/` into the app and the helper
  (`--version`; the app's Hardware & Safety page), so an installed helper can be traced to reviewed
  source. It depends on `Sources/` only, so committing docs doesn't change the helper's checksum (the
  earlier handoff wrongly said every rebuild changes it: the build is reproducible).
- **Helper (group A):**
  - A charger switch-on counts only once `CHIE` reads back `00`; until then the record keeps it listed,
    the helper treats the charger as still off, and every safeguard retries. Reset says "incomplete".
  - The rollback record is shared safely between the daemon, the checks and `--reset` (lock file,
    re-read before each change). The checks refuse to run beside the helper service or the other app.
  - `--verify-macos-limit` needs the charger plugged in on **every** reading (an unplug could have
    passed it before: the drain read as "charging stopped").
  - `pmset` runs off the safeguards' queue with a 1.5 s limit.
  - App and helper check each other's protocol version before anything else.
  - Read-only `--record` (what Plateau has changed), `--version`, `--others` (the other app running?).
- **Group B:**
  - Leaving the simulator stops anything started there (a simulator discharge used to reach the real
    charger). A real lift of macOS's limit stays on record and is put back.
  - A failed "set macOS limit" request undoes only its own write.
  - "No limit" and 100% count alike as "still lifted"; the put-back is conditional in the helper, so a
    limit you change or switch off in System Settings meanwhile wins.
  - Policy approvals name the Mac model and macOS build (`verifiedOn`); a macOS update turns that
    switch off until its check passes again.
  - Saved state and the rollback record decode field by field; an unreadable record is kept as
    `helper-state.json.corrupt` and reported.
  - Other-app detection: the app shows a notice and sends nothing but defaults while the other app runs.
  - The heartbeat uses a clock that can't be set back.
- **Group E:** `plateau://` links that change charging ask first (Allow/Cancel); the helper test list
  is derived automatically; strict-concurrency warnings fixed.
- **Group D (UI), done by a separate agent working in its own copy, then merged:**
  - The popover is capped at 640 pt, with a fixed banner and footer and a scrolling middle (D1).
  - The status chip and reason line describe what the battery is really doing: 85% under an 80% limit
    no longer reads "Holding at limit" (D2).
  - Every switch, stepper and slider has a VoiceOver name (D3). The limitation is said once, in the
    notice (D4).
  - The gauge needs a 4 pt drag and offers only what can be set (80–100 in fives under macOS's
    limit); its tick always shows (D5). Contrast fixes (D6).
  - Switches for features that can't run here show off (D7). A stone colour with a no-entry sign means
    "No verified way here"; ember means heat only (D8). One vocabulary: Top up, Calibrate, Maximum
    capacity, Cycle count (D9).
  - Unavailable tiles carry a caption (D10); Schedule, delete with Undo, ⌘, and ⌘Q and plainer words on
    Hardware & Safety (D11). That agent reported D10 and D11 as only partly done.
  - Renders of "Monitoring only" (the state this Mac runs in) and dark versions of every page (D12).
- **After the merge (mine):**
  - A saved sailing or heat-protection setting no longer steers the rules where it can't run. Before,
    with the switch now showing off, it could still produce "Plateau wants to pause charging below
    macOS's 80%…" at 75–79%. The same now holds for "Stop charging when sleeping" and "Stay awake until
    the limit" (a saved switch could take a power assertion), and for the gauge's sailing band. Two
    older tests that expected the "wanted but not enforced" notice were rewritten to expect nothing; that
    notice stays in the code as a fallback no test reaches now. (Sailing, Stop charging when sleeping and
    Stay awake until the limit were removed on 2026-12-23.)
  - Hardware & Safety no longer says the charger switch "hasn't been checked here": `CHIE` passed on
    2026-12-17, and the app can't see that, so it now says the switch stays off until the helper's
    policy allows it, which needs a passing check first.
- **A correction from today:** I first reported an other-app background process running. It was my own
  throwaway check, whose name contained "otherapp". `--others` finds none.

## Morning steps, one gate at a time

Each step has a stop rule. Don't start a step until the previous one ended as expected. Every root
command is one you type; I never need your password.

### 0. Baseline (read-only, 5 min)
```sh
cd ~/Documents/Skydive/Plateau
make all                                      # tests pass, 0 warnings
build/com.plateau.helper --version            # helper source (older builds: source tree), and "this Mac: <stamp>"
build/com.plateau.helper --others             # expect: No other-app process found.
build/com.plateau.helper --record             # expect: outstanding changes: none
build/com.plateau.helper --read-keys CHIE CHLT  # expect CHIE = 00, CHLT = 50 05 05
build/com.plateau.helper --macos-limit        # expect: holding 80%
pmset -g ps | head -1                         # expect: 'AC Power'
sudo defaults read com.apple.smartcharging.topoffprotection MCLFeatureState   # root, read-only: expect 1
sudo defaults read com.apple.smartcharging.topoffprotection mclLimitValue     # root, read-only: expect 80
```
Save the output (paste it to me). **Stop if** `--others` finds the other app, the record isn't empty, or the
two preference values don't read 1 and 80.

**Result, 2026-12-18 15:18 IST: PASS.** At `81d02b7`, clean tree: 318 tests pass, 0 warnings; helper
SHA-256 `ed89e31c…ae242ba7b0a`, source tree `9d59e145…`, protocol 1; stamp `Mac16,7 macOS 26C62`; no
other-app process; record: none outstanding, no unrecorded-change warning; `CHIE` `00`, `CHLT` `50 05 05`;
macOS holding 80% (manual); AC power, 80%, not charging. Root reads (run by the owner):
`MCLFeatureState` 1, `mclLimitValue` 80.

### 1. Hands-on check in simulation (15–30 min, no risk)
`open build/Plateau.app --args --simulation-only`, then `docs/hands-on-check.md`. Look especially at
the popover's height and scrolling, the gauge (no change on a stray click), and the Simulated labels.

**Result, 2026-12-18 ~15:45 IST: PASS.** The user went through `docs/hands-on-check.md` and reported
every item passed. Note: the simulation copy was still running afterwards (the dashboard window had
been closed rather than the app quit); I stopped it by its PID before step 2.

### 2. Plateau on the real battery, read-only (5 min)
`open build/Plateau.app` with no helper installed (checklist step 23). Expect "Held by macOS 80%",
"Helper not installed", and nothing changes. Quit it afterwards.

**Result, 2026-12-18 15:58–16:13 IST: PASS.** The user checked checklist item 23 and reported every
item passed. Read-only snapshots before (15:58:55) and after (16:13:23) were identical: `CHIE` `00`,
`CHLT` `50 05 05`, rollback record empty, macOS holding 80%, 80% on AC not charging, 0 Plateau power
assertions, no helper binary, socket or LaunchDaemon. A second press of the popover's **Quit** button
ended the process (the first "quit" had closed the dashboard window, which leaves the menu-bar app
running, as designed); no power assertion was left behind.

### 3. `--verify-macos-limit` (5–10 min, root, first write of macOS's preferences)
Preconditions: battery 77–85% on the charger and not charging, step 0 clean, helper not installed.
```sh
make helper
build/com.plateau.helper --version            # "helper source <id>": the same as
#   for d in Core Hardware Helper; do git rev-parse HEAD:Sources/$d; done | git hash-object --stdin
# (builds from before 2026-12-20 printed "source tree", the ID of all of Sources)
shasum -a 256 build/com.plateau.helper        # was a950ed3b…2b68ce7e for the 2026-12-18 run; a later
#   commit gives a different value (45fcad61… for helper source d21fb432…, the night's last helper code). Note it and compare below.
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-5
sudo install -o root -g wheel -m 755 build/com.plateau.helper /var/tmp/plateau-verify-5/
shasum -a 256 /var/tmp/plateau-verify-5/com.plateau.helper   # must match the line above
sudo /var/tmp/plateau-verify-5/com.plateau.helper --verify-macos-limit --i-understand
```
Expected: macOS reports 90% within 30 s, a fresh reading shows charging (about +1500 mA) within about
4 minutes, the values are restored, macOS reports 80% again at the battery's next percent (about
4 minutes), and charging stops. Exit 0 = PASS. About 6–8 minutes, at most about 19.
**Stop rule:** keep the charger plugged in and the lid open; Ctrl-C at any time restores. Exit 2 means
"couldn't confirm" (leave the switch off); exit 3: run
`sudo /var/tmp/plateau-verify-N/com.plateau.helper --reset`; exit 4: set the limit in System Settings →
Battery (`--reset` can't help); exit 5: check `--macos-limit` after the next percent change.
Afterwards: `--macos-limit` says 80%, `--record` says none.

**Result, 2026-12-18 16:18–16:24 IST: not a pass (reported RESTORE FAILED); limit back at 80% by itself
at 16:23:57.** Run from `/var/tmp/plateau-verify-4`, checksum `ed89e31c…`, the other app off.
- Raise worked at once: preferences 1/90 read back, macOS reported 90% within 0 s, `CHLT` went
  `50 05 05` → `5a 05 00`, and a fresh gauge reading showed +4860 mA charging.
- Restore: preferences 1/80 written, notification posted, and read back, but macOS kept reporting 90%
  for the whole 30 s watch, so the check exited RESTORE FAILED. System Settings showed 80% (it reads
  the preference) while the header said "Charging".
- An independent read-only recorder (10 s samples, 16:22:57–16:37:58) then saw macOS switch to 80% at
  16:23:57, the moment the battery reached 81%; charging had stopped by 16:24:58 and stayed stopped.
  Afterwards: macOS holding 80% (manual), 81% on AC not charging, `CHIE` `00`, record empty,
  `CHLT` `50 05 03` (third byte differs from the `05` before; meaning unknown).
- This matches `batt`'s own note (pkg/powerui): "While the battery charges, the agent registers a
  reloaded target only once the battery level changes or charging stops."
- Conclusion: a limit written while the battery wasn't charging (the raise) took effect at once; one
  written while it was charging (the restore) took effect only at the next percent change, here about
  4 minutes. A raise written mid-charge is untested. The check's 30 s window was too short. Setting
  macOS's limit stays off in the policy until the changed check passes on a rerun.
- Fixed in code afterwards (tested with fakes only): the check now waits for the next percent change
  or charging stopping, plus 60 s, capped at 10 minutes, with exits 3/4/5 telling "run --reset",
  "use System Settings" and "not yet confirmed" apart; the app treats a limit sent mid-charge as waiting
  for the next percent (a notice, no error, no retry, given up after 90 s past the change or 15 min),
  and still puts back a Top up lift macOS hadn't taken yet.

**Rerun 2026-12-21 15:34–15:37 IST: PASS.** Run with the installed helper (checksum `e1313831…`,
source `4bd0e3b3…`). The check refuses while the helper service runs (two root processes must not change
the limit at once), so: quit Plateau, `sudo launchctl bootout system/com.plateau.helper`, the check,
then `sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist`. Raised to 90%:
macOS took it in 0 s, charging 5384 mA. Restored mid-charge: macOS took 80% at the next percent (81%),
82 s later; charging stopped. CHLT `50 05 05` → `5a 05 05` → `50 05 00`. An independent 10 s recorder
agreed (90% at 15:35:03, charging 15:35:13, 80% at 15:36:34, stopped 15:37:34). Afterwards: helper back
with its policy, record none, limit 80%. Not covered: writing 100% (Top up, calibration).

### Recovery card (any stage from here on)
| If… | Do this |
|---|---|
| The charger should be on but isn't (macOS shows it disconnected, no discharge running) | **Stop discharge** in Plateau. Then quit Plateau: the helper switches the charger on within 90 s. Then `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset` (exit 0 = done). |
| `--reset` exits 1 ("Reset incomplete") | Run it again. If it still fails: `sudo launchctl bootout system/com.plateau.helper`, then `--reset` again, then restart the Mac. Keep the log. |
| `--reset` exits 3 | Only macOS's Charge Limit is left: set the limit in System Settings → Battery. |
| `--reset` exits 4 | Nothing is recorded but the charger key reads "off" (next row), or (protocol 3) the charger key couldn't be read, so whether the charger is on can't be told: check `--read-keys CHIE`, then restart the Mac if it can't be read. |
| `--record` prints a WARNING about `CHIE` | A key is off with nothing recorded. Quit every other battery app, run `--record` again, restart the Mac if it persists (SAFETY §5). |
| Anything unexpected | `sudo scripts/uninstall-helper.sh` (it stops without removing anything if the charger isn't confirmed on). Keep `/var/log/com.plateau.helper.log`. |

Every stage: the other app stays quit, the charger plugged in, the lid open unless the step says otherwise.
After each stage, `/Library/PrivilegedHelperTools/com.plateau.helper --record` should say "outstanding
changes: none" with no WARNING, and the log should show nothing you can't explain.

### 4. Install the helper, every switch off (15–30 min, root)
```sh
git status --short                                  # must print nothing: you're installing what you reviewed
make helper
shasum -a 256 build/com.plateau.helper              # as yourself; compare with the value below
sudo scripts/install-helper.sh <that checksum>      # refuses on mismatch or while the other app runs
```
Check:
- `ls -l /var/run/com.plateau.helper.sock` → `srw-rw----  root  admin`.
- `/Library/PrivilegedHelperTools/com.plateau.helper --policy` → "No policy file: all hardware writes disabled."
- The log's start-up lines: "started; …", and **no** "could not register for sleep notifications" and
  no WARNING line.
- Open Plateau: "Helper connected", the same build on the Hardware & Safety page, nothing changes.
- `sudo launchctl kickstart -k system/com.plateau.helper` (a stop and restart): the log shows the
  restart, `--record` says none, Plateau reconnects within a minute.
- `sudo scripts/uninstall-helper.sh` → daemon stopped, `--reset` exit 0, `--record` none, `CHIE` 00,
  files removed, log kept. Then install again (same command).

**Stop if** the checksum doesn't match, the socket's owner or mode differ, the app shows a version
mismatch, or the log shows anything beyond start-up lines. Uninstall and report.

**Result, 2026-12-18 17:16–17:58 IST: PASS.** Installed by the user with checksum `a950ed3b…68ce7e`
(build `26cdd09e…`, commit `16464bd`, clean tree). Checked read-only after each stage:
- Install (17:16): socket `srw-rw---- root admin` (user in `admin`); binary root:wheel 755 with the
  same checksum; launch file root:wheel 644, byte-identical to the repo's; support folder root:wheel
  755; `--policy` "No policy file: all hardware writes disabled"; log one start-up line, no WARNING, no
  sleep-registration failure; record none; `CHIE` `00`, `CHLT` `50 05 05`, macOS 80%, 0 assertions.
- Plateau opened (17:56): the user saw "Helper connected"; nothing in the log, record, `CHIE` or macOS's
  limit changed.
- `launchctl kickstart -k` (17:56): new process, runs 2, the old one exited 0 (charger at defaults);
  second start-up line only; socket recreated root:admin 0660; Plateau reconnected by itself.
- Uninstall and reinstall (17:58): new job (runs 1), same checksum and launch file, the record and its
  lock removed by the uninstall, the log kept (three start-up lines, nothing else); `--record` "no
  record"; `CHIE` `00`, `CHLT` `50 05 05`, macOS 80%; Plateau still running.
- Not seen directly: the uninstall script's own output (judged from the state it left), and whether
  Plateau reconnected to the reinstalled helper.

**Reinstall, 2026-12-20 10:2x IST: PASS (read-only checks).** The user reinstalled the helper with
`install-helper.sh` from commit `46261ce` (clean tree; protocol 2; helper source `b89959e1…`), checksum
`cf5a36d7…0121cfa`, replacing the trial's `a950ed3b…` (protocol 1). Checked at 10:23: launchd running,
runs 1, new PID; socket `srw-rw---- root admin`; binary root:wheel 755 with that checksum; launch file
root:wheel 644, identical to the repo's; `--version` protocol 2 and the expected source; `--policy` "No
policy file: all hardware writes disabled"; no rollback record; `CHIE` `00`; log 4 lines in all, every
one a start-up line, no warning; Plateau (new build) started 10:22:50; 0 power assertions. The Mac was on
battery, so macOS's limit couldn't be read (known: it goes quiet on battery). Not seen by me: the popover's
"Helper connected" and the Builds row (the user's screen). Not in this install: engineer E5, E6, E14.

### Built during the trial (app only, 2026-12-18; tested with fakes, not yet tried by hand)
- **macOS's own full charge.** When macOS charges past its limit for a minute (its periodic full
  charge, or Charge to Full Now) with nothing of Plateau's explaining it, Plateau says so and its
  automatic discharge waits while macOS is charging. Once the battery is full and no longer charging,
  automatic discharge (if on) goes ahead as before. Detected by behaviour only: the cause isn't readable
  without root.
- **Right-click (or Control-click) menu on the menu-bar icon:** the charge and status, the popover's
  battery actions with the same availability rules, Open Dashboard, Settings…, Quit. SwiftUI's menu-bar
  item has none, so a local event monitor catches clicks on the status item's window: check by hand that
  a left click still opens the popover and a right click opens the menu.
- **Open at login** switch in Settings → Startup (`SMAppService.mainApp`). Never flipped by Plateau; off
  in simulation-only mode. Flipping it adds Plateau to System Settings → General → Login Items, so move
  the app to Applications first (the Settings text says so while it runs from `build/`).
- **Not built: High Power Mode rules.** This Mac already sets Energy Mode per power source (`pmset -g
  custom`: battery `powermode 0`, AC `powermode 2`, i.e. High Power on the adapter), so System Settings
  covers it. Found on the way: the helper's Low Power switch runs `pmset -a lowpowermode`, which applies to
  every power source and may overwrite that per-source setting. Untested; the `lowPowerMode` policy
  switch stays off until the helper sets only the battery's `powermode` (a helper change, after the trial).
- Tests: 351 pass, 0 warnings, strict concurrency 0. Deliberate breakages of the three features: 22 of
  23 caught (two runs, same result). The survivor ignores the "limit below 100%" check in the full-charge
  watch, which can't decide anything (the battery never reads above 100%). Two others survived at first
  and their tests were strengthened: charging *at* the limit for minutes, and Top up while Plateau's
  reading of macOS's limit is stale. The right-click menu's AppKit part (event monitor, menu drawing)
  has no unit tests; only its list of actions does. **Hand check 2026-12-19 19:52 (build `2f27135`): the
  user reports a left click opens the popover and a right click opens the menu.** Open at login not
  flipped.
- Open item: `writingToAVanishedPeerFailsInsteadOfKillingTheProcess` (socket test) failed once in nine
  runs; unexplained.
- Another line of Plateau, built by a second developer on top of `2f27135`, was read on 2026-12-19 and kept
  separate: nothing was merged, and its ideas used here were rewritten for this code.

### macOS's limit can go unreported on battery (found and fixed 2026-12-19, app only)
- Seen in the trial recorder: on battery `pmset -g battlimit` says "No battery level limits set" (from
  00:40 on 2026-12-19). The charger went back in at about 20:20 and it reported `manualChargeLimit`,
  80% straight away. The limit was never off. But unplugged while awake at 20:58 the same day, macOS
  kept reporting 80% for the 4 minutes watched. The silent stretch followed a night unplugged and
  asleep (last reading on the charger 22:21, next 00:40); whether the sleep, the unplug or something
  else starts it isn't known.
- Plateau read that silence as "no limit": on battery it would have said "macOS isn't limiting the
  charge", planned around 100%, and reported a limit sent on battery as failed.
- Fix (`AppModel.absorbSystemLimit`): on battery a "no limit" reading keeps the last reading (shown as
  "from the last charge" internally, `macOSLimitFromLastCharge`); started on battery with nothing read
  yet, it says macOS isn't reporting its limit on battery right now. A limit sent while it's silent
  waits for the
  charger (no failure, a notice says so), and its grace and cap restart when the charger is back. The
  limit is now read after the battery on each tick. Tests: the fake Mac now reports nothing on battery
  like this Mac; 7 new tests (one with macOS still reporting on battery); 358 pass, 0 warnings, strict concurrency 0. Deliberate breakages: 9 of 9
  caught (two others showed a check that could never decide anything, so it was removed).
- Hands-on, same evening: unplugged at 20:58 (awake), macOS kept reporting 80% until at least 21:02 and
  was silent by 21:05. So it goes silent a few minutes after unplugging, awake too. The user reopened
  Plateau at 21:10 (during the silence) and sent a screenshot; follow-up fixes, app only:
  - The last limit macOS reported is saved with Plateau's state (`lastReportedLimit`, optional, so
    older state still loads), so a launch on battery during the silence still knows it. A notice says
    Plateau goes by the last limit macOS reported; plugging in replaces it.
  - The "Plateau wants to pause charging…" notices no longer show on battery (nothing charges there).
  - Popover: grows to fit the screen (up to 900 pt; screenshots keep 640 so they stay repeatable), and
    when the middle still doesn't fit, the visible part ends in the gap after the last whole block
    (`ScrollFit`), so action tiles are never cut in half. Checked by hand at 21:33 (user screenshot):
    tiles whole, no pause notice on battery. It showed the power-flow panel's "Unplugged" splitting
    mid-word; each value now stays on one line, checked in a new render (`popover-on-battery*.png`;
    no screenshot state had the Mac on battery before).
  - The popover's Maximum capacity showed "Gauge reading 70.8%" beneath it, which read as a second,
    alarming health figure; it was the gauge's raw charge level. It now shows full against design
    capacity ("4,598 of 5,003 mAh", shared with the dashboard, which used to print "of 0 mAh" when the
    design capacity was missing). The gauge reading stays on the dashboard under its own label.
  - Then, at the user's request: Maximum capacity stays on the raw figure (`AppleRawMaxCapacity` ÷
    design, 91.6% on this Mac), with the filtered one (`NominalChargeCapacity` ÷ design, 94.5%) as a
    small "Filtered" line beneath it. macOS's System Settings showed 95%; how Apple gets its figure
    isn't published, so Plateau doesn't try to match it. Each has an ⓘ button (popover and dashboard)
    that opens a short explanation with the live mAh numbers; a number not reported is left out of the
    sentence. The filtered figure moved too (8,095 → 8,105 mAh in about 20 minutes), so its text says
    it moves far less, not that it never moves. Checked: the real reader gets all three numbers on this
    Mac; renders show the layout. Hand check 2026-12-19 22:00 (build `90d5300`): the popover showed
    92.0% / Filtered 94.8%, matching a direct read; the user clicked both ⓘ buttons and the panels
    opened and closed fine.
  - Tests: 365 pass, 0 warnings, strict concurrency 0. Deliberate breakages of this round and the
    first: 18 of 19 caught. The survivor drops the immediate save when macOS's report changes; the
    state is also saved on quit, every 5 minutes and on other changes, so tests can't isolate it.
- Helper `--macos-limit`: fixed overnight (below); on battery it now says macOS isn't reporting its
  limit, not that there is none. `--verify-macos-limit` already needs the charger on every reading.

### Overnight 2026-12-19 → 20: helper batch (code only, fakes; the installed helper is unchanged)
None of this is installed: the running helper is still `a950ed3b…`. It reaches the Mac only when you
reinstall from the latest commit (a root step, with you). The other line's fixes were rewritten for this
code, not copied (it has a different project layout).
- Probe (`HardwareProber.examine`): a key the SMC says is missing is told apart from one whose read
  failed for another reason (bf keys without root, a busy SMC). A lower-priority key is used only when
  every higher one is definitely missing: CH0B+CH0C never past an unreadable CHTE, CH0I never past an
  unreadable CHIE. The mechanism then stays unknown rather than wrong. (`527c126`, `a8ae04d` in the other line.)
  (Removed 2026-12-23: only `CHIE` is probed for control now.)
- Rollback: a change on record whose key couldn't be read at start-up is probed again before giving
  up; if the key reads now, it's restored through it. This path only ever switches back on.
  (`6cb1690`.)
- Battery floor: a failed re-enable is logged (first, then at most every 5 minutes while it keeps
  failing), and the recovery is logged with the number of failed tries. It used to fail silently.
  (`1ed2a11`, `0a63610`.)
- Start-up and `--reset`: a charger key that exists but can't be read is reported, and `--reset` exits
  4 for it, as for a changed key with no record. (`d64be67`.)
- "record cleared" is said only once the record is saved; `--verify-adapter` notes when the charger is
  back on but the record couldn't be cleared; an unreadable record's "a copy is kept at …" is said only
  when the copy exists. (`859a29e`, `51edb5e`, `1f26b37`.)
- Socket: one thread per connection (at most 8) instead of Dispatch's shared pool. (`6d6a1af`.) The
  test that failed 1 run in 9 before passed 30 of 30 after.
- Low Power Mode: the helper now changes only the power source the rule acts on (`pmset -b` on
  battery, `-c` on the charger), so the charger's High Power setting isn't overwritten. A request from
  an older app (no source named) still changes every source, as before. The `lowPowerMode` policy
  switch stays off, so none of this can run yet.
- Not ported: the other line's protocol 2 and bf-key fallbacks (`--reset` exits 4 there when bf keys can't
  be read as root, which could block uninstall). Whether bf keys read as root on this Mac is still unknown:
  a read-only check as root, with you, would settle it.
- Tests: 383 pass, strict concurrency 0. Deliberate breakages of the batch: 18 of 18 caught (one
  survivor first; a test was added for it).

### Overnight 2026-12-20: the other line's app features, rebuilt one at a time (app only, fakes and renders)
- **Notifications** (`AppCore/Notifications.swift`, `App/NotificationDispatcher.swift`): limit reached
  (off by default: it would come daily), Top up done, discharge done, calibration done, battery too
  warm, charger too weak, helper problem. One switch each on the Notifications page, plus "in the
  simulator too" (off). Each kind is rate-limited (10 minutes to an hour), and the limit is saved
  across launches. A condition already true at launch isn't news. "Helper problem" means a helper that
  answered this session and then went quiet for over a minute, or a version mismatch; a helper that was
  never installed is never "lost". macOS asks for permission on the first post, or on "Send a test".
  Not built: its "helper refused a change" (with every policy switch off, refusals are routine and
  it would nag) and "re-check needed" (this code has no such state).
- **Weak charger** (`AppCore/WeakCharger.swift`): when the Mac draws more than the charger's rating for a
  minute (both ways; a gap over 30 s or a clock step restarts the minute), a solid ochre warning shows
  in the popover and on every dashboard page, and a notification goes out. It's never shown while
  Plateau holds the charger off. It uses only the charger's rating and the Mac's draw, which Plateau
  already read. The simulator's charger now covers the Mac first (a 5 W charger drains a 9 W Mac even
  "while charging"), and the Simulator page has a charger rating to try it.
  Not built, your call: its charger details (adds its voltage and current, two more numbers read
  from the charger). Say if you want them.
- **Accessibility**: see [accessibility.md](accessibility.md). Contrast is computed and tested for every
  pair; secondary text is darker (6.6:1); Increase Contrast firms up lines and grey text; VoiceOver reads
  each readout, power-flow node, statistic and chart as one sentence; headings; the gauge takes Tab and
  arrow keys. Not checked live: VoiceOver and the keyboard by hand (its "Still to check" list).
- Hand checks for these (simulation-only is enough, `open build/Plateau.app --args --simulation-only`):
  1. Notifications → Send a test: macOS asks once, then the sample shows.
  2. the Simulator page → Charger rating 5 W: after about a minute the ochre warning shows, and a
     "Charger too weak" notification if "In the simulator too" is on.
  3. VoiceOver (⌘F5) over the popover; Tab to the gauge and press the arrow keys.

### Overnight 2026-12-20: the four reviews' fixes (code only, fakes and renders; nothing installed)
The reviews are in [REVIEW-2026-12-20.md](REVIEW-2026-12-20.md), with what was done about each. The
installed helper is still `a950ed3b…`; none of the helper changes below reach the Mac until you
reinstall from the latest commit.

**Helper** (needs a reinstall to take effect):
- A charger key the start-up probe couldn't read is reported at start, in `--status`, and makes a plain
  `--reset` exit 4; before, it looked like "this Mac has no charger key" and `--reset` said all clear.
- A line that repeats (a restore failing on every 15 s watchdog tick) is written once, then at most every
  5 minutes with a count; the log isn't rotated, so this kept it from filling.
- When the app goes quiet, the helper compares hardware only: the "keep limit on disconnect" flag no
  longer made it re-run a no-op rollback every tick. (The flag was removed on 2026-12-23.)
- Build ID: the helper now reports an ID of its own code only (`Sources/Core`, `Hardware`, `Helper`). An
  app-only change no longer alters the helper's checksum (checked: identical before and after an
  app-only edit) and no longer reads as "a different helper" on Hardware & Safety. Recompute it from
  a commit with `for d in Core Hardware Helper; do git rev-parse <commit>:Sources/$d; done | git hash-object --stdin`.
  `--version` now prints "helper source <id>". The installed helper reports the old whole-tree ID, so
  Hardware & Safety will say it differs until you reinstall (true: it predates these changes).
- Protocol still 1. The Low Power power-source field was added without a bump, and a protocol-1 helper
  from before it changes every source. Bump to 2 **at the next reinstall**, not before: the version
  check is exact, so a bumped app would stop talking to the helper you're trialling.

**App** (in the build now):
- A stopped discharge or calibration is saved at once, so a crash can't bring it back; the control loop
  keeps running while a menu or alert is open; one unreadable scheduled task no longer empties the
  schedule (the readable ones load, and a copy of the original is kept); simulation-only mode can't
  reach the helper even through the renderer's preview; SIGTERM quits cleanly.
- Low Power Mode: every change names its power source. The low-battery rule's battery setting is put
  back at the next plug-in (or when the charge rises above the level unplugged), so the next unplug at
  90% isn't still in Low Power Mode; a setting you made is never undone. A change the helper couldn't
  make is reported. A hand toggle goes to the source macOS is using.
  (Since 2026-12-23, `d238fd3`: what the battery had before the rule is saved, so the put-back also
  happens after a relaunch, whenever the battery is above the low level or on the charger, and only
  while macOS still shows Low Power on battery. It goes back to the mode the battery had, not always
  Automatic. A put-back that fails is sent again every 30 s, five tries, then every 5 minutes.)
- Notifications show while Plateau is the active app (they were dropped then, including "Send a test");
  the notification baseline waits for the helper's first answer (a mismatched helper was "news" at
  every launch); switches for events that can't happen here are off with the reason; when permission
  is refused, the row offers Notifications Settings instead of a test that shows nothing.
- `plateau://` Discharge, Top up and Calibrate links pass the same checks as the buttons; Calibrate from
  a button or the menu asks first (hours, a full cycle of wear).
- Overlapping macOS-limit sends (arrow keys on the gauge): only the latest reply counts, and a failure
  puts back the setting from before the burst.
- The simulator has its own in-memory history (pretend readings used to go into the saved one), and the
  schedule waits while simulating, as if the Mac were asleep; the Schedule page says so. History
  already saved by earlier builds may still hold simulator readings: they aren't marked, so they can't
  be picked out.
- A discharge counts as enforced while the charger is off. Before, the chip said "Not enforced" during
  a discharge below macOS's limit, though nothing could charge.
- Action results show in the popover and on every page, with a dismiss button, and clear after five
  minutes.
- Wording: "Needs helper" comes before "Off until checked" when the helper isn't installed; Discharge
  says "Below the limit" vs "At the limit" and its tile names the target ("To 80%"); calibration gives
  one reason; "Pause charging" is now "Set limit to the current charge" (what it did then; since 2026-12-23
  "Pause charging" is a real pause) and never
  changes a saved limit that has no effect; the schedule form says what a task would really do here
  before it's added, and its limit stepper offers only 80–100% where macOS sets the limit.
- VoiceOver: keep-awake menu named with its state; segmented controls in rows named; calibration steps
  read "Step n of 4"; the gauge is "Charge limit gauge"; battery power keeps its sign.
- Design: glyphs for holding and on battery no longer draw a battery level; the no-flow leg is one
  dashed line; the charger leg is neutral; true minus for watts and milliamps; stat icons in a fixed
  column; tiles top-aligned; dashed kept for "not enforced" only (the Mac's draw is solid, the limit
  rule is dashed when not enforced, end-of-list arrows hide, another battery app is a solid warning);
  the simulation footer and the overview's second limit figure are gone.
- Kept on purpose: the "Simulated" chips on every row in the simulator. The designer wanted fewer;
  you asked for simulated features to say "Simulated" rather than "Works".

**Second pass, same night** (after the advisor's check):
- Status words: below macOS's limit and not charging, the chip says "Not charging" in slate, not
  "Charging paused" (nobody paused anything); a weak charger reads "Battery assisting" in slate, not
  an ochre "Discharging"; Plateau's own modes keep their words and colours. "N min until 100%" (and the
  menu bar's time) shows only where the limit in force is 100% or Top up is running. The gauge's line
  is hidden where it only repeats the readout (on battery, battery assisting).
- A path to the reason: feature badges, the "Monitoring only" banner ("See why in Hardware & Safety")
  and the popover footer's helper status open Hardware & Safety (disabled tiles don't yet, and the page
  doesn't scroll to the row). Its legend moved above the list, and
  "docs/SAFETY.md" became an "Open the Safety Guide" button (when Plateau runs from its build folder).
- One name per thing: "Battery Settings…" in the popover and on Charge Control; "Undo Plateau's change";
  "Not possible" (control while asleep) and "Not needed here" (stay awake; both rows removed
  2026-12-23) instead of "No verified way here"; "the simulation" for the mode in the UI
  ("simulation-only mode" and "synthetic" are gone; "Simulated" stays on badges and "pretend" in
  sentences, as the user asked); the banner says macOS's limit "is set to 80%", true even while the
  battery is above it; "Label: value" run-ons are sentences.
- Where things live: the Low Power Mode switch joins its rules in Settings; the simulator is first in
  Settings; Charge Control's "Indicators" section is "MagSafe light", its row "Show the limit"; empty
  History charts say so, and its footer says the simulation's samples are kept in memory only; with no
  reading, the popover shows why ("Battery status unreadable.") instead of "Reading the battery…".
- Engineer E8: after a failed request, the app asks the helper for its status at the next tick (at
  least 5 s apart, so a hung helper can't collect a queue of 2 s requests), not after 30 s. At a 20 s update interval the old wait could pass the helper's 90 s timeout and switch the
  charger back on mid-discharge. The fake helper answers inline, so only the unit test shows the rule;
  the integration test checks the outcome.

**Not done, with reasons:**
- Helper E5 (refreshable probe for floor and sleep), E6 (sleep latch), E14 (an unreadable record's
  mechanism kept forever): root code, low severity, and best changed with you before the reinstall.
  E5 fails safe (it refuses to switch the charger off), E6's window is milliseconds, and E14 can't
  happen on this Mac (its pause keys are all definitely absent).
- Architect 8–13 (splitting AppModel's macOS-limit logic, typed feature names): refactors with no
  change you'd see; the review itself said later.
- Designer 11 (one surface for the popover readout), 13 (Hardware & Safety grouped by state), 14
  (Settings split into pages, drag to reorder): layout redesigns marked "consider"; better judged
  with you on the real screen than from renders.
- UX 12's stall warning on one page: unchanged; the Calibrate confirmation covers the one-click start.

**Results:** 464 tests pass (383 before the night's work), strict concurrency 0 in app and helper,
all night's commits are `git log b533317..HEAD` (34 at the last count), nothing pushed. Deliberate breakages: 38 of 38 caught (29 in the first
pass, after tests were added for the 2 that first survived; 9 in the second). Not broken on purpose:
the schedule hint, notification availability, the Calibrate confirmation, the copy and layout changes. The trial recorder ran all night: helper
PID 94463 throughout, charger key `00` in all 134 rows, no record, macOS limit 80% whenever on the
charger (macOS reports none on battery).

**Hand checks for these** (simulation-only is enough unless marked; none done yet):
1. Notifications → Send a test, with Plateau's dashboard in front: the banner shows.
2. Popover → Calibrate: the "Start calibration?" question; Cancel leaves nothing started.
3. the Simulator page → Charger rating 5 W: the ochre warning after about a minute; then 96 W: it
   goes at once.
4. Schedule page while simulating: the "waits while the simulator is on" note; pick "Set charge limit"
   and check the hint and the stepper's range.
5. VoiceOver (⌘F5) over the popover and a calibration run's steps.
6. Real Mac, no root: Hardware & Safety → Builds shows "Installed helper … different helper code"
   (expected until the reinstall).
7. Real Mac, no root: click a "Needs helper" badge, the banner's "See why in Hardware & Safety" and the
   footer's "No helper": each opens Hardware & Safety. "Open the Safety Guide" opens SAFETY.md.
8. Real Mac: below 80% on the charger, the chip says "Not charging" (slate).

### Daytime 2026-12-20: last UI items, energy list, `make install` (app only; renders and fakes)
Main never touches `Sources/Core`, `Hardware` or `Helper` until the next reinstall, so the app keeps
reporting the installed helper (`b89959e1…`, protocol 2) as matching. Work that must change them goes on
the local branch `helper-next`.
- Tiles, Hardware & Safety, the popover's readout surface, Stay awake's place, Settings pages and drag
  reorder: see REVIEW-2026-12-20.md, "Daytime".
- **Apps using significant energy** (Overview): `/usr/bin/top -l 2 -s 1 -o power` (read-only, no
  privileges; about 2 s per read), at most every 30 s and only while Overview shows. App names and icons
  for regular apps, process names otherwise; `top` itself left out. Approximate: a relative score, not
  watts. One real read checked 2026-12-20 10:5x: 11 rows parsed.
- **`make install` / `make uninstall-app`**: copies `build/Plateau.app` to /Applications through a
  staging copy, checks the signature, refuses while that copy runs; never touches the helper. Tried
  against a scratch folder only. The user approved running it; it runs once, at the end, from main.
- Hand checks for these (first one first):
  1. The popover says "Helper connected" with the protocol-2 helper (not yet confirmed by the user), and
     Hardware & Safety → Builds says the installed helper matches.
  2. Click a greyed-out tile (Discharge): the dashboard opens on Hardware & Safety, scrolled to the
     Discharge row, which is tinted for two seconds. "Plug in first" or "At the limit" tiles do nothing.
  3. Menu Bar → Popover: drag a row onto another; the switches still work beside the drag handle.
     VoiceOver offers Move up and Move down on each row.
  4. Overview's energy list fills within a few seconds; leave Overview and check in Activity Monitor
     that no `top` keeps running.
- **Visual overhaul** (commit `6e8df80`, tag `pre-overhaul` marks the look before it): the readout's
  surface is washed in the state colour, the status chip fills while something is happening, available
  tiles get a filled disc, the gauge's limit is a draggable handle, and each page has a coloured icon in
  the sidebar and its header. Rules in `docs/design-language.md`. Contrast tests cover the new pairs.
  To go back: `git revert 6e8df80` (never a checkout over the tree).
  5. With the charger in, the gauge's highlight drifts left to right; with Reduce Motion on (System
     Settings → Accessibility → Display) it stays still.
  6. Drag the limit handle; it moves in steps and the label follows. Increase Contrast: the handle's
     outline and the chip's white text stay readable.
  7. The selected sidebar row: off-screen renders draw it black (a known render gap); check the live
     window shows the accent colour with the white page icon readable.

### Afternoon and evening 2026-12-20: review rounds 1–3 and their fixes (code only; fakes and renders)
Four independent reviewers (app architect, Swift engineer, Apple designer, UI/UX and accessibility)
read frozen copies of the code three times; round 4 used two (code, UI), round 5 two again, limited to
MAJORs. Every MAJOR they flagged was fixed, with a test that fails
when the fix is undone (mutation checks). Reports: `review-r2/` and `review-r3/` in the session
scratchpad; round 1 is summarised in `docs/REVIEW-2026-12-20.md`.

| Round | MAJORs flagged | What they were | Fixed in |
|---|---|---|---|
| 2 | 3 | the dashboard's mode banner scrolled out of view; the charger counted as off before the helper confirmed it; link-error retries could hold a pause past the helper's watchdog | `86a2990`, `694b2b7`, helper-next `8735185` |
| 3 | 4 | Charge Control's Discharge drawn solid when it can't run; "Not enforced" for one reading after every discharge start; the power-flow diagram drew the charger from the request; with "Keep the limit after quitting" on (removed 2026-12-23), retries asked the helper to hold a pause after the app went | `054ed90`, `a91c59a`, `26eb1c9`, helper-next `dbd5544` |
| 4 | 5 | Top up and Discharge offered during a calibration; a saved Automatic discharge steered where it couldn't run; Energy Mode lagged a Low Power change by up to a minute; an old battery reading stayed on screen as live; "Keep the limit after quitting" could still outlast a running but silent app (not reachable on this Mac; removed 2026-12-23) | `b76d648`, helper-next `2267035`, `2054894` |
| 5 | 5 (UI 2, code 3) | after a dropped battery reading, the menu bar, actions and right-click menu still showed the last mode (an old discharge even came back with the reading); quitting while the simulator was on could keep a pause taken from the pretend battery (not reachable on this Mac); with replies lost, an automatic discharge ended at once but the app kept saying "switched off" for up to a minute | `d3353e5`, `294fcf8`, `a94907f`, `f258b12` |
| 6 | 5 (UI 2, code 3; one found by both) | entering the simulator while the real battery couldn't be read left the simulator marked unreadable; "Asked on" drew the charger off while the reading showed it charging; "stopped" was said while the charger stayed off until the helper's watchdog, and a macOS limit lifted for Top up stayed lifted; on main, "asked back on" described a request that main's status-only retry never sent | `610cc03`, `5154232`, `211a01d` |

Also fixed (minors), app side on main: Discharge and Top up on Charge Control show why they can't run
next to the button; the limit mark dims while the limit isn't holding; an unreadable battery is a solid
warning; no discharge is queued behind the running other app, and no "Plateau keeps asking" under the
other-app warning; a `plateau://limit/N` link names the limit that will really be set; no Stop discharge
for a discharge that can't run. On helper-next: a late Stop past the retry bound is sent once; putting
back a High Power Mode that Plateau set keeps a 5-minute retry after five failures; Energy Mode is read
(`pmset -g custom`, read-only) and shown on Overview ("Energy Mode") and in Settings ("Energy Mode
now"); the Settings rows are titled "Switch Low/High Power Mode automatically".

Round 4 also changed (minors): the answer to a button press is pinned under the banner and a repeat is
announced again; the banner keeps one height on every page; Move up/down are arrow buttons; a scheduled
Low Power task is logged when the helper answers; a limit link names the limit really set and says a
block before asking; the "hasn't confirmed" notice waits 2 s for the reply; **"Keep the limit after
quitting" is now asked for only in the quit request** (a crash no longer keeps the limit: it fails safe).
The switch was removed on 2026-12-23: quitting now always switches the charger back on.

Hand checks for these (simulation is enough unless noted):
  8. Charge Control below the discharge target: Discharge is dashed with "At or below N%" beside it;
     Top up on battery is dashed with "Plug in first".
  9. Press Discharge (simulation): the chip reads "Discharging" at once, with no "hasn't confirmed"
     notice.
  10. Scroll any dashboard page: the Simulation banner stays pinned above it.
  11. Popover with Automatic discharge running: the first tile reads "Stop discharge".
  12. With the other app open (real battery): Discharge is dashed, "the other app is running".
  13. Start a calibration (simulation): Discharge and Top up turn dashed, "Calibrating".
  14. Press a dashed button twice on a scrolled page: the message shows pinned under the banner both times.

Round 5 changed: a dropped reading shows a warning triangle in the menu bar, a solid "Battery status
unreadable" warning pinned under the banner, every action dashed with "Battery unreadable", the Low Power
switch disabled, and stops a running discharge, Top up or calibration with a message. Leaving the
simulator drops its reading; quitting from it keeps nothing paused. A charger asked back on but not yet
confirmed reads "Charger asked back on" (power flow "Asked on"), never "switched off". A long
`plateau://` link is cut to 60 characters in the message. The stale-reading grace covers one and a half
update intervals. **Decided 2026-12-21 (you): keep the fail-safe behaviour.** In a link error an
automatic discharge ends at once and starts again when replies return, so one lost reply can switch
the charger on and off once (SAFETY.md, "One reply from the helper is lost").

Hand checks for round 5 (simulation renders are in place; the real-battery ones can't be forced safely,
so they wait for a natural fault):
  15. Open `plateau://` followed by a few hundred characters: the pinned message is one or two lines,
      ending in "…".
  16. Turn the simulator on, then off: the real battery's reading shows within one update, never the
      pretend one.
  17. (Only if it happens naturally) battery unreadable for 15 s: the menu bar shows a warning
      triangle, the dashboard pins "Battery status unreadable", every button is dashed.

Round 6 changed: entering the simulator clears the real battery's unreadable state (the flask shows,
not the triangle); a reading that shows the battery charging confirms a charger asked back on; a lost
reading sends the helper a reset at once and puts back a macOS limit lifted for Top up or calibration;
"asked back on" appears only after a request asking for it was really sent, and only after 2 s; the
compact label reads "Switching on"; the popover's failed-read warning is the slate triangle, and its
unreadable view shows the message bar. Hand check:
  18. Simulator on, then off, then on again: the flask shows each time it's on, never a triangle.

Round 7 (the last round; you ended the rounds after its fixes, 2026-12-21). UI: 1 MAJOR plus 1 outside
the diff; code: 3 MAJORs. All fixed, each with a test that fails without the fix:
- A resting battery (no current, not charging) after "charger back on" was asked now confirms it, so
  "Asked back on" doesn't linger once the reading shows the charger is back (`17964a7`).
- A charger the helper may still hold off (an "off" sent within the helper's 90 s watchdog plus 15 s)
  is never drawn as on or unplugged, even when its confirmation lapsed (`37a0e30`).
- A macOS limit lifted for Top up or calibration but not yet taken by macOS (it waits for the next
  percent) is still put back when the reading is lost (`6e99adb`; on helper-next the same rule is in
  `MacOSLimitTracker`).
- The reset that hands the charger back when the reading is lost is sent again every few seconds, even
  while the link is in error, until a reply confirms it (`6e99adb`).
- The reviewer's probes re-run on the final main: the charger is drawn off and on at the same moments
  it really switches; "asked back on" never shows without a request sent; probe B1 (reset never lands)
  is 0 s wrong when measured by what is drawn (`49b2cb0` keeps that as a test).
Left as minor, not fixed: the compact "Switching on" label can overflow its power-flow node at the
largest text size; an action message expires after 5 minutes even if the fault it describes continues;
if macOS's limit itself can't be read at all while the battery is unreadable, the lifted limit is put
back only once either reads again.

The bold look (`f479dfe`, merged 2026-12-21): contour lines behind the hero (hidden with Increase
Contrast), a stronger state-coloured wash, a larger percentage with a half-size "%", and action tiles
with a coloured disc. See docs/design-language.md, "The bold pass". Hand check:
  19. Open the popover and the dashboard in light and dark mode, and with Increase Contrast on: text
      reads clearly everywhere, contours vanish with Increase Contrast.

### 5. Let it run for a few days with every switch off (no time from you)
Use the Mac normally, including sleep, lid closed and restarts. Then check the log for errors,
`--record` for none, and that the battery behaved exactly as before. This is the first time the daemon
runs for real: its sleep handling, watchdog and socket have only run against fakes.

### 6. Turn on one switch at a time (root), each with its own supervised test

**6a. `adapterControl`, then a supervised discharge (20–30 min).** Policy file (use your stamp from step 0):
```sh
sudo tee "/Library/Application Support/Plateau/helper-policy.json" >/dev/null <<'JSON'
{ "adapterControl": true,
  "evidence": { "adapterControl": "CHIE verified 2026-12-17 via --verify-adapter: PASS (third run)" },
  "verifiedOn": { "adapterControl": "<stamp from step 0>" } }
JSON
sudo chown root:wheel "/Library/Application Support/Plateau/helper-policy.json"
sudo chmod 644 "/Library/Application Support/Plateau/helper-policy.json"
sudo launchctl kickstart -k system/com.plateau.helper
```
`--policy` must say "Policy loaded." with `adapterControl: true`. Then in Plateau: discharge from 80% to
77%. Expect macOS to show the charger as disconnected (normal here), the battery to drop, and the
charger to come back at 77%. **Stop rule:** **Stop discharge** at any time; if the charger doesn't come
back within 30 s, follow the recovery card.

**Done 2026-12-21 (you, supervised; independent 5 s recorder):** policy with `adapterControl` added
(14:38, exit 0, runs 4, "Policy loaded."; turning it on changed nothing). Discharge now, 80% → 75% (the
target steps in 5s, so 77% isn't selectable). Charger key 00 → 08 at 14:39:45, macOS "unplugged" 6 s
later, "Battery Power; discharging", record "outstanding changes: adapter". Drain ~720–790 mA. 79% 14:49:57,
78% 14:56:16, 77% 15:02:09, 76% 15:07:37, 75% 15:13:21: charger key back to 00 and macOS "AC attached" in
that same 5 s sample. Record "outstanding changes: none"; helper same process, no new log lines; no
Plateau power assertions. macOS resumed charging to its 80% limit within 3 min (5.4 A at 15:16).
Note: the battery's current reading is slow to update (it read 0 for the first minute off the charger,
and the last discharge value for ~2 min after the charger returned), as seen on 2026-12-17.
**Result: PASS.**

**6b. The safeguards, one at a time (25 min).** Start a 3% discharge before each. Keep a second
Terminal window watching the charger key: `while true; do date +%T; /Library/PrivilegedHelperTools/com.plateau.helper --read-keys CHIE; sleep 2; done`
(read-only). Plateau re-sends its state when it reconnects and on wake, so in steps 2–4 **the
discharge resumes by itself** within about 30 s; that's expected. What matters is the moment in
between.
1. Quit Plateau: `CHIE` goes to `00` within about 90 s and stays there (nothing re-sends).
2. Close the lid for a minute and open it: the log shows "before sleep: charger switched back on" and no
   ERROR; after wake the discharge resumes.
3. `sudo launchctl kickstart -k system/com.plateau.helper` (SIGTERM): `CHIE` reads `00` within a few
   seconds, the log shows "rollback (signal 15)", then the discharge resumes once Plateau reconnects.
4. `sudo launchctl kill SIGKILL system/com.plateau.helper` (a crash: no rollback of its own): within
   about 10 s launchd restarts it, its start-up rollback sets `CHIE` to `00`, then the discharge resumes.
After each: press **Stop discharge**; `CHIE` reads `00` and `--record` says none.
**Stop rule:** if `CHIE` doesn't read `00` at the moment described, or stays `08` for more than 2
minutes after **Stop discharge**, follow the recovery card and don't go on.

**Done 2026-12-21 15:18–15:32 (you, supervised; independent 2 s recorder of CHIE, plug, helper and app
processes).** One discharge to 65%, started 15:19:03 (CHIE 08). A force-quit test was added: a normal
quit hands the charger back itself, so only a force-quit exercises the helper's heartbeat watchdog.
| Test | Charger key back to 00 | Helper log |
|---|---|---|
| Quit Plateau | 15:19:23, the same 2 s sample the app exited | "rollback (requested): adapter re-enabled" |
| Force Quit Plateau (~15:21:36) | 15:22:53, ~77 s later (watchdog) | "rollback (app heartbeat lost): adapter re-enabled" |
| Lid closed 1 min (asleep 15:24:26) | 15:24:22, before sleep; stayed 00 through a DarkWake 15:25:05–15:26:06; discharge resumed at full wake 15:29:45 | "before sleep: charger switched back on" |
| `kickstart -k` (SIGTERM) | 15:31:00, same sample the process changed; exit code 0; discharge resumed 15:31:16 | "rollback (signal 15): adapter re-enabled" |
| `kill SIGKILL` | 15:31:35, same sample the restarted process appeared ("Killed: 9", runs 6); discharge resumed 15:31:52 | "rollback (startup): adapter re-enabled" |
| Stop discharge | 15:32:06 | (none: a normal apply) |
After: record "outstanding changes: none", CHIE 00, 0 ERROR or WARNING lines in the log, AC attached at
80%, no Plateau power assertions. **Result: all six PASS.**

**6c. `macOSChargeLimit` (only if step 3 passed), then set 85% from Plateau and back to 80% (10 min).**
Add `"macOSChargeLimit": true` and its `verifiedOn` entry (the stamp step 3 printed) to the policy,
kickstart, then change the limit in Plateau. Expect `--macos-limit` to follow within a minute.

**Done 2026-12-21 15:39–15:43 (you; independent 10 s recorder): PASS.** Policy with `macOSChargeLimit`
added (kickstart, exit 0). From Plateau, at 81% not charging: set 85% (via 90% and 95% and back, stepping):
macOS reported 85% by 15:39:56 and charging started (4254 mA). Set 80% at ~15:41 while charging: macOS
took it at the next percent, 82%, at 15:42:18; charging stopped by 15:43:19. Afterwards: limit 80%, CHIE
00, 0 ERROR/WARNING lines. Two findings, both in the helper (fixed in code after this, needing a reinstall):
- The log showed "set to 85%", "90%", "95%" and nothing after: the repeat limiter held back the later
  "set to 90%" and "set to 85%" as repeats of lines logged under 5 minutes earlier, so the log's last
  value wasn't the real one. The record, macOS and the recorder all had 85%.
- Set back to the original 80%, the record still said "outstanding changes: macoslimit" (original 80,
  last set 80): nothing to put back, but `--record` didn't say "none".

**6d. Top up: the first 100% write (10–20 min).** Start Top up and note what `--macos-limit` shows
(**"100%" or "no limit"**: this settles review item B3 live; Plateau handles both). End Top up: 80%
comes back. **Stop rule:** if 80% doesn't come back, use **Undo Plateau's change** (formerly Put back original) or System Settings.

**6d result (2026-12-21): PASS.** First, the new helper was installed: `90d82dd3…`, source `628dc8c4…`,
with the policy kept. Then `make install`; the app showed "Helper connected". The record still held the
old helper's "macoslimit" entry (original 80, written 80), so each rollback logged "incomplete:
macoslimit" until Top up cleared it. Top up started 16:06; recorder every 5 s:
- `--macos-limit` read **"holding 100%"**, not "no limit" (settles B3 on this Mac). The helper logged
  "set to 100%". Charging started at 80% between 16:06:34 and 16:06:50 at 5.2 A, CHIE `00` throughout.
- 81% 16:09:19, 82% 16:10:36, 83% 16:11:58, 84% 16:13:15. Top up ended at about 16:13:30: the helper
  logged "set to 80%" and the record became "outstanding changes: none".
- macOS took 80% at the next percent, 85%, at 16:14:37; charging stopped at 16:15:33.
- **Then macOS ran the Mac from the battery down to its limit while plugged in:** charger input
  0.2 W, battery −1 to −2.8 A, CHIE `00` (Plateau's switch on, no Plateau discharge). The shown
  percentage lagged the raw charge: 85% still showing at 16:28 while the raw counter read 80.2%. It
  read 84% at 16:29, 80% at 16:43:04, and the current was 0 by 16:44:01, holding at 80% since. This
  confirms SAFETY §1a's reported `chargeSocLimitDrain`. It explains why the battery had come back
  from 82% to 80% after 6c.
- Plateau showed this as "Battery assisting" (meant for a weak charger) and still offered Discharge to
  80%. Fixed app-side, without touching the helper's code (checksum still `90d82dd3…`). The badge now
  says "Coming down to 80%". The readout says "Plugged in, on battery until 80%" in the popover and
  "Plugged in, macOS runs the Mac on battery until its 80% limit" in the dashboard. The popover's
  Discharge shows "macOS is doing it". It needs a readable charger input of 2 W or less, so a weak
  charger stays "Battery assisting". Tests: 685 pass, and three mutations were caught.
- The "not yet tried" note on Top up was removed in `55ccaab`, together with the other-app check.

**Other-app check removed (2026-12-21, `55ccaab`).** The owner has uninstalled the other app and asked for it
to be removed from the README and the app. Removed: `OtherBatteryApps` (Core), the app's scan, warning,
blockers and messages, the helper's `otherController` refusal, `--others`, the verification refusal,
and the installer's check, along with their 9 tests and 2 screenshots. 676 tests pass and strict
concurrency is 0 for both. Nothing now detects another battery app; SAFETY §3 says so. New helper:
SHA-256 `d29db6952c923db826473e175a97187193f231dd2d0402dd7f4e7373cd920144`, source `44274d41…`,
protocol 3 (unchanged, so the installed `90d82dd3…` helper keeps working with the new app until it's
reinstalled). The README was rewritten for newcomers, and release v0.1.0 held the app as a zip.

**In-app helper, stage 1 (2026-12-21, version 0.2.0).** Design:
[docs/superpowers/specs/2026-12-21-in-app-helper-design.md](superpowers/specs/2026-12-21-in-app-helper-design.md);
plan: [docs/superpowers/plans/2026-12-21-in-app-helper.md](superpowers/plans/2026-12-21-in-app-helper.md).
- **Password prompt test (you, 2026-12-21):**
  - `do shell script … with administrator privileges` runs with euid and ruid 0.
  - On success it returns stdout and drops stderr. On a non-zero exit, osascript exits 1, stderr
    names the status (`err\n (3)`), and stdout is lost.
  - Cancel gives `User cancelled. (-128)`.
  - macOS 27 ignores the `with prompt` text and shows "Allow administrator access for a script
    started by …?" with an "Apple could not verify this script" warning.
  - The root shell inherited the user's PATH, with `~/.bun/bin`, `~/.local/bin` and
    `/opt/homebrew/bin` ahead of `/usr/bin`. The app now runs the script under `env -i` with a
    system PATH.
- **Built:**
  - `make app` puts the helper, its launchd file and the scripts in `Contents/Resources/Helper`, and
    compiles the helper's SHA-256 into the app (`build/HelperDigest.swift`).
  - The new `scripts/plateau-admin.sh` (install, remove, start; `--dry-run`; it always ends with
    `plateau-admin-exit: N`) is tested by `scripts/test-admin.sh` in `make test`.
  - `install-helper.sh` takes `--yes` and `--from <dir>`, and clears the quarantine flag.
    `uninstall-helper.sh` exits 3 or 4 when only leftovers or the charger warning stop it.
  - The Hardware & Safety page has a Helper section with Install, Update, Start and Remove buttons,
    disabled during a discharge, Top up or calibration.
- **Helper code unchanged:** SHA-256 `d29db695…0144`, so the installed helper matches the app.
- **Nothing has run as root from the app yet.** Everything above was tested with fakes and
  `--dry-run`.
- **Still to do (you, with your password):** plan Task 7.
  1. Run the exact command the app runs, with `start` (harmless while the helper runs; plan Task 7,
     step 3.0).
  2. Save the policy.
  3. `make install`, then Remove and Install from the app.
  4. Check the installed helper has no quarantine flag.
  5. Put the policy back.
  6. Run the same from a browser-downloaded draft-release zip.
  7. Take a screenshot of macOS's dialog for the README.
- **Stage 2 (checks and switches) comes next,** in its own plan.

**Plateau, by Kiln (2026-12-21, app and docs only).** Plateau is made by Kiln, your plugin brand (kit:
the "Kiln brand kit" artifact; local copy in `~/Documents/Skydive/Kiln-brand-kit`). Plateau keeps its
own icon and in-app colours, because every colour in the app means a state, and Plateau's own `ember`
means heat.
- **In the app:** a right-click menu item "About Plateau" opens the standard About window ("Made by
  Kiln. MIT licence." and a credits line). The Builds section starts with "Plateau 0.2.0 (3), made
  by Kiln." Info.plist has the same copyright line, which Finder's Get Info shows. Bundle IDs stay
  `com.plateau.*`.
- **README:** a banner (`docs/brand/plateau-banner.png`, drawn from `plateau-banner.html`) with the
  kiln mark as a badge, a "Made by Kiln" byline linking to Kiln's site, and a "Made by Kiln" section
  with `docs/brand/kiln-badge.svg` (the white wordmark on a Charcoal tile, so it shows on light and dark
  pages). Of the kit's other logo files only `kiln-mark-white.svg` stays, for the banner's badge (2026-12-23).
- **Still to do (you):**
  - Done 2026-12-23: `docs/brand/plateau-banner.png` is the repository's social preview (uploaded by
    you; GitHub's `openGraphImageUrl` serves the same file).
  - Done 2026-12-23: release v0.2.0 "Plateau 0.2.0, by Kiln" (tag at fee6390, `Plateau-0.2.0.zip`
    SHA-256 `4f572a63…3d21`, built from a clean clone of the tag: 995 tests, admin 32, bundled helper
    `d24383df…` = the one installed here). The notes show the banner from the tag.
  - Decide whose name goes on the licence. LICENSE still names you as the copyright holder, and the
    kit's rule is that your name never appears in the brand. A licence holder has legal
    meaning, so this is yours to choose.
- **2026-12-22:** the About credits no longer repeat "made by Kiln" (the copyright line says it). The
  banner's badge follows the kit's updated mark; the kit's wordmark didn't change.

**First-launch helper offer (2026-12-22, app only; design in
`docs/superpowers/specs/2026-12-22-first-launch-helper-prompt-design.md`).** The first time Plateau
opens on a Mac without the helper, it opens the dashboard with a sheet, "Set up the charge controller".
**Install helper** goes to Hardware & Safety's Helper section and starts the same Install there;
**Not now** closes it. Either answer is saved (`helperPromptAnswered` in Plateau's state) and it's not
offered again; a Mac that already has a helper never sees it, even after removing the helper. It
says honestly that installing changes nothing yet; stage 2 rewords it to a one-step setup that ends
with a working limit. Your Mac has the helper, so you'll only see it in `docs/screenshots/helper-prompt.png`
(to see it live you'd need a Mac, or user account, without the helper).

### 7. Uninstall with a change on record (10 min, root)
During Top up (macOS at 100%), run `sudo scripts/uninstall-helper.sh`. Expect it to put 80% back before
removing anything, and stop without removing anything if that fails. Reinstall afterwards if you keep it.

### 8. Keep awake and a restart (10 min)
Keep awake for 30 minutes: `pmset -g assertions` lists Plateau's assertion; it's gone when Plateau
quits. Restart the Mac: the helper's start-up line appears in its log, `--read-keys CHIE` reads `00`
and macOS's limit is unchanged. (Whether `CHIE` itself survives a restart can't be seen this way: the
helper resets it at start-up by design.)

## Results (actual runs, no hardware)
**Current (2026-12-21, after round 7, the last):** main `49b2cb0`: 548 tests in 106 suites pass;
helper-next (main merged): 677 tests in 132 suites pass; strict concurrency 0 warnings for app and
helper on both; every fix from review rounds 2–7 has a test that fails without it (several were
tightened after a mutation first survived). Main's helper code is unchanged since `46261ce`, the
installed helper. The table below is the earlier
baseline, kept for its history.

All from `make all` at commit `16464bd` (the macOS-limit restore-wait fix; earlier rows' mutation
counts are from `3549210`); nothing here touched root, the hardware or any setting.

| Check | Result |
|---|---|
| Synthetic tests | 329 pass in 45 suites (318 before the restore-wait fix, 11 added) |
| Build | app and helper, 0 warnings |
| Strict concurrency (`-strict-concurrency=complete`) | app and helper, 0 warnings |
| Deliberate breakages (mutation checks) | group A 16/16 caught, group B 10/10, post-merge fixes 4/4; helper hardening 18/18, review fixes 7/9 (the 2 survivors can't be reached by tests: a lock error other than "busy", and a file swapped between the check and the read), final fixes 4/4; restore-wait fix 12/12 (two survived at first; their tests were tightened) |
| Helper build ID | source tree `26cdd09e0b5aba85d0e12e006e439d78c4937c09`, protocol 1 (unchanged: no wire format change) |
| Helper SHA-256 | `a950ed3b821390568852b4a52e4beb584d89ba3a5eae1fa680a8489b2b68ce7e` (two builds from the clean commit, identical) |
| Independent review | a separate reviewer read the hardening diff; its findings were checked against the code. Fixed: all but three. Not fixed, on purpose: an SMC that can't be opened still makes `--reset` exit 1 with no override (nothing can be checked then); sleep that can't be refused (lid, menu) still goes ahead if the charger isn't confirmed on (only idle sleep can be refused); uninstall's evidence line reads only `CHIE` (the key this Mac uses) |
| This Mac's stamp | `Mac16,7 macOS 26C62` (what `verifiedOn` must name) |
| Renders | the 60 in `docs/screenshots/` are from the `9d59e145…` build; not regenerated for `26cdd09e…` (it adds one notice, shown only while a limit waits mid-charge) |
| Helper runs during this work | `build/com.plateau.helper --version` once (read-only, no root), to print the build ID; the final build ID was read from `build/BuildInfo.swift` instead |

Not tested at all: the helper as a real service (launchd, socket, real user check, sleep hook), the
install and uninstall scripts, writing macOS's limit, any discharge, keep awake, and the screens by
hand. Of the hardening, these have never executed (SAFETY §6): the daemon's exit while a check holds
its lock, its SMC retry loop, exit status 3 after an incomplete SIGTERM rollback, the idle-sleep
refusal, the refusal to switch off without sleep notifications, the `root:admin` socket, `--reset`
asking a running service, and both scripts end to end. Visual points to check in step 1: the popover's scrolling edge (in a render the power-flow card
is simply cut off under the footer), whether the popover opens short and then grows, the "Top up" tile
caption wrapping, and faint chart fills in dark mode.

## Deferred, on purpose
- **The larger refactors** (one resolver for "which mechanism holds the limit", splitting AppModel).
  They change no behaviour and are best done after the helper's first live run, so their tests can
  include what the live run teaches.
- **macOS-forced calibration**: no documented way to ask macOS for it.
- The unattended-resume tool stays disabled.
- Built since this list was first written, so no longer deferred: `make install` (to /Applications),
  Open at login (Settings → Startup, through `SMAppService`, off until you switch it on), the menu-bar
  item's right-click menu and the menu-bar choices (Menu Bar page). High Power Mode rules are on the
  `helper-next` branch, behind its own policy switch.

## helper-next (local branch, 2026-12-20): helper fixes, protocol 3, two new switches

This work is on the local branch `helper-next` (worktree `~/Documents/Skydive/Plateau-helper-next`,
branched from main at `7006352`). It is not pushed and not merged. It is code only: tested with fakes,
nothing installed, no root, no hardware or setting written, and neither new command has ever run. The
installed helper is still main's protocol-2 build (`b89959e1…`).

### What's on the branch
Helper and Core fixes. These are active as soon as this helper is installed, with every switch off:
- **Late replies (app side).** While the link is in error (replies timing out, helper not answering),
  the app's 5 s retry is the `apply` it wants, not a bare `status`. A Stop now reaches the helper within
  seconds, and heartbeats keep flowing. Before, the helper's 90 s heartbeat timeout restored the
  charger. If the start of a discharge is never confirmed, the discharge ends within seconds. A discharge
  that was confirmed and then went blind ends from the app side about 90 s after the last reply.
- **E5: the probe can be refreshed.** A charger or charge-inhibit key (since 2026-12-23, the charger key
  only) the helper couldn't read at start is examined again when a write, the floor, sleep or a rollback
  needs it, and what's found is kept.
  Before, adapter writes were refused until a restart.
- **E6: going-to-sleep latch.** From "will sleep" until "has powered on", the helper refuses to switch
  the charger off, with a 300 s timeout in case the powered-on message never comes. An `apply` that
  arrives while latched runs the sleep preparation again. After wake, a discharge can resume up to 30 s
  late, if the app's re-send arrives before the powered-on message: that one is refused, the discharge
  isn't cancelled, and the next re-send is honoured (tested with fakes).
- **E14: guessed record entries.** A record that can't be read is taken as "charger and charging may be
  changed" (since 2026-12-23, the charger only). Those entries are now marked as guesses. Only an
  explicit `--reset` clears a guess, and only when no usable key turns up on a fresh probe; the service
  keeps a guess listed and retries it (the key may read again, and the guess may be true). For a charger
  key unreadable at that moment, `--reset` then exits 4 instead of 1, so uninstalling isn't blocked
  forever.
- **Architect 8.** While connected, the app goes by the helper's probe for the charger, charge inhibit
  and the light (since 2026-12-23 the charger only: the light went on 2026-12-22, the pause key on
  2026-12-23). Where the helper found nothing, the app's own finding stays, so a key the helper
  couldn't read at start is still offered and the helper finds it when the write needs it.
- **Architect 13 and 10.** Mechanism names are an enum, and the record's on-disk spelling is unchanged
  (golden test). macOS's-limit decisions move into Core (`MacOSLimitTracker`), with behaviour unchanged.
- **Protocol 3.** It adds the commands `powerSample` and `setEnergyMode` and the optional fields
  `HelperResponse.powerSample`, `HelperRequest.energyMode` and `energyModeSource`.

Two new switches, both off by default. Each is gated by its own policy flag, which reads as false when
absent (older policy files still load), and needs its `verifiedOn` stamp like the others. While they are
off, `--policy` doesn't list them (they're written only when on):
- **`powerMetrics`, power by component (read-only, root).** The `powerSample` command runs
  `/usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist` with exactly those arguments and
  no others, a 5 s limit and a 512 KB output cap, at most once every 10 s (otherwise it returns the
  cached sample with its age). It parses CPU, GPU and ANE power (mW, plus "combined" if present).
  Missing keys give nil. A failed run clears the cached sample. The app's model can request it every
  10 s while something asks for it (`powerBreakdown.wanted`). Nothing asks yet: there's no view, so
  turning the switch on changes nothing until the UI is merged.
- **`powerMode`, Energy Mode per power source.** The `setEnergyMode` command runs
  `/usr/bin/pmset -b|-c powermode 0|1|2` (0 Automatic, 1 Low Power, 2 High Power), always for one named
  source and with a 1.5 s limit, like Low Power Mode's command. **High Power rules** (`EnergyModeRules`,
  saved as a new optional field; old saved state decodes) set High Power on the charger when it is
  rated at least 60, 90 or 140 W (default 90) and the battery is below a threshold (30 to 45 °C, default
  40 °C; once reached, the battery counts as too warm until it is 2 °C below it). Otherwise they set
  Automatic. They act only on changes (plug-in, another charger, the temperature crossing), never on
  the first reading, and never on battery. While they're on and allowed, they own the charger source:
  the Low Power rules' charger action is dropped (their battery action stays). The rules are off by
  default and have no view yet, so turning the switch on changes nothing until the UI is merged.
  Energy Mode isn't in the rollback record: `--reset` and uninstalling don't change it back (set it in
  System Settings → Battery).

### Not verified (must be checked live before each switch goes on)
(The powermetrics output and a `pmset powermode` write were checked live on 2026-12-21: steps 2 and 3
below. The rest of this list still stands.)
- **The powermetrics plist format.** The key names (`processor.cpu_power`, `gpu_power`, `ane_power`, or
  `*_energy` with `elapsed_ns`, and `gpu.gpu_power`) are guesses from the man page and public
  descriptions. powermetrics needs root, so it has never run here. It's also unknown whether
  `cpu_power,gpu_power` reports ANE power without an `ane_power` sampler. If it doesn't, the fixed
  argument list must change, which means a new build and a new checksum.
- **`pmset powermode`.** It isn't in this Mac's `pmset` manual page (macOS 27.3). `pmset -g custom`
  (read-only) shows `powermode` per source: Battery 0, AC 2. Not known: whether the write works, whether
  2 is accepted on this Mac's charger and battery, and whether `powermode 1` and `lowpowermode 1` are the
  same setting. If they are, the High Power and Low Power rules must not both drive one source (they
  don't: see above).
- **Never executed, only reviewed:** the daemon's handling of "has powered on" (0xE0000300), the
  powermetrics run on the global queue and its hand-back to the daemon queue, and the real
  `pmset powermode` call. Tests inject stand-ins for all three.

### One-time root steps (you run every one; stop at the first surprise)
**The app and the helper must be built from the same code.** This helper is protocol 3. An app built from
main (protocol 2) shows "reinstall the helper" with every write disabled. That's safe, but nothing
works. So either build and run the app from this worktree while trying the branch, or merge first and
build both from the merged commit. Main doesn't change `Sources/Core`, `Hardware` or `Helper`, so the
checksum below should hold after a merge; check it anyway.

1. **Reinstall the helper from this branch.** (Pins updated 2026-12-21 for the log and record fixes after 6c;
   the run below was with `e1313831…`, source `4bd0e3b3…`. A reinstall keeps the policy file.)
   ```sh
   cd ~/Documents/Skydive/Plateau-helper-next
   git status --short                         # must print nothing
   make all
   shasum -a 256 build/com.plateau.helper     # expect 90d82dd3930ba6aae8a44b891bbaac500958d4a31b3e4f362ed9105aefefd2fd
   build/com.plateau.helper --version         # expect helper source 628dc8c40f3098ddba2ade016648c900f2b8bfcf, protocol 3
   sudo scripts/install-helper.sh 90d82dd3930ba6aae8a44b891bbaac500958d4a31b3e4f362ed9105aefefd2fd
   ```
   Then run the same checks as step 4 above: socket `root:admin` 0660; `--policy` "No policy file";
   start-up lines only in the log; `--record` none. Open `build/Plateau.app` **from this worktree**:
   "Helper connected", with no mismatch.
   Then let it run with every switch off, as in step 5. It's the first time the sleep latch runs for
   real: after a lid-close, the log should show "before sleep: charger switched back on" and nothing
   unexpected.
   **Done 2026-12-21 12:49 (you):** main fast-forwarded to helper-next (`242c68d`), clean build
   `e1313831…`, source `4bd0e3b3…`, protocol 3, installed. Checked: launchd running, runs 1; socket
   `root:admin` 0660; installed file's checksum and `--version` match; "No policy file"; no record;
   CHIE 00; macOS limit holding 80%; start-up lines only in the log. App installed in /Applications
   from the same build; opened 12:52, "Helper connected", no mismatch, no power assertions.
   **Sleep check 2026-12-21 (you closed the lid ~13:29, opened 13:39):** helper same process, runs 1;
   charger on; limit 80%; no record. One log line, at 13:35:01 during a maintenance DarkWake: "no
   powered-on message within 300 s of sleep". macOS sent no "powered on" for the DarkWakes and no new
   "will sleep" before the maintenance sleeps, so the helper's latch timed out with the lid still closed.
   Not a gap in practice: the app asks for the charger on from "will sleep" until "did wake", which macOS
   posts only on a full wake, so a request in a DarkWake never asks for it off (that 13:35:01 request
   asked for it on). Test `maintenanceWakesKeepTheChargerOnAfterTheHelpersLatchTimesOut` covers it and
   fails if the app's sleep pause is removed. Expect this line after any long lid-closed sleep. The
   "before sleep: charger switched back on" line can only appear once `adapterControl` is on (step 6a).
2. **Before turning on `powerMetrics`: one supervised powermetrics run.**
   ```sh
   sudo /usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist > ~/plateau-powermetrics.plist
   sudo /Library/PrivilegedHelperTools/com.plateau.helper --power-sample
   ```
   The first command saves the raw sample (your shell writes the file, so you own it). The second runs
   exactly the helper's fixed command and prints what the parser understood. Expect `cpu:`, `gpu:` and
   `ane:` in mW. "NOT UNDERSTOOD", or any "not found", means the parser or the sampler list needs
   changing (a new build and checksum): send me the file. Don't switch it on.
   If both look right: add `"powerMetrics": true` and `"verifiedOn": { …, "powerMetrics": "Mac16,7 macOS 26C62" }`
   (your stamp from `--version`) to the policy, then `sudo launchctl kickstart -k system/com.plateau.helper`.
   `--policy` should say "Policy loaded." and show `"powerMetrics" : true`.
   **Done 2026-12-21 ~14:30 (you):** `--power-sample` printed cpu 512 mW, gpu 940 mW, ane 0 mW,
   combined 1452 mW: parsed, no "NOT UNDERSTOOD". The raw plist wasn't saved (it can carry machine
   details; only needed if parsing fails). Helper log unchanged, same process.
   **Switched on 2026-12-21 14:32 (you):** policy with only `powerMetrics` (root:wheel 644), kickstart;
   exit code 0, runs 2; "Policy loaded." with every other switch false; log "started; Policy loaded.";
   no record; CHIE 00; limit 80%.
3. **Before turning on `powerMode`: one supervised `pmset powermode` write, on the charger.**
   ```sh
   pmset -g custom                       # note each source's powermode and lowpowermode (read-only)
   sudo /usr/bin/pmset -c powermode 1    # Low Power on the charger
   pmset -g custom                       # AC powermode should read 1; note whether lowpowermode changed too
   sudo /usr/bin/pmset -c powermode 2    # back to what it was (2 here on 2026-12-20; use the value you noted)
   pmset -g custom                       # AC powermode back as noted
   ```
   Also look at System Settings → Battery → Energy Mode (on power adapter) after each write. If any
   step errors, or the read-back doesn't follow, stop and set it back in System Settings. If both read
   back: add `"powerMode": true` and its `verifiedOn` stamp, kickstart, and check `--policy`.
   (Whether `lowpowermode` moved with `powermode` decides whether the two rule sets may ever drive the
   same source. Tell me what you saw.)
   **Done 2026-12-21 ~14:33 (you):** before: AC powermode 2, battery 0 (no separate `lowpowermode` key
   on this macOS). `sudo pmset -c powermode 1`: AC read 1, battery stayed 0, System Settings showed Low
   Power on the power adapter. Set back with `-c powermode 2`: AC 2, battery 0 (read back 14:34).
   Helper untouched.
   **Switched on 2026-12-21 14:35 (you):** policy with `powerMetrics` and `powerMode`, kickstart; exit
   code 0, runs 3; "Policy loaded." with every other switch false; no record; CHIE 00; limit 80%;
   Energy Mode unchanged (AC 2, battery 0). The Energy Mode rules stay off until turned on in Settings.

### Results (fakes only)
571 tests in 98 suites pass (20 more runs of the same test binary: all passed). The app and the helper build with 0 warnings, and the strict-concurrency
checks report 0 warnings for both. Each fix was checked by breaking it on purpose, and every breakage
made at least one test fail (two survived at first, and tests were added for them). Two helper builds from the clean tree are identical:
SHA-256 `4ef0cfeb…94b863f`, helper source `fd6cc3cb…`, protocol 3 (that build is superseded: see
the update below).

**Update 2026-12-21, after review round 7 (the last):** 677 tests in 132 suites pass; strict concurrency
0 warnings for app and helper. Round 7 changed `Sources/Core/MacOSLimitTracker.swift` (a lift sent while
charging and not yet taken by macOS is still put back), so the helper changed. Two clean builds are
identical: SHA-256 `e1313831…3245ad58`, helper source `4bd0e3b3…`, protocol 3; the runbook above uses it.

## Stage 2: one-password setup (helper-next, 2026-12-22; code only, fakes and renders; nothing installed)

Design: [docs/superpowers/specs/2026-12-22-one-password-setup-design.md](superpowers/specs/2026-12-22-one-password-setup-design.md).
Plan: [docs/superpowers/plans/2026-12-22-one-password-setup.md](superpowers/plans/2026-12-22-one-password-setup.md).
What it does: the one password at **Install helper** (or **Update helper**) also records consent
(`setup-consent.json`); after that the app asks the helper to run each feature's check by itself, one
at a time, and the helper switches on each feature that passes. Protocol 4. SAFETY.md §2a has the
safety argument; the README's "Turn on charge control" describes it for users.

Built and tested with fakes only: the helper's check runner (sleep, quit and heartbeat stops; the
crash-safe `checkRestore` marker; following macOS's limit back after a check), the no-limit form of
the macOS limit check, the Energy Mode check, the LED sequence, consent in the scripts, removal that
keeps the results (`--forget` deletes them), the app's scheduler, the "Setting up on this Mac" rows,
the popover banner, notifications and the popup's new wording.

Not verified on hardware: every check run inside the daemon (rather than by hand), the no-limit form
(refused by the helper until Task 15 approves it), `pmset powermode` writes.

### Live steps (each waits for your approval; you run every root step)

1. **Task 15, supervised no-limit run.** Switch macOS's limit off in System Settings → Battery, charge
   above 85% while plugged in, then from a root-owned copy (SAFETY §4):
   `sudo /var/tmp/plateau-verify-N/com.plateau.helper --verify-macos-limit --i-understand`, with a
   read-only recorder logging `pmset -g battlimit` and the battery current every 10 s. PASS → set
   `SetupFeature.noLimitFormApproved = true` and record the run in SAFETY.md; anything else → leave it
   false and report.
   Since `1c1da77` (2026-12-23) this build's `--verify-*` also sees the installed older helper (its
   lock under the old name, `helper-running.lock` beside the record, as in every build before
   `c9da2e4`) and refuses to run beside it, as SAFETY §4b asks. Stop it first with
   `sudo launchctl bootout system/com.plateau.helper` (it rolls back as it stops) and start it again
   afterwards with `sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist`.
2. **Task 16, live run.** Quit Plateau, `make install`, open it: **Update helper** (one password).
   Expect the consent file, the kept policy and protocol 6 (was 5 before 2026-12-22's `5506309`).
   Energy Mode stays off until its version 2 check passes, which the app asks for by itself ("Audit
   fixes" at the end). Watch the app check `powerMetrics`,
   `powerMode`, `adapterControl` and `macOSChargeLimit` and switch each on; stop one midway (restored,
   recorded as stopped); switch one off and back on; remove the helper and install it again (features
   back without a check). Record the results here.

Recovery card: as before (`--record`, `--reset`, Remove helper); a check's change is in the record
while it runs, so `--reset` undoes it too.

### The MagSafe light is gone (2026-12-22, protocol 5)

Its check failed on this Mac (wrote `04`, read back `03`), and older Macs aren't a target, so the
feature was removed everywhere: the setup row and its sheet, the Charge Control toggle, the Hardware
& Safety row, `ACLC` in the write whitelist, `--verify-led`, and `magsafeLED` in the install script's
consent list. Protocol 5, because `AppliedState.led` and `confirmLED` went: an app and helper of
different versions get the usual "reinstall the helper" handling. Files from before still load
(`LightRemovalTests`): a consent or policy naming `magsafeLED` (the key is ignored), a rollback record
with `led` or `ledOriginal` (dropped as it loads, never outstanding, the light never written), saved
settings with `magsafeIndicatesLimit`, and a leftover `checks/magsafeLED.json` (not read). Updating the
helper is enough; nothing needs deleting by hand.

### Audit fixes (2026-12-22 and 23, protocol 6; code only, fakes and renders; nothing installed)

Commits `acb0396` to `2102f94` on `helper-next`: the fixes from the code, security, architecture and UX
audits of 2026-12-22, and from the review of those fixes. SAFETY.md says what each one does. What
matters for the live steps above:

- **Protocol 6.** Low Power Mode is Energy Mode's Low Power (`pmset powermode 1`), behind the
  `powerMode` switch. The `setLowPowerMode` command and the `lowPowerMode` policy switch are gone; a
  policy that still names `lowPowerMode` loads, with that key ignored. The installed helper, from
  before protocol 6, and this app show the usual "reinstall the helper" until Task 16.
- **The policy file alone decides.** Each switch needs this Mac's stamp (`verifiedOn`) and, for the
  four checked features, its check's current version (`checkVersions`; a missing entry counts as 1).
  Energy Mode's check is now version 2 (it always tries Low Power), so **after the update Energy Mode
  is off until that check passes again**. The app asks for it by itself once the helper is connected;
  every switch whose check is still at version 1 keeps working.
- **Locks** live in `locks/`, a folder only root can enter. The installer removes the old
  `helper-state.json.lock` and `helper-running.lock`. Until then this build's `--verify-*` and
  `--reset` treat an older helper holding the old name as running, and never create the old files
  (Task 15 above).
- **Minimum macOS 26.4** (`MIN_MACOS` in the Makefile, stamped into the bundle).
- Also: the helper's log is trimmed in place past 2 MB to its newest 0.5 MB, by one writer; a reply
  gives up 2 s after it starts, however slowly the caller reads; a failed check whose switch-off can't
  be saved stays off while the helper runs. Heat protection on the charger switch starts at 25% or
  more, pauses for 5 minutes, then charges for at least 5, and ends a pause at 23%; automatic
  discharge waits for it. Quitting puts back a Top up's lift of macOS's limit, from the simulator too.
  No check is offered while that limit is lifted, and a check cut short by quitting runs again. Low
  Power rule changes are retried like the High Power rules'; the High Power rules put back only
  Plateau's own High; the simulator can't change the real Energy Mode. Links that keep the Mac awake
  until turned off, or stop a calibration, ask first, with Cancel as the default.
- **Rulings:** switching Energy Mode off doesn't put back Plateau's own High or Low
  Power (SAFETY §2a, §3); the helper doesn't check the caller's code signature (SAFETY §2.4, accepted:
  ad hoc signing, a new code hash every build); the admin scripts' trust model is written down instead
  of building the planned root-step change (SAFETY §5a: a program running as you could replace the
  whole ad hoc signed app).
- Results at `2102f94`: 955 tests in 152 suites pass, admin script 32 cases.

### The pause key is gone (2026-12-23, protocol 6; code only, fakes; nothing installed)

Commits `58bd137` to `2869e59` on `helper-next`. This Mac has no key to pause charging (`CHTE`, `CH0B`
and `CH0C` absent; `CH0I` unused), so the pause path could never run here. It went, with every feature
that needed it:

- **Helper:** `CHIE` is the only key probed for control and the only one writable. A request's state
  is the charger switch alone (no `allowCharging` or `holdOnDisconnect`), and the watchdog always goes
  back to the defaults. A policy's `chargeInhibit` is read and ignored. A rollback record that lists
  `inhibit` loads without it (`Mechanism.retired`), and an unreadable record assumes only the charger.
  Protocol 6, released as 0.2.0 later that day.
- **App:** Sailing, Stop charging when sleeping, Keep the limit after quitting, Stay awake until the
  limit and the "Control while asleep" row are gone. Quitting always sends a reset: the charger comes
  back on, and macOS's own limit keeps holding. Heat protection ran on the charger switch
  (it moved to macOS's limit later that day: next section). The
  simulator pretends to be this Mac: the charger switch and macOS's limit, no pause key.
- **Older files still load** (`PauseKeyRemovalTests`): saved settings and state with the removed
  switches, a policy naming `chargeInhibit`, and a record listing `inhibit` (beside `adapter`, the
  charger is still restored). The next save drops what was removed.
- SAFETY.md, the design notes and the hands-on check follow. README.md still names Sailing; it's
  updated separately.
- Results at `2869e59`: 945 tests in 151 suites pass, admin script 32 cases.

### Pause charging, and heat protection on macOS's limit (2026-12-23; code only, fakes; nothing installed)

After 75% and 77% held on this Mac, the limit became the pause (SAFETY §1, "Pausing charging").

- **Rules** (`ChargeController`): one temporary limit serves Top up, calibration, a pause and heat
  protection. `macOSLimitLiftedFrom` is the user's limit to put back, `macOSLimitLiftedTo` the temporary
  one (nil means 100). `pausedAt` and `heatHoldAt` are fixed when they start.
- **Helper:** every reply says what macOS's preferences hold (`HelperResponse.macOSLimitPrefs`), and a
  temporary change names the value it replaces (`HelperRequest.macOSLimitOnlyOver`). Protocol 7:
  0.2.0's helper (6) neither reports nor checks, so Plateau asks for the helper update first.
- **One decision step:** `ChargeController.reconcileMacOSLimit` (`MacOSLimitLift.swift`) compares the record
  with those preferences and takes one step. `AppModel+MacOSLimit.swift` sends it. A request's outcome only
  decides messages and when to try again. The first version judged by outcomes; its review found lost and
  late answers that left the pause's limit in place or saved the wrong limit as the user's.
- **App:** `AppModel+Pause.swift`; the row under the popover's tiles, Charge Control, the right-click menu,
  the schedule action, `plateau://pause` and `plateau://resume`. `pause` used to set the limit to the
  current charge, and saved schedules that did so now pause.
- **Also fixed (in 0.2.0 too):** choosing the old limit again before macOS had switched to the new one was
  ignored, because it was compared with the limit still in force.
- **What a second review broke** (`PauseTroubleTests`): the battery unreadable during a pause, the simulator
  switched on during one, a clock change, sleep during a Top up that heat paused, quitting during a setup
  check, a limit chosen in Plateau just after one in System Settings. Each has a test that failed first.
- **Tidied:** `AppModel.swift` split (`+Links`, `+Schedule`, `+QuickActions`, `+Persistence`); tests filed by
  subject, with one `FakeMac.launch` and the fakes in files of their own. Left for later: the Low Power and
  High Power rules' two hand-written retry machines in `AppModel+EnergyMode.swift` could share one type.

- **What the last reviews found** (2026-12-24; a code review, a security and usability review, and one more of
  their fixes): five rarer ways to a wrong limit, a request that crashed the helper in Apple's JSON decoder, three
  different instructions for updating from 0.2.0, `plateau://stop` switching a setting off unasked. A crash
  between saving the helper's record and writing the limit no longer makes a pause's level the one to go back
  to (`HelperState.macOSLimitReplaced`).
- **The helper's record** (`InterruptedWriteTests`): a helper that dies in the middle of a change, or of a setup
  check while Plateau holds a limit, still knows whose limit is whose. A reviewer's model tried every order of
  changes, failures and crashes it covers (`review-0.3.0-helper-record.md` in the review outputs).
- **Known and left:** `--reset` or uninstalling while macOS charges to full during a pause (Charge to Full Now)
  forgets your limit, so the pause's level could stay if macOS goes back to it. macOS didn't within 80 minutes of
  a full charge (SAFETY §1a). A write that reads back wrong and can't be undone either isn't put right by `--reset`. A limit chosen in System Settings and then another in Plateau within about 5 s, with
  Plateau crashing before the helper's next reply: the one from System Settings stays. The helper dying just
  before it writes a lasting limit over a newer System Settings choice: `--reset` goes back to the older one.
- Results for 0.3.0: 1,161 tests in 153 suites pass, 12,000 random sequences, admin script 32 cases, no warnings.

**To try live, each with your approval:** pause while charging (one point above the charge), resume with less
than 5 points to the limit, a pause through a lid-closed sleep, quit during a pause, force quit and reopen,
another limit in System Settings during a pause,
and heat protection with its threshold set just under the battery's temperature.

### What's installed on this Mac now (read 2026-12-24)

0.3.0 (build 4), app and helper (protocol 7), updated from the app.

**Live checks done:** the limit set to 70% from Plateau: macOS ran the battery down from 80% and held 70%
(SAFETY §1a). Pause while charging, Resume 2 points under the limit, Quit during a pause, and
force quit then reopen, another limit in System Settings during a pause, and about 12 minutes of sleep during a pause
(Apple menu, not the lid): all worked (SAFETY §1a). Charge to Full Now during a pause: the pause ended, and macOS left its
limit off afterwards; the app's words say so (`limitSwitchedOff`). The other
checks listed above are still to do.

## Core and AppCore (2026-12-23)

`Sources/Core` now holds only what the helper is compiled from as well as the app: the protocol, the
client and socket, the write policy, setup checks, the probe types (`HardwareProbe.swift`), Energy Mode
types, the battery snapshot and the machine stamp. The app's own logic and words (the feature matrix,
the charge controller, heat protection, the scheduler, the simulator, notifications, palette, spoken
text and the rest) moved to `Sources/AppCore`, which the app and tests compile and the helper never
does. So `helperSource` covers exactly the helper's code: an edit in AppCore leaves it unchanged
(checked), and the app no longer asks for a helper update after a wording change. The Makefile's
`APPCORE` adds it to the app and test builds.

## 0.3.1 and the review rounds before it (2026-12-25 and 26)

Fresh reviewers, each with one speciality, look at the app; every finding is checked, gets a failing test first
where it can, and is fixed. Only faults and savings count, no new features.

- **Round 1:** interface, charging logic, helper security, a first-time user, performance, schedule and saved data.
- **Round 2:** changes since 0.3.0, fit with macOS, accessibility, simpler code, long random runs of the whole app, and
  the documents against the code.
- **Round 3:** battery numbers and charts, run-time faults (hangs, leaks, threads), building and installing, the power
  features over long days, and a last reader for everything changed since 0.3.0, who found three wrong sentences and
  no charging fault.
- **What mattered most:** calibration lifts macOS's limit only in its two charge steps (a lid closed in a discharge
  step charged to 100% before); a pretend heat pause ends with the simulator; your limit survives a helper that is
  away at quit, at sleep or on entering the simulator; History opens on a battery above 103% of its design capacity.
- **The helper changed** (`0da7fcf`, and small fixes on 2026-12-26), so Plateau asks for one helper update after 0.3.0.
  The protocol is still 7: until then the 0.3.0 helper goes on working. App and helper were installed on this Mac on
  2026-12-26, checked read-only, with a 75% limit holding.
- **0.3.1 (build 5)** is these fixes. The owner chose to release first and do the live checks below afterwards.
- After round 3: 1,279 tests in 176 suites and 66 script cases pass.
- **To try live, each with the owner's approval:**
  - Top up right after starting a discharge, and a Top up unplugged while the Mac sleeps.
  - Pausing again within half a minute of Resume: macOS may not have taken the new limit yet, and the pause could end.
  - Whether the Mac goes to sleep by itself during a discharge started by hand, and a discharge with the lid closed.
  - Opening a second copy; `plateau://topup` with Plateau closed; opening Plateau again with its menu bar item hidden.
  - Quit with the first-launch window open; the helper switched off in Login Items and started again.
  - Processor use with the dashboard covered, closed and opened again.
  - One pass with VoiceOver, and one with Increase Contrast.
  - The first real calibration, watched: macOS's limit changes four times.
  - Open at login on and off on an account that never had it; Start helper with one that doesn't answer.
  - Whether "Off on the charger" for Low Power undoes a High Power chosen by hand on plugging in.

## 0.3.2: macOS 27.3.1, the update notice and a limit that works at once (2026-12-28)

- **0.3.2 (build 6)** is the changes below. The helper changed, so Plateau asks for one helper update after 0.3.1; the
  protocol is still 7, so until then the 0.3.1 helper goes on working.

- **What happened.** This Mac was updated to macOS 27.3.1 (26C91). Plateau's switches went off until checked again,
  as designed; power readings, Energy Mode and the charger switch passed the same morning. The limit check couldn't
  run: macOS's limit went off at 10:40:26 (the log doesn't say what did it), and the no-limit form isn't approved.
  The battery charged to 99%, and the popover never mentioned an update.
- **The notice.** `AppModel+MacOSUpdate.swift`: while a check that passed
  on another build of the same Mac hasn't passed on this one, "macOS was updated" is pinned at the top of the
  popover and the dashboard. It asks for the Charge Limit step when macOS's limit is off, ticks off what the check
  needs before it starts, and says how long it takes. The running check's banner has the usual time and the
  minutes so far, and is on the dashboard too.
- **The limit check failed on a busy Mac (helper change).** On its
  first run here the check raised 80% to 90% and saw charging, then took -357 mA for "charging stopped". The Mac was
  using more power than the charger gives. macOS put 80% back late and the check was recorded as failed. The check
  now also reads the charger's input power, so the battery helping out under load no longer counts as stopped, and a
  check that only ran out of time runs again by itself. Details in SAFETY.md, 4b.
  **Re-run and passed on this Mac, 2026-12-28 19:43**; the Mac wasn't busy this time, so that part is only tested with fakes.
- **The limit no longer waits for its check (helper change).** The owner's decision, after a morning
  without a slider: after an install or a macOS update macOS's Charge Limit works at once, *on trial*, and the helper
  confirms it from ordinary use (`Sources/Helper/LimitTrialWatch.swift`, `WritePolicy.trial`, `AppModel+LimitTrial.swift`;
  rules in SAFETY.md, 2b). 15 days, then the full check runs by itself. **Check now** is on the dashboard. The charger
  switch keeps its check. This Mac was never on trial: its check had failed on 26C91, and **Check again** passed at 19:43.
  Not seen live yet: that takes a new install or the next macOS update.
- **`make test` leaves nothing behind.** The tests' files go in one folder, deleted however the run ends
  (`Sources/Tests/TestTemp.swift`). Setting `TMPDIR` alone doesn't do it: Foundation ignores it.
- **Left to do:** the no-limit form (`SetupFeature.noLimitFormApproved`) still needs a supervised run. It matters less
  now: with the limit on trial, one can be set from Plateau while macOS's is off, and the check then has a limit to raise.

## 0.3.3: Low Power Mode on a MacBook Air (pull request #6, 2026-12-30)

- **0.3.3 (build 7)** is the changes below. The protocol is still 7, so the 0.3.2 helper goes on working until it's updated.
- **From a contributor (00kaku).** A MacBook Air (Mac16,13, macOS 26.6.2) lists `lowpowermode` but no `powermode`, so
  its Energy Mode check failed. Plateau now reads and sets `lowpowermode` there, and High Power is refused and shown
  as not available. The contributor ran the check on the Air: it passed. The build also works with Swift 6.3.
- **Added in review:** the helper sends nothing when it can't read which setting the Mac has (it guessed `powermode`),
  a failed reading no longer brings High Power back in the app, and the setup words leave High Power out on such a Mac.
- **After updating:** the helper changed, so Plateau asks for one update. On an Air whose Energy Mode check has
  already failed, it doesn't run again by itself: click **Check again** after the update.
- **Passed on a Mac with `powermode`** (this one, macOS 27.3.1, 26C91), 2026-12-30 11:18, with the new helper: Low Power
  set and read back on the charger and on the battery, then both back to Automatic.
- **Still to try live:** the Energy Mode check on the Air again, with the helper as changed in review. The owner chose to
  release first, so the contributor can download the app instead of building it.
