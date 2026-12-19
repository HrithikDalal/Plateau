# Plateau

A local macOS menu-bar app for battery care: charge limit, sailing, discharge, heat protection,
calibration, scheduling and monitoring, with a dashboard window. It's an original app in the same
category as the other app, with its own name, design and code. Everything runs on your Mac; there's no
network access.

**Read [docs/SAFETY.md](docs/SAFETY.md) before installing the helper.** Hardware writes are off by
default and need per-Mac verification.

## Bottom line on this Mac (Mac16,7, macOS 27.3)

- **Works today, no helper:** monitoring, health, temperature, history, the dashboard and popover,
  schedules, and showing macOS's own 80% Charge Limit (which holds the limit, also with Plateau quit).
- **Works after your approval** (helper installed, then a policy switch per mechanism, each after its
  supervised check): discharge and automatic discharge (`CHIE`, check passed), setting macOS's limit
  from Plateau (80–100%), Top up and calibration (check not yet run), Low Power Mode rules.
- **Not possible here:** sailing, heat protection, stop-charging-on-sleep and limits below 80%. They
  need a way to pause charging below macOS's limit, and this Mac has no verified one.

## Status on the development Mac (macOS 27.3, Apple silicon)

| Feature | Status | Why |
|---|---|---|
| Battery monitoring, health, cycles, gauge % | ✅ Works | IOKit, no privileges |
| Battery temperature | ✅ Works | Read-only SMC sensors TB0T/TB1T/TB2T |
| Power flow | ≈ Approximate | Battery power = V × I; system draw from SMC PSTR; no per-component breakdown |
| History charts (level, temperature, power, capacity) | ✅ Works | One sample a minute, 7 days |
| Schedule (7 actions, 7 repeat rules, templates, catch-up, log) | ✅ Works | While the app runs and the Mac is awake |
| Charge limit | ✅ Held by macOS (read) · ⏸ setting it off until checked | On macOS 27 there's no SMC key to pause charging; macOS's own Charge Limit does it (80% to 100%). Plateau reads it (`pmset -g battlimit`), shows it, and plans discharge and the gauge around it. The helper can also **set** it (80–100%) the way the open-source `batt` does, but that stays off until `--verify-macos-limit` passes and you enable `macOSChargeLimit` (SAFETY §1a, §4b). Most likely it was the other app that put this Mac's 80% there. |
| Top up, calibration's charge steps | ⏸ With `macOSChargeLimit` | Plateau lifts macOS's limit to 100% for the run and puts it back afterwards (also after a relaunch). Off until setting the limit is allowed. |
| Keep the limit after quitting | ✅ Held by macOS | macOS's own limit keeps working when Plateau quits. |
| Sailing, heat protection, stop-on-sleep | ❌ No verified way here | These need a pause below the limit, which nothing verified provides. macOS resumes charging a few percent below its limit on its own (reported, not checked here). |
| Discharge, automatic discharge, calibration | ⏸ Off until checked | `CHIE` was switched off and on in three supervised runs (SAFETY §1). The third **passed** by the test's own rules: charger input fell to about 0.2 W and the battery drained with the charger off, and both recovered after the restore. It stays off until you approve adding `adapterControl` to the helper policy. While Plateau holds the charger off, macOS reports it as unplugged; Plateau handles that (SAFETY §3). |
| MagSafe light | ⏸ Off until checked | `ACLC` reads 0x02, outside the community value table |
| Low Power Mode toggle and rules | ⏸ Off by policy | Current state is shown read-only. Automatic rules (on the charger, on battery, at low battery) are built and work in the simulator; the real switch needs the helper and its policy. |
| Keep awake (Sleep Control) | ≈ Built, not tried live | 30 min, 1 h, 3 h or until turned off, through a public power assertion; released when Plateau quits. Pretend in simulation-only mode. |
| Shortcuts | ≈ Approximate | `plateau://` URLs via Shortcuts' Open URL; App Intents need full Xcode |
| Apps using significant energy, per-component power | ✗ Not implemented | No public API |
| Control while asleep or off | ✗ Impossible on Apple silicon | |

**Not built (yet), from the other app's feature list** (build plan and a hands-on simulation checklist in [docs/hands-on-check.md](docs/hands-on-check.md)):
several menu-bar items, spacing and right-click actions (what the one item shows is now a setting);
editing the popover from inside it (Settings → Menu bar popover does this, with presets and a chart); High Power Mode rules (`pmset` documents no power-mode option on this Mac); handling of macOS-forced
calibration; launch at login. Calibration is refused while macOS's Charge Limit holds and Plateau may not lift it, because its charge to 100% would stop at the limit. Two logged-in users are handled by the helper: one user's Plateau is in control at a time (SAFETY §3).

**What changed and what's left to test** after the latest work sessions: [docs/HANDOFF-2026-12-17.md](docs/HANDOFF-2026-12-17.md), then [docs/HANDOFF-NEXT.md](docs/HANDOFF-NEXT.md).

**Health figure:** "Maximum capacity" is `AppleRawMaxCapacity ÷ DesignCapacity`. It can differ from the
percentage System Settings shows, which applies Apple's own rounding and conditioning.

On a Mac whose firmware *does* expose `CHTE` or `CH0B`/`CH0C`, the limit features become available
after verification and a policy entry. The logic is fully implemented and tested in simulation.

## Build and run (no Xcode needed)

SwiftPM is broken in this machine's Command Line Tools (manifest link error), so a Makefile drives
`swiftc` directly.

```sh
make test       # all tests on synthetic data and a fake SMC: rules, scheduler, policy, simulated scenarios,
                #   helper fail-safes, the charger-off test's faults and interruptions, and the app ↔ helper
                #   wiring over a real socket in a temp folder. None touch the installed helper or hardware.
make app        # build/Plateau.app (ad-hoc signed)
open build/Plateau.app --args --simulation-only   # synthetic battery; never touches IOKit/SMC/helper
open build/Plateau.app                            # real battery, read-only unless the helper + policy allow writes
build/Plateau.app/Contents/MacOS/Plateau --render-snapshots /tmp/plateau-shots   # PNGs of every screen, synthetic data
make helper     # build/com.plateau.helper (not installed)
build/com.plateau.helper --probe                  # read-only key probe of your Mac
build/com.plateau.helper --record                 # read-only: what Plateau has changed and not undone
build/com.plateau.helper --version                # the helper code it was built from
```

The build compiles two IDs from git hashes of the sources. The helper's covers only the code it is
built from (`Sources/Core`, `Hardware` and `Helper`): `--version` prints it, and the app's Hardware &
Safety page compares it with the app's own copy of that code, so a change to the app's screens alone
doesn't read as "a different helper", and doesn't change the helper's checksum. The app's covers all of
`Sources/`. Neither changes when only docs are committed. Version control is a local
git repository; nothing is pushed anywhere.

The helper is installed only by `sudo scripts/install-helper.sh <checksum of your build>` and removed by
`sudo scripts/uninstall-helper.sh` (see SAFETY §5).

## Layout

```
Sources/Core      pure logic: ChargeController (limit/sailing/discharge/top-up/sleep/LED), HeatProtection,
                  CalibrationRun, Scheduler, BatteryHistory, SimulatedBattery, WritePolicy, FeatureMatrix, IPC types
Sources/Hardware  IOKit battery reader (whitelisted numeric fields), SMC client, key probe and write values
Sources/Helper    root daemon, policy and rollback controller, supervised verification commands
Sources/App       SwiftUI menu-bar popover, dashboard (7 pages), helper client, snapshot renderer
Sources/Tests     Swift Testing suites (run as a plain executable)
scripts/          launchd plist, install and uninstall scripts (review before running)
docs/             SAFETY.md, design.md, design-language.md, screenshots/ (rendered with --render-snapshots)
```

## Design

Plateau has its own look, not a copy of the other app's. The rules (one bold gauge, solid means real and dashed means
not happening, colour always means a state, one type scale, one button style) are in
[docs/design-language.md](docs/design-language.md).

## URL actions (for Shortcuts)

`plateau://limit/80`, `plateau://discharge/50`, `plateau://topup`, `plateau://calibrate`,
`plateau://pause`, `plateau://stop`, `plateau://lowpower/1`, `plateau://awake/60`

Any app or web page can open these, so the ones that change charging (limit, discharge, top up,
calibrate, pause, Low Power Mode) show an Allow/Cancel alert first. `stop` and `awake` run directly.
