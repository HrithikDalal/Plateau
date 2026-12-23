# Plateau: design record (2026-12-17)

## Intent

A local, self-built alternative to the other app with the same feature set (charge limit, automatic
discharge, sailing, heat protection, calibration, scheduling, monitoring; sailing was removed on
2026-12-23, with no pause key on this Mac) and a similar menu-bar
and dashboard experience. The look is Plateau's own (see design-language.md); only the feature set
follows the other app. Hard requirements from the owner:

- Safe tests.
- Honest reporting of hardware and API limits; no feature may pretend to work.
- Ask before installing software or changing system settings.
- Keep unverified SMC writes, including the LED, disabled by default.
- Collect only minimal numeric battery fields: no serials or charger identifiers.

**Non-goals:** copying the other app's name, artwork or exact UI; distribution or notarisation; Intel Macs
(the code doesn't exclude them, but they're untested).

## Constraints discovered

- No Xcode, only Command Line Tools. SwiftPM's manifest fails to link, and SwiftUI's `@State` macro
  plugin is missing. Fix: a Makefile with direct `swiftc`, `State<T>` stored explicitly, and Swift
  Testing run from a hand-written entry point.
- This Mac's firmware has no documented charge-inhibit key. Adapter (`CHIE`), LED (`ACLC`),
  temperature and power keys exist. See SAFETY §1. So Plateau has no pause key: the pause path written
  for other Macs' keys was removed on 2026-12-23, and `CHIE` is the helper's only writable SMC key.

## Approaches considered

1. **Single app that calls `sudo`/AppleScript for each write.** Password prompts on every change,
   no fail-safe when the app dies. Rejected.
2. **App plus a privileged launchd helper over XPC with SMAppService.** Needs a Developer ID-signed
   bundle and Xcode-built bundle layout, which aren't available here.
3. **(Chosen) App plus a launchd root daemon over a Unix socket, with peer-credential checks, a
   whitelist, a root-owned write policy (off by default), crash-safe rollback and a heartbeat
   watchdog.** It works with ad-hoc signing, and every safety property is inspectable.

## Architecture

- **Core** is pure and testable: the controller is a function of (reading, settings, time) → request.
  The simulator models charge tapering, temperature and load, so scenarios like an overnight hold,
  heat under fast charging, a discharge on the charger and a full calibration run in milliseconds.
  Since 2026-12-23 it pretends to be this Mac: the charger switch and macOS's limit, no pause key.
- **Hardware** is read-only for the app. Writes happen only in the helper.
- **App** keeps "what Plateau wants" (requested mode) separate from "what the battery is doing"
  (physical state from IOKit), so a limit that can't be enforced is visible, not hidden.

## Calls made by the builder (owner may override)

- Name **Plateau**, teal/green/amber/violet palette, and a draggable "plateau" gauge in place of a
  plain slider.
- Limit range 20–100% where the limit isn't macOS's (the simulator's pretend battery holds it; on a real
  Mac nothing can, and the notice says so); where the limit is macOS's own Charge Limit,
  the gauge, stepper and VoiceOver offer only 80–100% in steps of 5 (what macOS accepts); heat threshold 25–50 °C (default 35); a 5-minute heat hold
  as the other app documents. (The sailing band, 1–20%, went with sailing on 2026-12-23.)
- Calibration low target 10%; a stall warning after 4 h without finishing a charge phase.
- Schedule grace window 10 min; catch-up off by default; 200-entry log.
- Heartbeat 30 s, watchdog timeout 90 s.
- Admin group required to talk to the helper.
- History: one sample a minute, kept for 7 days.

## Left open

- `CHIE` (the charger switch) passed its owner-run check on 2026-12-17; `ACLC` (the MagSafe light) is
  still unverified (`--verify-led` not run). Both stay off in the helper policy until the owner adds them
  (SAFETY §4).
- This Mac has no SMC key that pauses charging. Its 80% limit is macOS's own Charge Limit (`pmset -g
  battlimit`, read-only); public sources say the other app 1.39+ uses that same limit, so the other app most likely set
  it (SAFETY §1, §1a). Plateau can set that limit only through the helper, and only once
  `--verify-macos-limit` passes. Quit the other app before any check: the helper refuses while its app runs.
- Launch at login (needs `SMAppService`, a system setting; not added).
