# Accessibility

What Plateau does for VoiceOver, keyboard, contrast and Increase Contrast, and what still needs a
person at the Mac to confirm. Built 2026-12-20 after another developer's audit of Plateau (rewritten
for this code, not copied).

## Checked by tests and renders (no screen reader was driven)

- **Contrast** (`Sources/AppCore/Palette.swift`, `ContrastTests`): every token's text version is 4.5:1
  or better on the instrument surface, the bare window and its own tint, in light and dark; white on
  every filled button 5.9:1 or better; every fill 3:1 or better. Secondary text uses `Theme.muted`
  (6.6:1 on a surface) instead of the system grey (about 3.9:1), the charts' axis labels and legend too. Ochre moved from #C98A2B (2.9:1 as a
  fill) to #C0831F (3.2:1).
- **Increase Contrast**: muted text darkens (10:1), and hairlines, the gauge track, surface outlines
  and every dashed or solid outline in a token colour are drawn at full strength. Tinted and neutral
  buttons, which have no outline otherwise, get one. Handled in the
  dynamic colours (macOS gives Increase Contrast its own appearance names), so every view follows it.
- **VoiceOver wording** (`Sources/AppCore/Spoken.swift`, `SpokenTests`): units are spoken as words.
  - The menu-bar item reads "Plateau, 80 percent, Holding at limit" (", simulated" for pretend data).
    While nothing is enforced it says what the battery does too ("Charging, not enforced"), and a time or
    power shown beside the icon is read in words ("3 hours 10 minutes left").
  - The readout and its chip read as one sentence, in the popover and on Overview.
  - Each power-flow node reads as one element ("Battery, giving 4 watts"); the connecting legs are hidden.
  - Each statistic reads title, value and detail as one; its ⓘ buttons stay separate ("About Maximum capacity").
  - Charts have a name and a summary: first and last value, lowest, highest, limit or threshold.
  - Page and section titles are headings, for the heading rotor.
  - Settings rows read title, badge and explanation as one; the control stays separate.
  - A feature badge is a button: it reads its words ("Needs helper"), with the feature's explanation and
    "Opens Hardware & Safety" as its hint. The popover footer's helper status reads the full status
    ("Helper not installed") with the same hint. The banner's "See why in Hardware & Safety" is its own
    button inside the banner.
  - History's Hour/Day/Week group is named "Time range", with the selected one marked.
  - Icons that only decorate are hidden: chips, notices, banners, warnings, keep awake.
- **Gauge**: VoiceOver's increment and decrement move the limit within what can be set now. Its hint
  says so, and is empty when the limit can't be changed. With the keyboard, Tab reaches it when it
  can be changed, and the left and right arrows move it one step.
- **Warnings** (a weak charger): solid, read as "Warning: …".
- **Added 2026-12-20, after the UX review:**
  - The keep-awake menu sits in a group named "Keep awake" and reads its state ("Off", "Awake, 25 min
    left"). A label or value on the menu itself is dropped by macOS.
  - Segmented controls inside settings rows are named for the row ("Low Power Mode on battery",
    "Simulator speed", "Popover layout"), so the options aren't read without context.
  - Calibration steps read as one element each: "Step 2 of 4, Discharge to low level, in progress".
  - The gauge is "Charge limit gauge", so it isn't a second "Charge limit" after the row's title.
  - Battery power and current keep their sign: "minus 9 watts" (the screen shows a true minus, −).
  - A tile's caption is read with it while it can be used ("Discharge, to 80%").
  - Action results ("Calibration didn't start: …") show in the popover and on every page, with a
    "Dismiss message" button; they no longer appear only on Charge Control.
  - Reorder arrows at the end of the list are hidden from VoiceOver as well as from view.

- **Added 2026-12-26:**
  - The result of installing, updating, starting or removing the helper is announced, and so are a
    scheduled task added, deleted or put back.
  - A badge or tile that leads to the Helper section or to a check's row asks VoiceOver to move there,
    as for a feature's row.
  - Buttons that repeat on every check's row name the feature ("Switch off Energy Mode").
  - Escape answers Cancel when a link asks before it changes something; Return does as well.
- **Reduce Motion**: the gauge's highlight stays still, and Hardware & Safety jumps to a row instead of
  scrolling to it. Anything else that moves later must check it.

## Still to check by hand (VoiceOver: ⌘F5; Full Keyboard Access: System Settings → Keyboard)

1. The popover and dashboard read in the order and wording above; nothing is read twice.
2. The gauge takes focus with Tab inside the popover's scroll view, shows a focus ring, and the
   arrow keys move the limit. (Not seen: SwiftUI builds no accessibility tree in a headless render.)
3. Charts: whether VoiceOver's Audio Graph still works on a chart that has its own label and value.
4. Increase Contrast on (System Settings → Accessibility → Display): outlines and grey text get firmer.
5. From a "Needs helper" badge, VoiceOver lands on the Helper section's status line.

## Not done

- A data table for the History charts (asked for in that audit).
