<p align="center"><img src="docs/brand/plateau-banner.png" width="880" alt="Plateau, by Kiln: keeps your Mac's battery at a gentler charge"></p>

# Plateau

<sub>Made by <a href="https://hrithikdalal.com/kiln/">Kiln</a></sub>

**A menu-bar app that looks after your Mac's battery.** Plateau shows what the battery is doing right
now and how it has behaved over the last week. It can hold the charge at a limit that's gentler on the
battery, pause charging, run the Mac from the battery while plugged in, top up to 100% before a trip,
and do all of this on a schedule.

Everything runs on your Mac. There's no account, no network access and no analytics.

<p align="center">
  <img src="docs/screenshots/popover-holding.png" width="300" alt="The popover in light mode: 80%, holding at the limit">
  &nbsp;&nbsp;
  <img src="docs/screenshots/popover-holding-dark.png" width="300" alt="The same popover in dark mode">
</p>

<p align="center"><sub>Screenshots come from Plateau's built-in simulator, so they show pretend readings.</sub></p>

## Features

### See what your battery is doing

- **Menu bar and popover:** the charge, what's happening ("Charging", "Holding at limit", "Coming down
  to 80%"), and the limit, a click away.
- **Dashboard:** battery health (maximum capacity), cycle count, temperature, and a live power flow
  between the charger, the Mac and the battery. With the helper, also the power drawn by the CPU, GPU
  and Neural Engine.
- **History:** charge, temperature, power and capacity, one sample a minute, kept for a week.

<p align="center"><img src="docs/screenshots/page-history.png" width="560" alt="The History page: charge, temperature and power charts"></p>

### Control charging

These need Plateau's helper, which you install from the app with your password (see
[Turn on charge control](#turn-on-charge-control-optional)).

- **Charge limit:** set macOS's own Charge Limit (50% to 100%, in steps of 5%) from Plateau.
  That's lower than System Settings goes, which stops at 80%.
- **Top up:** lift the limit to 100% once, until you unplug or stop it, then put your limit back.
- **Pause charging:** stop charging about where the battery is now, from 50% up, while the Mac runs from the
  charger. Your limit comes back when you click **Resume**, unplug, or quit Plateau.
- **Discharge:** run the Mac from the battery while it's plugged in, down to a target, then switch back
  to the charger. **Automatic discharge** does this whenever the battery is above the limit.
- **Calibration:** charge to 100%, run down to 10%, charge to 100% again, then return to the limit. It takes
  several hours. A full run hasn't been tried yet.
- **Heat protection:** when the battery gets too warm while charging, pause charging until it has cooled,
  for at least 5 minutes, then charge for at least 5 minutes before the next pause. It's off until you turn it on.

<p align="center"><img src="docs/screenshots/popover-discharging.png" width="300" alt="The popover while discharging to 80%"></p>

### Automate it

- **Schedule:** set the limit, top up, pause charging, discharge, calibrate, or turn Low Power Mode on or off, at set
  times, once or repeating. Tasks run while Plateau is open and the Mac is awake; to catch up on one the Mac
  slept through, turn on **Run missed tasks on wake**. If you travel, a repeating task keeps its time of day in
  the new time zone.
- **Energy Mode rules:** turn Low Power Mode on or off by power source and when the battery runs low,
  and, on a Mac that has High Power Mode, switch to it on a strong charger while the battery is cool.
- **Keep awake:** keep the Mac awake for 30 minutes, an hour, 3 hours or until you turn it off.
- **Shortcuts:** `plateau://` links for the Shortcuts app (listed [below](#shortcuts-and-links)).

<p align="center"><img src="docs/screenshots/page-schedule.png" width="560" alt="The Schedule page with a monthly calibration and a weekly top up"></p>

### Safe by default

- Without the helper, the app only **reads** the battery. It changes no charging or power setting.
- The helper changes only what has passed its check on your Mac, one feature at a time. The one exception is
  macOS's own Charge Limit, which works at once and is confirmed as you use it. Each check
  puts back what it changed, and you can stop it while it runs.
- If Plateau quits, crashes or stops answering, or the Mac sleeps or restarts, the helper puts the
  charger back on. Quitting also puts your limit back after a top up, a pause or a calibration. After a
  crash or a force quit, that happens when you next open Plateau.
- The **Hardware & Safety** page shows what works on your Mac, what's waiting for setup and what
  isn't possible, and why.
- A **simulator** lets you try the controls on pretend readings (the schedule waits while it's on).

On the Mac Plateau was built on (macOS 27), the only known way to stop charging and stay on the charger is
macOS's own limit, so Plateau works with that limit rather than around it:

- The limit is macOS's Charge Limit, from 50% to 100%. macOS keeps it even when Plateau is closed, and
  lets the battery rest a little under it. Above the limit, macOS runs the Mac on battery down to it,
  even with the charger connected.
- System Settings goes no lower than 80%. Set a lower limit in Plateau, and leave the slider in System
  Settings alone: moving it replaces your limit.
- Limits under 80% have been tried on one Mac, at 70%, 75% and 77% on macOS 27.3. If macOS doesn't take the limit
  you pick, Plateau tells you.
- **Pause charging** holds macOS's limit at the charge the battery has now, or one point higher if it's
  charging. macOS takes a lower limit only when the percentage next changes, so a pause can take a few
  minutes to start, and Plateau says it's waiting. Plateau sets no limit under 50%, so a pause can't be
  lower either.
  A pause stays on while the Mac sleeps. If macOS doesn't hold it, Plateau ends the pause, puts your limit
  back and says so. Choosing another limit in System Settings also ends it, and that limit stays.
- **Heat protection** pauses charging the same way, and puts your limit back before the Mac sleeps. Under
  50% it switches the charger off for 5 minutes at a time instead, so the Mac runs from the battery. It
  does that only at 25% or more, never takes the battery to 20% or below, and the charger comes back on before
  sleep and when Plateau quits.
- **Pause** and **Resume** have been tried on one Mac: paused at 82% while charging, it stopped at 83% within two
  minutes and held there, and charging started again less than a minute after **Resume**. A pause
  at 82% also held through about 12 minutes of sleep; a whole night hasn't been tried. Heat protection holds
  the charge the same way but hasn't been tried on a warm battery yet.
- **Charge to Full Now**, in macOS's battery menu, switches the Charge Limit off. It charges to 100%, ends a
  pause, and leaves the limit off afterwards: on the Mac it was tried on, the limit was still off more than an
  hour after the battery was full. Plateau shows **Off in macOS** under **Charge limit**. To get your limit
  back, set it again in Plateau. For one full charge that puts your limit back by itself, use **Top up**.
- Plateau doesn't offer stopping charging on sleep.

### Changes take a moment

macOS does the charging and decides when to act on a new limit, so the battery doesn't always follow at once
or stop on the exact percentage. This is normal:

| What you do | What to expect |
|---|---|
| Set a lower limit, or click **Pause**, while charging | macOS switches when the percentage next changes, then takes up to about a minute to stop. The charge can end a point higher than when you clicked |
| Set a higher limit, or click **Resume** | Charging starts within about a minute |
| Set a limit below the current charge | The Mac runs from the battery down to the limit, with the charger connected. The percentage can stay the same for the first 10 minutes, and going from 80% to 70% took about half an hour |
| Leave the battery at its limit | It can rest a point or two under the limit without charging |

These times were measured on one Mac. They vary with the charger and with what the Mac is doing.

The power numbers don't always add up either: macOS refreshes the battery's reading about once a minute, while
the Mac's and the charger's are live.

## What you need

- A Mac with Apple silicon on **macOS 26.4 or later**. That's when Apple added the Charge Limit that
  Plateau's limit, Top up and calibration rely on. Intel Macs aren't supported.
- An administrator account. On a standard account Plateau can only read the battery, even if an
  administrator's password installed the helper.
- No other battery app running. Two battery apps would fight over the same settings, so quit any other
  one and remove it from your login items.

Plateau has mostly been run on one Mac model (Mac16,7, on macOS 27). On a MacBook Air (Mac16,13, on macOS 26.6)
the Energy Mode check has passed; the Air has Low Power Mode but no High Power Mode. Every Mac runs its own checks
before a feature is switched on, so a feature that doesn't work on yours stays off.

## Install

### Option 1: Download the app

1. Download **Plateau-&lt;version&gt;.zip** from the [latest release](https://github.com/HrithikDalal/Plateau/releases/latest),
   or in Terminal:
   ```sh
   gh release download --repo HrithikDalal/Plateau --pattern 'Plateau-*.zip'
   ```
2. Double-click the zip and drag **Plateau.app** into **Applications**.
3. Open Plateau from Applications. Plateau isn't notarized by Apple, so the first time you do this, macOS says it
   can't verify the app. Click **Done**, then go to **System Settings → Privacy & Security**, scroll to
   *Plateau was blocked*, and click **Open Anyway**. You're asked once for each version you download; later
   opens work normally.

   If you'd rather use Terminal, this does the same:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Plateau.app
   ```

The download includes everything, the helper too, so there's nothing to build. You install the
helper from inside the app, and Plateau then checks each feature by itself and switches on the ones that pass.

### Option 2: Build it yourself

This needs the free Command Line Tools (`xcode-select --install`), with Swift 6. Xcode isn't needed.

```sh
git clone https://github.com/HrithikDalal/Plateau.git
cd Plateau
make test
make install
open /Applications/Plateau.app
```

`make test` runs every test on pretend data and changes nothing on your Mac (one test reads your
Energy Mode settings). `make install` builds the app and copies it to `/Applications`. Every test
should pass. Don't install if any fail.

If you can't write to `/Applications`, run `mkdir -p ~/Applications`, then
`make install INSTALL_DIR="$HOME/Applications"`. Use `~/Applications/Plateau.app` wherever this README
says `/Applications/Plateau.app`, and pass the same `INSTALL_DIR` to `make uninstall-app`.

### First run

- The battery readout appears in the menu bar. Click it to open the popover (the menu-bar window).
  Its **Dashboard** button opens the full window.
- The first time Plateau opens, it shows a **Set up Plateau's helper** window. Click **Install helper…** to
  install the helper now (see [Install the helper](#1-install-the-helper)), or **Not now** to skip it. This window doesn't
  appear again. To install the helper later, click **Install helper…** in the *Monitoring only* banner, or click
  **No helper** at the bottom of the popover to open **Hardware & Safety**, which has the same button.

  <p align="center"><img src="docs/screenshots/helper-prompt.png" width="480" alt="Set up Plateau's helper: what the helper unlocks, that Plateau then checks each feature by itself and puts back what a check changes, and where to install it later, with Not now and Install helper buttons"></p>

- To start Plateau when you log in, turn on **Open at login** on the dashboard's **Settings** page.
- To try the controls on pretend readings first, quit Plateau, then run this in Terminal (while Plateau is
  open it only brings up the dashboard, on the real battery):
  `open /Applications/Plateau.app --args --simulation-only`.

At this point Plateau shows everything about your battery, plus macOS's own limit.

**Just want charging to stop at 80%?** macOS does that by itself. Open **System Settings → Battery**, click the
info button (ⓘ) next to **Charging**, and set **Charge Limit** to 80%. Many people need nothing more.

## Turn on charge control (optional)

Charge control needs Plateau's **helper**, a small background service that runs as root. It's the only
part of Plateau that changes charging or Energy Mode. Installing it asks for your password once. After that, Plateau
checks each feature on your Mac by itself and switches on the ones that pass. Read
[docs/SAFETY.md](docs/SAFETY.md) first: it explains what the helper can change, how it undoes changes,
and the evidence behind each feature.

Your charge limit, Top up and Pause charging work as soon as the helper is installed. You don't need to turn anything on
in System Settings first.

### 1. Install the helper

Click **Install helper…** in any of three places: the **Set up Plateau's helper** window that appears the
first time Plateau opens, the *Monitoring only* banner, or the Helper section of the dashboard's
**Hardware & Safety** page. All three run the same install.

<p align="center"><img src="docs/screenshots/helper-not-installed.png" width="560" alt="The Helper section: Not installed, with an Install helper button"></p>

macOS then asks for your password in its own dialog. The dialog says "Allow administrator access for a
script started by …?" and warns that **Apple could not verify this script is free of malware**. That
warning is expected: Plateau is shared for free, without a paid Apple Developer ID, so Apple hasn't
checked it. The script is `Plateau.app/Contents/Resources/Helper/plateau-admin.sh`, and you
can read it before you agree. It installs only the helper that came inside the app, and only if its checksum
matches the one built into Plateau. It also records that you agreed to the checks.

When it's done, the Helper section of **Hardware & Safety** says **Installed and running**. Later, the same section
offers **Update helper…** (when a new Plateau carries a different helper) and **Remove helper**.

### 2. Plateau checks each feature on your Mac

You don't need Terminal or a second password. While Plateau is open, it runs one check at a time, when your Mac
is in the right state for it, and switches on each feature whose check passes. A setting that works on
one Mac proves nothing about another, so every Mac runs its own checks.

**Your charge limit doesn't wait for a check.** It works right away, and Plateau confirms it in the background as you
use it: macOS takes a limit you set, and the battery stops there. If you'd rather know now, click **Check now** on
the dashboard. After 15 days without an answer, Plateau runs the check itself. If macOS doesn't keep the limit, Plateau
says so, stops changing it, and checks it again.

| Check | What it turns on | When it runs | What you'll notice |
|---|---|---|---|
| Power by component | CPU, GPU and Neural Engine power on Overview | Any time | Nothing |
| Energy Mode | Low Power Mode, and High Power Mode on a Mac that has it | Any time | Nothing (Low Power Mode is switched on, or off where it's already on, and put back within seconds) |
| Charger switch | Discharge, automatic discharge, calibration, and heat protection's fallback (switching the charger off) | Plugged in, battery at 30% or more | The charger is switched off for 1 to 2.5 minutes: macOS shows it as disconnected and the Mac runs from the battery. The whole check takes up to 5 minutes |
| macOS's Charge Limit | Nothing new: the limit, Top up, Pause charging and heat protection are already on | When you click **Check now**, or if using it hasn't settled it. Plugged in, macOS's limit at 90% or lower, the battery between 3% under and 5% over that limit, and not charging | The limit is raised by 10 points for up to 15 minutes, then put back. The whole check usually takes 6 to 8 minutes, and at most about half an hour |

Each check waits until its conditions have held for two minutes, and never runs during a discharge,
Top up, pause or calibration. While one runs, the popover and the dashboard say how long it usually takes and how
far it is, with **Stop**:

<p align="center"><img src="docs/screenshots/popover-setup-check.png" width="300" alt="The popover while a check runs: Checking charger switch on this Mac, with a Stop button"></p>

**Hardware & Safety → Setting up on this Mac** shows each check's state: waiting (and for what),
checking, on, or didn't pass (and why). Clicking a badge such as **Needs helper** or **Waiting for limit check**,
anywhere in the app, opens this page at the helper or at that check.

<p align="center"><img src="docs/screenshots/setup-one-failed.png" width="640" alt="Setting up on this Mac: Power by component and Energy Mode on, Charger switch didn't pass with a Check again button, macOS's Charge Limit on and being confirmed in the background, with a Check now button"></p>

- **Stop** ends a check and puts back what it changed. Plateau doesn't start a check you stopped again
  by itself: its row says **Stopped: you stopped it**, and **Check again** runs it when you're ready.
- **Switch off** turns a feature off and undoes its change to the charger or macOS's limit, which goes back to what
  it was before Plateau changed it. Energy Mode stays as Plateau left it: set it in System Settings → Battery. **Check and switch on** checks
  the feature again and turns it back on if it passes.
- A feature that **didn't pass** is switched off, even if it was on before, and stays off. **Check again**
  runs its check once more.
- After a macOS update your limit keeps working, and Plateau confirms it in the background again. The other features'
  checks run again by themselves, since the update may have changed how the Mac charges; each is off until its check
  passes, usually within a few minutes with the charger connected. **macOS was updated** at the top of the popover
  and the dashboard says so. A feature that didn't pass waits for **Check again**.
- Plateau posts a notification when a check passes or doesn't (the dashboard's **Notifications**
  page, **Feature checks**).

Calibration's charging steps need macOS's limit out of the way. Plateau lifts the limit for each of them and puts
it back after.

## Updating

- **Downloaded app:** quit Plateau, download the latest release, and replace **Plateau.app** in **Applications**.
  macOS blocks each downloaded version the first time you open it: click **Open Anyway** again (see
  [Download the app](#option-1-download-the-app)).
- **Built yourself:** run `git pull` and `make test`, quit Plateau, then run `make install`.
- **Helper:** if the new Plateau carries a different helper, **Hardware & Safety** says **Installed, from a
  different version of Plateau**. Click **Update helper…** and enter your password. You're asked only when the
  helper's own code has changed: an update that changes only the app keeps the helper you have. When the two
  don't fit together, Plateau only reads the battery until you update the helper. Features
  that passed their checks stay on. If the new helper checks one of them differently, Plateau checks
  that one again by itself.

## Removing Plateau

1. If you installed the helper, open **Hardware & Safety** and click **Remove helper**. It first undoes
   every change to the charger and to macOS's limit, then removes the helper. The limit goes back to what it was
   before Plateau changed it, so a limit you set in Plateau goes too. Low Power Mode and Energy
   Mode stay as they are. Plateau's check
   results are kept, so installing again turns the same features back on without checking them again
   (unless macOS has been updated in the meantime). To delete them too, choose **Remove and forget the checks**.

   If the helper can't confirm the charger is back to normal, nothing is removed. The page says why and
   offers **Start helper…**, so the helper can still put the charger back to normal. If only macOS's limit couldn't be put
   back, the page also offers **Remove anyway**. If you use it, check your limit in **System Settings → Battery → Charging** afterwards.
2. Quit Plateau and move **Plateau.app** to the Bin (or run `make uninstall-app` if you built it). If you
   also want to delete Plateau's settings and history, do that first (see below).

Already deleted the app? Its helper is still installed. Download Plateau again, open it, and do step 1.

To also delete Plateau's settings and history, quit Plateau and run this in Terminal before you move the
app to the Bin:

```sh
sudo zsh -f /Applications/Plateau.app/Contents/Resources/Helper/uninstall-helper.sh --user-data
```

## If something goes wrong

### Quick fixes

| What you see | What to do |
|---|---|
| macOS says Plateau can't be opened | **System Settings → Privacy & Security → Open Anyway** (see [Download the app](#option-1-download-the-app)) |
| Plateau says **Off in macOS**, **Turn on Charge Limit** or **Not enforced**, or the battery charges past your limit | macOS's Charge Limit is most likely off. If Plateau lets you choose a limit, choose it there. Otherwise turn on Charge Limit, at 90% or lower: **System Settings → Battery**, the info button (ⓘ) next to **Charging** |
| The limit or charging changes by itself | Another battery app may be running: quit it and remove it from your login items |
| A feature shows **Needs helper**, **Waiting for … check** or **Didn't pass** | Click the badge. It opens **Hardware & Safety** at the helper or at the check the feature waits for, which says what's missing |
| The popover's footer says **Update helper** | Click **Update helper…** in **Hardware & Safety** and enter your password (see [Updating](#updating)) |
| The popover's footer says **Helper problem** or **No helper** | Open **Hardware & Safety**, which offers to start or install it. Or check the service: `sudo launchctl print system/com.plateau.helper \| grep state` should say `running` |
| The charge limit doesn't seem to hold | Check the limit macOS holds: `pmset -g battlimit`. While charging, macOS may show the old limit until the percentage next changes. Give it a few minutes (see [Changes take a moment](#changes-take-a-moment)) |
| Charging is stuck under your limit after a crash or force quit | A pause was running. Open Plateau: it puts your limit back and ends the pause |
| You want the charger and limit put back now | Quit Plateau, then run `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset`. It switches the charger back on and puts macOS's limit back to what it was before Plateau changed it, so a limit you set in Plateau goes too. Energy Mode stays as it is |
| You want to turn one feature off but keep the helper | Click **Switch off** next to its check under **Hardware & Safety → Setting up on this Mac** |
| Plateau's icon isn't in the menu bar | The menu bar may be full. Open Plateau again from Applications: the dashboard appears |
| You see several Plateau entries in Spotlight or Launchpad | Delete any copies of **Plateau.app** outside **Applications** |

### Collect details

None of these commands change anything. In Terminal, run the ones that apply and keep the output for
your [issue](#report-an-issue):

```sh
sw_vers -productVersion; sysctl -n hw.model
defaults read /Applications/Plateau.app/Contents/Info.plist CFBundleShortVersionString
pmset -g batt; pmset -g battlimit
ls ~/Library/Logs/DiagnosticReports | grep -i plateau
```

These show your macOS version and Mac model, Plateau's version, the charge, the charger and macOS's
limit, and any Plateau crash reports. If the helper is installed, also run these, for its version,
the changes it has recorded, macOS's limit as it reads it, and its recent log:

```sh
/Library/PrivilegedHelperTools/com.plateau.helper --version
/Library/PrivilegedHelperTools/com.plateau.helper --record
/Library/PrivilegedHelperTools/com.plateau.helper --macos-limit
tail -50 /var/log/com.plateau.helper.log
```

Also take a screenshot of the popover and of **Dashboard → Hardware & Safety**.

**Don't paste** the full output of `ioreg`, `system_profiler` or `pmset -g everything`. They include
serial numbers and other identifiers that an issue doesn't need.

### Try it in the simulator

Quit Plateau, then run `open /Applications/Plateau.app --args --simulation-only`: it opens on pretend readings. If a
problem shows up there too, it's in the app, not in your Mac's hardware. In your issue, say whether it
shows up in the simulator.

### Report an issue

If something still looks wrong, [open an issue](https://github.com/HrithikDalal/Plateau/issues/new).
Include:

- what you did, what you expected, and what happened instead;
- your Mac model and macOS version, and how you installed Plateau (download or build);
- the output and screenshots from [Collect details](#collect-details).

## Shortcuts and links

`plateau://limit/80`, `plateau://discharge/50`, `plateau://topup`, `plateau://calibrate`,
`plateau://pause`, `plateau://resume`, `plateau://stop`, `plateau://lowpower/1`, `plateau://awake/60`, `plateau://awake/off`

Use them in the Shortcuts app with **Open URL**. The dashboard's **Shortcuts** page lists each one with
what it does and a **Copy** button.

- `plateau://limit/<n>` sets macOS's limit, which takes 50 to 100 in steps of 5. Any other number is
  rounded to the nearest step, and the question it asks before running (see below) names the limit that will be set.
- `plateau://pause` pauses charging, like the **Pause** button, and `plateau://resume` ends the pause. Under
  50% charging can't be paused, and Plateau says so.
- `plateau://lowpower/0` turns Low Power Mode off.
- `plateau://awake/30`, `/180` and `/on` keep the Mac awake for 30 minutes, 3 hours or until you turn
  it off.

Any app or web page can open these links, so most ask you to **Allow** or **Cancel** first: every link
that changes charging or Low Power Mode, and `plateau://awake/on`. `plateau://resume` doesn't ask: it only
goes back to your own limit. `plateau://stop` asks while a
calibration is running, since a stopped calibration can't be resumed, and while an automatic discharge is
running, since it also switches **Automatic discharge** off. **Cancel** is the default
button, so pressing Return never allows a link.

## For developers

| Folder | What's in it |
|---|---|
| `Sources/Core` | Shared by the app and the helper: the app–helper protocol and client, the socket, the write policy, setup checks, probe and battery types, Energy Mode types and the High Power rules |
| `Sources/AppCore` | The app's own logic: charge controller, heat protection, calibration, scheduler, Low Power Mode rules, history, simulator, feature matrix, notifications |
| `Sources/Hardware` | Battery reader (numeric fields only), SMC client, key probe |
| `Sources/Helper` | The root helper: policy, change record and rollback, setup checks |
| `Sources/App` | Menu-bar popover, dashboard, settings, helper setup, screenshot renderer |
| `Sources/Tests` | Swift Testing suites, run as a plain executable by `make test` |
| `scripts/` | The app's root entry point (`plateau-admin.sh`), helper install and uninstall scripts, the launchd file, the icon generator |
| `docs/` | [SAFETY.md](docs/SAFETY.md), [design-language.md](docs/design-language.md) and [HANDOFF-NEXT.md](docs/HANDOFF-NEXT.md) (the hardware runbook and results) |

The helper is compiled from `Core`, `Hardware` and `Helper` only, and its build ID covers exactly
those. A change in `AppCore` or `App` leaves the helper as it is.

To install the helper from Terminal instead of from the app, run these in the `Plateau` folder. Check
that `git status` shows nothing unexpected in your copy, and run `shasum` as yourself, not with sudo.
Note the checksum it prints and pass it to `--consent`, which lets the helper check and switch on
features:

```sh
git status
make helper
shasum -a 256 build/com.plateau.helper
sudo scripts/install-helper.sh --consent <that checksum>
```

To remove it again, run `sudo scripts/uninstall-helper.sh`. It first undoes every change to the
charger and to macOS's limit. Add `--forget` to also delete the check results.

### Checking a feature by hand

The app runs these checks itself. To run one by hand, use the helper that came inside the app, with the
helper service stopped (the `--verify-` checks refuse to run while the service is running):

| Feature | Check |
|---|---|
| `macOSChargeLimit` | `--verify-macos-limit` ([SAFETY §4b](docs/SAFETY.md)), battery between 3% under and 5% over macOS's limit, and not charging |
| `adapterControl` | `--verify-adapter` ([SAFETY §4](docs/SAFETY.md)), battery at 30% or more |
| `powerMetrics` | `--power-sample`, run with sudo, prints CPU, GPU and Neural Engine power |
| `powerMode` | Note your usual value first (`pmset -g custom` lists `powermode` for each power source), run `sudo pmset -c powermode 1`, check that System Settings → Battery shows Low Power, then put your value back. The app's own check does the same on each power source |

Quit Plateau first. If you built the helper yourself, set `H` to `build/com.plateau.helper` instead.
The `xattr` line clears the quarantine flag a downloaded copy carries. To check the charger switch,
use `--verify-adapter` in place of `--verify-macos-limit`.

```sh
H=/Applications/Plateau.app/Contents/Resources/Helper/com.plateau.helper
sudo launchctl bootout system/com.plateau.helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-1
sudo install -o root -g wheel -m 755 "$H" /var/tmp/plateau-verify-1/
sudo xattr -c /var/tmp/plateau-verify-1/com.plateau.helper
sudo /var/tmp/plateau-verify-1/com.plateau.helper --verify-macos-limit --i-understand
sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist
```

Exit code 0 means it passed; SAFETY.md explains the other codes. A check run by hand doesn't switch
anything on. To switch features on by hand, write the policy file yourself, listing only the features that
passed. The command below replaces the whole file, so include every feature that's already on
(`/Library/PrivilegedHelperTools/com.plateau.helper --policy` shows them). Each `verifiedOn` entry must
name your Mac's stamp: the part after `this Mac:` on the second line that
`/Library/PrivilegedHelperTools/com.plateau.helper --version` prints (for example `Mac16,7 macOS 26C62`):

```sh
sudo tee "/Library/Application Support/Plateau/helper-policy.json" >/dev/null <<'JSON'
{ "macOSChargeLimit": true, "adapterControl": true,
  "evidence":   { "macOSChargeLimit": "--verify-macos-limit PASS <date>",
                  "adapterControl":   "--verify-adapter PASS <date>" },
  "verifiedOn": { "macOSChargeLimit": "<your Mac's stamp>",
                  "adapterControl":   "<your Mac's stamp>" } }
JSON
sudo chown root:wheel "/Library/Application Support/Plateau/helper-policy.json"
sudo chmod 644 "/Library/Application Support/Plateau/helper-policy.json"
sudo launchctl kickstart -k system/com.plateau.helper
```

The helper ignores the file unless only root can change it, and ignores any switch whose stamp names a
different Mac or macOS build. A switch whose check is past its first version also needs that version
under `checkVersions` (Energy Mode's `powerMode` check is at version 2: `"checkVersions": { "powerMode": 2 }`).

### Building

`make app` puts the helper, its launchd file and the three scripts in
`Plateau.app/Contents/Resources/Helper`, and compiles the helper's SHA-256 into the app. The app runs
`plateau-admin.sh` through macOS's administrator prompt, with a clean environment.
`zsh -f scripts/test-admin.sh` (part of `make test`) checks that script's arguments without root.

The Makefile drives `swiftc` directly, because SwiftPM's manifest step fails with some Command Line
Tools installs. Builds go to `build.noindex/`, with `build` as a link to it, so Spotlight doesn't list
every build. `build/Plateau.app/Contents/MacOS/Plateau --render-snapshots <folder>` renders every
screen to PNGs from pretend data; the screenshots in this README come from it.

The README banner is drawn from
[docs/brand/plateau-banner.html](docs/brand/plateau-banner.html): open it in a browser and save a
1280 × 640 screenshot of the banner as `docs/brand/plateau-banner.png`. The same image is meant for the
repository's social preview (on GitHub: **Settings → General → Social preview**).

## Made by Kiln

<a href="https://hrithikdalal.com/kiln/"><img src="docs/brand/kiln-badge.svg" height="56" alt="Kiln"></a>

Plateau is made by [Kiln](https://hrithikdalal.com/kiln/), Hrithik's personal brand for things made
with AI in spare time. Each Kiln tool is small and started with something that was annoying enough to
fix. They're all free, and the code is on GitHub. Plateau also has a page on
[Kiln's site](https://hrithikdalal.com/kiln/plateau/).

## Licence

Plateau is released under the [MIT Licence](LICENSE). You can use, change and share it freely. It comes
with no warranty: it changes how your Mac charges, so read [docs/SAFETY.md](docs/SAFETY.md) before
installing the helper.
