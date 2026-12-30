# Plateau: hardware safety, evidence and rollback

Plateau reads battery data freely. It changes hardware only through a root helper, only for
mechanisms you have verified on your own Mac, and it can always undo what it changed.

## 1. Evidence from the development Mac (2026-12-17)

Collected with **read-only** SMC calls as a normal user (`--probe`, `--status`, `--list-keys`).
No root was used and no key was written.

| Item | Finding |
|---|---|
| Model / macOS | **Mac16,7**, macOS 27.3, Apple silicon (arm64). |
| Battery data (IOKit) | `CurrentCapacity`, `Voltage`, `Amperage`, `CycleCount`, `ExternalConnected`, `IsCharging`, `FullyCharged` at the top level. Capacity fields (`AppleRawCurrentCapacity`, `AppleRawMaxCapacity`, `DesignCapacity`) are nested under `BatteryData`. **No temperature field** in IOKit on this macOS. |
| Charge inhibit (a pause key) | `CHTE`, `CH0B`, `CH0C` **absent**. Undocumented keys with suggestive names exist (`CHLT` hex_/3 B, `CHLS` 0 B, and others). Plateau does **not** touch them: a key's name doesn't establish what writing it does. With no pause key here, Plateau's pause path was removed on 2026-12-23: the helper probes and writes only `CHIE` (§2). |
| Adapter control | `CHIE` present (hex_/1 B), current value `00`. One supervised run by the owner (old 15 s version of the test, §4): `08` was accepted and read back, macOS reported the charger disconnected, and `00` was restored and read back. Result **INCONCLUSIVE** because every current reading was stale (rows below). The third run **passed**: `08` switches the charger off and `00` back on, on this Mac. That covers on/off only, not sleep or restart. |
| Second `CHIE` run (fixed test, 18:09–18:12) | Run once by the owner with approval. With `08`, charger input fell from about 17 W to 0.2–0.3 W within about 2 s, macOS showed the charger disconnected, and a fresh gauge refresh 60 s later read **−1415 mA**. With `00` restored and read back, charger input came back to about 15 W within about 1 s. The independent read-only recorder saw the next fresh refresh (18:11:54) at **0 mA**, but the test itself read **−1149 mA** for it and reported **INCONCLUSIVE**. The cause was a torn read in Plateau's reader, not the Mac (§3; fixed since). Not a PASS by the test's own rules, so `adapterControl` stayed **off**. |
| Third `CHIE` run (torn-read fix, 19:03:19–19:05:27) | **PASS (exit 0)** by the test's own rules. Run once by the owner with approval, from a fresh root copy (SHA-256 `18bd759a…48361`, checked against the build). Baseline: charger connected, input 11.6–15.0 W, 0 mA. After writing `08` (read back `08`): macOS showed the charger disconnected; input fell to 0.2–0.3 W within about 2 s and stayed there; a fresh gauge refresh 60 s later read **−1212 mA**, twice. After restoring `00` (read back): input came back to 16.6–22.0 W, and a fresh refresh 60 s later read **0 mA**, twice. Charger off for about 61 s. The independent read-only recorder saw the same transitions at the same times. Afterwards `CHIE` = `00`, AC power, rollback record empty. Enabling `adapterControl` was a separate, approved policy change: the owner made it on 2026-12-21, then ran a supervised discharge (§6). |
| Battery gauge refresh | `UpdateTime` advances every **60 s**, counted from the previous refresh. Refreshes also come off that cycle around a plug-state change, and one taken at the switch samples the current **before it has settled**. In a real unplug (read-only recording), the current read 0 mA for the next 60 s, then −1831 mA. Around the replug, refreshes still showed a drain (down to −2134 mA) until 0 mA arrived 6 s later. So `Amperage` can be up to a minute behind. |
| Charger input with a real unplug | `PDTR` fell from 28 W to 0 W within about 1 s of unplugging, and rose above 9 W within about 2 s of replugging. It is a fast, live signal for the charger's input power here. With `CHIE` = `08` it fell to 0.2–0.3 W within about 2 s, not to 0 W (the second and third runs above). |
| MagSafe light | `ACLC` present (ui8/1 B). Plateau doesn't use it: its light feature was removed on 2026-12-22, after the supervised check on this Mac wrote `04` and read back `03`. The helper no longer reads or writes it. |
| Temperature | `TB0T`, `TB1T`, `TB2T` (flt) read about 25 °C: plausible, read-only. |
| Power telemetry | `PSTR` read 13.6 W and `PDTR` 17.1 W while plugged in and not charging (flt, read-only). |
| Battery state | 80%, plugged in, 0 mA. It stayed at 80% and not charging even with the other app quit, including after replugging. **Explained on 2026-12-17 (read-only):** macOS itself holds the limit. `pmset -g battlimit` lists `chargeSocLimitSoc = 80`, `chargeSocLimitReason = manualChargeLimit`, owned by Apple's `PowerUIAgent`, and the SMC key `CHLT` reads `50 05 05` (0x50 = 80). Who set it isn't recorded; public sources say the other app 1.39+ uses this same macOS limit (see §1a), so the other app most likely set it. **Quit the other app before any verification run**, or two controllers will fight. |

**Consequence for this Mac:** there's no SMC key Plateau can use to pause charging, so since 2026-12-23
every pause holds macOS's own limit at the charge (**Pausing charging**, below). The charge limit is **held by macOS** (§1a): Plateau reads it, shows it
as "Held by macOS" and plans around it, and sets it once `macOSChargeLimit` is on (§4b). macOS's limit
outlives Plateau: quitting switches the charger back on, and the limit keeps holding. It also lets the
battery sit a point or two under the limit without charging (seen 2026-12-22 at 78–79% under 80%). The
features that needed a pause of Plateau's own (Sailing, Stop charging when sleeping, Keep the limit
after quitting, Stay awake until the limit) were removed.

**Heat protection** is off by default. Above the threshold, and only on a real charge (macOS reports the
battery charging, or 100 mA or more), it pauses charging. Where `macOSChargeLimit` is on, it holds macOS's
limit (below). It uses the charger switch (`CHIE`, §4) where the limit can't do it: under 50%, while macOS
charges past its own limit, or where only `adapterControl` is on. Then, at 25% or more, the charger goes
off so the Mac runs from the battery for 5 minutes. Then the charger stays on for at least 5 minutes, warm or not, before another
pause can start, so the battery gets charge back between pauses; a load heavier than the charger can
still bring the charge down. A pause ends early at a reading of 23% or below: the gauge refreshes about
once a minute, and three points above 20% cover a drain of up to 2% a minute, so no reading reaches
20%. The charging window holds through a moment without the helper (a reply that doesn't come) and
through a relaunch of Plateau. Automatic discharge waits while a heat pause or its charging window runs,
so a pause during macOS's charge to full isn't taken for the end of that charge. Top up stays under heat
protection; calibration overrides it. The usual rules bring the charger back before sleep, when Plateau
quits or crashes, and when the helper starts. Neither way has been **tried on this Mac** with a real hot
battery.

**Pausing charging.** The **Pause** button and heat protection hold macOS's Charge Limit at the charge the
battery has now, or one point above it while it's charging (macOS takes a lower limit mid-charge only at
the next percent). The level is fixed when the pause starts. The Mac stays on the charger. Your own limit
is saved with the app's state first, and put back when the pause ends.

- A pause you ask for ends when you resume, unplug or quit Plateau, when the battery can't be read, when you
  start a discharge, Top up or calibration, and when you set a limit at or under it. A Top up under way
  goes on after **Resume**. It stays through sleep.
- A heat pause goes on while the battery is above the threshold, for at least 5 minutes, then gives charging at
  least 5 minutes. It's put back before sleep: nothing is awake to end it then.
- The lowest pause is 50%, the lowest limit Plateau sets. One percent from the limit or closer, there's
  nothing to pause.
- If macOS doesn't take the limit or charges past it, or it's changed or switched off elsewhere (System
  Settings, Charge to Full Now), the pause ends with a message. A limit set elsewhere stays.
- **The helper doesn't end a pause by itself.** It leaves macOS's limit alone at start-up, at sleep and when
  the app goes silent (§2). So after a crash or a force quit, macOS holds the paused limit until Plateau is
  next opened, which puts yours back and ends the pause. `--reset` also undoes it, but goes back to the limit
  from before Plateau's own changes, not to one you set in Plateau.
- Pauses need the helper of protocol 7 or later, the first that says what macOS's preferences hold, which
  every step goes by (§2). Plateau asks for the update when it finds an older one.
- **Evidence (2026-12-24, §1a):** a pause at 82% while charging set 83%, one point above the charge. macOS
  took it and held it, and a raise of 2 points after **Resume** started charging again. Not tried: a pause
  under 82%.

Top up and calibration's charge steps work by
**lifting** macOS's limit to 100% while they charge, once `macOSChargeLimit` is enabled after
`--verify-macos-limit` passes (§4b); until then calibration is refused while macOS's limit holds,
because its charge to 100% would stop at the limit. Discharge, automatic discharge and calibration's
discharge phases work through `CHIE` (verified 2026-12-17, third run) and stay **off** until
`adapterControl` is enabled in the policy. On this Mac the owner switched on `adapterControl` and
`macOSChargeLimit` on 2026-12-21, and a discharge and a Top up ran under supervision (§6). Calibration
hasn't been run here.

### 1a. How charging is paused on macOS 27 (research, 2026-12-17)

From public sources only (no other-app binaries inspected). Confidence is noted per item.

- **No SMC pause key any more.** `CHTE`/`CH0B`/`CH0C` are absent here, and Plateau's pause path for
  them was removed on 2026-12-23. The newer `bfF0`/`bfD0`/`bfE0` limit keys used on macOS 15–26
  firmware fail with "not privileged" even as root from macOS 27 beta 4 (user report,
  github.com/charlie0129/batt/issues/152). Not probed here.
- **macOS's own Manual Charge Limit is the mechanism.** Apple added a Charge Limit (80–100%, System
  Settings → Battery) in macOS 26.4 (support.apple.com/102338). The open-source `batt` (v0.9+, source
  code, github.com/charlie0129/batt/pull/166) sets it from a root daemon by writing `MCLFeatureState = 1`
  and `mclLimitValue = <percent>` to root's `com.apple.smartcharging.topoffprotection` preferences and
  posting `com.apple.smartcharging.defaultschanged`. The 80% minimum is System Settings' own: values
  below it work too (75% checked here, below). The
  domain also holds battery-learning data and must never be deleted wholesale (batt issue #190).
  `MCLFeatureState = 2` appears after "Charge to Full Once" (macOS 27.2.1 report). Plateau needs
  macOS 26.4 or later, the first with this limit (`MIN_MACOS` in the Makefile).
- **The other app.** Its 1.39 changelog says "Completely rebuilt charge control with macOS 27 support" and
  that limits below 80% need a toggle "for the best experience with Apple's new charge control
  systems" (developer statement; that it uses this exact mechanism is an inference).
- **On this Mac (read-only):** `pmset -g battlimit` reports the 80% limit (above), and `CHLT` mirrors
  it. `CHLT`'s format isn't publicly documented; the first byte is the limit (`50` is 80%).
  What the other two mean is uncertain: "5% band" was a guess, and Battery-Toolkit-SP's notes read the
  second as flags (1 = drain down to the limit, 4 = end of charge).
  macOS reportedly resumes charging about 5% below the limit and may drain from the charger when
  above it (`chargeSocLimitDrain = 1`). The drain was seen here on 2026-12-21: plugged in at 85% with an
  80% limit, macOS ran the Mac on battery (charger 0.2 W) down to 80%, then stopped. Resuming 5% below
  isn't checked here.
- **Verified on this Mac (2026-12-21):** writing the preferences above. `--verify-macos-limit` passed on
  its rerun: 90% taken at once, 80% back at the next percent. (The first run, on 2026-12-18, reported
  RESTORE FAILED: macOS took the put-back only at the next percent, after the check's 30 s watch.) The
  owner then switched `macOSChargeLimit` on, set 85% and then 80% again from Plateau, and ran a Top up,
  which wrote 100% (§6). The switch is off by default (§2). Since
  2026-12-28 the helper switches it on, on trial, once the person agrees at install (§2b).

- **A limit under 80%, checked on this Mac (2026-12-23, macOS 27.3).** Typed by hand by the owner, with
  macOS's limit off and the battery charging at 99%: state 1, `mclLimitValue` 75 and the notification.
  `battlimit` listed 75% as the battery reached 100%; within a minute the Mac was running on battery with
  the charger connected (3.4 A). It passed 80% without stopping, reached 75% in about 52 minutes, and
  stopped there, holding 75% at 0 mA with the charger connected (watched for 10 minutes). So Plateau offers 50–100% in steps of 5. 50–69% aren't checked
  here (other projects report 50% and 55% on macOS 27.0–27.2), nor is what System Settings then shows.
  Plateau reads `battlimit` after every change and says so if macOS doesn't take it.
- **An exact limit set mid-charge, checked on this Mac (2026-12-23).** Typed by hand by the owner: 85%
  from the 75% hold (charging began within about 16 s of macOS listing it), then 77% while charging at
  5.4 A. macOS took 77% as the battery reached 76%, and charging stopped at 77%: 0 mA for 5 minutes with
  the charger connected. So limits off the 5% steps work, and a limit near the current charge acts as a
  pause. Plateau's slider still sets steps of 5; its pauses use any whole percent from 50 (§1).

- **70%, set from Plateau, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Plugged in and idle at 80%
  with an 80% limit, the owner chose 70% in Plateau. `battlimit` listed 70% by 12:29:03, and by 12:29:47 the
  Mac was running on battery with the charger connected. The shown percentage stayed at 80% until 12:38, so
  the percentage alone doesn't show that the drain has begun. It reached 70% at 12:58:28, was at 0 mA by
  12:59:28, and held 70% at 0 mA until the recording ended at 13:07. The helper had changed only the limit.

- **Pause and Resume from Plateau, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit 85%, charging at
  3.4 A. The owner clicked Pause at 82%: the helper set 83%, `battlimit` listed it when the battery reached 83%
  (13:43:27), and by 13:44:28 the current was 0 mA with the charger connected. It held 83% at 0 mA until the owner clicked
  Resume about 15 minutes later. The limit read 85% again at 13:59:49 and charging had restarted by 14:00:29, so a raise
  of 2 points is enough.
- **Quitting during a pause, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit 90%, paused at 87% and idle.
  The owner clicked Quit without resuming: the limit read 90% again at 14:10:39 with Plateau closed, and charging had
  restarted by 14:10:59.
- **Force quitting during a pause, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit 90%, paused at 88% and
  idle. After `pkill -9` the limit stayed at 88% and the battery idle, for about 3 minutes with Plateau closed.
  Plateau was opened again at 14:17:04: the limit read 90% by 14:17:13, and charging had restarted by 14:18:03.
- **Another limit in System Settings during a pause, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit
  95%, paused at 91% and idle. System Settings showed the pause's own number ("Your Mac will charge to 91% limit"),
  with its slider between the marks. The owner chose 85% there: `battlimit` listed it by 14:28:49, Plateau sent nothing
  more and didn't put 95% back, and by 14:29:48 the battery was running down to 85%. Plateau showed
  85%, ended the pause and said the limit had been changed.
- **Sleep during a pause, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit 90%, paused at 82% and idle
  from 18:40:20. The owner chose Apple menu > Sleep with the charger connected: asleep from 18:44:27 to 18:56:11, with
  short DarkWakes in between. macOS's sleep log gave 82% at every one, and after waking the limit still read 82%, the
  battery was idle and Plateau still showed the pause. After Resume the limit read 90% at 19:00:50 and charging had
  restarted by 19:01:20. Not tried: a whole night, and sleep with the lid closed.
- **Charge to Full Now during a pause, checked on this Mac (2026-12-24, 0.3.0, macOS 27.3).** Limit 90%, paused at
  85%. The owner chose it in macOS's battery menu at 19:47:44. macOS set `MCLFeatureState` to 2, kept the pause's 85 in
  `mclLimitValue` and listed no limit; System Settings showed 100%. Plateau ended the pause within about 10 s and
  sent nothing. The battery was full and charging ended at 20:38:02. At 22:05 nothing had changed: more than 80
  minutes at full on the charger, about 30 s unplugged, then 2 minutes connected again. So macOS doesn't switch its limit on
  again by itself, at least in that time, and the state is the same as choosing 100% in System Settings: Plateau can't tell the two apart. Choosing 75%
  in Plateau switched the limit on again (state 1, limit 75), `battlimit` listed it at 22:05:49 and the battery ran
  down to it. Not tried: whether macOS switches it on again after a longer time unplugged.
- Not tried yet: heat protection.

## 2. Write controls (defence in depth)

1. **Whitelist.** The helper can write only one SMC key, `CHIE`, with fixed values (`08` off, `00` on;
   `Sources/Hardware/SMCKeys.swift`). Until 2026-12-23 the list also held the pause keys `CHTE`, `CH0B`
   and `CH0C` (absent here) and another charger key, `CH0I` (unused here). The helper can also set
   exactly two keys in root's `com.apple.smartcharging.topoffprotection` preferences
   (`MCLFeatureState` = 1, `mclLimitValue` = 50–100) and post `com.apple.smartcharging.defaultschanged`
   (`Sources/Helper/MacOSLimitControl.swift`). It never deletes that domain or touches its other keys.
   There's no command to write an arbitrary key or preference or run an arbitrary program.
   Protocol 3 added two programs, each with fixed arguments and only behind its
   own switch: `/usr/bin/powermetrics -n 1 -i 1000 -s cpu_power,gpu_power -f plist` (read-only: one
   sample of about 1 s; 5 s limit, 512 KB output cap, at most once every 10 s, the cached sample
   otherwise) and `/usr/bin/pmset -b|-c powermode 0|1|2` (Energy Mode for one named source, never
   `-a`; a request that names none is refused; 1.5 s limit). On a Mac whose `pmset -g custom` lists
   `lowpowermode` but no `powermode` (a MacBook Air), it runs `pmset -b|-c lowpowermode 0|1` instead,
   with the same check and limits, and High Power is refused. The helper reads which of the two the Mac has
   before its first change (0.4 s limit); if that can't be read, it sends nothing and looks again at the next change. `powermode` isn't in this Mac's `pmset`
   manual page. Typed by hand on 2026-12-21, `sudo pmset -c powermode 1` read back 1 for the charger
   (System Settings showed Low Power) and `2` read back after; the helper's own calls ran in its
   Energy Mode check on 2026-12-22 and 23 (§6), and again on 2026-12-30 with the look-up above. From protocol 6 (0.2.0), Low Power Mode is Energy
   Mode's Low Power (`powermode 1`), behind the same switch; the separate `pmset lowpowermode` command
   and its policy switch are gone. The supervised check `sudo com.plateau.helper --power-sample` runs the same fixed
   powermetrics command once, whatever the policy says (it's a check run by hand, like `--verify-*`),
   and prints what the parser understood (run on 2026-12-21: §6).
2. **Probe gate.** A mechanism is usable only if its key exists on this Mac.
3. **Policy gate, off by default.** The helper loads
   `/Library/Application Support/Plateau/helper-policy.json` and accepts it only if it's **owned by
   root and not group- or world-writable**, and so is the folder it's in. It's opened without
   following a symbolic link, and the owner and mode checked are those of the file actually read. A
   missing, malformed, linked or loosely-permissioned file means no writes. Each mechanism (`adapterControl`,
   `macOSChargeLimit`, and from protocol 3 `powerMetrics` and `powerMode`) is a separate switch.
   `powerMetrics` gates a read-only command too, so a fresh install runs nothing new. The two new
   switches are written to the file only when on, and need their `verifiedOn` stamp like the others.
   **The file alone decides what the helper may write.** Each time the helper loads it, a switch
   counts only if its `verifiedOn` entry is this Mac's stamp (model and macOS build) and, for the four
   switches the helper checks itself (§2a), its `checkVersions` entry is the current version of that
   check (a missing entry counts as 1). Any other switch loads as off, and the policy note says why.
   So after a macOS update, or once a check has changed, the feature is off until its check passes
   again. **One exception, macOS's Charge Limit:** it also counts while its `trial` entry names this Mac's
   stamp (§2b). A `trial` entry for any other switch is ignored. A policy written before a mechanism existed still loads,
   with that mechanism off; one that still names `magsafeLED` (the removed MagSafe light),
   `lowPowerMode` (before protocol 6) or `chargeInhibit` (the removed pause key) loads with that key
   ignored (`LightRemovalTests`, `OlderVersionsTests`, `PauseKeyRemovalTests`). This is unit-tested
   (`policyFileMustBeRootOwnedAndNotWritableByOthers`).
4. **Caller check.** The daemon's socket is `root:admin`, mode 0660, so the kernel refuses anyone
   outside the admin group before the daemon sees them; each connection is then checked again
   (`getpeereid` and group lookup). At most 8 connections are served at once; more are closed
   unanswered. Each request must arrive within 2 s in all, and each reply gives up 2 s after it
   starts, however slowly the caller reads it, so a slow reader can't keep one of the 8 places.
   Malformed requests, requests over 64 KB and ones with more than 16 opening brackets (far more
   than a real one, and deep nesting can crash Apple's JSON decoder) are rejected. **Accepted (security audit M1):** the
   helper checks the caller's user, not the program. It doesn't check the connecting program's code
   signature or audit token: Plateau is ad hoc signed and its code hash changes with every build, so
   there's no stable identity to check. So any program running as an admin user can talk to the helper
   without a password and send it any of its commands. The commands are fixed and bounded: the
   charger off down to the 5% floor, macOS's limit within 50–100%, defaults, status, from protocol 3
   (each behind its switch) one power sample and Energy Mode for one source, and from protocol 4 the
   setup checks (§2a).
5. **Battery floor.** The helper refuses to disable the adapter at or below 5% (or when the level is
   unknown), and its 15-second watchdog re-enables the adapter if the battery reaches the floor
   mid-discharge. Separately, the app never targets a discharge below 10% (URL, schedule and UI included).
6. **App-side honesty.** The app computes what *can* be enforced from the probe and the policy, and
   shows a notice for everything it can't do.

### 2a. Who can switch a write on (protocol 4, one-password setup)

Until protocol 4, switching a hardware write on needed root: only a hand-written, root-owned policy
file did it. From protocol 4 the helper writes that file itself, and a feature comes on when both of
these hold (macOS's Charge Limit needs only the first, and is confirmed in use: §2b):

1. **Consent, recorded by root at install.** `install-helper.sh --consent` (which `plateau-admin.sh` passes
   when the app installs or updates the helper, behind the one password) writes
   `/Library/Application Support/Plateau/setup-consent.json`, root:wheel 644, with a fixed list:
   `powerMetrics`, `powerMode`, `adapterControl`, `macOSChargeLimit`. The list is in the
   script, never taken from the app. Without the file the helper runs no check.
2. **A pass of that feature's check, run by the helper on this Mac.** For the charger and macOS's
   limit, the same supervised checks as the `--verify-*` commands (§4, §4b), run
   inside the daemon with the same preconditions, restore and rollback record. Energy Mode's check
   (version 2) takes the power sources one at a time, charger first: it sets Low Power on a source
   that isn't in it, or Automatic on one already in Low Power, and reads it back. Then it puts every
   source it touched back as it found it. A put-back that fails or doesn't read back is tried once
   more; if it still doesn't take, the check fails and names the mode to set in System Settings →
   Battery. A pass needs every change read back and the sources back as they started. The check also
   notes whether macOS's own Low Power flag (`lowpowermode`) followed, as evidence only, not as a
   condition for passing. These changes last seconds and aren't in the rollback record, so a helper
   killed meanwhile leaves the mode it set (System Settings → Battery puts it back). Power readings run
   the read-only `powermetrics` sample. A pass writes the switch, this Mac's stamp (`verifiedOn`) and
   the check's version (`checkVersions`) into the policy in one write, and the helper loads a switch
   only while both are current (§2.3). So after a macOS update, or after a check changes (Energy Mode's
   is at version 2, so a pass from an earlier helper doesn't count), the feature is off until its check
   passes again; while Plateau runs, it asks for that check again by itself. A check that fails
   switches its feature off, whatever was on before. If that switch-off can't be saved (a full disk),
   the running helper keeps the feature off all the same, shows the failed result, and tries the save
   again at its next request or 15 s watchdog tick. A restart of the helper before the save succeeds
   loses that hold: the feature is back on with its earlier pass.

Any program in the admin group can talk to the socket (§2.4), so without a password such a program can:

- **ask for a consented check to run.** Effect: what the check does (the charger off for up to
  2.5 minutes; macOS's limit raised for up to 15 minutes; Energy Mode changed on each source for a few
  seconds), restored at the end. At most one start per
  feature per hour, one check at a time, and none while the change record lists anything outstanding
  (other than Plateau's own held macOS limit). Once `adapterControl` is on, the same program can
  already switch the charger off with `apply`.
- **switch features off.** That only makes the Mac do less. A feature switched off can be switched
  back on the same way, but only through a new pass (`runCheck`); switching off doesn't withdraw
  consent. Switching Energy Mode off puts nothing back: while it's off Plateau sends no Energy Mode
  change, so a power source Plateau set to High Power or Low Power stays so unless you change it in
  System Settings → Battery (Energy Mode isn't in the rollback record). Once Energy Mode is on again,
  Plateau's own High, or the low-battery rule's Low Power, can be put back as usual.

It can't switch on a feature that failed or wasn't checked, add a feature to the consent, change the
policy's stamp, or skip a check's preconditions or restore. This replaces the earlier claim that only
root can switch writes on.

A check that changes macOS's limit marks what it found in the change record before its first write
(`checkRestore`), and closes the mark as soon as the preferences read back as they were, so a helper
that crashed mid-check puts the limit back at start-up, and a closed check never rewrites a limit set
later. A limit chosen elsewhere (System Settings, another app) while the check runs is kept: the check
ends as cut short, writes nothing over it and runs again later. If macOS hasn't taken the original limit back when the check ends, the helper keeps watching
until macOS reports what the preferences hold, after the app quits too; the app shows "Putting your
limit back" meanwhile. If the charger is unplugged then, the check counts as not run (macOS takes the
limit once it's plugged in) and is tried again later. The helper also stops a
check when the app stops answering for 90 seconds, when the Mac goes to sleep, and when the helper is
stopped, and doesn't start one while the Mac is going to sleep. Plateau stops a running check as it
quits. A check cut short this way (quitting, sleep, the app falling silent, the helper stopping, a
reset) runs again later by itself; one you stop from Plateau runs again only when you ask.

**When Plateau asks for a check by itself.** These are the app's rules; the helper's own limits are
the ones above. The app asks for one check at a time (power readings, Energy Mode, charger, macOS's
limit, in that order) once that check's conditions have held for 2 minutes, and offers the same
feature again no sooner than an hour and a minute later: the helper allows one start an hour and
times it from when the request reaches it. It doesn't ask while the charger is held off for any
reason (a heat pause included), while a discharge, Top up or calibration that can run is running, or
while macOS's limit is changed for a Top up, calibration or pause that can run, or waits to be put
back: the helper changes nothing else while a check runs, so the limit couldn't be put back until the
check ended. **Check again** waits in that last case too, and says why. A discharge, Top up or
calibration that can't run (its feature off after a macOS update, say) doesn't hold the checks back:
it carries on by itself once its check has passed.

**macOS's limit check has two forms.** With a limit on, it raises the limit 10 points and puts it back
(the form in §4b). With no limit set, it sets an 80% limit and removes it again. Its first supervised
run (2026-12-23) was INCONCLUSIVE: it gave macOS 30 s, and a charging battery's lower limit is taken only
at the next percent. It now waits for that plus 90 s, 10 minutes at most. **The no-limit form is
unproven**: until it passes a supervised run on the development Mac, with its results added here, the
helper refuses it in a check it runs itself (`SetupFeature.noLimitFormApproved` is false), the app
doesn't ask for it, and the app says it can't check this yet on a Mac with no limit set. The
`--verify-macos-limit` command run by hand can still use it; that is how it gets its supervised run.

### 2b. macOS's Charge Limit works before its check has passed (on trial)

Decided by the owner on 2026-12-28. After an install or a macOS update the limit used to stay off until its check
passed, which could take hours: the check needs the battery at rest near the limit. Now the limit works at
once, and the helper confirms it from ordinary use.

**Why only this switch.** It sets a preference of macOS's own, within 50–100%, that System Settings also sets. If
macOS ignores it, the battery charges further than wanted, and nothing is harmed. The charger switch writes to the
hardware, so it stays off until its check passes. Power readings and Energy Mode are checked within seconds.

**When a trial starts.** As the helper starts, with the person's consent on record, and only if the limit
(a) has never been judged on this Mac, or (b) was on, by a pass on an earlier macOS build of this Mac. Never over a
failed check, a limit macOS didn't keep, or the person's own **Switch off** or **Stop**. The helper writes
the entry itself (`trial`: stamp, start, whether it passed before); no request can start one, extend one or
end it as a pass. `verifiedOn` keeps naming the build of the last real pass until the trial ends.

**What confirms it** (`LimitTrialWatch`). Once a minute, with the charger connected, the helper compares the
preferences with `battlimit` and the battery. It changes nothing to find out. A pass needs the limit listed and the
battery at rest at it, or running down to it with the charger's input near 0 W, for 5 minutes. After an install,
macOS must also have taken a limit that Plateau changed. After an update the earlier pass stands for that, so
a macOS update that broke only the *live* taking of a new limit would be confirmed, and would then show as Plateau's
"macOS hasn't taken the …% Charge Limit" message at the next change.

**What ends it.** macOS lists another limit, or none, 15 minutes after the battery's percent changed or charging
stopped; or it charges 3 points or more past the limit it lists, for 10 minutes, on two occasions. Once isn't counted:
macOS does that by itself every few weeks. The count is in memory, so a helper restart clears it. The switch then goes
off, the limit in System Settings is left as it is, the app says the limit didn't hold, and the full check (§4b) runs by itself.
A full check that runs meanwhile decides as always.

**After 15 days** without an answer the limit stays on, and the app asks for the full check by itself once its
conditions hold. **Check now** on the dashboard and on Hardware & Safety runs it at any time.

Tested with fakes only (`LimitTrialTests`). **Not yet seen live**: it takes a new install or the next macOS update.

## 3. Fail-safe behaviour

| Event | What happens |
|---|---|
| Before any non-default write | The mechanism is recorded as "dirty" in `helper-state.json`, so a crash still leaves a rollback record. **If that record can't be saved, the write isn't made.** |
| System about to sleep | The daemon (IOKit system-power notification) re-enables the adapter before allowing sleep, retrying for about 2 s if it doesn't read back; it logs "before sleep: charger switched back on" when it did, and an error if it couldn't. Sleep that can't be refused (lid closed, Apple menu) then goes ahead regardless; the app also requests adapter-on and pauses discharge and calibration until wake. Idle sleep, which asks first, is refused while the charger can't be confirmed on. If the daemon couldn't register for sleep notifications at start-up, it refuses to switch the charger off at all. |
| An `apply` handled after "will sleep" (protocol 3) | The helper latches on macOS's "will sleep" message and refuses to switch the charger off until "has powered on" (0xE0000300), or 300 s if that message never comes (the daemon's clock counts through sleep). An `apply` that arrives while latched gets the rest of its request, has its charger-off part refused ("going to sleep"), and runs the sleep preparation again, so a switch-on that failed at the notification is retried. Idle sleep's question ("can the system sleep?") doesn't latch. After wake, a discharge can resume up to 30 s late, if the app's re-send arrives before the powered-on message. Tested with fakes (`SleepLatchTests`). On this Mac (2026-12-21, an earlier build) the daemon latched on a real "will sleep" and logged the 300 s timeout during a maintenance DarkWake, for which macOS sent no "has powered on"; a real "has powered on" isn't recorded as seen. |
| The charger key couldn't be read when the helper started (protocol 3) | The helper examines the probe again when a write, the floor, sleep or a rollback needs the key, and only when the SMC doesn't say the key is missing. What it finds is kept, so later writes don't fail until a restart (`ProbeRefreshTests`). While connected, the app goes by the helper's probe for the controls it writes. Where the helper found nothing, the app's own finding stays, so the feature is still offered and the helper looks again when asked. |
| An entry listed only because the record was unreadable (protocol 3) | An unreadable record is taken as "the charger may be switched off". Those entries are marked as guesses in the record (`assumed`, written only when non-empty). A real write turns a guess into a real entry. The service never clears a guess: it keeps it listed and retries, so a charger that really was left off is switched on once its key reads. Only an explicit `--reset` clears a guess, and only when no usable key turns up on a fresh probe, so uninstalling can finish (`AssumedRecordTests`). An untrusted record can't mark anything as a guess. |
| State file not root-owned, group/world-writable or corrupt | Treated as untrusted: rollback still switches the charger back on, but never writes a value taken from it. |
| Helper starts (boot, launchd restart after a crash) | Rolls back every dirty mechanism first. If the SMC can't be opened, it retries every 30 s before serving anything. A record entry is cleared as "no such key on this Mac" only when the SMC itself says the key is missing, so a passing error during the probe can't erase a real record. |
| Helper receives SIGTERM, SIGINT or SIGHUP (e.g. uninstall) | Rolls back, retrying for about 5 s until the charger reads back on (launchd allows 30 s, `ExitTimeOut`), removes the socket and exits 0; if the charger still isn't confirmed on it logs what's left and exits 3, and the next start-up or `--reset` retries. |
| App silent for 90 s (quit, crash, hang) | Only a successful `apply` from the app in control counts as contact (the app re-sends its state every 30 s); a status poll, a refused request or any other command doesn't, so a second copy of Plateau or a script polling the helper can't keep a discharge alive. The helper goes back to the defaults: the charger **always** comes back on. |
| App quits normally | Sends reset: the charger comes back on, and macOS's own limit keeps holding. Also while the link is in error (a reply timed out doesn't mean the helper is gone), and with the simulator on (simulation-only mode never reaches the helper); not when the helper is missing or of another version. A macOS limit changed for a Top up, calibration or pause is put back first (rows "Top up or calibration with macOS's limit" and "A pause that holds macOS's limit"). |
| App switched to simulation | Sends reset immediately, under the same rule. |
| App switched back from simulation | The simulator's reading and what it asked for are dropped at once; the next real reading decides. If the battery can't be read, it shows as unreadable, never as the pretend reading. |
| Battery unreadable in the app | The last reading is kept for 15 s (or one and a half update intervals, if longer), then dropped. From then on: nothing is shown as running, no action can start, Low Power isn't changed (the power source is unknown), the keep-awake assertion is released, and a manual discharge, Top up, calibration or pause is stopped with a message, so none comes back with the reading. When the reading is dropped the app sends the helper a reset at once (charger on), so "stopped" is true when it is said, and a macOS limit changed for a Top up, calibration or pause is put back without waiting for a reading (round 6 review). After that nothing more is sent until the battery reads; the helper's watchdog is the backstop. |
| One reply from the helper is lost | The app keeps the helper's last "charger off" confirmation until the helper's own 90 s watchdog would have acted, so a running manual discharge isn't cancelled by one dropped reply. After that it assumes the charger is back on. An automatic discharge is different: in a link error it can't be used, so the app wants the charger back at once. It shows "asked back on" only once a request asking for it has actually been sent and not confirmed; a build whose link-error retry is only a status poll (protocol 2 and before) has sent nothing new, so it keeps showing "switched off", which is then true, until the helper's watchdog puts the charger back (round 6 review). When replies return, the automatic discharge starts again, so one lost reply can switch the charger on and off once. **Decided (you, 2026-12-21): keep this fail-safe behaviour**: the charger comes back at once rather than an automatic discharge riding out the 90 s confirmation. |
| Every reply times out (protocol 3 build) | The helper acts on each request, but the app hears only "timed out" and its link stays in error. The app's retry (every 5 s) is then the `apply` it wants, not a bare `status`. A Stop reaches the helper within seconds, and heartbeats keep flowing while a discharge is wanted. A discharge whose start was never confirmed ends at once. One that was confirmed and then went blind ends from the app side about 90 s after the last reply, whatever the update interval (`LateReplyTests`, at 4, 5, 7 and 20 s readings). The retry repeats the last state sent while connected, never one worked out while the policy reads as disabled: it can let the charger back on (a Stop, the end of a discharge or of a heat pause) but never switches it off anew. Past the helper's 90 s watchdog with no reply at all, the retry falls back to status polls, which don't count as contact, so the watchdog restores the defaults instead of the retries holding the charger off for good; the one exception is the charger coming back on, which is sent once even then (`RetryPauseBoundTests`). |
| The helper doesn't switch the charger off (a refusal, a write that fails, another user in control) | The app counts a wanted charger-off as happening only while the helper confirms it: no "Discharging", a slate gauge, and a notice that it hasn't confirmed (`ChargerOffConfirmedTests`). |
| Energy Mode change keeps failing | Retried every 30 s, at most five times; then Plateau says so and stops until you plug in, unplug or the temperature crosses the threshold. A High still waiting when the rules are switched off is dropped. A Low Power rule's change (Low Power Mode is an Energy Mode change) is kept the same way: sent again every 30 s, at most five times, only while the situation it was made for lasts, and dropped if you change that source by hand; after five tries Plateau stops until you plug in, unplug or the battery reaches the low level. While a setup check runs the helper refuses every Energy Mode change, so neither rule set sends anything then and no tries are used up; what's waiting goes once the check ends. Putting back a mode Plateau set itself (the High Power rules' High on the charger, the low-battery rule's Low Power on battery, both saved across a relaunch) is, after five failed tries, tried every 5 minutes instead, and only while macOS still shows that mode: one chosen since is left. |
| Two users logged in (fast user switching), each running Plateau | One user's app holds control while it holds a non-default state and keeps in contact. The other user's app may read status and reset to defaults, but its changes are refused ("Another user's Plateau is controlling the battery right now"), and its requests don't count as contact. If the holder's app goes quiet past 90 s, what it held is undone first, before any other request is handled. |
| A caller hangs up at once, or never sends anything | The daemon ignores SIGPIPE and protects each connection before writing; a caller that already hung up gets no reply. Every connection is served on its own with a 2 s read limit, so one silent caller can't hold up the app. |
| A caller reads its reply slowly | The reply gives up 2 s after it starts, even against a caller that takes it a byte at a time: the socket doesn't block while the reply is written, and each wait for room lasts only as long as is left. So slow readers free their places by that deadline and can't keep the app out (`HelperSocketHardeningTests`). |
| The helper's log grows | The daemon writes `/var/log/com.plateau.helper.log` through one writer, the lines from the setup checks' controllers included, so no line lands in the middle of a trim. Every 200 lines it looks at the size, and a log over 2 MB is cut in place to its newest 0.5 MB, starting at a whole line. The trim reads only the log's own file, through a reader opened when the daemon starts, so it keeps the newest part even after the log was removed or something else was put at its path; nothing at that path is ever read into the log. Without such a reader nothing of the log is kept, but the cap still holds (`LogCapTests`). |
| A write fails | The helper rolls back everything it changed. |
| A charger write doesn't take | Every charger write is read back. A switch-off that doesn't read back fails the request, which rolls back. A write that reports an error but reads back as wanted counts as done (so a record can clear when the key already reads `00`). A switch-on (rollback, `--reset`, battery floor, sleep, heartbeat) counts only once `CHIE` reads `00`: until then the record keeps it listed, the helper treats the charger as still off, and the next rollback, request, floor check (every 15 s), sleep or `--reset` tries again. The app's reset and `--reset` say "Reset incomplete" instead of reporting success. |
| Two Plateau processes change the record at once | The daemon, `--verify-*` and `--reset` all change `helper-state.json` through one lock, `locks/helper-state.lock`, re-reading the file before every change, so none saves over another's entry. The lock files live in `locks/`, a folder only root can enter (mode 0700): anyone who can open a lock file can hold it. Helpers from before that folder lock the record with `helper-state.json.lock` beside it. This build never creates that file; while it's there, a record change takes it too, waiting up to 0.5 s, and while an older build holds it a new entry isn't recorded, so that change isn't made; clearing goes ahead. Installing and uninstalling remove the old file. The lock is never held across a hardware write; a restore that can't take the lock still switches the charger on and leaves the record listing it (the safe direction). `--reset` while the service runs asks the service to reset first, and a process that switched the charger off itself switches it back on in its own rollback even if another process cleared the record meanwhile. Quit Plateau before `--reset`, or its next re-send applies its state again. |
| A supervised check while the helper service runs | Refused: the daemon holds `locks/helper-running.lock` for as long as it runs, and `--verify-*` must take it first (this works even if the daemon has stopped answering). `--verify-*` and `--reset` also count a helper from before the `locks/` folder, which holds `helper-running.lock` beside the record, as running; when that file is there and free they hold it too until they exit, so such a helper can't start midway. They never create it, and the daemon itself looks only at the new name. Stop the service first with `sudo launchctl bootout system/com.plateau.helper`. The other way round, a daemon started while a check holds the lock exits without touching anything, and launchd tries again about 10 s later. |
| The charger key reads "off" but the record lists nothing | For example a record deleted by hand, or another battery app. Start-up logs a warning, and `--record` and `--reset` print it. Plateau never writes a key its record doesn't list, so it doesn't switch it back on by itself (§5). |
| Rollback record's folder not root-owned, or writable by others | A new change can't be recorded there, so it isn't made. Clearing the record is always allowed, so `--reset` and uninstall can finish. The record is saved as a new private file renamed into place, never written through a symbolic link. |
| Another battery app running alongside the helper | Not detected. Two apps changing the charger or macOS's limit would undo each other's changes: run only one. |
| `pmset` hangs | Energy Mode's `pmset -b|-c powermode` call, which Low Power Mode uses too, runs off the daemon's queue, with a 1.5 s limit (under the app's 2 s socket timeout), then is stopped. The watchdog, battery floor, sleep handling and SIGTERM rollback never wait for it. The daemon and the tests take one request route (`HelperService.handle`): it decides the request on the queue, runs `pmset` off it and builds the reply back on it. The tests run that route with a stand-in for `pmset`. On this Mac the daemon's own `pmset` calls have run in its Energy Mode check (§6). |
| `powermetrics` hangs or floods (protocol 3) | It runs off the daemon's queue with a 5 s limit and a 512 KB output cap, then is stopped. Its result is handed back to the daemon's queue. At most one run every 10 s: other requests get the cached sample and its age. A failed run clears the cached sample. A plist that doesn't parse, or values outside 0–10 kW, give "not available", never a guess. The parser is tested on plausible samples and read one real sample on this Mac: `--power-sample`, run by hand on 2026-12-21, gave CPU, GPU and ANE power. The raw output wasn't kept. The daemon's own run passed its check on 2026-12-22 and 23 (§6). |
| App and helper from different builds | Both send their protocol version and check the other's before reading anything else. A mismatch shows in the app as **Installed, from a different version of Plateau**, with an **Update helper…** button, and every write is disabled. The helper handles nothing from a mismatched app except a reset, which only moves back to the Mac's defaults: the app sends one as soon as it sees the mismatch, so a charger held off for an older app comes back on at once, not after the helper's 90 s watchdog. A helper installed before this change refuses even that, and its watchdog puts the charger back. `--version` prints the helper-code ID it was built from (`Sources/Core`, `Hardware`, `Helper`); the app's Hardware & Safety page compares it with its own copy of that code. |
| macOS update, or a changed check, after a check passed | Each mechanism in the policy file names the Mac model and macOS build it was checked on (`verifiedOn`), and each the helper checks itself also the version of the check that passed (`checkVersions`; a missing entry counts as 1). One checked on another model or build, with no stamp, or by an older version of its check, loads as disabled, and the policy note names it, until its check passes again. While Plateau runs, it asks for that check again by itself (§2a). macOS's Charge Limit stays on, on trial (§2b). |
| Rollback record from another helper version, or damaged | Read field by field, so an older or newer record still loads. Values to write back (macOS's limit) come only from a trusted record of a schema this helper knows. An unreadable record is copied to `helper-state.json.corrupt` before it is replaced, and `--reset` says so: it restores the charger defaults, and you check macOS's Charge Limit in System Settings. `--record` shows the record without root. |
| Rollback record from a helper that had the MagSafe light | The light's entry (`led`) and its saved byte (`ledOriginal`) are dropped as the record loads: they aren't outstanding, they don't block `--reset` or uninstalling, and the light is never written. Every other entry loads and restores as before (`LightRemovalTests`). |
| Files from before the pause key went (2026-12-23) | Saved settings and state that still hold Sailing, Stop charging when sleeping, Keep the limit after quitting or Stay awake until the limit load with those switches ignored, and the next save drops them. A policy that names `chargeInhibit` loads with that key ignored. A rollback record that lists the pause key (`inhibit`) loads without it: it isn't outstanding, doesn't block `--reset` or uninstalling, and no pause key is written; a charger entry beside it is still restored. An unreadable record is taken to list only the charger (`PauseKeyRemovalTests`). |
| macOS Charge Limit set by Plateau | Before the first change, the two preference values (or their absence) are saved in `helper-state.json`, with the value about to be written; if that can't be saved, nothing is written. Every write is read back. A write that fails or doesn't read back is undone by the same request, back to what the preferences held just before it, and the record goes back with it; a request refused before writing changes nothing. So a failed request never restores an older original over an earlier lift or a limit chosen in System Settings since. When a Top up, calibration or pause changes a limit that was chosen in System Settings after Plateau's last change, that limit becomes the recorded original. A limit Plateau set itself never does, also after a crash between saving the record and writing the limit: the record names the value being replaced until the write is confirmed. **Start-up, the watchdog, sleep, quitting the app and switching to simulation leave it alone** (quitting does put back a limit changed for a Top up, calibration or pause, and a heat pause is put back before sleep: next rows): it is a lasting setting like the one in System Settings, and leaving it can't harm the battery. Only `--reset` (which uninstalling runs) or the app's **Undo Plateau's change** restores the recorded values exactly, read back again; if the limit was changed elsewhere since (System Settings, another app), they leave the newer choice alone and clear the record. A corrupt record never writes these preferences; an untrusted one is cleared without writing its values. |
| Top up or calibration with macOS's limit | The app lifts the limit to 100% while either charges and puts the previous value back when it ends (unplugging ends Top up). Calibration lifts it only for its two charge steps; in the discharge steps it's back: asleep with the charger on, macOS would otherwise charge to 100% again. The previous value is saved with the app's state before anything is sent, so a relaunch still puts it back. Every reply from the helper says what macOS's two preferences hold (not while a setup check has its own limit there), and the app goes by that alone: an answer that got lost is settled by the next reply, never by assuming the change was or wasn't made. At quit, before sleep and on entering the simulator too: the helper is asked first when an unanswered change would otherwise be forgotten. Every change names the value it replaces, and the helper writes only if the preferences still hold it; a limit changed elsewhere meanwhile (System Settings, another app) is left as it is, with a message. With macOS's limit switched off, or set aside for Charge to Full Now, nothing is written and the saved limit waits until it's on again. A refused lift stops Top up or calibration and says so; a refused put-back is tried again after 30 s, one without an answer after 10 s, never in a tight loop. A clock that is changed, or a night asleep, neither stretches these waits nor uses up the time macOS gets to take a limit. Quitting Plateau puts the limit back too, also when you quit from the simulator after a real lift. If that put-back is refused or fails, or Plateau crashes or is killed during Top up, macOS stays at 100% until Plateau, run again on the real battery, puts it back, `--reset` is run, or the limit is set in System Settings. A lift that would come right after macOS's limit check waits for a reading taken after the check ended, so the value put back later is yours, not the check's raised limit. While the limit is lifted for a Top up or calibration that can run, or waits to be put back, Plateau asks for no setup check (§2a). |
| A pause that holds macOS's limit (yours, or heat protection's) | The same way as a Top up, with the pause's own percentage in place of 100%. A refused pause ends at once, with a message; one macOS doesn't take, or charges past, ends once that shows, and your limit goes back. Before a pause counts as not held, the helper is asked once more what the preferences hold, so a limit you chose elsewhere isn't mistaken for it; a report from macOS that can't be read doesn't count at all, only the battery charging more than 1% past the pause does. A heat pause holds through a moment without the helper. If macOS doesn't hold it, the charger switch does the job until the next unplug; if the helper only refused it (a setup check was running, say), the limit is tried again after 5 minutes, with the charger switch, where it's on, stopping the charge meanwhile. Quitting, sleep (for a heat pause; to 100% if it interrupted a Top up) and switching to the simulator put your limit back at once, behind any request still waiting, and wait for the helper's answer. If that fails on switching to the simulator, Plateau goes on trying from there and says so. Plateau crashing or being killed leaves the paused limit in macOS until Plateau is next opened (it ends the pause and puts yours back), `--reset` is run, or the limit is set in System Settings: the battery stays lower than your limit, never higher. The helper isn't updated or removed from the app while a pause holds the limit. |
| `--verify-adapter` stopped (Ctrl-C, `kill`, closing the Terminal) | SIGINT/SIGTERM/SIGHUP only set a stop flag (dispatch source, not signal context). The test loop checks it 4 times a second, restores `CHIE` to `00`, reads it back and exits 130. |
| `--verify-adapter`: Mac told to sleep (lid, Apple menu) | Idle sleep is refused and a no-idle-sleep assertion is held for the test. On forced sleep the test stops, restores and confirms `CHIE`, and only then lets the Mac sleep (waits up to 10 s). |
| `--verify-adapter`: restore doesn't take | `CHIE` is read back after the restore; if it isn't `00` the restore is retried once. If it still isn't, the test prints **RESTORE FAILED** with the `--reset` command and exits 3, and the record stays on disk. |

**While Plateau holds the charger off (discharge, calibration).** On this Mac macOS then reports the
charger as **unplugged** (both supervised runs). That reading can't be told apart from a real unplug,
and before 2026-12-17 the charge rules took it as one, which would have broken every discharge as soon
as `adapterControl` was enabled. A manual discharge would have cancelled itself on the next reading;
automatic discharge and calibration would have switched `CHIE` off and on with every reading. Now:
- the app tells the rules whether the charger is **confirmed** held off. That comes from the helper's
  reply (what it actually wrote after its policy), or the simulator's own state; a request alone doesn't
  count. While it is, "unplugged" counts as "still plugged in" (`ChargeController.step(chargerHeldOff:)`).
- The confirmed flag is cleared on sleep (after the last reading before sleep, so a discharge is
  paused for sleep rather than taken as unplugged and cancelled), on wake, when the helper can't be
  reached, and on switching to the simulator. The sleep and wake paths run only in normal mode, so
  no simulation exercises them. The helper restores the charger in all those cases.
- The simulator now behaves like this Mac. Scenario tests show a discharge switching the charger off
  once and back on once; without the fix they reproduce the self-cancel and the flapping.
- **Accepted cost:** a real unplug during a discharge isn't noticed. The discharge carries on from the
  battery to its target (never below 10%, and the helper's floor and sleep rules still apply), then the
  charger is switched back on and the unplug shows. A brief race the other way (a reading taken just
  before the helper's reply arrives) can end a discharge once; that fails safe.
- Possible way to tell them apart, untested: `PDTR` read 0.2–0.3 W under `CHIE=08` but 0.0 W on the real
  unplug. That's one observation each, not enough to rely on.

**Residual risks.**
- `plateau://` links (for Shortcuts) can be opened by any app or web page; browsers ask before opening
  them. They can only do what the buttons do: discharge targets stay at 10% or more, and nothing runs
  that the policy doesn't allow. Plateau asks Allow or Cancel before a link that changes charging or
  Low Power Mode, keeps the Mac awake until turned off, stops a running calibration, or stops an automatic
  discharge (which switches that setting off). Cancel is the default, so Return never allows a link.
  `plateau://resume` doesn't ask, nor does `plateau://stop` for a discharge or Top up you started, so a page
  could end those or your pause: that only goes back to your own limit.
- Low Power Mode is Energy Mode's Low Power. When the policy allows Energy Mode (`powerMode`), Plateau
  sets it with `pmset -b|-c powermode 1` for one power source, never `-a`: the other source's Energy
  Mode is yours. Turning it off sets Automatic, and only over Low Power: a source in High Power stays as
  it is. The low-battery rule's Low Power is put back to the battery's mode from before the rule,
  after a relaunch too, once the battery is above the low level or on the charger, and only while
  macOS still shows Low Power on battery. A normal system setting. It isn't part of the rollback record, so `--reset` and
  uninstalling don't change it back; you can change it in System Settings → Battery or Control Centre.
- Energy Mode (protocol 3, `powerMode` switch) is switched with `pmset -b|-c powermode`, another normal
  system setting that isn't in the manual page. It isn't in the rollback record either: set it back in
  System Settings → Battery. The High Power rules put back only Plateau's own High: macOS is read again
  first and a charger it shows in another mode is left as it is; High sent over a charger already in
  High Power isn't counted as Plateau's, and a Low Power change on the charger ends Plateau's claim.
  While the High Power rules are on and allowed, they own the charger source, and the Low Power rules'
  charger action is dropped. **Switching Energy Mode off puts nothing back:** while it's off Plateau
  sends no Energy Mode change, so a source Plateau set to High Power or Low Power stays so meanwhile.
  Switching the Low Power rules off doesn't put their Low Power back either: they forget it. Switching the High Power rules off, with Energy Mode still on, does put
  Plateau's own High back to Automatic. The simulator never changes the real Mac's Energy Mode: its
  Low Power rules keep their own memory, and a change decided on one side is dropped if Plateau
  switches sides before it is sent.
- During a pause, choosing in System Settings exactly the percentage the pause holds can't be told from
  Plateau's own change, so your earlier limit is put back when the pause ends.
- Keep awake holds a standard idle-sleep (or display-sleep) assertion while it's on. macOS releases it
  when Plateau quits or crashes. It doesn't stop a forced sleep (lid closed, Apple menu → Sleep).
- SIGKILL, a crash, a kernel panic or power loss during the off phase (usually about 60 s, about 120 s without a charger-input reading, at most 150 s) can't be caught. Without
  the helper installed nothing restores automatically: the record stays in `helper-state.json`, and
  `--reset` from the copy that ran the check (for example `sudo /var/tmp/plateau-verify-4/com.plateau.helper --reset`)
  restores `CHIE` (tested against the fake SMC). A newer build reads an older record too.
- Whether `CHIE` survives sleep, restart or an SMC reset on this firmware is unknown.
- If the sleep notification can't be registered, the test prints a warning; keep the lid open.
- The 10 s sleep hold is a timeout: if restoring took longer, the Mac would sleep with the charger
  possibly still off until wake, when the test finishes restoring.

### What has and hasn't been exercised

- **Tested (fake SMC, `Sources/Tests/HelperSafetyTests.swift`):** default policy writes nothing; dirty is
  recorded before the write; an unsaveable record blocks the write; floor refusal; floor watchdog; sleep
  re-enable; crash-then-restart rollback; a record that still names the MagSafe light never touches it; a failed write
  leaves a usable rollback record; untrusted and corrupt state files; only whitelisted keys are written
  even when undocumented keys exist. A mutation check (removing the record-before-write line) made four
  of these tests fail.
- **Tested (fake SMC, `Sources/Tests/AdapterVerificationTests.swift`):** the charger-off test
  refuses without writing when `CHIE` isn't `00`, an earlier change is still recorded, the battery is
  under 30%, the charger is unplugged or the record can't be saved; a stop during the baseline writes
  nothing; a stop during the off phase restores before any further reading; forced sleep restores
  before the sleep hook is released; a failed or ignored "off" write skips the off phase; a restore that
  throws or silently doesn't take is retried once, then reported with exit 3 and the record kept, and a
  later `--reset` recovers; "macOS says unplugged while the charger is off" isn't a false fail, but a
  real unplug is inconclusive; the sudo binary must be root-owned in a root-owned (or sticky) path.
  Mutation check: each of 8 deliberate breakages of these fixes made at least one test fail.
  Stale-data fixes (13 tests): the fake gauge behaves like the recorded one, refreshing every 60 s and
  sampling the current before it settles on a plug-state refresh. The tests show the stale readings in a 15 s window
  no longer decide the result, and that a refresh at the switch isn't counted as fresh. The off phase
  ends soon after one fresh refresh when charger input is readable, or needs two without it. A gauge that
  never refreshes is inconclusive and capped at 150 s, and a gauge with no refresh time is refused before
  writing. Charger input that doesn't follow the switch, already reads about 0 W, or can't be read while
  off (never taken as 0 W) is inconclusive, as is a drain that continues after the restore. When charger
  input and battery current disagree, both values are reported. A stop while waiting after the restore is reported as
  interrupted with the charger on. Mutation check: each of 5 deliberate breakages made at least one test
  fail. Torn-read fix (4 tests): the reader now copies the whole battery property table in one call.
  It used to fetch `Amperage` and `UpdateTime` separately, with SMC reads in between, so a refresh landing
  between them paired the old current with the new time. The verdict also judges each fresh refresh on
  its latest reading, and a phase never ends on the newest refresh's first reading. The tests replay the
  second run's torn read, which now passes, and check a gauge that refreshes every second. Each of 4
  deliberate breakages made at least one test fail. (These runs force a rebuild: macOS's make 3.81 misses edits made in the same second as a build,
  which is why every binary now rebuilds on each `make`.)
- **Tested (charge rules and simulator, `ControllerTests.swift`, `ScenarioTests.swift`):** with the charger
  confirmed held off, an "unplugged" reading keeps a discharge going, while sleep and the floor still
  switch the charger back on. Without that confirmation an unplug still ends a discharge. An automatic
  discharge switches the charger off once and back on once; without the fix it flaps more than 50 times
  an hour. A real unplug mid-discharge runs to the target, then restores the charger and shows the
  unplug. Removing the fix made 4 tests fail. Saved settings decode tolerantly and are clamped to their
  ranges (`PersistenceTests.swift`).
- **App ↔ helper wiring and multiple users** (`HelperIntegrationTests.swift`). `AppModel` now runs in the tests
  through a seam (`AppHooks`) that swaps IOKit, the socket and the clock for fakes, against the
  daemon's real decision code (`HelperService`) on a fake SMC.
  - **End to end:** a discharge runs while macOS says "unplugged" and stops at its target.
  - **Heartbeat:** it keeps the watchdog quiet at 2, 5 and 20 s tick rates.
  - **Dropped reply:** one dropped reply no longer cancels a discharge (it did before tonight).
  - **Silent helper:** a helper silent past 90 s ends with the charger on.
  - **Sleep and wake:** sleep pauses a discharge without cancelling it, and wake resumes it.
  - **Quit and simulator switch:** quitting, or switching to the simulator, switches the charger back on.
  - **Policy off or no helper:** nothing is written, and the notice says why.
  - **Real socket:** the client and server run over a real Unix socket in a temp folder. Covered: an
    unauthorised caller is refused before anything is read; a silent client doesn't block others; a
    malformed request gets an error reply; an over-long path is refused, not cut short; a write to a
    vanished peer returns EPIPE instead of SIGPIPE.
  - **Breakage checks:** 14 deliberate breakages of this logic, each caught by at least one test.
- **Fixed by this work** (each found by these tests or the review):
  - The daemon could be killed by SIGPIPE, skipping its rollback handler, when the app gave up before
    a reply.
  - One silent connection held the single-threaded socket for 5 s.
  - The client threw "write failed" instead of reading the helper's refusal.
  - One failed reply made the app treat macOS's "unplugged" as a real unplug and cancel the discharge.
  - With no helper installed, the notice said "disabled until verified" instead of naming the helper.
  - A refused `apply` stayed as the watchdog's fallback request.
  - `--reset` printed "Nothing to roll back" and exited 0 when a restore had failed.
  - A corrupt rollback record (read as "everything may be dirty") listed charge-inhibit on this Mac,
    which has no such key, so `--reset` would have failed forever and the uninstaller refused to run.
    A listed mechanism this Mac has no key for is now cleared. (Since 2026-12-23 an unreadable record
    lists only the charger, and an `inhibit` entry is dropped as the record loads.)
  - The caller's user ID was looked up twice, and an unknown ID counted as "the same user". It is
    now asked once, and an unknown caller is refused access, and refused control while someone holds it.
  - `uninstall-helper.sh --purge-logs` would have aborted when there were no logs (zsh "no matches
    found"); `install-helper.sh` gave no advice when launchd refused to start the helper.
- **Tested (fakes, protocol 3):** the late-reply retry (`LateReplyTests`,
  `HelperIntegrationTests`); probe refresh (`ProbeRefreshTests`); the sleep latch (`SleepLatchTests`);
  guessed record entries (`AssumedRecordTests`); the rollback record's encoding frozen
  (`RollbackRecordGoldenTests`); the app's use of the helper's probe (`HelperProbeTests`); macOS's-limit
  decisions in Core (`MacOSLimitTrackerTests`); `powerSample`: policy gate, rate limit, cache, size cap
  and parser (`PowerSampleTests`); `setEnergyMode` and the High Power rules: policy gate, fixed
  arguments, one named source, rule transitions and the too-warm latch (`EnergyModeRulesTests`); the new
  wire fields, policy flags and saved field (`EncodingGoldenTests`). Each fix was checked by breaking it
  on purpose, and every breakage made at least one test fail.
- **Tested (fakes, audit fixes of 2026-12-22 and 23, protocol 6):** the policy's check versions and a
  failed check whose switch-off can't be saved (`SetupCheckRunnerTests`); files from protocol 5 and
  before (`OlderVersionsTests`); the reply deadline (`HelperSocketHardeningTests`); the log cap
  (`LogCapTests`); older helpers' lock names (`OlderHelperLockTests`); whole-or-nothing file writes
  (`AtomicWriteTests`); the Energy Mode check's put-back (`PowerModeVerificationTests`); the High
  Power put-back and the Low Power rules' retries and put-back (`EnergyModeRecoveryTests`,
  `LowPowerRulesModelTests`); the simulator kept off the real Mac (`SimulatorSeparationTests`); heat
  protection's floor margin and charging window (`HeatTests`, `MacOSLimitAppWiringTests`); the
  macOS-limit put-back at quit (`MacOSLimitLiftTests`); the app's setup-check rules (`SetupAppTests`);
  the link questions (`LinkQuestionTests`); the pause key's removal and files from before it
  (`PauseKeyRemovalTests`); pauses and heat protection on macOS's limit (`ChargingPauseTests`); the one step that
  decides every temporary change of the limit (`MacOSLimitMoveTests`); and lost, late and refused replies,
  quitting, sleep and changes in System Settings during a pause, in chosen and in random order
  (`PauseSequenceTests`; `PLATEAU_SEQUENCES=40` runs 12,000 random sequences), and an unreadable battery, a
  changed clock, the simulator or a setup check in the middle of one (`PauseTroubleTests`). What has
  run on this Mac is in §1a and §6.
- **Not tested by any automated test:** the keep-awake power assertion and the idle-sleep assertion
  (real IOKit calls), the real `NSWorkspace` sleep and wake notifications (the tests call the same
  methods directly), and the real `pmset` call (tests inject a stand-in; they never reach `pmset`).
- **Run on this Mac with earlier builds (protocols 1 to 4, 2026-12-18 to 22; §6):** the daemon shell
  (`HelperDaemon.swift`): the launchd lifecycle, the `root:admin` socket, the IOKit sleep notification
  before sleep, the SIGTERM signal source, the 15 s timer (the heartbeat watchdog after a force quit)
  and real `CHIE` writes by the daemon. 0.3.0 (protocol 7) has run here since 2026-12-24 (§1a).
  **Not exercised:** the peer check against `getpeereid` for a non-admin user. The fake SMC can't show
  what `CHIE` does on real hardware; the runs in §1 and §6 show it for off and on.

## 4. Verifying a mechanism on your Mac (needs your explicit go-ahead)

These commands write an **unverified** key: the adapter test keeps the charger off for about 1 to
2.5 minutes. Run them only if you accept that.

**What the adapter test proves, and what it doesn't.** A PASS shows only that `CHIE` = `08` switches
the charger off on this Mac and `00` switches it back on. That would enable discharge, automatic
discharge, the discharge steps of calibration and heat protection's fallback, which stops the charge by
running from the battery (§1). It says **nothing** about the charge limit: that is macOS's own, and Plateau
sets it, lifts it to 100% for Top up and holds it for a pause, only through `macOSChargeLimit` and its own check (§4b).

**Before you start:** quit any other battery app (it could change the same thing during the check); quit
Plateau; charger connected; battery at least 30%, ideally 50%+; lid open; Mac awake; Terminal in front for
2 to 3 minutes (5 at most).

**Stop the helper service**, if it's installed: the check refuses to run beside it.
`sudo launchctl bootout system/com.plateau.helper`

**Where to run the commands.** In the project folder, with your own build. If you downloaded Plateau, there's
nothing to build. Leave out `make helper`, make the root-owned copy from
`/Applications/Plateau.app/Contents/Resources/Helper/com.plateau.helper`, and clear the download's quarantine
flag on it: `sudo xattr -c /var/tmp/plateau-verify-N/com.plateau.helper`. Use that copy wherever another
command here says `build/com.plateau.helper`.

The test refuses to run as root from a folder a normal user can change, so the commands copy it to a
root-owned one. Replace `N` with a number you haven't used: one copy per build, in a new folder. Use that same
copy for `--reset` if anything goes wrong. The `--status` line is read-only, needs no root, and should print
`CHIE [hex_] = 00`.

```sh
make helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-N
sudo install -o root -g wheel -m 755 build/com.plateau.helper /var/tmp/plateau-verify-N/
build/com.plateau.helper --status | grep '^CHIE'
sudo /var/tmp/plateau-verify-N/com.plateau.helper --verify-adapter --i-understand
```

It refuses, without writing anything, unless `CHIE` reads `00`, no earlier change is recorded (a macOS limit
Plateau holds for you doesn't count), the charger is connected, the battery is at least 30% and the gauge reports its refresh time. Then: 5 s of
baseline readings; record the change; write `08` and read it back; readings until the battery gauge has
refreshed at least 10 s after the switch (once when charger input is readable, twice without; usually
about 60 s or 120 s, never over 150 s); restore through the rollback and read back `00` (one retry); readings until
the gauge has refreshed again in the same way. Each line shows how old the gauge's reading is and marks
fresh ones. Every line is also appended to `/Library/Application Support/Plateau/verify-adapter.log`;
if that file can't be opened the test says so, and the terminal output is the only record.

| Exit | Meaning |
|---|---|
| 0 PASS | Read back `08`. Fresh gauge readings show the battery drained (< −100 mA) with the charger off and stopped draining after the restore. Where readable, charger input was above 1 W before, at or below 1 W while off, and above 1 W after. Charger connected before and after. macOS's "plugged in" flag during the off phase is shown but not required. |
| 1 | Refused; nothing written. |
| 2 INCONCLUSIVE | Restored and confirmed, but the test couldn't confirm the switch. This is not evidence that it fails. Leave `adapterControl` off. |
| 3 RESTORE FAILED | `CHIE` didn't read back `00`. Run `sudo /var/tmp/plateau-verify-N/com.plateau.helper --reset` at once. |
| 130 | Stopped early; restored and confirmed. |

**Check recovery afterwards** (none of these need root):

```sh
build/com.plateau.helper --status | grep '^CHIE'
pmset -g ps | head -1
build/com.plateau.helper --record
```

They should print `CHIE [hex_] = 00`, `Now drawing from 'AC Power'` and `outstanding changes: none`. (If
Plateau has set macOS's limit, `--record` lists `macoslimit` too: that's the limit it holds for you, not a
leftover of this check.)

Remove the copy when you're done:
`sudo rm -r /var/tmp/plateau-verify-N`. Keep it until `--record` shows no outstanding change from the check:
it is the binary that made the change.

**Start the helper service again**, if you stopped it:
`sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist`

Then enable only what passed, with a root-owned file. This replaces the whole file, so also list every
feature that's already on (`build/com.plateau.helper --policy` shows them, with their stamps and versions).
The last command makes the running service read it:

```sh
sudo tee "/Library/Application Support/Plateau/helper-policy.json" >/dev/null <<'JSON'
{ "adapterControl": true,
  "macOSChargeLimit": false,
  "evidence": { "adapterControl": "CHIE verified <date> via --verify-adapter: PASS" },
  "verifiedOn": { "adapterControl": "<the stamp the passing check printed, e.g. Mac16,7 macOS 25D125>" } }
JSON
sudo chown root:wheel "/Library/Application Support/Plateau/helper-policy.json"
sudo chmod 644 "/Library/Application Support/Plateau/helper-policy.json"
sudo launchctl kickstart -k system/com.plateau.helper
```

A switch written by hand also needs its check's current version in `checkVersions`, unless that
version is 1, as a missing entry counts as 1 (§2.3). Today only `powerMode`'s check is past 1: it needs
`"checkVersions": { "powerMode": 2 }`.

### 4b. Checking that Plateau can set macOS's Charge Limit (`--verify-macos-limit`)

**What it does.** It reads macOS's current limit (`pmset -g battlimit`) and the two preference values.
**It stops with nothing written unless the preferences hold exactly the limit macOS reports** (state 1,
same percentage): otherwise restoring them might not restore the limit, and the printed values are the
finding. It also stops unless the charger is connected, the battery isn't charging, and the battery sits
between 3 points under macOS's limit and 5 points above it (77–85% for an 80% limit), so a charging
response is expected to start and then stop again. Under the limit counts because macOS holds a battery a
point or two under its limit without charging (seen on this Mac on 2026-12-22: 78–79% at an 80% limit).
Then:

1. It records the values and raises the limit by 10 (80% → 90%), wide enough that macOS's reported habit
   of resuming only about 5 points below its limit doesn't get in the way. It watches `battlimit` for up
   to 30 s.
2. It waits up to 4 minutes for the battery to start charging, judged only on a fresh gauge refresh read
   twice, the same rule as the charger check.
3. It restores the recorded values exactly, reads them back, and watches for macOS to report the original
   limit again. While the battery charges, macOS takes a lower limit only at the battery's next percent
   change or once charging stops (seen on this Mac on 2026-12-18: about 4 minutes; `batt` describes the
   same). So the watch lasts until one of those happens plus 60 s, capped at 10 minutes, and logs only
   when something changes. A battery that only helps a busy Mac (current out of it while the charger
   delivers) isn't "charging stopped", and neither is a pause after which it charges again.
4. It waits up to 4 minutes for the charging to stop, plus 3 minutes for each point the battery started
   under the limit: from there it rightly charges on up to the limit first (about 85 s a point on this
   Mac).

Usually about 6–8 minutes (a few more from under the limit), at most about 28. The charger stays on
throughout; the battery gains a point or two, or up to the limit from under it. Idle sleep is blocked while it runs; a forced sleep (lid) stops the check, which restores the values
first.

**A busy Mac (2026-12-28, macOS 27.3.1, 26C91).** The first run on this build raised 80% to 90% and saw
879 mA of charging. While 80% was going back, the Mac used more than the charger gave (-357 mA, then
-1131 mA, at 84%); the check took that for the end of charging and gave up 60 s later. The preferences
already held 80%, and `battlimit` listed it again by 13:50, within 9 minutes. The check now tells the two
apart by the charger's input: near 0 W when macOS runs the Mac on its battery, well above it when the battery
helps. If a wait ends with the battery only helping, or the 10 minutes pass with the percentage standing
still, the check counts as cut short and runs again later, not as failed.

**Passed on 26C91 (2026-12-28, 19:43, after the helper update).** From 80% and not charging, the limit went up
to 90% and the battery charged at 4810 mA. With 80% put back, macOS listed it again 60 s later, at the
change from 81% to 82%, and the charging stopped (-878 mA, still plugged in). The limit switch is on again.
The battery charged at every reading until 80% was back, so the busy-Mac handling is still only tested
with fakes.

**What a PASS proves.** That writing these preferences as root changes macOS's own limit on this Mac,
that macOS then charges by it, and that putting them back restores both. A limit macOS reports without
the charging response is INCONCLUSIVE: a value read back alone doesn't show what macOS does with it. It
doesn't cover writing 100% (a Top up first did that live on 2026-12-21: §6), how far below
the limit macOS resumes, or limits below 80% (§1a).

**Before you start:** quit any other battery app (it may set the same limit); quit Plateau and stop the
helper service, as in §4, which also says where to run the commands with a downloaded app and how to start
the service again afterwards; charger connected; battery at 77–85% and not charging (with the 80%
limit holding, it sits at 78–80%); no Plateau change on record other than a macOS limit it holds for you
(`build/com.plateau.helper --record` shows "outstanding changes: none" or `macoslimit`). Every battery
reading while it waits must show the charger connected: an unplug, even a brief one, ends that wait as INCONCLUSIVE (the values are still restored).

```sh
make helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-4
sudo install -o root -g wheel -m 755 build/com.plateau.helper /var/tmp/plateau-verify-4/
build/com.plateau.helper --macos-limit
sudo /var/tmp/plateau-verify-4/com.plateau.helper --verify-macos-limit --i-understand
build/com.plateau.helper --macos-limit
```

Both `--macos-limit` lines are read-only. The first should say "holding 80%" (or your own limit), the second
the same limit again.

Exit codes:
- 0 PASS.
- 1 not run.
- 2 INCONCLUSIVE (macOS didn't take the new limit, or the battery didn't respond; values restored).
- 3 RESTORE FAILED: the preferences didn't read back as recorded. Run
  `sudo /var/tmp/plateau-verify-4/com.plateau.helper --reset`.
- 4 RESTORE NOT TAKEN: the preferences hold the original, but macOS still showed the raised limit 60 s
  after the battery's percent changed or charging stopped. Set it in System Settings → Battery;
  `--reset` can't help (its record is already cleared).
- 5 RESTORE NOT YET CONFIRMED: the preferences hold the original, but the watch ended (10-minute cap
  with no percent change, or the charger unplugged) before macOS showed it. It should follow at the next
  percent change: check `--macos-limit` later, and use System Settings if it doesn't.
- 130 stopped (values restored; if the stop came during the restore watch, macOS may take them only at
  the next percent change).

The log lists every `battlimit` entry and `CHLT` before, at the target and after, every battery reading
of both charging waits, and each change during the restore watch. A limit that snaps back to 80% may be
another battery app's background helper, which can outlive the app.

**Interruptions.** Ctrl-C, `kill` or closing Terminal stop the watch and go straight to the restore.
A crash or power loss mid-test leaves the higher limit in place with the original on record;
`--reset` puts it back, or set it in System Settings. A higher limit for a while is harmless.

## 5. Removal and rollback

Run commands that start with `build/` or `scripts/` in the project folder. If you downloaded Plateau, use the
copies on your Mac instead: `/Library/PrivilegedHelperTools/com.plateau.helper` for
`build/com.plateau.helper`, and
`sudo zsh -f /Applications/Plateau.app/Contents/Resources/Helper/uninstall-helper.sh`, with the same options,
for `sudo scripts/uninstall-helper.sh`.

| Goal | Command |
|---|---|
| See what Plateau has changed | `build/com.plateau.helper --record` (no root, read-only) |
| Undo any hardware change now | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset`, or after a verification run the same copy that ran it, e.g. `sudo /var/tmp/plateau-verify-4/com.plateau.helper --reset`. Any build from 2026-12-18 on reads older records; the copies in `-2` and `-3` predate the macOS-limit record, so don't use them for that. Exit 0: nothing left. Exit 1 with "Reset incomplete": the charger didn't read back on; run it again, then restart the Mac if it still fails. Exit 3: only macOS's Charge Limit couldn't be put back (set the limit in System Settings → Battery). Exit 4: nothing is recorded, but the charger key doesn't read its default (next row), or can't be read (from protocol 3 this includes a guessed entry from an unreadable record, cleared by `--reset` while the key couldn't be read): whether the charger is on can't be told. |
| The charger key reads "off" and nothing is recorded | `--record` shows a WARNING line. Quit every other battery app (one may have set it) and run `--record` again. If it still says so, restart the Mac; whether a restart resets the key hasn't been checked on this Mac. Plateau has no command that writes a key its record doesn't list; adding one is your decision. |
| Disable all writes, keep the helper | `sudo rm "/Library/Application Support/Plateau/helper-policy.json" && sudo launchctl kickstart -k system/com.plateau.helper`. With the consent file in place, Plateau runs a feature's check again by itself after a macOS update or a changed check (or when you ask), and a pass writes the policy again; to stop that, also remove `/Library/Application Support/Plateau/setup-consent.json` (installing or updating the helper from the app records it again) |
| Install, update or remove the helper from the app | **Hardware & Safety → Helper**: **Install helper**, **Update helper**, **Start helper**, **Remove helper**. Each asks for an administrator password in macOS's own dialog, then runs `Plateau.app/Contents/Resources/Helper/plateau-admin.sh` as root, which runs the install script below with `--yes --from` that folder, or the uninstall script. **Install helper**, **Update helper** and **Remove helper** are disabled while a discharge, Top up or calibration runs, because changing the helper stops it, and while a pause (yours or heat protection's) holds the limit or your limit is being put back. **Start helper** isn't. See §5a |
| Install the helper from Terminal | `make helper`, then `shasum -a 256 build/com.plateau.helper` as yourself, then `sudo scripts/install-helper.sh --consent <that checksum>`. `--consent` records that you agree to the checks (§2a); without it, and with no agreement kept from an earlier install, the helper runs no check. It refuses on a checksum mismatch. It writes the launchd file from its own copy and refuses if `scripts/com.plateau.helper.plist` differs from it, then checks both installed files against what it checked before starting the service. The checksum guards against installing a different build than the one you checked; it can't guard against someone who can already change files in your project folder, so review `git status` and `git diff` before running the script with `sudo` |
| Remove the helper completely | `sudo scripts/uninstall-helper.sh`: stops the daemon (which rolls back) and waits for it, runs `--reset`, and **stops without removing anything if the charger isn't confirmed back on**. It exits 3 when only macOS's limit is left, 4 when the charger key reads "off" with nothing recorded, 1 for any other failure; the app reads these and offers **Remove anyway** only for 3. Otherwise it prints `--record` and the charger key as evidence and deletes the binary, plist, socket and state, and the lock files (`locks/`, and the old names beside the record), keeping the daemon log and the `verify-*.log` evidence. The policy, the consent file and the check results (`checks/`) are kept, so a reinstall brings the same features back without a check (unless the stamp or a check's version changed); `--forget` deletes them too (the app's **Remove and forget the checks**) |
| Remove it although macOS's limit couldn't be put back | `sudo scripts/uninstall-helper.sh --accept-leftovers` (only when `--reset` exits 3; then set the limit in System Settings) |
| Remove it although the charger key reads "off" with nothing recorded | `sudo scripts/uninstall-helper.sh --accept-charger-warning` (only when `--reset` exits 4, after the row above) |
| Also remove the logs | `sudo scripts/uninstall-helper.sh --purge-logs` |
| Also remove app data | `sudo scripts/uninstall-helper.sh --user-data` |
| Remove the app | Remove the helper first (above), quit Plateau, then delete `/Applications/Plateau.app` (or wherever you put it) |
| Put macOS's Charge Limit back as it was | **Undo Plateau's change** in Charge Control (formerly Put back original; hidden while a pause, Top up or calibration has the limit changed, since ending that puts yours back), or `--reset` (above). Or set it by hand in System Settings → Battery |
| Last resort | Restart the Mac. With the helper installed, its startup rollback runs; without it, SMC behaviour after reboot is firmware-defined (unverified). |

### 5a. The app's password prompt

- **The password is the gate,** as `sudo` is in Terminal. Without it nothing runs as root. The one
  password at install also records consent to the setup checks; after that a feature comes on only
  through a pass of its check on this Mac (§2a). The policy file stays writable by root only.
- **macOS shows its own dialog.** On macOS 27 it ignores the text an app asks it to show, so the
  dialog reads "Allow administrator access for a script started by …?" and warns that Apple couldn't
  verify the script. Plateau says what it's about to do on the page before the dialog opens. The
  warning appears because Plateau isn't signed with a paid Apple Developer ID.
- **The scripts run as root from inside the app bundle, which your account can change.** Any program
  running as you could change those scripts, or replace the whole app (it's ad hoc signed, so there's
  no developer signature a replacement would have to match), and it would get root the next time you
  click **Install helper**, **Update helper**, **Start helper** or **Remove helper** and type your
  password. The SHA-256 check stops a different helper binary being installed; it doesn't stop a
  changed script, and a replaced app carries its own checksum. Running `sudo scripts/…` from the
  project folder has the same exposure. Plateau doesn't try to close this: a program running as you
  could replace the app whatever the app checked. What you can do: keep Plateau.app where the account
  you work in can't change it. `make install` copies it as you, so that copy is yours; and Plateau's
  helper talks only to administrator accounts, which can write to /Applications, so putting it there
  isn't enough on its own. Don't run software you don't trust, and treat the password prompt as the
  boundary: type your password only after clicking one of those buttons yourself.
- **A clean environment.** Run this way, the root shell inherits the caller's whole environment: on
  macOS 27.3 that included the user's `PATH`, with folders the user can write to ahead of `/usr/bin`.
  The root `/bin/sh` is bash 3.2, which also acts on variables such as `SHELLOPTS` and `PS4` before
  running anything. So the app starts `osascript` with only `PATH=/usr/bin:/bin:/usr/sbin:/sbin` in its
  environment, the command runs the script under `/usr/bin/env -i` with that `PATH`, and the script sets
  it again itself. This doesn't protect against a program that can already change the app bundle's
  scripts (above).
- **Nothing else starts meanwhile.** While an install, update, start or removal runs, including while
  the password dialog is open, Plateau refuses to start a discharge, Top up, calibration or pause, by hand
  or on a schedule, because restarting the helper would end it halfway.
- **Fixed arguments.** The app passes only a fixed action (`install`, `remove`, `start`), the 64-hex
  checksum it was built with, and the fixed flags `--accept-leftovers` and `--forget` (remove, each at
  most once). The script refuses anything else, and adds `--consent` itself when it installs.
- **No quarantine flag on the installed helper.** A downloaded app carries macOS's quarantine flag; the
  install script clears it on the copy it installs.

## 6. What was and wasn't run during development

- **Run:** the unit, scenario and fake-SMC tests (synthetic data only); SwiftUI snapshot rendering
  and an 8-second live launch, both in `--simulation-only` mode (no IOKit, SMC or helper access); the
  read-only SMC probes listed in §1; and syntax checks of the scripts and plists.
- **Run by the owner, with approval:** three `sudo` `--verify-adapter` runs (results in §1), each writing
  `CHIE` `08` and then `00`. These were the first SMC writes; the daemon's came later (below).
  - The first used the old 15 s version, from `/var/tmp/plateau-verify`. No log file was written: the log
    was opened before its folder existed (fixed since).
  - The second used the fixed version, from `/var/tmp/plateau-verify-2`; its log is complete.
  - The third used the torn-read fix, from `/var/tmp/plateau-verify-3`, and passed.
  Both root copies are still in `/var/tmp`. Removing them needs root.
- **Read-only recording:** a physical unplug and replug, sampled once a second as a normal user (§1).
- **Run by the owner on this Mac with earlier helper builds (protocols 1 to 3), 2026-12-18 to 21.** The
  dated results are in the project's `docs/HANDOFF-NEXT.md`.
  - `install-helper.sh` (2026-12-18, then reinstalls on 2026-12-20 and 21). The daemon has run since:
    socket `root:admin` 0660, and the launchd file the installer writes identical to the repo's.
    `launchctl kickstart -k` restarted it cleanly. `uninstall-helper.sh` and a reinstall ran on
    2026-12-18; the uninstall's own output, its `--reset` included, wasn't seen, only the state it left.
  - `--verify-macos-limit`: RESTORE FAILED on 2026-12-18 (macOS took the put-back at the next percent,
    after the check's 30 s watch), PASS on its rerun on 2026-12-21 (§1a).
  - `adapterControl` switched on, then a discharge from 80% to 75% through the daemon (2026-12-21).
  - With a discharge running (2026-12-21): quitting Plateau, a force quit (the heartbeat watchdog), a
    lid-closed sleep ("before sleep: charger switched back on"), SIGTERM (`kickstart -k`) and SIGKILL
    (the start-up rollback). Each put `CHIE` back to `00`, and the record ended empty.
  - `macOSChargeLimit` switched on; 85% set from Plateau, then 80% again; a Top up, which wrote 100% and
    put 80% back (2026-12-21).
  - `--power-sample` (2026-12-21): CPU, GPU and ANE power parsed. `powerMetrics` and `powerMode` were
    switched on afterwards.
  - `sudo pmset -c powermode 1`, then `2`, typed by hand on the charger (2026-12-21): each read back, and
    the battery's mode stayed 0. Read-only `pmset -g custom` had shown `powermode` per source (Battery
    0, AC 2, 2026-12-20).
  - A long lid-closed sleep (2026-12-21): the sleep latch's 300 s timeout was logged during a maintenance
    DarkWake.
- **Run by the owner on this Mac with the one-password setup build (protocol 4), 2026-12-22.** Installed
  and later updated from the app's own Install and Update buttons (`plateau-admin.sh` run as root, one
  password each). Consent was written, and the daemon ran its setup checks by itself: the charger switch,
  macOS's Charge Limit, the power sample (the daemon's own `powermetrics` call) and Energy Mode at check
  version 1 (the daemon's own `pmset powermode` calls) passed; the MagSafe light check failed, and that
  feature was removed. Only each check's result was read back, not its lines.
- **Run by the owner on this Mac with the 0.2.0 build (protocol 6), 2026-12-23.** Updated from the app.
  All four setup checks passed: the charger switch, macOS's Charge Limit, the power sample and Energy Mode
  at check version 2.
- **Run by the owner on this Mac with 0.3.0 (protocol 7), 2026-12-24.** Updated from the app. Setting 70% from
  Plateau, pausing and resuming, quitting and force quitting during a pause, a limit chosen in System Settings
  during one, a short sleep during one, and Charge to Full Now during one: the results are in §1a.
- **Not recorded as run on this Mac:**
  - The no-limit form of macOS's limit check.
  - The app's Start and Remove buttons.
  - Heat protection, calibration and keep awake. For pauses: one under 82%, a whole night's sleep, and sleep
    with the lid closed. Limits under 70%.
  - A real "has powered on" message, `--reset` typed by hand or asking a running service, the daemon's
    exit when a check holds its lock, its SMC retry loop, its exit status 3 after an incomplete SIGTERM
    rollback, the idle-sleep refusal, the refusal to switch off without sleep notifications, and the
    battery floor acting on real hardware.
  Their decisions that live in testable code (exit codes, retries, refusals, file checks, the socket's
  cap and deadline) are covered by the synthetic tests.
- `--macos-limit` and `--read-keys` (both read-only, no root) were run. The scripts were also reviewed
  and syntax-checked (`zsh -n`, `plutil -lint`). The new reader was checked read-only against `ioreg`
  on this Mac (same current and refresh time).
