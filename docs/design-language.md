# Plateau design language: "terrain"

Plateau keeps a battery level flat, the way a plateau is a flat-topped hill. The interface takes that one image and uses it in one place: the gauge. Everything else stays quiet so the gauge, and the difference between what Plateau wants and what's actually happening, are easy to read.

The tokens live in `Sources/App/Theme.swift`, the shared pieces in `Sources/App/Components.swift`. A view should build from these and never pick its own colours, sizes or spacing.

## The seven rules

1. **One bold element.** The gauge (`PlateauGauge`) is a bar with one labelled target tick at the limit ("Limit 80%"; dashed and "not enforced" when Plateau can't hold it). Sailing is stated in words, not drawn, so the bar carries one mark. It appears in the popover and on the Overview page and nowhere else.
2. **Solid means real, dashed means not happening.** A solid line, fill or label is a fact: power is flowing, the feature works, the task ran. A dashed one is intent that isn't being carried out, or something possible here but switched off: the mesa when the limit isn't enforced, the "Not enforced" chip, a power-flow leg with no current, an unavailable button, a calibration step not reached yet, an "Off until checked" badge.
3. **Surfaces are for live instruments only.** The readout, gauge, power flow, calibration progress and charts sit on a tinted `Surface`. Settings, values and lists sit flat on the page, separated by `Hairline`s under a `PageSection` heading. There are no cards around settings.
4. **Colour always means a state.** No colour is used for decoration.

   | Token | Hex | Means |
   |---|---|---|
   | `plateau` | #1F8A84 | Holding at the limit, sailing, the app's own controls |
   | `meadow` | #4E9F5A | Charging, a feature that works (fully or approximately), a task that ran |
   | `ochre` | #C98A2B | Discharging, battery power |
   | `ember` | #C8553D | Heat; a feature Plateau has no documented, verified way to do on this Mac (other software may still manage it) |
   | `dusk` | #6B5FD3 | Calibration, simulation, preview |
   | `slate` | #6E7B88 | On battery, idle, not enforced, switched off (dashed), not built yet (solid), the Mac's own draw |

5. **Two type voices on one scale.** Numbers use SF Pro Rounded with monospaced digits (`display` 56, `readout` 40, `value` 17, `smallValue` 13). Words use SF Pro Text (`title` 22, `heading` 13, `body` 13, `caption` 12, `footnote` 11, plus `label` 11 and `button` 12 for text on controls). Code and SMC keys use `code`.
6. **One button style.** `.plateauButton(.primary | .secondary | .quiet, tint:)` covers every button, `ActionTile` and the `Segmented` choice control. The tint follows rule 4: Discharge is ochre, Top Up meadow, Calibrate dusk. One named exception: `KeepAwakeMenu`, a borderless menu whose label *is* the current state ("Off", "Awake, 25 min left"), in the button typeface and the plateau tint. Use it only where the control and its state are the same words.
7. **Plain words.** Sentence case and no all-caps labels. Each fact gets its own line, with no "A · B · C" strings and no "Label: value" run-ons. Say "charger", never "adapter". A feature keeps one name: the Hardware page uses the section or setting name from Charge Control (Discharge covers both "Automatic discharge" and "Discharge now"). Saved and IPC raw values never change; display names come from `Theme.title(_:)`.

## Spacing and shape

- Spacing steps: `xs` 4, `s` 8, `m` 12, `l` 16, `xl` 24, `xxl` 32. Pages use `xxl` padding and `xl` between sections.
- Radii: surfaces 12, controls 8, chips are capsules.
- Every page and the popover start with a `ModeBanner` when Plateau isn't in control: **Simulation** (dusk), **Preview of this Mac** (dusk) or **Monitoring only** (slate). In the simulator, feature badges read "Simulated", never "Works". The menu-bar item shows a flask.
- Text and icons in a palette colour use `Theme.ink(_:)`, a darker (light mode) or lighter (dark mode) version, for readable contrast on tints and translucent backgrounds. Small text is never tertiary grey: captions are 12 pt and footnotes 11 pt in secondary.
- Surfaces, notices, banners and unavailable tiles sit on `Theme.surfaceFill`, close to the window colour, so they read cleanly over the translucent menu-bar window.
- Every page uses the same `PageShell`: title, a one-sentence summary, the mode banner, then any not-enforced notices.

## Where each piece is used

| Piece | Used for |
|---|---|
| `PlateauGauge` | Popover and Overview only |
| `Surface` | Readout, power flow, calibration steps, charts |
| `PageSection` + `Hairline` | Every group of settings, values or rows |
| `SettingRow` | Every setting: title, availability badge, explanation, control on the right |
| `Chip` / `FeatureBadge` | Status: mode, feature state, task outcome |
| `NoticeBox` | Why something isn't enforced (dashed, slate) |
| `StatValue` | A labelled number: icon and title, value, optional detail line |
| `PowerFlowView` | Charger to Mac to battery; dashed legs carry nothing |

## Known rendering gaps

The screenshots in `docs/screenshots` come from SwiftUI's off-screen renderer, and it doesn't match the live window in three places. None has been checked in the live app yet, because that needs Screen Recording permission or someone looking:

- Switches show the knob in the right position but without the `plateau` tint.
- The selected sidebar row comes out as a solid black bar. If the live window does the same, replace the `List` selection with custom rows drawn from these tokens.
- The live window shows the page name in both the toolbar (`navigationTitle`) and the page header, which may read as doubled.
- Off-screen capture draws neither materials nor blur. The `popover-*-busy` images put a striped backdrop under the window colour at 72% opacity with no blur, which is harsher than the real menu-bar window. Use them as a worst case; the real check is item 5 of `docs/hands-on-check.md`.
