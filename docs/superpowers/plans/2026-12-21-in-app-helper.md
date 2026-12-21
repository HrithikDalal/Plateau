# In-app helper, stage 1 (helper buttons) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install, update, start and remove Plateau's root helper from the Hardware & Safety page, through macOS's own password prompt, with no Terminal and no build step for the person using the app.

**Architecture:** The app bundle carries the helper binary and its scripts in `Contents/Resources/Helper/`, and the helper's SHA-256 is compiled into the app. Each button runs one fixed root script, `plateau-admin.sh <action>`, through `osascript` (`do shell script … with administrator privileges`). The script wraps the existing install and uninstall scripts and ends with a machine-readable exit line. The app sees the outcome through an `AdminRunner` protocol, which the tests replace with a fake.

**Tech Stack:** Swift 6.4 in Swift 5 mode (swiftc, Command Line Tools only), SwiftUI, Swift Testing, zsh scripts, Makefile.

**Spec:** `docs/superpowers/specs/2026-12-21-in-app-helper-design.md` (approved 2026-12-21). Stage 2 (checks and switches) gets its own plan after this one lands, because it builds on this stage's runner and Helper section.

**Calls this plan makes beyond the spec (the owner may overrule):**
- The app's **Remove helper** doesn't offer deleting Plateau's own settings and history. The running app would write them straight back. So the spec's "pass the username for `--user-data`" isn't needed in stage 1, and README keeps that one Terminal command for people who want everything gone.
- Install, update and remove are disabled while a discharge, Top up or calibration runs, because restarting the helper stops them. The spec says this for checks only.
- The `reset` action and the progress file belong to stage 2. Stage 1's fallback after a refused removal is **Start the helper again**.

## Global Constraints

- **No change under `Sources/Core`, `Sources/Hardware` or `Sources/Helper` in this stage.** The installed helper's checksum must stay `d29db6952c923db826473e175a97187193f231dd2d0402dd7f4e7373cd920144` (helper source `44274d41…`), so `BuildInfo.helperSource` and the installed helper keep matching. Run `git diff --stat fad16a6 -- Sources/Core Sources/Hardware Sources/Helper` before each commit (working tree against the plan's commit): it must be empty.
- The helper protocol, socket permissions, policy-file rules and rollback record stay as they are (spec, Constraints).
- No new network access, no new dependencies, Command Line Tools build only. Target `arm64-apple-macos14`.
- No free text reaches the root shell: the app passes only its own script path, a fixed action name, the 64-hex SHA-256 and the fixed flag `--accept-leftovers`.
- macOS 27 ignores `with prompt`: the dialog is Apple's own ("Allow administrator access for a script started by …?" plus an "Apple could not verify this script" warning). So the app says what it's about to do in its own window before the dialog (`AdminRequest.prompt` is that in-app line), and the source has no `with prompt`.
- The root command runs with a clean environment: `/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root /bin/zsh -f …`. The spike showed `do shell script` as root inherits the user's PATH (user-writable folders before `/usr/bin`). `plateau-admin.sh` also sets and exports that PATH as its first line.
- Nothing in tests touches `/Library`, runs `osascript`, `sudo` or `launchctl`. Script tests use `--dry-run`.
- Screen wording follows `docs/design-language.md`: sentence case, plain verbs, no "the other app".
- Commits: no Claude attribution of any kind. Commit on `main` in `~/Documents/Skydive/Plateau`; afterwards fast-forward `helper-next` (`git -C ~/Documents/Skydive/Plateau-helper-next merge --ff-only main`).
- Gates before every commit: `make test` passes, and the strict-concurrency typecheck reports 0 diagnostics for the app (the command in Task 1, step 6, which now includes `build/HelperDigest.swift`).
- Installing the helper, entering the password and any live run are the owner's steps (Task 7). The implementer never runs `sudo`, `osascript` with administrator privileges, `launchctl` writes or `make install`.

## Review Focus

1. **A downloaded app.** The zip comes from a browser, so the app and the helper inside it carry the quarantine flag, and macOS may run the app from a randomized path that contains spaces. The install must still work, and the installed helper must not carry the flag. Pinned by the quoting tests in Task 3 and the `xattr -c` step in Task 2. Checked live in Task 7, step 4.
2. **Cancel in the password dialog.** Nothing changes and no error is shown, only "Cancelled: nothing was changed." Pinned by `AdminOutcome.parse` tests (Task 3) and `cancelledInstallChangesNothing` (Task 4).
3. **Refused removal leaves the service stopped.** The uninstall script boots the service out before its rollback. After exit 3, 4 or 1 the app must offer **Start the helper again**, and after exit 3 also **Remove anyway**. Pinned in Task 4. Exit codes are pinned in Task 2.
4. **Buttons pressed mid-task.** Install, update and remove restart or stop the helper, and the service's SIGTERM rollback turns the charger back on. They are disabled, with the reason, while a discharge, Top up or calibration runs, and while another admin action is running. Pinned in Task 4.
5. **A copy that doesn't carry the helper.** This covers `build/Plateau` run outside the bundle, a bundle without `Contents/Resources/Helper`, and a bundled binary whose SHA-256 differs from the compiled one. The button is disabled with a reason, and the script refuses a mismatched checksum. Pinned by `OsascriptAdminRunner.unavailableReason` tests (Task 3), the Makefile guard (Task 1) and `install-helper.sh`'s existing checksum check.

---

### Task 0: Spike: the password prompt on this macOS (the owner runs it, after approving)

Nothing in this plan has yet run `do shell script … with administrator privileges` on macOS 27.3. Before Task 1, settle how it behaves. Every later task's parsing depends on it.

Already checked, no password needed: every root check in `Sources/Helper` and `scripts/` uses the effective user ID (`geteuid()`, `$EUID`). Only `uninstall-helper.sh --user-data` reads `SUDO_USER`, and the app doesn't use it.

- [ ] **Step 1: Owner runs, and enters the password once:**
  `osascript -e 'do shell script "id -u; id -ru; echo $PATH; echo out; echo err >&2; exit 3" with prompt "Plateau test: harmless, prints who it runs as." with administrator privileges without altering line endings'; echo "status $?"`
  Record: what stdout and stderr show, the effective and real user IDs (expected 0 and 0), PATH, whether the prompt text shows, and how a non-zero exit comes back (expected: osascript exits 1, and stderr names the exit status and the output).
- [ ] **Step 2: Owner runs it again and presses Cancel.** Record osascript's exit status and stderr. Expected: status 1, and stderr containing `(-128)`.
- [ ] **Step 3: Write down what was seen** in `docs/HANDOFF-NEXT.md`. If anything differs from the expectations in Tasks 2 and 3 (the exit-line approach, the `-128` match, the uids), change those tasks before starting them.

**Done 2026-12-21. Seen on macOS 27.3:**
- euid and ruid are both 0.
- Success: osascript exits 0, and stdout comes back while stderr is dropped.
- Failure (`exit 3`): osascript exits 1, the stderr is `0:196: execution error: err\n (3)`, and stdout is lost.
- Cancel: osascript exits 1, and the stderr is `0:196: execution error: User cancelled. (-128)`.
- The prompt text was not shown. The dialog read "Allow administrator access for a script started by "zsh"?" with "Apple could not verify this script is free of malware…".
- PATH was the user's full PATH, with `~/.bun/bin`, `~/.local/bin` and `/opt/homebrew/bin` before `/usr/bin`.

Plan changes from this:
- The clean environment (Global Constraints).
- No `with prompt`.
- The exit-line approach is confirmed, because stdout is lost on a non-zero exit.
- The README shows the dialog and explains the warning.

---

### Task 1: The bundle carries the helper, and the app knows its checksum

**Files:**
- Modify: `Makefile` (build-info block ~lines 52–64, `$(BUILD)/Plateau` rule ~line 88, `app` rule ~lines 101–109, `APP_TESTABLE` ~line 76)
- Create: `Sources/Tests/HelperDigestForTests.swift`

**Interfaces:**
- Produces: `BuildInfo.helperSHA256: String`, the 64-hex SHA-256 of the helper binary in `Contents/Resources/Helper/com.plateau.helper`. In tests it is `String(repeating: "a", count: 64)`.
- Produces: bundle folder `Plateau.app/Contents/Resources/Helper/` containing `com.plateau.helper`, `com.plateau.helper.plist`, `install-helper.sh`, `uninstall-helper.sh`, `plateau-admin.sh` (the last created in Task 2; until then the rule copies what exists, see step 3).

- [ ] **Step 1: Add the generated digest file.** Add `HELPERDIGEST := $(BUILD)/HelperDigest.swift` with a rule depending on `$(BUILD)/com.plateau.helper`. It writes, through a `.tmp` file and `mv -f` like the build-info rule:

```swift
// Generated by make. Do not edit.
extension BuildInfo {
    /// SHA-256 of the helper binary this app carries in Contents/Resources/Helper.
    static let helperSHA256 = "<shasum -a 256 of build/com.plateau.helper>"
}
```

- [ ] **Step 2: Compile it into the app only.** `$(BUILD)/Plateau` gains `$(HELPERDIGEST)` as a prerequisite and as a source. The helper and the tests don't compile it. Tests get `Sources/Tests/HelperDigestForTests.swift` with the same extension and the value `String(repeating: "a", count: 64)`. That file comes in through the existing `TESTS` wildcard.

- [ ] **Step 3: Copy the Helper folder in the `app` rule**, before `xattr -cr`:
  - `mkdir -p $(APP_BUNDLE)/Contents/Resources/Helper`, then copy into it `$(BUILD)/com.plateau.helper`, `scripts/com.plateau.helper.plist`, `scripts/install-helper.sh`, `scripts/uninstall-helper.sh` and `scripts/plateau-admin.sh`. Use `cp` for the plist and `install -m 755` for the binary and scripts. Add the five sources to the `app` rule's prerequisites.
  - Until Task 2 creates `scripts/plateau-admin.sh`, create it as an empty placeholder with `#!/bin/zsh -f` and `exit 2` in this task, so the rule is complete now.
  - After copying, add a guard that fails the build when the bundled binary's `shasum -a 256` differs from the value in `$(HELPERDIGEST)`. Print "The bundled helper doesn't match HelperDigest.swift" and exit 1.

- [ ] **Step 4: Build and check the bundle.**
  Run: `make app && ls build/Plateau.app/Contents/Resources/Helper && shasum -a 256 build/Plateau.app/Contents/Resources/Helper/com.plateau.helper && grep helperSHA256 build/HelperDigest.swift && codesign --verify --deep build/Plateau.app && echo OK`
  Expected: the five files listed, the same 64-hex value twice, and `OK`. The checksum equals `d29db695…0144` (the helper sources are unchanged). If it doesn't, stop and report: a non-deterministic helper build breaks the install check.

- [ ] **Step 5: Run the tests.** Run `make test`. Expected: all pass (676 today).

- [ ] **Step 6: Strict concurrency.** Run (zsh):
  ```
  F="-typecheck -target arm64-apple-macos14 -swift-version 5 -parse-as-library -strict-concurrency=complete -import-objc-header Sources/Hardware/SMCBridge.h"
  swiftc ${=F} -module-name Plateau build/BuildInfo.swift build/AppBuildInfo.swift build/HelperDigest.swift Sources/Core/*.swift Sources/Hardware/*.swift Sources/App/*.swift
  ```
  Expected: no output.

- [ ] **Step 7: Commit.** `git add Makefile Sources/Tests/HelperDigestForTests.swift scripts/plateau-admin.sh && git commit -m "Build: the app carries the helper and its scripts, with the helper's SHA-256 compiled in"`

---

### Task 2: The root scripts

**Files:**
- Modify: `scripts/install-helper.sh`
- Modify: `scripts/uninstall-helper.sh`
- Create: `scripts/plateau-admin.sh` (replaces the Task 1 placeholder)
- Create: `scripts/test-admin.sh`
- Modify: `Makefile` (`test` target)

**Interfaces:**
- Produces, for Task 3 and the app:
  ```
  plateau-admin.sh [--dry-run] install <sha256>
  plateau-admin.sh [--dry-run] remove [--accept-leftovers]
  plateau-admin.sh [--dry-run] start
  ```
  The script always prints its output, then a last line `plateau-admin-exit: <N>`, and exits 0. N is the wrapped script's status, or 2 for a usage error. Without `--dry-run` it needs root, otherwise it ends with `plateau-admin-exit: 1` and "Plateau's admin script must run as root."
- Produces: `uninstall-helper.sh` exit codes: 0 removed; 3 only macOS's Charge Limit or the MagSafe light couldn't be put back; 4 the charger key reads "off" with nothing recorded; 1 every other failure.

- [ ] **Step 1: Write the failing script test.** `scripts/test-admin.sh` (zsh, no root) runs `scripts/plateau-admin.sh --dry-run …` and asserts on the output. On failure it prints the case and exits 1; at the end it prints `admin script: N cases passed`. Cases:
  - `install <64 hex>` prints `would run: /bin/zsh -f <dir>/install-helper.sh --yes --from <dir> <sha>` and ends with `plateau-admin-exit: 0`. `<dir>` is the script's own folder, resolved with `${0:A:h}`.
  - `remove` prints `would run: /bin/zsh -f <dir>/uninstall-helper.sh`; `remove --accept-leftovers` adds that flag.
  - `start` prints `would run: launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist`.
  - Each of these ends with `plateau-admin-exit: 2` and runs nothing: `install` with no checksum, with 63 hex characters, with uppercase hex, or with `abc;rm -rf /`; `remove --purge-logs`; `start extra`; `frobnicate`; no action at all.
  - Usage errors and dry-run both exit 0, and the exit line is always the last line.
  - Run from a copy of the scripts in a scratch folder whose path contains a space and an apostrophe. `<dir>` must come out exactly.
  - `install-helper.sh --from` without a directory, and `install-helper.sh --bogus`, print usage and exit 1, before the root check, when run without root.

- [ ] **Step 2: Run it to see it fail.** Run: `zsh -f scripts/test-admin.sh`. Expected: it fails at the first case, because the placeholder exits 2 with no output.

- [ ] **Step 3: Write `plateau-admin.sh`.**
  - Start with `#!/bin/zsh -f`, then `PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH`, `set -u` and `exec 2>&1`. Put the usage in a header comment.
  - `HERE=${0:A:h}`.
  - Validate arguments exactly as in Interfaces. The checksum matches `^[0-9a-f]{64}$`.
  - Run the wrapped script with `/bin/zsh -f` (never by its exec bit, so a quarantine flag or a missing `x` doesn't matter), and capture its status.
  - `start`:
    - Bootstrap only if `/Library/LaunchDaemons/com.plateau.helper.plist` exists and `launchctl print system/com.plateau.helper` fails.
    - Then wait up to 10 s for `/var/run/com.plateau.helper.sock`, as install-helper.sh does.
    - The status is 0 when the socket appears, otherwise 1, with "The helper didn't start. Look at /var/log/com.plateau.helper.log."
  - End with `print "plateau-admin-exit: $st"; exit 0`.

- [ ] **Step 4: Change `install-helper.sh`.**
  - Parse options before the root check: `--yes`, `--from <dir>`, then the checksum. Anything else, or `--from` without a directory, prints the usage and exits 1.
  - Without `--from`, keep today's behaviour: `cd` to the project, `BIN=build/com.plateau.helper`, compare with `scripts/com.plateau.helper.plist`.
  - With `--from`, don't `cd`. Use `BIN=$FROM/com.plateau.helper` and compare with `$FROM/com.plateau.helper.plist`. Change the messages that name `build/…` to say "the helper in this copy of Plateau".
  - Right after copying into `$STAGE`, run `xattr -c "$STAGE/com.plateau.helper"`. After installing to `$DEST`, run `xattr -c "$DEST"` before the checksum comparison.
  - `--yes` skips only the `read "reply?Continue? [y/N] "` question. Everything printed before it stays.
  - Update the header comment with the two new options.

- [ ] **Step 5: Change `uninstall-helper.sh` exit codes.** Where the rollback is incomplete, exit `3` when `RESET == 3`, `4` when `RESET == 4`, otherwise `1`. Add the codes to the header comment. Nothing else changes: the script has no question, so it needs no `--yes`.

- [ ] **Step 6: Wire it into `make test`.** The `test` target runs `$(BUILD)/PlateauTests`, then `zsh -f scripts/test-admin.sh`.

- [ ] **Step 7: Run it.** Run: `make test`. Expected: all Swift tests pass, and the last line is `admin script: <N> cases passed`.

- [ ] **Step 8: Check the scripts' syntax.** Run: `for s in scripts/*.sh; do zsh -n "$s" || echo "BAD $s"; done`. Expected: no output.

- [ ] **Step 9: Commit.** `git commit -m "Scripts: plateau-admin.sh runs install, remove and start for the app; install-helper.sh takes --yes and --from and clears the quarantine flag; uninstall exit codes 3 and 4"`

---

### Task 3: The admin runner

**Files:**
- Create: `Sources/App/AdminPrompt.swift`
- Modify: `Makefile` (`APP_TESTABLE` gains `Sources/App/AdminPrompt.swift`)
- Test: `Sources/Tests/AdminPromptTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct AdminRequest: Equatable { let arguments: [String]; let prompt: String }
  enum AdminOutcome: Equatable {
      case cancelled
      case finished(status: Int32, output: String)   // output without the exit line
      case couldNotRun(String)
      static func parse(osascriptStatus: Int32, stdout: String, stderr: String) -> AdminOutcome
  }
  enum AdminScript {
      static func shellQuoted(_ s: String) -> String
      static func source(scriptPath: String, request: AdminRequest) -> String
  }
  @MainActor protocol AdminRunner: AnyObject {
      /// Why this copy of Plateau can't run admin actions, or nil.
      var unavailableReason: String? { get }
      func run(_ request: AdminRequest, completion: @escaping @MainActor (AdminOutcome) -> Void)
  }
  @MainActor final class OsascriptAdminRunner: AdminRunner {
      init(helperFolder: URL?, compiledSHA256: String)
  }
  ```

- [ ] **Step 1: Write the failing tests** in `AdminPromptTests.swift`:
  - `shellQuotingSurvivesSpacesAndQuotes`: `shellQuoted("/Volumes/My Disk/it's \"x\"\\y/Plateau.app")` equals `'/Volumes/My Disk/it'\''s "x"\y/Plateau.app'`.
  - `sourceIsOneFixedCommand`: for path `/A "B"/plateau-admin.sh`, request `AdminRequest(arguments: ["install", "ab…"(64)], prompt: "anything")`. The source equals:
    `do shell script "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root /bin/zsh -f '/A \"B\"/plateau-admin.sh' 'install' 'ab…'" with administrator privileges without altering line endings`
    The prompt isn't part of the source.
    Inside the AppleScript string literal, `\` becomes `\\` and `"` becomes `\"`, after shell quoting.
  - `parseFinished`: status 0, stdout `"line one\nline two\nplateau-admin-exit: 3\n"`, so the outcome is `.finished(status: 3, output: "line one\nline two")`.
  - `parseCancelled`: status 1, stderr `"0:196: execution error: User cancelled. (-128)"` (as seen in the spike), so the outcome is `.cancelled`. A second case uses stderr `"0:120: execution error: Benutzer hat abgebrochen. (-128)"` and must also give `.cancelled`. Match the `(-128)` error number only, never the English words, because macOS translates them.
  - `parseMissingExitLine`: status 0 and stdout without the exit line, so the outcome is `.couldNotRun` with text containing "didn't finish".
  - `parseOtherError`: status 1, stderr `"0:196: execution error: err\n (3)"` (as seen in the spike), so the outcome is `.couldNotRun(<that stderr, trimmed>)`. plateau-admin.sh never exits non-zero, so this only happens when the script didn't run.
  - `runnerUnavailableReasons`:
    - `helperFolder: nil` gives "This copy of Plateau doesn't carry its helper. Use the app from the release zip or from make app."
    - A temporary folder that's missing any of the five files gives the same text.
    - A folder whose `com.plateau.helper` SHA-256 differs from `compiledSHA256` gives "The helper inside this copy of Plateau has been changed. Download Plateau again."
    - A complete folder with a matching checksum gives nil. Write the files into a temporary directory; no `/Library` paths.

- [ ] **Step 2: Run them to see them fail.** Run `make test`. Expected: a compile failure, because `AdminScript` and the other types aren't defined yet.

- [ ] **Step 3: Implement `Sources/App/AdminPrompt.swift`.**
  - `OsascriptAdminRunner.run` launches `/usr/bin/osascript -e <source>` with `Process` off the main actor. It reads stdout and stderr to the end, parses them, and calls `completion` on the main actor.
  - The script path is `helperFolder/plateau-admin.sh`.
  - It computes `unavailableReason` once, at init, using CryptoKit's `SHA256` (a system framework, not a new dependency).
  - It runs one request at a time: a second `run` while one is running calls back `.couldNotRun("Another helper action is running.")`.

- [ ] **Step 4: Run them to see them pass.** Run `make test`. Expected: all pass.

- [ ] **Step 5: Commit**, after the strict-concurrency check from Task 1, step 6, comes back clean. `git commit -m "App: an admin runner that runs Plateau's root script through macOS's password prompt"`

---

### Task 4: The model's helper actions

**Files:**
- Create: `Sources/App/AppModel+HelperSetup.swift`
- Modify: `Sources/App/AppModel.swift`. Add to `AppHooks` (line 8):
  - `var adminRunner: AdminRunner? = nil`
  - `var helperFilesInstalled: (() -> Bool)? = nil`
  
  Also hold `helperProblem(now:)` (line 712) while an action runs.
- Test: `Sources/Tests/HelperSetupTests.swift`, with `FakeAdminRunner` recording requests and calling back with a scripted outcome

**Interfaces:**
- Consumes: `AdminRunner`, `AdminRequest` and `AdminOutcome` from Task 3, and `BuildInfo.helperSHA256` from Task 1.
- Produces:
  ```swift
  enum HelperSetupState: Equatable { case unused, notInstalled, stopped, running, differentCode }
  enum HelperAction: Equatable { case install, update, start, remove(acceptLeftovers: Bool) }
  struct HelperActionResult: Equatable {
      let text: String; let isProblem: Bool
      let offers: [HelperAction]; let offersIssueLink: Bool
  }
  extension AppModel {
      var helperSetup: HelperSetupState { get }
      var helperActionRunning: HelperAction? { get }      // stored, private(set)
      var helperActionResult: HelperActionResult? { get }  // stored, private(set); cleared when an action starts
      var helperActionBlocker: String? { get }
      func perform(_ action: HelperAction)
      static func adminRequest(for action: HelperAction) -> AdminRequest
  }
  ```
- `helperSetup` rules:
  - `unused` in simulation, or when there's no runner.
  - `running` when `helper == .connected` and `link.helperBuild` is nil or equals `BuildInfo.helperSource`.
  - `differentCode` when `helper == .incompatible`, or when connected with a different `helperBuild`.
  - `stopped` when not connected and `helperFilesInstalled()` is true.
  - `notInstalled` otherwise.
  - The real `helperFilesInstalled` checks for `/Library/LaunchDaemons/com.plateau.helper.plist`. The real `adminRunner` is `OsascriptAdminRunner(helperFolder: Bundle.main.resourceURL?.appendingPathComponent("Helper"), compiledSHA256: BuildInfo.helperSHA256)`, made only in `.normal` launch mode with nil hooks. Follow the `loginItem` pattern at AppModel.swift:1283.
- Requests and the in-app line shown before macOS's password dialog (exact copy; `prompt` is shown by the Helper section while the action waits, not passed to macOS):

  | Action | Arguments | Prompt |
  |---|---|---|
  | install | `["install", BuildInfo.helperSHA256]` | Plateau wants to install its helper. It changes charging only for features you switch on. |
  | update | `["install", BuildInfo.helperSHA256]` | Plateau wants to update its helper to the version this app carries. |
  | start | `["start"]` | Plateau wants to start its helper again. |
  | remove(false) | `["remove"]` | Plateau wants to remove its helper. It undoes every hardware change first. |
  | remove(true) | `["remove", "--accept-leftovers"]` | Plateau wants to remove its helper and leave macOS's Charge Limit or the MagSafe light as they are now. |

- `helperActionBlocker`, first match wins:
  - Another action is running: "Wait for the helper action that's running to finish."
  - `runner.unavailableReason` is set: that reason.
  - `controller.topUpActive`: "Stop the Top up first: changing the helper stops it."
  - `controller.calibration != nil`: "Stop the calibration first: changing the helper stops it."
  - `requested.mode == .discharging`: "Stop the discharge first: changing the helper stops it."
  - Otherwise nil.

  `perform` does nothing when there's a blocker.
- Results:

  | Outcome | Text | isProblem | offers | issue link |
  |---|---|---|---|---|
  | cancelled (any action) | Cancelled: nothing was changed. | false | [] | false |
  | install, 0 | Helper installed and running. Charge control stays off until you switch features on. | false | [] | false |
  | update, 0 | Helper updated and running. | false | [] | false |
  | start, 0 | Helper running again. | false | [] | false |
  | remove, 0 | Helper removed. Every hardware change was undone first. | false | [] | false |
  | remove, 3 | The helper wasn't removed: macOS's Charge Limit or the MagSafe light couldn't be put back. Check System Settings → Battery → Charging. | true | [.remove(acceptLeftovers: true), .start] | false |
  | remove, 4 | The helper wasn't removed: the charger key reads "off" but Plateau recorded no change. Plateau won't override this. | true | [.start] | true |
  | any other non-zero, or couldNotRun | The helper action didn't finish: \<last non-empty line of output, or the couldNotRun text\> | true | [.start] when `helperSetup == .stopped` after the refresh, else [] | false |

  After every outcome except cancelled, call `refreshHelper(force: true)`.

- [ ] **Step 1: Write the failing tests** in `HelperSetupTests.swift`. Use `FakeMac` and its hooks, set `adminRunner` and `helperFilesInstalled`, and build the model as `LoginItemTests.start` does. Each test is named for what it pins:
  - `setupStatesFollowTheLink`: the five states, from `helper`, `helperBuild` and `helperFilesInstalled`.
  - `requestsAreFixed`: every row of the requests table, matched exactly.
  - `installSuccessRefreshesTheHelper`: the fake returns `.finished(0, …)`. Then the result text matches the table, `helperActionRunning == nil`, and a refresh was requested (FakeMac counts helper requests after the callback).
  - `cancelledInstallChangesNothing`: `.cancelled` gives the cancelled text, `isProblem == false`, and no refresh.
  - `refusedRemovalOffersStartAndRemoveAnyway`: exit 3 gives offers `[.remove(acceptLeftovers: true), .start]`.
  - `chargerWarningOffersOnlyStartAndAnIssue`: exit 4 gives offers `[.start]` and `offersIssueLink`.
  - `otherFailureShowsTheLastLine`: `.finished(1, "a\nThe running helper did not stop; nothing was changed.\n")` gives text ending with that line.
  - `blockedWhileDischargingOrTopUp`: `perform(.update)` during a manual discharge sends nothing and `helperActionBlocker` names the discharge. Do the same for Top up.
  - `oneActionAtATime`: a second `perform` while the fake holds the first callback sends nothing.
  - `noLostHelperWarningDuringAnAction`: while an action runs and the link is down for longer than `helperLostAfter`, `helperProblem(now:)` is nil.
  - `simulationHasNoHelperSetup`: `.simulationOnly` gives `helperSetup == .unused` and nothing is sent.

- [ ] **Step 2: Run them to see them fail.** Run `make test`. Expected: compile errors for the missing names.

- [ ] **Step 3: Implement** `AppModel+HelperSetup.swift` and the `AppHooks` fields to the Interfaces above. Store `helperActionRunning` and `helperActionResult` in `AppModel.swift` beside the other published state, if an extension can't hold stored properties.

- [ ] **Step 4: Run them to see them pass.** Run `make test`. Expected: all pass. Then mutation-check two rules, restoring from a scratchpad backup each time:
  - Make `helperActionBlocker` ignore discharge.
  - Drop `.start` from the exit-3 offers.

  Each change must fail a test.

- [ ] **Step 5: Commit**, after the strict-concurrency check comes back clean. `git commit -m "App: install, update, start and remove the helper through the admin runner, blocked during discharge, Top up and calibration"`

---

### Task 5: The Helper section on Hardware & Safety

**Files:**
- Modify: `Sources/App/OtherPages.swift` ("Helper and write permissions" section ~line 346)
- Modify: `Sources/App/SnapshotRenderer.swift` (renders for review)
- Modify: `Sources/App/PopoverView.swift` (only if the "Needs helper" caption doesn't already open Hardware & Safety; check line ~415 and the feature tiles first)

**Interfaces:**
- Consumes from Task 4: `helperSetup`, `helperActionRunning`, `helperActionResult`, `helperActionBlocker`, `perform(_:)`.

- [ ] **Step 1: Rename the section and lay it out.** The section becomes "Helper". Keep the policy note and the Safety Guide button. Above them:
  - A status line for each `helperSetup`:
    - notInstalled: "Not installed. All hardware writes are off."
    - running: "Installed and running"
    - differentCode: "Installed, from a different version of Plateau"
    - stopped: "Installed, but stopped"
    - unused: today's "Not used by the simulator"
  - One primary button for each state: notInstalled gets **Install helper**, differentCode gets **Update helper**, stopped gets **Start helper**. Running gets **Remove helper** as a secondary button. Stopped also shows **Remove helper** as a secondary button.
  - The button is disabled with `helperActionBlocker` shown as a caption below it.
  - While an action runs, the button area shows a small progress indicator, the action's `prompt` line, and "macOS asks for your password next. Its dialog warns that Apple couldn't check the script: that's expected for an app shared without an Apple Developer ID. This can take up to a minute."
  - **Remove helper** first asks with a confirmation dialog: title "Remove Plateau's helper?", message "Plateau undoes every hardware change, then removes the helper and its settings for charge control. Your Plateau settings and history stay.", buttons **Remove** (destructive) and **Cancel**.

- [ ] **Step 2: Show the result.** Under the button, `helperActionResult.text`, in the warning style when `isProblem` is true. Then one button for each offer:
  - `.start` becomes **Start the helper again**.
  - `.remove(acceptLeftovers: true)` becomes **Remove anyway**, with the same confirmation dialog, whose message adds "macOS's Charge Limit or the MagSafe light stays as it is now."
  - When `offersIssueLink` is set, a link button **Report this on GitHub** opens `https://github.com/HrithikDalal/Plateau/issues/new`.

- [ ] **Step 3: Update the copy.** The "Every hardware change is off by default…" text now ends: "Install the helper here. Switching each feature on still uses the steps in the Safety Guide for now." The "Builds" section's mismatch text becomes "…Update the helper above."

- [ ] **Step 4: Renders for review.** Add renders of the Helper section for notInstalled, running, an action running, and the exit-3 result, in light and dark, through SnapshotRenderer's existing mechanism. Render them, then look at each image for clipping, contrast and wording.

- [ ] **Step 5: Build, test and typecheck.** Run `make app && make test` and the strict-concurrency check. Expected: all clean.

- [ ] **Step 6: Commit.** `git commit -m "Hardware & Safety: a Helper section with install, update, start and remove buttons"`

---

### Task 6: Docs and version

**Files:**
- Modify: `README.md` ("Turn on charge control", "Updating", "Removing", "For developers")
- Modify: `docs/SAFETY.md` (§5 and the install steps)
- Modify: `docs/HANDOFF-NEXT.md`
- Modify: `Resources/Info.plist` (0.2.0, build 3)

- [ ] **Step 1: README.**
  - Installing becomes: open Hardware & Safety, click **Install helper**, enter your password in macOS's prompt. Show that dialog (screenshot, taken in Task 7) and explain its "Apple could not verify this script" warning: Plateau isn't signed with a paid Apple Developer ID, the script is `Plateau.app/Contents/Resources/Helper/plateau-admin.sh`, and anyone can read it.
  - Updating becomes: after replacing the app, click **Update helper** when the page offers it.
  - Removing becomes the **Remove helper** button. The `--user-data` Terminal command stays, for those who also want their settings gone.
  - Switching features on stays the Terminal steps for now. Say plainly that a later version moves that into the app.
  - The current `sudo scripts/install-helper.sh` route moves under "For developers".
  - Re-render any README screenshot that shows the old section.

- [ ] **Step 2: SAFETY.md §5.** Add the spec's three security notes, in its own words:
  - The password prompt is the gate, as `sudo` is, and names the action.
  - The scripts run as root from inside the app bundle, which the logged-in user can change. That's the same trust as running `sudo scripts/…` from the project folder. The SHA-256 check stops a different helper binary, not a changed script.
  - The socket gains no commands.

  Add the uninstall exit codes 3 and 4. Rebuild, because SAFETY.md is copied into the bundle.

- [ ] **Step 3: HANDOFF.** Record stage 1, the unchanged helper checksum, and that stage 2 is next.

- [ ] **Step 4: Check and commit.** Run `make app && make test`. Expected: clean. `git commit -m "Docs: install, update and remove the helper from the app; version 0.2.0"`

---

### Task 7: Review and the owner's live run (needs the owner's approval and password)

- [ ] **Step 1: Whole-branch review** by a fresh reviewer on the most capable model, against the spec's stage 1 and this plan's Review Focus. Fix what it confirms, with tests.

- [ ] **Step 2: Push** `main` to `origin` (HrithikDalal/Plateau). This includes the design commit `2215844`.

- [ ] **Step 3: Owner's live run, after the owner approves it.** I explain each step first, and the owner runs every step that needs the password.
  0. Owner, before anything else: the exact command the app runs, harmlessly. With the helper running,
     `start` changes nothing. Run:
     `env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/osascript -e 'do shell script "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root /bin/zsh -f '"'"'/Users/hrithikdalal/Documents/Skydive/Plateau/build/Plateau.app/Contents/Resources/Helper/plateau-admin.sh'"'"' '"'"'start'"'"'" with administrator privileges without altering line endings'`
     Expected: "The helper is running." and `plateau-admin-exit: 0`.
  1. Owner: save the current policy (`sudo cp "/Library/Application Support/Plateau/helper-policy.json" ~/Desktop/plateau-policy-backup.json`), because removal deletes it.
  2. Owner: quit Plateau; I run `make install`; the owner opens Plateau.
  3. Owner: Hardware & Safety → **Remove helper** → password. I check read-only:
     - `launchctl print system/com.plateau.helper` fails;
     - `pmset -g battlimit` shows macOS's own limit;
     - `/Library/PrivilegedHelperTools/com.plateau.helper` is gone.
  4. Owner: **Install helper** → password. I check:
     - the service is running;
     - `shasum -a 256 /Library/PrivilegedHelperTools/com.plateau.helper` equals `d29db695…0144`;
     - `xattr -p com.apple.quarantine` on it fails (no quarantine flag; macOS may leave `com.apple.provenance`, which is fine);
     - the socket is root:admin 0660;
     - the helper's `--record` says none.
  5. Owner: put the policy back (`sudo install -o root -g wheel -m 644 ~/Desktop/plateau-policy-backup.json "/Library/Application Support/Plateau/helper-policy.json"`), then reopen Hardware & Safety. Features show as before.
  6. Owner: press Cancel in one password prompt. Expected: "Cancelled: nothing was changed."

- [ ] **Step 4: The downloaded-zip run (mandatory: it's the spec's success test).** A locally made zip carries no quarantine flag, so test a real download.
  1. With the owner's approval, I upload `Plateau-0.2.0.zip` to a **draft** release.
  2. The owner downloads it in a browser, unzips it in `~/Downloads`, and opens it there with Open Anyway. It runs translocated, from a path with no quarantine-free shortcut.
  3. From that copy, the owner clicks **Remove helper**, then **Install helper**, and enters the password each time.
  4. I repeat the step 3 checks, including no `com.apple.quarantine` on the installed helper. Also
     check that README step 2's copy-and-`xattr -c` route runs `--version` from `/var/tmp`.
  5. The owner puts the policy back as in step 3.5.
- [ ] **Step 5: Publish the release**, only when the owner asks.
