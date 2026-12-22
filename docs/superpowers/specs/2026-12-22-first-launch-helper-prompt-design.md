# First-launch helper prompt (approved 2026-12-22)

**Why.** Installing the helper (the "charge controller") is a button inside Hardware & Safety. Someone
new has to find it before Plateau can change charging. The owner wants it offered the first time the app
opens, skippable, with a pointer to where it lives later.

**What.**
- On the first normal launch, once Plateau knows the helper isn't installed, it opens the dashboard with
  a sheet: "Set up the charge controller", what the helper is, that macOS asks for a password once,
  that installing changes nothing yet (each feature is switched on separately, after it's checked),
  and where to do it later (Hardware & Safety → Helper, or "No helper" in the menu-bar window's footer).
- **Install helper** closes the sheet, opens Hardware & Safety at the Helper section and starts the
  existing Install action there, so its progress and result show where they already do.
- **Not now** (or Escape) closes it. It never shows again after either answer.
- Never shown in the simulator, never when a helper is already installed (that also marks it answered,
  so removing the helper later doesn't bring it back).

**Not now.** Stage 2 (checks and switches) rewords it to a one-step setup that ends with a working limit.
No new popover reminder: the footer's "No helper" link already is one.

**Approaches.** A plain macOS alert (can't show install progress, reads like an error), a separate small
window, or a sheet on the dashboard. The owner approved the dashboard sheet as sketched.

**Builder's calls.** The answered flag lives in Plateau's saved state (optional field, so older state
loads). The menu-bar label opens the dashboard when the prompt is due, since it's the one view that
always exists at launch. The sheet's copy lives in one enum so it's tested.
