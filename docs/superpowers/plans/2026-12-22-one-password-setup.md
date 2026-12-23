# One-password setup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After one password at install, the helper itself checks each consented feature on this Mac when the app asks and conditions allow, and switches on what passes, with no Terminal step ever.

**Architecture:** Core gains the setup vocabulary (features, consent, check records, protocol 4 requests). The helper gains a policy writer, a record store and an in-process check runner that `HelperService` owns; the existing checks become callable inside the daemon, plus a no-limit form of the macOS-limit check and a new Energy Mode check. The install script writes the consent file; removal keeps results unless told to forget. The app gains a scheduler that picks the next check, the setup rows, a popover banner, notifications and new wording.

**Tech Stack:** Swift 6.4 in Swift 6 language mode (since 2026-12-22), Swift Testing, Makefile + swiftc (Command Line Tools only), zsh scripts.

**Spec:** `docs/superpowers/specs/2026-12-22-one-password-setup-design.md` (approved 2026-12-22). Background: `docs/superpowers/specs/2026-12-21-in-app-helper-design.md` (stage 1, built), `docs/SAFETY.md`.

## Global Constraints

- No new dependencies, no network, Command Line Tools build. `make test` must stay green after every task (it also runs `zsh -f scripts/test-admin.sh`).
- Strict concurrency stays at 0 diagnostics: the typecheck command in `docs/HANDOFF-NEXT.md` ("For developers").
- No test touches `/Library`, the real SMC, `pmset` or the real socket: helper tests use `FakeSMC`, `FakeMacOSLimit`, temp folders and `HelperStateStore(path:requireRootOwner: false)`; script tests use `--dry-run`.
- Policy file rules stay: root-owned, not writable by group/others, `verifiedOn` = `MachineIdentity.current.stamp` per mechanism (`WritePolicy.load`, `PolicyLoader.load`).
- Socket access stays root or admin group (`PeerAuth.isAuthorized`). `HelperIPC.protocolVersion` becomes **4**.
- Consented features, fixed list, in this order: `powerMetrics`, `powerMode`, `adapterControl`, `macOSChargeLimit`, `magsafeLED`. `lowPowerMode` and `chargeInhibit` are never checked or enabled by the helper. (Since then `magsafeLED` left the list, on 2026-12-22, and the helper reads and ignores `lowPowerMode` and `chargeInhibit` in a policy, from 2026-12-22 and 2026-12-23.)
- A check starts only at the app's request (`runCheck`); at most one runs; one start per feature per 60 minutes unless its stamp or check version changed.
- Values pinned by the spec: adapter check battery ≥ 30%; limit-on form raises by 10 with 5 points headroom; no-limit form needs plugged in, charging ≥ 100 mA, battery ≥ 85%, sets 80%; LED confirmation valid for 10 minutes; conditions held 2 minutes before the app asks.
- Copy follows `docs/design-language.md`; words in this plan marked "exact" are fixed by the spec.
- Commits carry no attribution lines. Push to `origin main` is authorized; fast-forward the `helper-next` worktree after each push.

## Review Focus

1. **Sleep or lid closed during a check:** the check stops, restores before the Mac sleeps, and its record says "stopped", not "failed" (test in Task 8).
2. **Plateau quits or crashes during a check:** the helper notices the lost heartbeat, stops the check restore-first, and records "stopped" (test in Task 8).
3. **Charger unplugged during a check:** the check ends restore-first; the record is "refused: plug in the charger" so the scheduler tries again when plugged in, never "failed" (tests in Tasks 4 and 12).
4. **Helper killed during a limit check:** start-up puts macOS's limit back to what the check found, from the record (test in Task 5).
5. **macOS updated while Plateau holds its own limit:** features load off by stamp, and every re-check runs without a manual step because Plateau's own recorded limit doesn't block it (tests in Tasks 4 and 12).

---

## Part A: helper (code and tests with fakes)

### Task 1: Setup vocabulary and protocol 4

**Files:**
- Create: `Sources/Core/SetupCheck.swift`
- Modify: `Sources/Core/HelperProtocol.swift` (commands, request fields, response field, version 4)
- Test: `Sources/Tests/SetupCheckTests.swift`

**Interfaces:**
- Produces:
  - `public enum SetupFeature: String, Codable, CaseIterable, Sendable { case powerMetrics, powerMode, adapterControl, macOSChargeLimit, magsafeLED }` with `public var checkVersion: Int` (all 1 now) and `public static let noLimitFormApproved = false` (flipped in Task 15).
  - `public enum CheckResultKind: String, Codable, Sendable { case passed, failed, refused, stopped, restoring }`
  - `public struct CheckRecord: Codable, Equatable, Sendable { feature: SetupFeature; result: CheckResultKind; detail: String?; stamp: String; checkVersion: Int; helperSource: String; finishedAt: Date; lines: [String]; switchedOffByYou: Bool }` with `func stillCounts(stamp: String) -> Bool` (passed, same stamp, same `feature.checkVersion`).
  - `public struct SetupConsent: Codable, Equatable, Sendable { var features: [SetupFeature] }`; decoding drops unknown names; `static let path = "/Library/Application Support/Plateau/setup-consent.json"`.
  - `public struct RunningCheck: Codable, Equatable, Sendable { feature: SetupFeature; startedAt: Date; lines: [String] }`
  - `public struct SetupFeatureState: Codable, Equatable, Sendable { feature: SetupFeature; consented: Bool; record: CheckRecord? }`
  - `public struct SetupStatus: Codable, Equatable, Sendable { running: RunningCheck?; features: [SetupFeatureState] }`
  - `HelperRequest.Command` adds `runCheck, stopCheck, checkStatus, switchOff, confirmLED`; `HelperRequest` adds `setupFeature: SetupFeature?`, `ledLooked: Bool?`; `HelperResponse` adds `setup: SetupStatus?`; `HelperIPC.protocolVersion = 4`.

- [ ] **Step 1: Write the failing tests** in `SetupCheckTests.swift`, suite "Setup vocabulary":
  - `consentDropsUnknownNames`: decoding `{"features":["adapterControl","lowPowerMode","bogus"]}` gives `[.adapterControl]`.
  - `recordCountsOnlyOnThisMacAndCheckVersion`: a `.passed` record with stamp `"Mac16,7 macOS 26C62"` and `checkVersion: 1` → `stillCounts(stamp: "Mac16,7 macOS 26C62") == true`, `"Mac16,7 macOS 27A1"` → false; with `checkVersion: 0` → false; a `.failed` record → false.
  - `protocolIsFour`: `HelperIPC.protocolVersion == 4`; a `HelperRequest(command: .runCheck, setupFeature: .adapterControl)` round-trips through JSON.
  - `olderRequestShapeStillDecodes`: a protocol-4 `{"protocolVersion":4,"command":"status"}` decodes with `setupFeature == nil`.
  - `consentOrderIsTheSpecs`: `SetupFeature.allCases == [.powerMetrics, .powerMode, .adapterControl, .macOSChargeLimit, .magsafeLED]`.
- [ ] **Step 2: Run** `make test` → FAIL: `SetupFeature` not found.
- [ ] **Step 3: Implement** the types above in `SetupCheck.swift` and the protocol additions (`HelperRequest.init` gains `setupFeature: SetupFeature? = nil, ledLooked: Bool? = nil`; `HelperResponse.init` gains `setup: SetupStatus? = nil`). Update `EncodingGoldenTests` only where protocol 3 → 4 changes a golden, and say so in the commit message.
- [ ] **Step 4: Run** `make test` → all pass.
- [ ] **Step 5: Commit** `git commit -m "Setup vocabulary and helper protocol 4: features, consent, check records, five setup requests"`

### Task 2: Policy writer and setup store

**Files:**
- Create: `Sources/Helper/SetupStore.swift`
- Test: `Sources/Tests/SetupStoreTests.swift`

**Interfaces:**
- Consumes: Task 1 types; `WritePolicy`, `PolicyLoader.load(path:folderMustBeRoot:identity:)`, `FileTrust`.
- Produces: `final class SetupStore` with `init(folder: String = "/Library/Application Support/Plateau", requireRoot: Bool = true)` and:
  - `func consent() -> SetupConsent?` (nil unless the file is root-owned and not group/other-writable when `requireRoot`)
  - `func record(_ f: SetupFeature) -> CheckRecord?`, `func save(_ r: CheckRecord) throws` (`checks/<feature>.json`)
  - `func enable(_ f: SetupFeature, evidence: String, stamp: String) throws` and `func disable(_ f: SetupFeature) throws`: merge one key into `helper-policy.json`, keep every other key, `evidence` and `verifiedOn`; write a temp file in the same folder, chmod 644, chown 0:0 when `requireRoot`, rename into place.
  - `func status(running: RunningCheck?) -> SetupStatus`

- [ ] **Step 1: Write the failing tests** (temp folder, `requireRoot: false`), suite "Setup store":
  - `enableMergesOneKey`: start from a policy with `adapterControl: true` and its evidence; `enable(.macOSChargeLimit, evidence: "checked by Plateau on this Mac, 2026-12-22, PASS", stamp: "Mac16,7 macOS 26C62")` → decoded file has both `true`, both evidence entries, `verifiedOn["macOSChargeLimit"] == "Mac16,7 macOS 26C62"`; mode is `0o644`.
  - `enableWithNoPolicyCreatesIt`: no file → file with only that key on.
  - `disableKeepsTheRest`: `disable(.adapterControl)` → `adapterControl == false`, `macOSChargeLimit` untouched.
  - `writtenPolicyLoadsAsEnabled`: after `enable`, `WritePolicy.load(data:ownerUID: 0, mode: 0o644, identity:)` with the same stamp reports it on.
  - `consentNeedsRootWhenRequired`: with `requireRoot: true` a file owned by the test user → `consent() == nil`.
  - `recordsRoundTrip`: `save` then `record(_:)` returns the same `CheckRecord`.
- [ ] **Step 2: Run** `make test` → FAIL: `SetupStore` not found.
- [ ] **Step 3: Implement** `SetupStore`. A new file in `Sources/Helper` is compiled into the tests automatically (`HELPER_TESTABLE` is every helper file except the three wiring files).
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Helper: setup store writes one policy entry at a time, keeps check records, reads consent"`

### Task 3: Plateau's own macOS limit doesn't block a check (call 1)

**Files:**
- Modify: `Sources/Helper/SMCController.swift` (new `func outstandingChanges(ignoringMacOSLimit: Bool) -> [String]`)
- Modify: `Sources/Helper/AdapterVerification.swift:112`, `Sources/Helper/MacOSLimitVerification.swift:105` (the LED sequence gets the same rule when Task 9 moves it)
- Test: `Sources/Tests/AdapterVerificationTests.swift`, `Sources/Tests/MacOSLimitTests.swift`

**Interfaces:**
- Produces: `SMCController.outstandingChanges(ignoringMacOSLimit:)`. The adapter check (and the LED sequence, Task 9) refuses only on outstanding changes other than `macoslimit`. The limit check starts from the preferences as they are and restores exactly those values; when `.macOSLimit` was already recorded, the record's `macOSLimitOriginal` (the person's own limit) is the same before and after the check.

- [ ] **Step 1: Write the failing tests:**
  - `AdapterVerificationTests.runsWithPlateausOwnLimitRecorded`: controller whose record lists `macoslimit` only → outcome is not `.refused`, and the fake check reaches its baseline phase.
  - `AdapterVerificationTests.stillRefusesOtherOutstandingChanges`: record lists `adapter` → `.refused`.
  - `MacOSLimitTests.checkFromPlateausLimitKeepsThePersonsOriginal`: record dirty `macoslimit` with original 80 and written 85, preferences at 85, battery 86% not charging → check raises to 95, restores 85; afterwards the record still lists `macoslimit` with `macOSLimitOriginal.limit == 80` and `macOSLimitWritten.limit == 85`.
- [ ] **Step 2: Run** `make test` → the three fail as described.
- [ ] **Step 3: Implement.** The limit check saves the record's macOS-limit fields before its first write and puts them back with its restore.
- [ ] **Step 4: Run** `make test` → pass, including every existing check test.
- [ ] **Step 5: Commit** `git commit -m "Checks: Plateau's own held macOS limit no longer blocks the charger, LED or limit check"`

### Task 4: The no-limit form of the macOS-limit check

**Files:**
- Modify: `Sources/Helper/MacOSLimitVerification.swift`
- Modify: `Sources/Helper/Verification.swift` (`macOSLimit()` prints the form and its PASS meaning)
- Test: `Sources/Tests/MacOSLimitTests.swift`

**Interfaces:**
- Produces: `enum Form: String { case limitOn, noLimit }`; `Report.form: Form?`; `Environment.allowNoLimit: Bool` (default `true` for the CLI). The form is `.noLimit` when `readLimit().reading == .none`. Constants: `noLimitTarget = 80`, `noLimitMinimumPercent = 85`.

- [ ] **Step 1: Write the failing tests** (fake limit and battery, as the existing ones):
  - `noLimitPassesWhenChargingStopsThenResumes`: reading `.none`, plugged, 200 mA, 88% → writes `MCLValues(featureState: 1, limit: 80)`; fake battery stops charging after the write and resumes after the restore → `.pass`, `form == .noLimit`, preferences back to the original `featureState`/`limit` exactly.
  - `noLimitRefusesBelow85`: 84% → `.refused` mentioning 85%.
  - `noLimitRefusesWhenNotCharging`: 40 mA → `.refused`.
  - `noLimitInconclusiveWithoutTheStop`: charging never stops after the write → `.inconclusive`, restore done.
  - `noLimitUnpluggedMidwayRestoresFirst`: unplug after the write → restore happens, outcome `.inconclusive("charger disconnected")` (Review Focus 3).
  - `noLimitNotOfferedUnlessAllowed`: `allowNoLimit: false`, reading `.none` → `.refused("…limit…")`.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement** the second form inside `run()`, sharing the restore, record and stop logic with the limit-on form; PASS needs macOS reporting 80%, a fresh gauge refresh at ≤ `notChargingMA`, macOS reporting no limit again, and a fresh refresh at ≥ `chargingMA`.
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "macOS limit check: a no-limit form (sets 80%, expects charging to stop, removes it, expects it back)"`

### Task 5: A limit check's restore is followed to the end (call 3)

**Files:**
- Modify: `Sources/Helper/SMCController.swift` (`HelperState` gains `checkRestore: MCLValues?`, encoded only when set; `rollBack(why: "startup")` re-applies it)
- Modify: `Sources/Helper/MacOSLimitVerification.swift` (sets `checkRestore` before its first write, clears it once macOS reports the original)
- Test: `Sources/Tests/MacOSLimitTests.swift`, `Sources/Tests/RollbackRecordGoldenTests.swift`

**Interfaces:**
- Produces: `SMCController.followCheckRestore(readLimit: () -> SystemChargeLimit) -> Bool` (re-writes `checkRestore` if the preferences differ, returns true once macOS reports it and clears the marker). The runner (Task 8) calls it every 60 s while a record is `.restoring`.

- [ ] **Step 1: Write the failing tests:**
  - `startUpRestoresAnInterruptedCheck` (Review Focus 4): record with `checkRestore = (1, 80)` and preferences at 90 → after `rollBack(why: "startup")` the preferences read `(1, 80)` and a notification was posted.
  - `followUntilMacOSTakesIt`: `checkRestore` set, fake `readLimit` reports 90 twice then 80 → `followCheckRestore` returns false, false, true; marker cleared after the third.
  - Golden: a record without `checkRestore` encodes byte-for-byte as before.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.** The 10-minute cap stays for the CLI; the in-daemon runner turns `restoreNotApplied`/`restoreUnconfirmed` into a `.restoring` record and follows it.
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Helper: a limit check's restore survives a crash and is followed until macOS takes it"`

### Task 6: Energy Mode and power-sample checks

**Files:**
- Create: `Sources/Helper/PowerModeVerification.swift`
- Test: `Sources/Tests/PowerModeVerificationTests.swift`

**Interfaces:**
- Consumes: `EnergyMode`, `EnergyModeReading.parse(_:)` (Core), `PowerSourceScope`.
- Produces: `struct PowerModeVerification { read: () -> EnergyModeReading?; set: (EnergyMode, PowerSourceScope) throws -> Int32; func run() -> (passed: Bool, detail: String) }` and `enum PowerSampleCheck { static func passed(_ s: PowerSample) -> Bool }` (true when `cpuMilliwatts` and `gpuMilliwatts` are both non-nil).

- [ ] **Step 1: Write the failing tests:** `setsADifferentModeOnEachSourceAndPutsItBack` (fake reading charger High, battery Automatic → sets each to a different mode, reads back, restores both, final reading equals the first, passed); `failsWhenReadBackDiffers`; `restoresEvenWhenTheSecondSetFails`; `powerSamplePassesOnlyWithCpuAndGpu`.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.** Never `-a`; a different mode means any of `EnergyMode.allCases` other than the current one for that source.
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Checks: Energy Mode set-and-restore on each source; power sample passes with CPU and GPU readings"`

### Task 7: The check runner inside the helper

**Files:**
- Create: `Sources/Helper/SetupCheckRunner.swift`
- Modify: `Sources/Helper/HelperService.swift` (owns the runner; handles the five requests; `apply`, `setMacOSLimit`, `restoreMacOSLimit`, `setEnergyMode`, `setLowPowerMode` refuse with "A setup check is running on this Mac" while one runs; `reset` stops the check first)
- Modify: `Sources/Helper/SMCController.swift` (`func reloadPolicy()` via `PolicyLoader.load`, injectable loader for tests)
- Test: `Sources/Tests/SetupCheckRunnerTests.swift`

**Interfaces:**
- Consumes: Tasks 1–6.
- Produces:
  - `typealias SetupCheck = (_ stop: StopRequest, _ log: @escaping (String) -> Void) -> SetupCheckOutcome`
  - `enum SetupCheckOutcome: Equatable { case passed(evidence: String), failed(String), refused(String), stopped(String), restoring(String) }`
  - `final class SetupCheckRunner` with `init(store: SetupStore, checks: [SetupFeature: SetupCheck], stamp: String, helperSource: String, clock: () -> Date, start: (@escaping () -> Void) -> Void)` (the daemon passes a background-thread launcher; tests run inline), `func run(_ f: SetupFeature) -> String?` (nil = started, else why not), `func stop(why: String)`, `var running: RunningCheck?`, `func switchOff(_ f: SetupFeature, undo: () -> Bool) -> String?`, `func confirmLED(looked: Bool) -> String?`, `func status() -> SetupStatus`. Progress lines kept to the last 200.
  - On `.passed`: `store.enable(f, evidence:, stamp:)`, then the service calls `controller.reloadPolicy()`.

- [ ] **Step 1: Write the failing tests** (fake checks as closures, temp store), suite "Setup checks in the helper":
  - `refusedWithoutConsent`: no consent file → `run(.adapterControl)` returns a reason containing "agreed"; nothing ran.
  - `refusedForAFeatureNotConsented`: consent `[.powerMetrics]` → `run(.adapterControl)` refused.
  - `oneAtATime`: a blocking fake check running → second `run` refused.
  - `passSwitchesOnAndReloads`: passing fake → policy file has the key, record `.passed` with this stamp, `HelperService` reply's `policy.adapterControl == true`.
  - `onceAnHour`: a second `run` 59 minutes after the first start refused; at 61 minutes allowed; with the stamp changed in between, allowed at once.
  - `applyRefusedWhileChecking`: `process(apply…)` during a check → `ok == false`, error "A setup check is running on this Mac".
  - `switchOffUndoesThenDisables`: `undo` closure called before `disable`; record `switchedOffByYou == true`; if `undo` returns false, nothing disabled and the reply says why.
  - `runAfterSwitchOffIsAllowed` (call 2): `run` after `switchOff` starts the check and clears `switchedOffByYou` on its result.
  - `ledNeedsARecentSequence`: `confirmLED(looked: true)` without a `.passed` LED sequence record from the last 10 minutes → refused; with one → `magsafeLED` on; `looked: false` → stays off, record `.failed("You said the light didn't match")`.
  - `unpluggedIsRefusedNotFailed` (Review Focus 3): a check returning `.refused("plug in the charger first")` → record `.refused`, no `.failed`.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement** the runner and the service wiring. `checkStatus` and the four others are allowed from any authorised caller, also while another user holds control (they don't change the charge state; `runCheck` is refused while another user holds control).
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Helper: runs consented setup checks itself, one at a time, and switches on what passes"`

### Task 8: Checks stop safely on sleep, lost app, and shutdown

**Files:**
- Modify: `Sources/Helper/HelperService.swift` (`watchdogTick`, `systemWillSleep`, `willSleep`, `terminate`)
- Test: `Sources/Tests/SetupCheckRunnerTests.swift`

**Interfaces:**
- Consumes: Task 7. Produces: no new names; behaviour only.

- [ ] **Step 1: Write the failing tests:**
  - `sleepStopsTheCheckFirst` (Review Focus 1): during a running fake check, `systemWillSleep(now:)` → the check's stop was requested before `prepareForSleep`; record `.stopped("the Mac went to sleep")`.
  - `lostAppStopsTheCheck` (Review Focus 2): no request for `heartbeatTimeout + 1` s during a check → `watchdogTick` stops it; record `.stopped("Plateau stopped answering")`.
  - `terminateWaitsForTheRestore`: `terminate(why:)` during a check stops it and waits for the fake's restore before rolling back.
  - `restoringIsFollowed`: a `.restoring` outcome → each `watchdogTick` 60 s apart calls `followCheckRestore` until it returns true, then the record becomes `.failed("macOS took the limit back late")`. (Inconclusive, not a pass.)
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.** A check counts as app contact only through requests from the app (`checkStatus` polls refresh `lastContact`).
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Helper: a setup check stops restore-first on sleep, a lost app and shutdown; a slow limit restore is followed"`

### Task 9: LED sequence and daemon wiring

**Files:**
- Create: `Sources/Helper/LEDSequence.swift` (the colour sequence, testable; `Verification.led()` calls it)
- Modify: `Sources/Helper/HelperDaemon.swift` (build the five real `SetupCheck`s from the existing environments, an idle-sleep assertion while one runs, `runCheck` replies at once with "started")
- Test: `Sources/Tests/LEDSequenceTests.swift`

**Interfaces:**
- Consumes: Tasks 3–8. The no-limit form is allowed in the daemon only when `SetupFeature.noLimitFormApproved`.
- Produces: `enum LEDSequence { static func run(ctl: SMCController, stop: StopRequest, wait: (TimeInterval) -> Void, log: (String) -> Void) -> Bool }`: true only when green, orange and off were each written and read back and the original byte read back at the end; it refuses (false) on outstanding changes other than `macoslimit`.

- [ ] **Step 1: Write the failing tests** (`FakeSMC` with `ACLC`): `allColoursReadBackAndOriginalRestored` → true, `ACLC` back to its first byte; `aReadBackMismatchFails` (fake returns a different byte for orange) → false, original restored; `refusesOnAnOutstandingChargerChange` → false, nothing written.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement** `LEDSequence`; make `Verification.led()` use it; wire the daemon. The LED setup check saves a `.passed` sequence record only when `run` returned true; `confirmLED` (Task 7) makes the switch.
- [ ] **Step 4: Run** `make test`, `make app`, and the strict-concurrency typecheck → all clean.
- [ ] **Step 5: Commit** `git commit -m "Helper daemon: wires the real checks, holds the Mac awake during one; LED sequence tested on its own"`

### Task 10: Consent at install; removal keeps results

**Files:**
- Modify: `scripts/install-helper.sh` (`--consent` writes `setup-consent.json`, root:wheel 644, fixed list)
- Modify: `scripts/plateau-admin.sh` (`install` passes `--consent`; `remove [--accept-leftovers] [--forget]`)
- Modify: `scripts/uninstall-helper.sh` (keeps `helper-policy.json`, `setup-consent.json`, `checks/` unless `--forget`)
- Modify: `Sources/App/AppModel+HelperSetup.swift` (`HelperAction.remove(acceptLeftovers:forget:)`, install prompt text)
- Test: `scripts/test-admin.sh`, `Sources/Tests/HelperSetupTests.swift`, `Sources/Tests/AdminPromptTests.swift`

- [ ] **Step 1: Write the failing tests:**
  - `test-admin.sh`: `install <sha>` dry-run line contains `--consent`; `remove --forget` and `remove --accept-leftovers --forget` accepted; `remove --bogus` → usage, exit line 2.
  - `HelperSetupTests.installPromptSaysItChecks`: `AppModel.adminRequest(for: .install).prompt == "Plateau wants to install its helper. It will test each charging feature on this Mac and switch on the ones that pass."` (exact).
  - `HelperSetupTests.removeAndForgetPassesTheFlag`: `.remove(acceptLeftovers: false, forget: true)` arguments `== ["remove", "--forget"]`.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.** The consent list in the script is exactly `powerMetrics powerMode adapterControl macOSChargeLimit magsafeLED`. Removal's last line says what was kept: "Kept your checks' results, so installing again switches the same features back on." The Helper section's Remove confirmation gains **Remove and forget the checks**.
- [ ] **Step 4: Run** `make test` → pass (Swift tests and "admin script: N cases passed").
- [ ] **Step 5: Commit** `git commit -m "Install records consent to the checks; removing the helper keeps their results unless told to forget"`

## Part B: app

### Task 11: The app reads setup status and drives the helper

**Files:**
- Create: `Sources/App/AppModel+Setup.swift`
- Modify: `Sources/App/AppModel.swift` (poll `checkStatus` with the status poll while connected; `helperBusy` also true while a check runs, so discharge, Top up, calibration and schedule tasks don't start; no lost-contact warning while "checking")
- Modify: `Sources/Tests/HelperIntegrationTests.swift` (`FakeMac` answers the five requests from a scripted `SetupStatus`)
- Test: `Sources/Tests/SetupAppTests.swift`

**Interfaces:**
- Produces on `AppModel`: `var setup: SetupStatus?`, `func requestCheck(_ f: SetupFeature)`, `func stopCheck()`, `func switchOff(_ f: SetupFeature)`, `func answerLED(looked: Bool)`, `var setupCheckRunning: SetupFeature?`.

- [ ] **Step 1: Write the failing tests:** `statusArrivesWithThePoll`; `noDischargeWhileChecking` (a discharge request during a running check is refused with the helper-busy reason); `noLostContactWarningWhileChecking`; `stopSendsStopCheck`; `switchOffSendsSwitchOff`.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "App: reads setup status from the helper and holds back changes while a check runs"`

### Task 12: The setup scheduler

**Files:**
- Create: `Sources/Core/SetupScheduler.swift`
- Modify: `Sources/App/AppModel+Setup.swift` (call it each tick while connected and the app runs)
- Test: `Sources/Tests/SetupSchedulerTests.swift`

**Interfaces:**
- Produces: `public struct SetupScheduler { public mutating func next(status: SetupStatus, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?, busy: Bool, stamp: String, now: Date) -> SetupFeature? }` and `public static func waiting(for f: SetupFeature, battery: BatterySnapshot?, macOSLimit: SystemChargeLimit?) -> String?` (the condition in words, nil when met).

- [ ] **Step 1: Write the failing tests:**
  - `orderIsMetricsModeAdapterLimitLED`: nothing checked, all conditions met for 2 minutes → `.powerMetrics`, then (after it's passed) `.powerMode`, `.adapterControl`, `.macOSChargeLimit`. `.magsafeLED` is never returned (it needs the person; the row asks).
  - `waitsTwoMinutesOfConditions`: plugged in at 119 s → nil; at 121 s → `.adapterControl`.
  - `adapterWaitsForCharger`: unplugged → nil; `waiting(for: .adapterControl…) == "Waiting: plug in the charger"` (exact).
  - `limitOnFormConditions`: limit 80, battery 82%, plugged, not charging → offered; battery 95% → `waiting == "Waiting: the battery needs to be between 80% and 85%"`.
  - `noLimitFormOnlyWhenApproved`: reading `.none`, 88%, charging 300 mA → nil while `noLimitFormApproved == false`, with `waiting == "Waiting: Plateau can't check this yet on a Mac with no limit set"`.
  - `failedIsNotRetried`, `refusedIsRetriedWhenConditionsReturn`, `switchedOffIsLeftAlone`, `nothingWhileBusy`.
  - `macOSUpdateRechecksWithPlateausLimitHeld` (Review Focus 5): records `.passed` with an old stamp, Plateau's limit held → `next` returns `.adapterControl` once its conditions hold.
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Commit** `git commit -m "Setup scheduler: one check at a time, in order, once its conditions have held for two minutes"`

### Task 13: Screens, banner, notifications and wording

**Files:**
- Create: `Sources/App/SetupSection.swift` ("Setting up on this Mac", under the Helper section; LED confirmation sheet)
- Modify: `Sources/App/AppModel+HelperPrompt.swift` (popup copy), `Sources/App/PopoverView.swift` (banner), `Sources/App/NotificationDispatcher.swift`, `Sources/App/OtherPages.swift`, `Sources/App/SnapshotRenderer.swift`
- Test: `Sources/Tests/SetupScreenTests.swift`, `Sources/Tests/HelperPromptTests.swift`

**Interfaces:**
- Produces: `enum SetupRow { static func words(_ s: SetupFeatureState, running: RunningCheck?, waiting: String?, now: Date) -> String; static func title(_ f: SetupFeature) -> String }`.

- [ ] **Step 1: Write the failing tests:**
  - Popup (exact): `HelperPrompt.what == "Plateau can watch your battery on its own. To control charging it installs a small helper that runs as administrator; macOS asks for your password once."` and `HelperPrompt.nothingYet` replaced by `HelperPrompt.afterwards == "Afterwards Plateau tests each feature on this Mac when it can (for example, it switches the charger off for a minute and back on) and turns on the ones that pass. You'll see each test as it runs, and you can stop it."`; update `wordingSaysWhatItDoesAndWhereToFindItLater` accordingly.
  - Row words: passed on 22 Dec → `"On, checked 22 Dec"`; failed → `"Didn't pass: <detail>"`; switched off → `"Off: you switched it off"`; stale stamp → `"macOS was updated: checking again"`; running 2 minutes into the adapter check → `"Checking… 2 of 5 minutes"`; waiting → the scheduler's words.
  - Notification texts: `"Charger control is on: it passed its check on this Mac"` and `"Charger control didn't pass its check: see Hardware & Safety"` (exact), with the feature title substituted for other features.
  - Popover banner text while running: `"Checking charger control on this Mac"` (exact for `adapterControl`).
- [ ] **Step 2: Run** `make test` → FAIL.
- [ ] **Step 3: Implement** the section (rows with **Stop**, **Check again**, **Check and switch on**, **Switch off**), the banner with **Stop** in the mode-banner slot, notifications through the existing dispatcher, the LED sheet ("Watch the MagSafe light", then "Did it go green, orange, then off?" with Yes / No). Add renders: setup section mid-check, all on, one failed; popover with the banner; light and dark.
- [ ] **Step 4: Run** `make test`, `make app`, render snapshots, read each new render.
- [ ] **Step 5: Commit** `git commit -m "App: Setting up on this Mac rows, popover banner, notifications and the popup's new wording"`

### Task 14: README, SAFETY and handoff

**Files:**
- Modify: `README.md` ("Turn on charge control" becomes what the app does after the one password; the `--verify-*` and hand-written policy steps move under "For developers"; "Removing Plateau" mentions **Remove and forget the checks**)
- Modify: `docs/SAFETY.md` (new section from the spec's Security part, replacing "only root can switch writes on"; the no-limit form marked unproven until Task 15)
- Modify: `docs/HANDOFF-NEXT.md` (stage 2 entry, live-run steps from Tasks 15 and 16)

- [ ] **Step 1:** Write them, with screenshots from Task 13.
- [ ] **Step 2: Run** `make test` (no code change expected) and check every README image path exists.
- [ ] **Step 3: Commit** `git commit -m "Docs: one-password setup in the README, the new safety argument in SAFETY.md"`, push, fast-forward `helper-next`.

Then the whole-branch review (executing-plans' final review), before any live run.

## Part C: on the owner's Mac (owner present; each step waits for their approval)

### Task 15: Supervised run of the no-limit form

- [ ] Owner switches macOS's limit off in System Settings → Battery, charges above 85%, then runs from a root-owned copy (`docs/SAFETY.md` §4): `sudo /var/tmp/plateau-verify-N/com.plateau.helper --verify-macos-limit --i-understand`. An independent read-only recorder logs `pmset -g battlimit` and battery current every 10 s.
- [ ] PASS → set `SetupFeature.noLimitFormApproved = true`, record the run in SAFETY.md, commit "Approve the no-limit form after its supervised PASS on Mac16,7"; anything else → leave it false and report.

### Task 16: Live run

- [ ] Owner: **Update helper** in the app (one password). Expect the consent file, the kept policy, protocol 4.
- [ ] Watch the scheduler run `powerMetrics`, `powerMode`, `adapterControl` and `macOSChargeLimit`, each switching on; stop one midway (restored, record "stopped"); switch one off and back on; remove the helper and install it again (features back without a check); confirm the LED from the sheet.
- [ ] Record results in `docs/HANDOFF-NEXT.md`.
