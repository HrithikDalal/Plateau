# Hands-on check in simulation

The screenshots in `docs/screenshots` are drawn off-screen. They use real AppKit controls, but they
can't show the menu-bar window's translucency, blur, hover, focus, the window's active/inactive
state or real interaction. This checklist covers those by hand. It never touches the battery:
`--simulation-only` doesn't open IOKit, the SMC or the helper, and keeps its settings apart from
normal mode.

```sh
cd ~/Documents/Skydive/Plateau && make app
open build/Plateau.app --args --simulation-only      # menu-bar app: no Dock icon
```

Quit it from the popover's Quit button when done. Note anything that fails next to its number.

## Menu bar and popover

1. The menu-bar item shows a flask and a percentage, so simulation is obvious even when the popover is closed.
2. The popover opens with the purple **Simulation** banner at the top, above the percentage.
3. The gauge shows one tick labelled "Limit 80%", with no stray line under the bar. A single click on
   the gauge changes nothing. Drag along it: the label follows, and on release the "Charge limit" value
   and stepper match. Dragging far left stops at the lowest limit that can be set in that state.
4. Action tiles: available ones have readable black/white text and a coloured icon. Unavailable ones
   have a dashed outline, readable grey text and a short caption saying why ("Off until checked",
   "Plug in first"); hovering one shows the full reason.
4a. The popover is never taller than about 640 pt. With Settings → Menu bar popover → Power user, the
   middle scrolls (trackpad or wheel) while the banner and the footer stay put, and a hairline sits
   above the footer. With Minimalist there's no hairline and nothing scrolls. The popover sizes itself
   after measuring its content, so watch the first opening: it shouldn't flash a short, empty middle
   before growing (the off-screen renders needed a second layout pass).
4b. Shortcuts with the popover open: ⌘, opens the dashboard on Settings; ⌘Q quits. With the dashboard
   in front, ⌘, and ⌘Q do the same.
5. Contrast on a busy backdrop: put a colourful full-screen image or web page behind the menu bar,
   then open the popover. Every label stays readable; surfaces look clean, not muddy.
6. Repeat 4 and 5 in Dark Mode (System Settings → Appearance; your choice, Plateau doesn't change it).
7. The power-flow lines are solid only where power is moving; dashed legs carry nothing.

## Driving the simulator (Dashboard → Settings → Simulator)

8. Set Speed to 600×. Turn "Charger connected" off: the popover changes to "On battery" and the
   charger leg goes dashed. Turn it back on.
9. Raise Room temperature to 40 °C: within a minute or two of simulated time the status becomes
   "Too warm, paused" (ember). Lower it again.
10. Popover → Discharge (when the battery is above the limit): status "Discharging", ochre fill,
    battery leg flowing towards the Mac. From the second reading the simulator, like this Mac, reports
    the switched-off charger as unplugged: the popover says "Charger switched off by Plateau", the
    charger node says "Off" (Overview: "Switched off"), and the discharge carries on rather than
    cancelling itself. Top up stays available. Stop discharge returns to holding.
11. Popover → Calibrate: Overview and Calibration show step 2 of 4 and so on; Stop calibration ends it.
    The Calibration page's button is also called Calibrate.

## Dashboard window

12. Sidebar: the selected row is highlighted in the system style (not a solid black bar), both
    with the window active and after clicking another app.
13. The page name isn't shown twice in a distracting way (toolbar title and page heading).
14. Charge Control: the limit slider has no tick marks under the track; switches turn teal when on;
    every feature shows a dashed "Simulated" badge.
14a. VoiceOver (⌘F5) on Charge Control and Settings: every switch, stepper and slider is read with its
    name ("Sailing, switch, on"), never as an unnamed control. On the gauge, VoiceOver reads "Charge
    limit" and swiping up/down changes it in steps of 5 within the allowed range.
15. Hardware & Safety: simulator-run features say "Simulated"; Power by component, Apps using
    significant energy and Control while asleep keep their real "Not implemented" or "No verified way
    here" labels.
16. Schedule: "Up next" is the first section. Add a "Set charge limit" task two minutes from now;
    it becomes Up next, runs, and shows "Done" in Task history. Each task's switch is on the right,
    next to its delete button. Delete it: a "Deleted … Undo" line appears, and Undo (or ⌘Z) brings the
    task back. Dates read the same way everywhere ("Sat 19 Dec, 01:00"). Choosing Calibrate as the
    action shows the advice against regular calibration.
17. History: Hour, Day and Week switch the charts (the selected one is filled teal); axes show %, °C
    and W. Temperature and capacity lines are neutral grey-black; power is shaded green while charging
    and ochre while the battery powers the Mac.
18. Keyboard: Tab moves through controls with a visible focus ring; Space toggles switches.
19. Keep awake (popover row, or Settings → Keep awake): choose 30 minutes. The row reads "Awake, 30 min
    left" and counts down with each reading; "Turn off" ends it. In the simulation nothing is held
    (Settings says "In the simulation nothing is held"): `pmset -g assertions` must **not** list "Plateau: keep awake".
20. Settings → Low Power Mode: turn on "Switch it automatically", set On battery to On. Turn the
    simulator's "Charger connected" off: the Overview's Low Power Mode reads On. Turn the charger back
    on (On the charger: Off): it reads Off. Start a discharge: Low Power Mode doesn't change, because
    Plateau's own discharge doesn't count as being on battery.
21. Settings → Menu bar shows: try each choice. "Charge only" hides the icon (except the simulator's
    flask, which always shows); "Icon and time left" shows h:mm or falls back to the charge; "Icon and
    battery power" shows +W while charging, −W while discharging. The item never goes blank.
22. Settings → Menu bar popover: pick Minimalist, then Power user, and open the popover after each.
    Hide a section and move another up or down: the popover follows at once, the Layout row says
    "Custom", and the choice survives quitting and reopening Plateau. The banner, the charge readout and
    any warnings always stay at the top whatever is hidden. The top row's up arrow and the bottom row's
    down arrow are dashed (unavailable).

## Normal mode, read-only (no helper needed)

23. Quit Plateau and open it **without** `--simulation-only`. Nothing is written in this mode while
    the helper isn't installed. The grey **Monitoring only** banner is at the top. The popover's Charge
    limit reads "80%" (with "macOS's own limit" under the title) and a **Battery Settings…** button that
    opens System Settings → Battery (nothing changes until you change it there). The footer says "No
    helper", as a link: clicking it opens Hardware & Safety, as do the banner's "See why in Hardware &
    Safety" and any "Needs helper" badge.
    The gauge can't be dragged. Overview says "Limit set by macOS"; Hardware & Safety shows Charge limit
    "Held by macOS" and "App build" with a 12-character hash; Charge Control shows Sailing and Heat
    protection as "No verified way here" with their switches off; Calibration shows why it can't start.
    If the battery sits a little below or above 80% while macOS isn't charging, nothing says
    "Charging" or "Holding at limit": the reason line reads "Below (or Above) the 80% limit, not
    charging". Compare with
    `build/com.plateau.helper --macos-limit`. Expected look: `docs/screenshots/*-monitoring-only*.png`.

## Not covered by this check

Anything about real charging. In simulation every action is pretend, by design. The real-hardware
steps are in `docs/SAFETY.md` §4 and are deferred.

Keep awake in **normal** mode creates a real (reversible) power assertion. Trying it is a separate,
approved step: start it, check `pmset -g assertions` lists "Plateau: keep awake", turn it off or quit
Plateau, and check the entry is gone.

# Features still to build

None of these need root or hardware writes unless noted. Each can be built and checked in simulation.

| Feature | Plan | Needs |
|---|---|---|
| Menu-bar customisation | **Partly built (2026-12-17).** Settings → Menu bar shows: icon and charge, charge only, icon only, icon and time left, icon and battery power. **Not built:** several items and spacing, and right-click actions (quick limit presets, pause, quit), which need an `NSStatusItem` in place of SwiftUI's `MenuBarExtra`; that is a rewrite of the menu-bar item, best checked hands-on. | App only |
| Popover editing | **Built (2026-12-17).** Settings → Menu bar popover: show, hide and reorder the limit gauge, actions, keep awake, power flow, battery details and a new 24-hour chart; presets Standard, Minimalist and Power user. Saved; an older or newer saved layout loads tolerantly. The banner, readout and notices can't be hidden. Done in Settings, not an edit mode inside the popover. | App only |
| Sleep Control | **Built (2026-12-17).** Popover row and Settings → Keep awake: 30 min, 1 h, 3 h or until turned off, optionally keeping the display on, through a public power assertion. Released when the time is up or Plateau quits; a crash releases it too, since macOS drops a process's assertions when it exits. `plateau://awake/60`, `/on`, `/off`. Not saved between sessions. | App only. **Not yet tried live** (normal mode): ask first |
| Low Power Mode rules | **Built (2026-12-17).** Settings → Low Power Mode: on the charger, on battery, and on at low battery (10/20/30%). Rules act only when the situation changes, so a change made by hand stays. Plateau's own discharge counts as plugged in. Works in the simulator; the real switch (`pmset -a lowpowermode` via the helper) stays off by policy. | Helper and policy for the real switch |
| Launch at login | `SMAppService`. Adds a login item, which is a system setting, so ask first; may need the app in /Applications. | Your go-ahead |
| macOS-forced calibration | Detect macOS's own occasional full charge and step aside instead of fighting it. Needs real charging control to matter. | A verified charging-control method |
