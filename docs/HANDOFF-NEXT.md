# Plateau handoff: night of 2026-12-17

Rules held all night: no root, no install, no system-setting change, no hardware or preference write,
no live test. `adapterControl` and every other policy switch are still off. The other app was left off.
Your Mac password was not asked for or used; every root step below is one you type yourself.

## The main finding: how the other app holds 80% on this Mac
- **macOS holds the limit, not an SMC key.** `pmset -g battlimit` (read-only) lists a limit of 80%,
  reason `manualChargeLimit`, owned by Apple's `PowerUIAgent`; the SMC key `CHLT` reads `50 05 05`
  (0x50 = 80). This is macOS's own Charge Limit (macOS 26.4+, 80–100% in System Settings → Battery).
- **Who set it isn't recorded.** Public sources say the other app 1.39+ ("completely rebuilt charge control
  with macOS 27 support") and the open-source `batt` both use this macOS limit, so the other app most likely
  set it. `batt`'s source shows how: as root, write `MCLFeatureState = 1` and `mclLimitValue = <percent>`
  to root's `com.apple.smartcharging.topoffprotection` preferences, then post
  `com.apple.smartcharging.defaultschanged`. Details and links: SAFETY §1a.
- **No other-app binaries were inspected.** Public web pages and read-only checks on this Mac only.

## What was built tonight
1. **Plateau reads macOS's limit** (read-only, about once a minute, off the main thread, keeping the
   last good reading through a failed read for 5 minutes).
   - Charge limit shows **"Held by macOS"**; popover "80% · set by macOS" with **Change** (opens
     Battery settings); Overview "macOS limit 80%".
   - Discharge, automatic discharge, the gauge and charts use macOS's number. Plateau's own saved
     limit is kept but not used while macOS holds one.
   - No false "can't pause charging" notice at the limit; a pause *below* it (sailing) is explained.
   - **Calibration is refused** while macOS's limit holds (its charge to 100% would stop at 80%).
2. **The helper can set macOS's limit** (code only, never run): policy switch `macOSChargeLimit`,
   off by default; 80–100% only; original values recorded on disk before the first write; every write
   read back; an unconfirmed write put back at once. The app's limit controls turn live (80–100%) when
   it's allowed, with **Put back original**.
3. **`--verify-macos-limit`**: a supervised check for you, usually about 3 minutes (SAFETY §4b). It
   raises the limit 80% → 90%, waits for macOS to report it **and for the battery to start charging**,
   restores the original exactly, and waits for macOS to report it and the charging to stop. A
   reported limit without the charging response is INCONCLUSIVE. Charger stays on.
4. **Top Up and calibration via macOS's limit** (behind the same switch): Plateau lifts the limit to
   100% while either runs and puts the previous value back afterwards, also after a relaunch. A failed
   lift stops the run and says so; a failed put-back retries every 30 s. (A breakage check found that
   retrying straight away looped as fast as the helper could refuse; fixed.) **The put-back first
   re-reads macOS and puts the old value back only if macOS still shows the 100% Plateau set**: a limit
   you changed in System Settings meanwhile stays, with a message. While a put-back can't be sent
   (helper gone), the app shows macOS's real limit and a notice saying what it's waiting for.
   Top Up and calibration say "not yet tried on this Mac": the check writes 90%, never 100%.
   "Keep the limit after quitting" now shows **Held by macOS**: macOS's limit outlives Plateau.
5. **Read-only diagnostics** (no root): `--macos-limit`, `--read-keys KEY…`.
6. **Docs**: SAFETY §1, §1a (research), §2, §3, §4b, §5, §6; README; checklist step 23.

## Decisions for your review
1. **macOS's limit is a lasting setting, not a temporary override.** Helper start-up, the watchdog,
   sleep, quitting the app and switching to the simulator leave it alone. Only `--reset`
   (uninstalling runs it) or **Put back original** restores it. Reason: a leftover higher limit is
   harmless, while undoing it at every reboot would defeat the feature.
2. **Separate policy switch** (`macOSChargeLimit`), not `chargeInhibit`: different mechanism,
   different evidence. Older policy files still load, with it off.
3. **80–100% only.** Below 80% reportedly registers via the preferences, but it's unverified and
   outside what macOS offers, so it's refused (schedule actions below 80% set 80%).
4. **Sailing and heat protection stay unavailable.** macOS's limit gives no way to pause charging
   below it. (Top Up works by lifting the limit, item 9.) macOS reportedly resumes about 5% below its limit on its own (not checked here).
5. **A corrupt rollback record never writes these preferences**; an untrusted one is cleared without
   writing its values (same rule as the LED).
6. **Calibration is refused, not attempted,** while macOS holds a limit that Plateau may not lift.
   With `macOSChargeLimit` on, it lifts the limit for the run instead.
7. **A newer choice wins.** If the limit was changed elsewhere after Plateau set it (System Settings,
   the other app), `--reset`, uninstalling and Put back original leave it alone and clear Plateau's record.
8. **The check refuses rather than guesses.** `--verify-macos-limit` writes nothing unless root's two
   preference values hold exactly the limit `battlimit` reports. If they don't, the printed values are
   still the answer to "where does this Mac keep its limit".
9. **Top Up and calibration lift macOS's limit only while Plateau runs.** Quit Plateau mid-Top Up
   and macOS stays at 100% until Plateau is reopened (it then puts the limit back), `--reset`, or
   System Settings. Leaving 100% is harmless; nothing runs in the background to undo it.
10. **The check needs the battery at 80–85%, on the charger and not charging.** Otherwise a charging
    response couldn't be expected to start and then stop, so it refuses rather than run an
    unjudgeable test. If macOS reports the raised limit but the battery doesn't charge within 4 minutes,
    the result is INCONCLUSIVE and `macOSChargeLimit` stays off.

## Results (actual runs)
- `make all`: exit 0, 0 warnings, 0 errors.
- `make test`: **239 of 239 pass** (173 at the start of the night).
- **Breakage checks:** 38 deliberate breakages of tonight's logic, each failing at least one test
  (5 app read side, 7 helper, 5 app write side, 7 review fixes, 6 Top Up/calibration lift, 3 put-back,
  5 charging response). One breakage was badly made and redone properly; two first slipped through and
  got new tests.
- **Review fixes late in the night:** the put-back after Top Up would have overwritten a limit changed
  in System Settings meanwhile (fixed, above); and `--verify-macos-limit` would have passed on macOS
  reporting the number alone, which your rule says proves nothing (now it needs the charging response).
- **Real reader, read-only:** `build/com.plateau.helper --macos-limit` printed "macOS Charge Limit is
  holding 80%."
- **Screenshots:** 38 rendered (8 new "macOS limit" scenes, including the allowed state), checked by eye; three wording/layout
  faults found that way were fixed.
- **Helper SHA-256:** `8928816fd9f7f7de39500ece067fd3c8030dfec62ea38e32115a5282175f4988`. It changes
  with every rebuild: compare with your own `shasum -a 256 build/com.plateau.helper` before copying.

## Not tested
- Writing macOS's charge-limit preferences at all (step 3 below is the first time).
- Top Up and calibration lifting the limit on the real Mac; how fast macOS starts charging after a lift.
- Whether macOS's limit survives sleep and restart (expected, as it's a system setting; unchecked).
- Everything from the previous handoff: the daemon shell, install and uninstall scripts, real
  `pmset`, keep awake's real assertion, live menu bar and popover.

## Morning, with you (each step needs your approval)
| Step | Your time | Notes |
|---|---|---|
| 1. Hands-on check in simulation, steps 1–22 of `docs/hands-on-check.md` | 15–30 min | No risk |
| 2. Step 23: open Plateau normally (read-only) and check it shows macOS's 80% | 5 min | Nothing is written without the helper |
| 3. `--verify-macos-limit` from a fresh root copy (SAFETY §4b) | 5–10 min | Root; battery at 80–85% on the charger, not charging; raises macOS's limit for about 2–5 minutes, then restores it |
| 4. Install the helper, policy still off: `sudo scripts/install-helper.sh` | 15–30 min | Check the checksum. Then test uninstall and reinstall |
| 5. Add `adapterControl` (and `macOSChargeLimit` if step 3 passed) to the policy | 5–10 min | Root |
| 6. Supervised discharge 80→77%, quit test, sleep test; set the limit to 85% from Plateau and back; start Top Up, watch macOS show 100%, end it and watch 80% return | 30–60 min | At the Mac |
| 7. Keep awake live; `CHIE` and macOS's limit across a restart | 10–20 min | |

The other app must stay quit from step 3 on: it sets the same macOS limit and would fight Plateau over it.
Root clean-up whenever you like: `sudo rm -r /var/tmp/plateau-verify-2 /var/tmp/plateau-verify-3`.

## Still not built
Several menu-bar items and right-click actions (an `NSStatusItem` rewrite best judged hands-on);
handling of macOS-forced calibration; launch at login (your go-ahead); High Power Mode rules.

## About unattended resume
Not enabled (unchanged): the gate in `tools/session-resume/` is mock-tested but its trigger is
unverified. Enabling it is your decision.
