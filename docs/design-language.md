# Plateau design language: "terrain"

Plateau keeps a battery level flat, the way a plateau is a flat-topped hill. The interface takes that one image and uses it in one place: the gauge. Everything else stays quiet so the gauge, and the difference between what Plateau wants and what's actually happening, are easy to read.

Since the December 2026 overhaul the quiet parts carry more colour, always from the state: the readout's surface is washed in the state colour, something happening now gets a solid chip, an action you can take gets a filled disc, and each page has a coloured icon. The rules below say where each is allowed.

The tokens live in `Sources/App/Theme.swift`, the shared pieces in `Sources/App/Components.swift`. A view should build from these and never pick its own colours, sizes or spacing.

## The seven rules

1. **One bold element.** The gauge (`PlateauGauge`) is a bar with one labelled mark at the limit ("Limit 80%"; the mark is dashed when Plateau can't hold it, and the notice says why). Where the limit can be dragged the mark is a handle: a capsule in the control colour with a primary-ink outline and a small shadow. Where it can't, it's a plain 2 pt tick. Either way it's outlined in primary ink, so it stays visible on any fill. The fill is the state colour lit from above (lighter along the top). While the battery charges, or during a discharge Plateau runs, a soft highlight drifts along the fill in the direction of the energy (`AppModel.gaugeFlow`); ordinary use on battery doesn't move it, and nothing moves with Reduce Motion on. It appears in the popover and on the Overview page and nowhere else. Dragging along it sets the limit; a plain click does nothing (a 4 pt drag threshold). Drag and VoiceOver offer only the limits that can be set in that state: 80–100% in steps of 5 when the limit is macOS's own, otherwise Plateau's range.
2. **Solid means real, dashed means not happening.** A solid line, fill or label is a fact: power is flowing, the feature works, the task ran. A dashed one is intent that isn't being carried out, or something possible here but switched off: the mesa when the limit isn't enforced, a power-flow leg with no current, an unavailable button, a calibration step not reached yet. Status badges (`Chip`, `FeatureBadge`) are never dashed, so they don't look like a button that can't act: they're small solid pills with a faint edge, and one for something that isn't happening ("Not enforced", "Off until checked") leads with a dashed circle.
3. **Surfaces are for live instruments only.** The readout, gauge, power flow, calibration progress and charts sit on a `Surface`: the control background at 88% with an 8% stroke, so it's told apart mostly by its edge, most of all in dark mode. Settings, values and lists sit flat on the page, separated by `Hairline`s under a `PageSection` heading. There are no cards around settings.
4. **Colour always means a state.** No colour is used for decoration. Two named exceptions, both identity rather than state: the page icons in the sidebar and page headers (`IconTile`, `DashboardPage.tint`), one colour per page so the list can be scanned, and `sky` (#2F7FC1), which only appears there (History, Shortcuts). Inside a page, colours keep their state meanings.

   | Token | Hex | Means |
   |---|---|---|
   | `plateau` | #1F8A84 | Holding at the limit, the app's own controls |
   | `meadow` | #4E9F5A | Charging, a feature that works (fully or approximately), a task that ran |
   | `ochre` | #C0831F | Discharging, battery power (was #C98A2B: too faint as a fill on light surfaces) |
   | `ember` | #C8553D | Heat only: "Too warm", the heat threshold |
   | `dusk` | #6B5FD3 | Calibration, simulation, preview |
   | `slate` | #6E7B88 | On battery, idle, not enforced, switched off (dashed), not built yet (solid), the Mac's own draw, power from the charger, another battery app running (solid warning) |
   | `stone` | #8A7968 | Unavailable: Plateau has no documented, verified way to do it on this Mac (other software may still manage it). Always with a no-entry sign, so colour isn't the only cue |

   Charts follow the same rule. A measurement with no state of its own (temperature, power, maximum capacity) is drawn in neutral ink (`ChartStyle.neutral`). Status colours appear only where they mean their state: the battery's power is shaded meadow where it charges and ochre where it powers the Mac, the heat threshold is an ember dashed line (only where heat protection can run), and the charge level stays plateau. The Mac's draw is a thin solid slate line: dashed is kept for "not enforced". The charge chart's limit rule is solid while the limit is enforced and dashed ("Limit 80%, not enforced") when it isn't; it is drawn before the data, so the charge line passes over it.

5. **Two type voices on one scale.** Numbers use SF Pro Rounded with monospaced digits (`display` 56, `readout` 40, `value` 17, `smallValue` 13). Page titles use the rounded voice too (`title` 26 bold rounded), so the display type matches the numbers. Other words use SF Pro Text (`heading` 13, `body` 13, `caption` 12, `footnote` 11, plus `label` 11 and `button` 12 for text on controls). Code and SMC keys use `code`.
6. **One button style.** `.plateauButton(.primary | .secondary | .quiet, tint:)` covers every button, `ActionTile` and the `Segmented` choice control (its selected option is `.primary`, so the choice is clear at a glance). A primary button's fill is `Theme.strong(tint)`, the tint darkened 30% in both appearances, so its white text is at least 5.4:1 for every token. The tint follows rule 4: Discharge is ochre, Top up meadow, Calibrate dusk. An available `ActionTile` may carry a caption naming its target ("To 80%", "To 100%"); an unavailable one is dashed and its caption says why, from the feature's state ("Needs helper", "Off until checked", "Not on this Mac") or a plain instruction ("Plug in first", "Below the limit"); the full reason is the tooltip and the VoiceOver hint. Tiles in a row are top-aligned. A button with nowhere to go (a reorder arrow at the end of a list) is hidden, not dashed. One named exception: `KeepAwakeMenu`, a borderless menu whose label *is* the current state ("Off", "Awake, 25 min left"), in the button typeface and the plateau tint. Use it only where the control and its state are the same words.
7. **Plain words.** Sentence case and no all-caps labels; that includes "Top up". An action keeps its name through its flow: Discharge / Stop discharge, Top up / Stop top up, Calibrate / Stop calibration, the same on tiles, page buttons and schedule tasks. Battery values use one name everywhere: Maximum capacity, Cycle count, Temperature, Gauge reading. Dates and times in text use `formatDateTime` ("Sat 19 Dec, 01:00"). Hardware & Safety explains each feature in plain words and puts key names and mechanisms on a second, monospaced line. Each fact gets its own line, with no "A · B · C" strings and no "Label: value" run-ons. Say "charger", never "adapter". A feature keeps one name: the Hardware page uses the section or setting name from Charge Control (Discharge covers both "Automatic discharge" and "Discharge now"). Saved and IPC raw values never change; display names come from `Theme.title(_:)`.

## The bold pass (branch `bold-look`)

- **The readout is a contour map.** Behind the percentage, contour lines in the state colour rise from
  the top trailing corner, every fourth one heavier (an index contour, as on a survey map). It is the
  one decorative element: hidden from VoiceOver, fading out under the numbers, and left out with
  Increase Contrast. The wash under it is stronger (24% at the corner); ContrastTests checks secondary
  text on it.
- **The percentage has two sizes.** The number heavy and rounded; the "%" half size, in the state's ink.
  One `Text`, so it is still read and copied as "52%".
- **Available tiles are coloured through.** A stronger wash, a 1.5 pt outline, the title in the tile's
  ink and a lit disc. Unavailable tiles are unchanged: dashed, grey, with the reason.
- **The battery node takes its state.** In the power flow, the battery's circle is green while it
  charges and ochre while it drains, the same as its leg. Charger and Mac stay neutral.

## Spacing and shape

- Spacing steps: `xs` 4, `s` 8, `m` 12, `l` 16, `xl` 24, `xxl` 32. Pages use `xxl` padding and `xl` between sections.
- Radii: surfaces 12, controls 8, chips are capsules, page icons 26% of their size.
- **The hero.** The readout's surface (popover and Overview) is a `HeroSurface`: a `Surface` washed in the gauge's colour, 14% at the top leading corner fading to 3%, with an edge in that colour. Secondary text on it is tested at the strongest wash (`ContrastTests.mutedTextOnTheHeroWash`). Not enforced, the wash is slate.
- **Solid chip for what's happening now.** The status chip is filled (`Theme.strong`, white text) while something is happening: charging, a discharge, Top up, calibration, a heat pause (`AppModel.statusIsActive`). Resting states (holding, on battery, paused) keep the 14% tint. A chip for something not enforced keeps the tint, leads with a dashed circle and never fills.
- **Action discs.** An available `ActionTile` shows its symbol white on a filled disc in `Theme.strong(tint)` over a light vertical tint; an unavailable one keeps the plain grey symbol and dashed outline.
- Every page and the popover start with a `ModeBanner` when Plateau isn't in control: **Simulation** (dusk), **Preview of this Mac** (dusk) or **Monitoring only** (slate). In the simulator, feature badges read "Simulated", never "Works". The menu-bar item shows a flask. In the dashboard window the banner is **pinned** above the scrolling page, with the answer to the last button press (`ActionMessageBar`) under it, so neither scrolls away; a hairline separates them from the page. The banner keeps one height on every page: where its link would lead to the page already shown, plain words take the link's place.
- Text and icons in a palette colour use `Theme.ink(_:)`, a darker (light mode) or lighter (dark mode) version, for readable contrast on tints and translucent backgrounds. Small text is never tertiary grey: captions are 12 pt and footnotes 11 pt in secondary.
- Surfaces, notices, banners and unavailable tiles sit on `Theme.surfaceFill` (macOS's control background at 88% opacity), so they read cleanly over the translucent menu-bar window.
- Every page uses the same `PageShell`: title, a one-sentence summary, the mode banner (in the window: pinned above it), then any not-enforced notices.
- **A button that can't run now is dashed, with its reason beside it.** Page buttons follow the same blockers as the popover's tiles (`dischargeBlocker`, `topUpBlocker`). A feature-level reason ("Needs helper") is the row's badge and isn't repeated; a momentary one ("Battery at 47%", "Plug in first", "Calibrating") is a footnote beside the button, and the button carries it as its VoiceOver value. Pressing a button whose answer repeats renews the message and announces it again.
- **Only what the helper confirmed is drawn as done.** The charger counts as off, for the chip, the gauge, the power-flow diagram and the sleep assertion, only once the helper (or the simulator) confirms it. The "hasn't confirmed" notice waits 2 s for the reply, so an ordinary wait doesn't flash it. A battery reading older than 15 s isn't shown: the page falls back to the solid "unreadable" warning. The limit mark is dashed whenever the limit isn't holding, including a charge above it.
- **Energy Mode** (helper-next): Overview's "Energy Mode" statistic and Settings' "Energy Mode now" row read macOS's mode per power source (`pmset -g custom`, read-only, once a minute and right after Plateau changes it); macOS's live Low Power flag wins over an older reading. High Power has no colour of its own: it's a setting, not a battery state.
- **Say a limitation once.** The notice is where "why Plateau can't do this" is explained. The other places stay quiet: the status chip reads "Not enforced", the gauge tick is dashed (its label is just "Limit 80%"), the reason line under the gauge says what the battery is really doing ("Above the 80% limit, not charging"), and unavailable tiles carry a few words. The Monitoring only banner states the mode, not each missing feature. The chip, the gauge colour and the reason line follow one decision (`StatusLine.matches`): Plateau's mode shows only while it's enforced *and* visibly true; otherwise all three describe what the battery is physically doing, so 85% under an 80% macOS limit never reads "Holding at limit", and 78% waiting for macOS to resume never reads "Charging". Those physical words claim nothing about a cause and are slate: "Not charging" (not "Charging paused": nobody paused it), "Battery assisting" for a weak charger (not an ochre "Discharging", which is a discharge Plateau runs), "On battery"; only "Charging" keeps meadow. The reason line is left out where it would only repeat the readout (on battery, battery assisting). macOS's time to 100% shows only where the battery is headed there (limit 100%, Top up, calibration, or a limit nothing holds).
- **A short reason links to the long one.** A feature badge, the Monitoring only banner ("See why in Hardware & Safety") and the popover footer's helper status are buttons that open Hardware & Safety. A disabled action tile whose reason is the feature itself opens Hardware & Safety on that feature's group (a chevron says so); one blocked only for now ("Plug in first") does nothing.
- A switch for a feature that can't run here shows **off** (and disabled), whatever is saved; the saved setting is kept for when the feature becomes available.
- Every control has an accessibility name: switches, steppers and sliders get a real title with `.labelsHidden()` where the row already shows it as text.
- The popover is as tall as the screen allows less 48 pt, between 480 and 900 pt (renders use 640 pt). The banner and footer stay put; the middle scrolls, with a faded lower edge and a hairline above the footer when there's more below. The footer has ⌘, (opens Settings) and ⌘Q (quit); the dashboard window has the same two as menu commands.

## Where each piece is used

| Piece | Used for |
|---|---|
| `PlateauGauge` | Popover and Overview only |
| `HeroSurface` | The readout and gauge, popover and Overview only |
| `Surface` | Power flow, calibration steps, charts |
| `IconTile` | Sidebar rows and page headers only |
| `PageSection` + `Hairline` | Every group of settings, values or rows |
| `SettingRow` | Every setting: title, availability badge, explanation, control on the right |
| `Chip` / `FeatureBadge` | Status: mode, feature state, task outcome |
| `NoticeBox` | Why something isn't enforced (dashed, slate) |
| `WarningBox` | A real condition that needs attention (solid): a weak charger (ochre), another battery app running (slate) |
| `ActionMessageBar` | The result of the last action that didn't go as asked; dismissible, gone after five minutes; in the popover and on every page |
| `StatValue` | A labelled number: icon and title, value, optional detail line |
| `PowerFlowView` | Charger to Mac to battery; dashed legs carry nothing |

## Known rendering gaps

The screenshots in `docs/screenshots` come from SwiftUI's off-screen renderer, and it doesn't match the live window in three places. None has been checked in the live app yet, because that needs Screen Recording permission or someone looking:

- Switches show the knob in the right position but without the `plateau` tint.
- The selected sidebar row comes out as a solid black bar. If the live window does the same, replace the `List` selection with custom rows drawn from these tokens.
- The live window shows the page name in both the toolbar (`navigationTitle`) and the page header, which may read as doubled.
- The `*-monitoring-only` images are the state this Mac runs in today (macOS's Charge Limit at 80%, helper not installed). They come from the recorded probe fixture with pretend readings, drawn as normal mode would draw them (a renderer-only switch, `plateauRenderAsNormalMode`); the app itself never draws a preview without its "Preview of this Mac" banner. Every page also has a `-dark` render.
- The popover renders are capped at 640 pt (the real popover grows to 900 pt on a tall screen), so they show only what's above the fold.
- Off-screen capture draws neither materials nor blur. The `popover-*-busy` images put a striped backdrop under the window colour at 72% opacity with no blur, which is harsher than the real menu-bar window. Use them as a worst case; the real check is item 5 of `docs/hands-on-check.md`.
