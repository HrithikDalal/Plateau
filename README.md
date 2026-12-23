<p align="center"><img src="docs/brand/plateau-banner.png" width="880" alt="Plateau, by Kiln: keeps your Mac's battery at a gentler charge"></p>

# Plateau

<sub>Made by <a href="#made-by-kiln">Kiln</a></sub>

**A menu-bar app that looks after your Mac's battery.** Plateau shows what the battery is doing right
now and how it has behaved over the last week. It can hold the charge at a limit that's gentler on the
battery, run the Mac from the battery while plugged in, top up to 100% before a trip, and do all of
this on a schedule.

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

- **Charge limit:** set macOS's own Charge Limit from Plateau, from 80% to 100% in steps of 5%.
- **Top up:** lift the limit to 100% once, until you unplug or stop it, then put your limit back.
- **Discharge:** run the Mac from the battery while it's plugged in, down to a target, then switch back
  to the charger. **Automatic discharge** does this whenever the battery is above the limit.
- **Calibration:** charge to 100%, run down to 10%, charge to 100% again, then return to the limit.
- **Heat protection** (off until you turn it on): when the battery gets too warm while charging, switch
  the charger off for 5 minutes so the Mac runs from the battery, then charge for at least 5 minutes
  before the next pause.

<p align="center"><img src="docs/screenshots/popover-discharging.png" width="300" alt="The popover while discharging to 80%"></p>

### Automate it

- **Schedule:** set the limit, top up, discharge, calibrate, or turn Low Power Mode on or off, at set
  times, once or repeating.
- **Energy Mode rules:** turn Low Power Mode on or off by power source and when the battery runs low,
  and switch to High Power on a strong charger while the battery is cool.
- **Keep awake:** stop the Mac sleeping for 30 minutes, an hour, 3 hours or until you turn it off.
- **Shortcuts:** `plateau://` links for the Shortcuts app (listed [below](#shortcuts-and-links)).

<p align="center"><img src="docs/screenshots/page-schedule.png" width="560" alt="The Schedule page with a monthly calibration and a weekly top up"></p>

### Safe by default

- The app on its own only **reads** the battery. It changes nothing.
- The helper changes only what has passed its check on your Mac, one feature at a time. Each check
  puts back what it changed, and you can stop it while it runs.
- If Plateau quits, crashes or stops answering, or the Mac sleeps or restarts, the helper puts the
  charger back on.
- The **Hardware & Safety** page shows what works on your Mac, what's waiting for setup and what
  isn't possible, and why.
- A **simulator** lets you try every feature on pretend readings.

Recent Apple silicon Macs have no way to pause charging below macOS's own limit, so Plateau works with
that limit rather than around it:

- The limit is macOS's Charge Limit, from 80% to 100%. macOS keeps it even when Plateau is closed, and
  lets the battery rest a little under it. Limits below 80% and stopping charging on sleep aren't
  possible, and Plateau doesn't offer them.
- **Heat protection** switches the charger off instead of pausing charging. It starts only at 25% or
  more, never takes the battery to 20% or below, and the charger comes back on before sleep and when
  Plateau quits.

## What you need

- A Mac with Apple silicon on **macOS 26.4 or later**. That's when Apple added the Charge Limit that
  Plateau's limit, Top up and calibration rest on. Intel Macs aren't supported.
- No other battery app running. Two battery apps would fight over the same settings, so quit any other
  one and remove it from your login items.

Plateau has so far been run on one Mac model (Mac16,7, on macOS 27). Every Mac runs its own checks
before a feature is switched on, so a feature that doesn't work on yours stays off.

## Install

### Option 1: Download the app

1. Download **Plateau-&lt;version&gt;.zip** from the [latest release](https://github.com/HrithikDalal/Plateau/releases/latest),
   or in Terminal:
   ```sh
   gh release download --repo HrithikDalal/Plateau --pattern 'Plateau-*.zip'
   ```
2. Double-click the zip and drag **Plateau.app** into **Applications**.
3. Open Plateau from Applications. Plateau isn't notarized by Apple, so the first time macOS says it
   can't verify it. Click **Done**, then go to **System Settings → Privacy & Security**, scroll to
   *Plateau was blocked*, and click **Open Anyway**. You're asked once; later opens work normally.

   If you'd rather use Terminal, this does the same:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Plateau.app
   ```

The download carries everything, the helper included, so nothing needs building. You install the
helper from inside the app, and Plateau then checks and switches on each feature by itself.

### Option 2: Build it yourself

This needs the free Command Line Tools (`xcode-select --install`), with Swift 6. Xcode isn't needed.

```sh
git clone git@github.com:HrithikDalal/Plateau.git
cd Plateau
make test        # runs every test on pretend data; touches no hardware
make install     # builds the app and copies it to /Applications
open /Applications/Plateau.app
```

Every test should pass. Don't install if any fail. If /Applications isn't writable for you, use
`make install INSTALL_DIR=~/Applications`.

### First run

- The first time Plateau opens, it offers to **Set up Plateau's helper**. Click **Install helper…** to
  do it now (see [Install the helper](#1-install-the-helper)), or **Not now** to skip it. It isn't
  offered again: later, click **Install helper…** in the *Monitoring only* banner, or **No helper** at
  the bottom of the menu-bar window.

  <p align="center"><img src="docs/screenshots/helper-prompt.png" width="480" alt="Set up Plateau's helper: what the helper unlocks, that Plateau then checks each feature by itself and puts back what a check changes, and where to install it later, with Not now and Install helper buttons"></p>

- The battery readout appears in the menu bar. Click it for the popover; **Dashboard** opens the full
  window.
- To start Plateau when you log in, turn on **Open Plateau at login** in Settings.
- To try everything on pretend readings first:
  `open /Applications/Plateau.app --args --simulation-only`.

At this point Plateau shows everything about your battery, plus macOS's own limit, which you can set
in **System Settings → Battery**. Many people need nothing more.

## Turn on charge control (optional)

Charge control needs Plateau's **helper**, a small background service that runs as root. It's the only
part of Plateau that changes anything. Installing it asks for your password, once. After that Plateau
checks each feature on your Mac by itself and switches on the ones that pass. Read
[docs/SAFETY.md](docs/SAFETY.md) first: it explains what the helper can change, how it undoes changes,
and the evidence behind each feature.

### 1. Install the helper

Click **Install helper…** in the popup Plateau shows the first time it opens or in the *Monitoring
only* banner, or open the dashboard's **Hardware & Safety** page and click **Install helper…** in the
Helper section. All three run the same install.

<p align="center"><img src="docs/screenshots/helper-not-installed.png" width="560" alt="The Helper section: Not installed, with an Install helper button"></p>

macOS then asks for your password in its own dialog. The dialog says "Allow administrator access for a
script started by …?" and warns that **Apple could not verify this script is free of malware**. That
warning is expected: Plateau is shared for free, without a paid Apple Developer ID, so Apple hasn't
checked it. The script it runs is `Plateau.app/Contents/Resources/Helper/plateau-admin.sh`, and you
can read it first. It installs only the helper that came inside the app, and only if its checksum
matches the one built into Plateau. It also records that you agreed to the checks.

When it's done, the page says **Installed and running**. The same section later offers **Update
helper**, when a new Plateau carries a different helper, and **Remove helper**.

### 2. Plateau checks each feature on your Mac

No Terminal and no second password. While Plateau is open, it runs one check at a time, when your Mac
is in the right state for it, and switches on each feature whose check passes. A setting that works on
one Mac proves nothing about another, so every Mac runs its own checks.

| Check | What it turns on | When it runs | What you'll notice |
|---|---|---|---|
| Power by component | CPU, GPU and Neural Engine power on Overview | right away | nothing |
| Energy Mode | Low Power Mode and High Power Mode | right away | nothing (Low Power is switched on and put back within seconds) |
| Charger switch | Discharge, automatic discharge, calibration and heat protection | plugged in, battery at 30% or more | the charger shows not charging, for up to 5 minutes |
| macOS's Charge Limit | Changing the limit from Plateau, and Top up | plugged in, macOS's limit at 90% or lower, the battery near the limit and not charging | the limit is raised 10 points, for up to 15 minutes, then put back |

Each check waits until its conditions have held for two minutes, and never runs during a discharge,
Top up or calibration. While one runs, the menu-bar window says so, with **Stop**:

<p align="center"><img src="docs/screenshots/popover-setup-check.png" width="300" alt="The popover while a check runs: Checking charger switch on this Mac, with a Stop button"></p>

**Hardware & Safety → Setting up on this Mac** shows each check's state: waiting (and for what),
checking, on, or didn't pass and why. A badge such as **Needs helper** or **Waiting for limit check**,
anywhere in the app, opens this page at the helper or at that check.

<p align="center"><img src="docs/screenshots/setup-one-failed.png" width="640" alt="Setting up on this Mac: Power by component and Energy Mode on, Charger switch didn't pass with a Check again button, macOS's Charge Limit not checked yet"></p>

- **Stop** ends a check and puts back what it changed. A check you stop isn't started again until you
  ask.
- **Switch off** undoes a feature's change and turns it off. **Check and switch on** checks it again
  and turns it back on if it passes.
- A feature that **didn't pass** stays off. **Check again** runs its check once more.
- After a **macOS update**, Plateau checks again every feature that had passed, since the update may
  have changed how the Mac charges. A feature that didn't pass waits for **Check again**.
- A feature whose check fails is switched off, even if it was on before.
- Plateau posts a notification when a check passes or doesn't (Settings → Notifications → Feature
  checks).

Calibration's charging steps need macOS's limit out of the way. Once the macOS Charge Limit check has
passed, Plateau lifts the limit for the run and puts it back after. Until then, turn off macOS's limit
and Optimized Charging in System Settings before you start.

If macOS's Charge Limit is off, Plateau can't check it yet: that form of the check is still being
proven. Plateau shows the limit as **Off**, with a **Battery Settings…** button. Turn the limit on in
**System Settings → Battery → Charging**, at 90% or lower, and Plateau checks it then.

## Updating

- **Downloaded app:** quit Plateau, download the new release, and replace Plateau.app in Applications.
- **Built yourself:** `git pull`, `make test`, quit Plateau, `make install`.
- **Helper:** if the new Plateau carries a different helper, Hardware & Safety says **Installed, from a
  different version of Plateau**. Click **Update helper** and enter your password. Only a change to the
  helper's own code asks for this: a Plateau that changes only the app keeps the helper you have. The
  features that passed their checks stay on, unless the new helper checks one of them differently. Then
  Plateau checks that one again by itself.

## Removing Plateau

1. If you installed the helper: open **Hardware & Safety** and click **Remove helper**. It undoes every
   change first, including macOS's limit if Plateau changed it, then removes the helper. Plateau's check
   results are kept, so installing again turns the same features back on without checking them again
   (unless macOS was updated meanwhile). To delete them too, choose **Remove and forget the checks**.
2. Quit Plateau and move Plateau.app to the Bin (or `make uninstall-app` if you built it).

If the helper can't confirm the charger is back to normal, nothing is removed. The page says why and
offers **Start helper**, so the helper can still put it back. If only macOS's limit couldn't be put
back, it also offers **Remove anyway**: then check **System Settings → Battery → Charging**.

To also delete Plateau's settings and history, quit Plateau and run this in Terminal before moving the
app to the Bin:

```sh
sudo zsh -f /Applications/Plateau.app/Contents/Resources/Helper/uninstall-helper.sh --user-data
```

## If something goes wrong

### Quick fixes

| What you see | What to do |
|---|---|
| macOS says Plateau can't be opened | **System Settings → Privacy & Security → Open Anyway** (see [Install](#option-1-download-the-app)) |
| Another battery app is running | Quit it and remove it from your login items |
| A feature shows **Needs helper**, **Waiting for … check** or **Didn't pass** | Click the badge. It opens Hardware & Safety at the helper or at the check the feature waits for, which says what's missing |
| The popover's footer doesn't say **Helper connected** | Check the service: `sudo launchctl print system/com.plateau.helper \| grep state` should say `running` |
| The charge limit doesn't seem to hold | Check what macOS holds: `pmset -g battlimit`. macOS applies a lower limit at the next percent change while charging, so give it a minute |
| You want every change undone now | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset` |
| You want a feature off but the helper kept | Click **Switch off** next to its check under **Hardware & Safety → Setting up on this Mac** |
| Several Plateau entries in Spotlight or Launchpad | Delete copies of Plateau.app outside Applications; a restart clears the list |

### Collect details

None of these change anything. Run the ones that apply and keep the output for your issue:

```sh
sw_vers -productVersion; sysctl -n hw.model                                  # macOS version and Mac model
defaults read /Applications/Plateau.app/Contents/Info.plist CFBundleShortVersionString   # Plateau's version
pmset -g batt; pmset -g battlimit                                            # charge, charger, macOS's limit
H=/Library/PrivilegedHelperTools/com.plateau.helper                          # if the helper is installed:
$H --version; $H --record; $H --macos-limit                                  #   its version, its changes, the limit
tail -50 /var/log/com.plateau.helper.log                                     #   its recent log
ls ~/Library/Logs/DiagnosticReports | grep -i plateau                       # crash reports, if Plateau crashed
```

Also take a screenshot of the popover and of **Dashboard → Hardware & Safety**.

**Don't paste** the full output of `ioreg`, `system_profiler` or `pmset -g everything`. They include
serial numbers and other identifiers that an issue doesn't need.

### Try it in the simulator

`open /Applications/Plateau.app --args --simulation-only` runs the app on pretend readings. If a
problem shows up there too, it's in the app, not in your Mac's hardware. Say which in your issue.

### Report an issue

If something still looks wrong, [open an issue](https://github.com/HrithikDalal/Plateau/issues/new).
Include:

- what you did, what you expected, and what happened instead;
- your Mac model and macOS version, and how you installed Plateau (download or build);
- the details above, and your screenshots.

## Shortcuts and links

`plateau://limit/80`, `plateau://discharge/50`, `plateau://topup`, `plateau://calibrate`,
`plateau://pause`, `plateau://stop`, `plateau://lowpower/1`, `plateau://awake/60`, `plateau://awake/off`

Use them in the Shortcuts app with **Open URL**. The dashboard's **Shortcuts** page lists each one with
what it does and a **Copy** button.

- `plateau://limit/<n>` sets macOS's limit, which takes 80 to 100 in steps of 5. Another number is
  rounded to the nearest step, and the question before it runs names the limit that will be set.
- `plateau://pause` sets the limit to the current charge, rounded down to a step of 5 (and at least
  80%), so charging stops now.
- `plateau://lowpower/0` turns Low Power Mode off; `plateau://awake/30`, `/180` and `/on` keep the Mac
  awake for 30 minutes, 3 hours, or until turned off.

Any app or web page can open these links, so the ones that change charging ask Allow or Cancel first.
So do `plateau://awake/on` and `plateau://stop` while a calibration is running. Cancel is the default
button, so Return never allows a link.

## For developers

| Folder | What's in it |
|---|---|
| `Sources/Core` | Shared by the app and the helper: the app–helper protocol and client, the socket, the write policy, setup checks, probe and battery types |
| `Sources/AppCore` | The app's own logic: charge controller, heat protection, calibration, scheduler, Energy Mode rules engine, history, simulator, feature matrix, notifications |
| `Sources/Hardware` | Battery reader (numeric fields only), SMC client, key probe |
| `Sources/Helper` | The root helper: policy, change record and rollback, setup checks |
| `Sources/App` | Menu-bar popover, dashboard, settings, helper setup, screenshot renderer |
| `Sources/Tests` | Swift Testing suites, run as a plain executable by `make test` |
| `scripts/` | The app's root entry point (`plateau-admin.sh`), helper install and uninstall scripts, the launchd file, the icon generator |
| `docs/` | [SAFETY.md](docs/SAFETY.md), [design-language.md](docs/design-language.md), and [HANDOFF-NEXT.md](docs/HANDOFF-NEXT.md), the hardware runbook and results |

The helper is compiled from `Core`, `Hardware` and `Helper` only, and its build ID covers exactly
those. A change in `AppCore` or `App` leaves the helper as it is.

To install the helper from Terminal instead of the app (from the `Plateau` folder):

```sh
git status                                  # check nothing unexpected changed in your copy
make helper
shasum -a 256 build/com.plateau.helper      # as yourself, not with sudo; note the checksum
sudo scripts/install-helper.sh --consent <that checksum>   # --consent: let the helper check and switch on features
sudo scripts/uninstall-helper.sh            # removes it again; undoes every change first (--forget also deletes the check results)
```

### Checking a feature by hand

The app runs these checks itself. To run one by hand, with the helper service stopped (the `--verify-`
checks refuse to run while it runs), use the helper that came inside the app:

| Feature | Check |
|---|---|
| `macOSChargeLimit` | `--verify-macos-limit` ([SAFETY §4b](docs/SAFETY.md)), battery at the limit and not charging |
| `adapterControl` | `--verify-adapter` ([SAFETY §4](docs/SAFETY.md)), battery at 30% or more |
| `powerMetrics` | `--power-sample` prints a CPU and a GPU reading |
| `powerMode` | `sudo pmset -c powermode 1`; check System Settings → Battery shows Low Power; then put your usual value back (`pmset -g` shows it). The app's own check does the same on each power source |

```sh
# Quit Plateau first.
H=/Applications/Plateau.app/Contents/Resources/Helper/com.plateau.helper   # or build/com.plateau.helper
sudo launchctl bootout system/com.plateau.helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-1
sudo install -o root -g wheel -m 755 "$H" /var/tmp/plateau-verify-1/
sudo xattr -c /var/tmp/plateau-verify-1/com.plateau.helper     # a downloaded copy carries macOS's quarantine flag
sudo /var/tmp/plateau-verify-1/com.plateau.helper --verify-macos-limit --i-understand   # or --verify-adapter
sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist
```

Exit code 0 means it passed; SAFETY.md explains each other code. A check run by hand doesn't switch
anything on. To switch features on by hand instead, write the policy yourself, listing only what
passed. `verifiedOn` must name your Mac's stamp, the second line of
`/Library/PrivilegedHelperTools/com.plateau.helper --version` (for example `Mac16,7 macOS 26C62`):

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
under `checkVersions` (Energy Mode's `powerMode` is at 2: `"checkVersions": { "powerMode": 2 }`).

### Building

`make app` puts the helper, its launchd file and the three scripts in
`Plateau.app/Contents/Resources/Helper`, and compiles the helper's SHA-256 into the app. The app runs
`plateau-admin.sh` through macOS's administrator prompt, with a clean environment.
`zsh -f scripts/test-admin.sh` (part of `make test`) checks that script's arguments without root.

A Makefile drives `swiftc` directly, because SwiftPM's manifest step fails with some Command Line
Tools installs. Builds go to `build.noindex/`, with `build` as a link to it, so Spotlight doesn't list
every build. `build/Plateau.app/Contents/MacOS/Plateau --render-snapshots <folder>` renders every
screen to PNGs from pretend data; the screenshots here come from it. The README banner is drawn from
[docs/brand/plateau-banner.html](docs/brand/plateau-banner.html): open it in a browser and save a
1280 × 640 screenshot of the banner as `docs/brand/plateau-banner.png`. The same image is meant for the
repository's social preview (GitHub's Settings, General, Social preview).


## Made by Kiln

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/kiln-wordmark-white.svg">
  <img src="docs/brand/kiln-wordmark.svg" height="44" alt="kiln">
</picture>

Plateau is made by Kiln, which also makes plugins for WordPress. Plateau keeps its own icon and
colours: inside the app, every colour means a battery state. Kiln's logo files are in
[docs/brand](docs/brand).

## Licence

Plateau is released under the [MIT Licence](LICENSE). You can use, change and share it freely. It comes
with no warranty: it changes how your Mac charges, so read [docs/SAFETY.md](docs/SAFETY.md) before
installing the helper.
