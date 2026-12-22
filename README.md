<p align="center"><img src="docs/brand/plateau-banner.png" width="880" alt="Plateau, by Kiln: keeps your Mac's battery at a gentler charge"></p>

# Plateau

<sub>Made by <a href="#made-by-kiln">Kiln</a></sub>

**A menu-bar app that looks after your Mac's battery.** Plateau shows what the battery is doing right
now and how it has behaved over the last week. It can keep the charge at a limit that's gentler on the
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
  between the charger, the Mac and the battery.
- **History:** charge, temperature, power and capacity, one sample a minute, kept for a week.

<p align="center"><img src="docs/screenshots/page-history.png" width="560" alt="The History page: charge, temperature and power charts"></p>

### Control charging

These need Plateau's helper, which you install from the app with one click and your password (see
[Turn on charge control](#turn-on-charge-control-optional)).

- **Charge limit:** set macOS's own limit, from 80% to 100%, from Plateau.
- **Top up:** charge to 100% once, then go back to your limit.
- **Discharge:** run the Mac from the battery while it's plugged in, down to a target, then switch back
  to the charger. **Automatic discharge** does this whenever the battery is above the limit.
- **Calibration:** charge to 100%, run down to 10%, charge to 100% again, then return to the limit.

<p align="center"><img src="docs/screenshots/popover-discharging.png" width="300" alt="The popover while discharging to 80%"></p>

### Automate it

- **Schedule:** set the limit, top up, discharge, calibrate or switch Energy Mode at set times, once
  or repeating.
- **Energy Mode rules:** Low Power or High Power, by power source.
- **Keep awake:** stop the Mac sleeping for 30 minutes, an hour, 3 hours or until you turn it off.
- **Shortcuts:** `plateau://` links for the Shortcuts app (listed [below](#shortcuts-and-links)).

<p align="center"><img src="docs/screenshots/page-schedule.png" width="560" alt="The Schedule page with a monthly calibration and a weekly top up"></p>

### Safe by default

- The app on its own only **reads** the battery. It changes nothing.
- The helper changes only what you've switched on, one feature at a time, and only after that feature
  has been checked on your Mac.
- If Plateau quits, crashes or stops answering, or the Mac sleeps or restarts, the helper puts the
  charger back on.
- The **Hardware & Safety** page shows what your Mac supports, what's switched off, and why.
- A **simulator** lets you try every feature on pretend readings.

Some features depend on the Mac. **Sailing, heat protection, stop charging on sleep and limits below
80%** need a way to pause charging below macOS's own limit, and recent Apple silicon Macs don't offer
one. Plateau shows these as unavailable rather than pretending.

## What you need

- A Mac with Apple silicon (M1 or later) on macOS 14 or later. Intel Macs aren't supported.
- macOS 26.4 or later, to set the charge limit from Plateau. That's when Apple added its own Charge
  Limit.
- No other battery app running. Two battery apps would fight over the same settings, so quit any
  other one and remove it from your login items.

## Install

### Option 1: Download the app

1. Download **Plateau-&lt;version&gt;.zip** (for example Plateau-0.1.1.zip) from the [latest release](https://github.com/HrithikDalal/Plateau/releases/latest),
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

The download carries everything, the helper included: nothing needs building. The helper is installed
from inside the app; switching each feature on still takes a few Terminal steps in this version (see
[Turn on charge control](#turn-on-charge-control-optional)).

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

- The first time Plateau opens, it offers to set up the charge controller (its helper). Click
  **Install helper** to do it now (see [Install the helper](#1-install-the-helper)), or **Not now**
  to skip it. It isn't offered again: you'll find it later on the **Hardware & Safety** page, or by
  clicking **No helper** at the bottom of the menu-bar window.

  <p align="center"><img src="docs/screenshots/helper-prompt.png" width="480" alt="Set up the charge controller: what the helper is, that installing changes nothing yet, and where to find it later, with Not now and Install helper buttons"></p>

- The battery readout appears in the menu bar. Click it for the popover; **Dashboard** opens the full
  window.
- To start Plateau when you log in, turn on **Open at login** in Settings.
- To try everything on pretend readings first:
  `open /Applications/Plateau.app --args --simulation-only`.

At this point Plateau shows everything about your battery, plus macOS's own limit, which you can set
in **System Settings → Battery**. Many people need nothing more.

## Turn on charge control (optional)

Charge control needs Plateau's **helper**, a small background service that runs as root. It's the only
part of Plateau that changes anything. Installing it asks for your password. Read
[docs/SAFETY.md](docs/SAFETY.md) first: it explains what the helper can change, how it undoes changes,
and the evidence behind each feature.

### 1. Install the helper

Click **Install helper** in the popup Plateau shows the first time it opens, or open the dashboard's
**Hardware & Safety** page and click **Install helper** in the Helper section. Both run the same install.

<p align="center"><img src="docs/screenshots/helper-not-installed.png" width="560" alt="The Helper section: Not installed, with an Install helper button"></p>

macOS then asks for your password in its own dialog. The dialog says "Allow administrator access for a
script started by …?" and warns that **Apple could not verify this script is free of malware**. That
warning is expected: Plateau is shared for free, without a paid Apple Developer ID, so Apple hasn't
checked it. The script it runs is `Plateau.app/Contents/Resources/Helper/plateau-admin.sh`, and you
can read it first. It installs only the helper that came inside the app, and only if its checksum
matches the one built into Plateau.

When it's done, the page says **Installed and running**. Until you switch a feature on, the helper
only reads the battery.

The same section later offers **Update helper**, when a new Plateau carries a newer helper, and
**Remove helper**.

### 2. Check each feature on your Mac

Switching features on still uses Terminal in this version. A later version moves these checks into the
app.

Each feature has its own switch. Turn one on only after its check passes on your Mac: a setting that
works on one Mac proves nothing about another. Each check needs the charger connected, no other battery
app running, the lid open and a few minutes at the Mac.

| Switch | What it turns on | How to check it |
|---|---|---|
| `macOSChargeLimit` | Setting the limit, Top up, calibration's charging | `--verify-macos-limit` ([SAFETY §4b](docs/SAFETY.md)), battery at 80–85% and not charging |
| `adapterControl` | Discharge, automatic discharge, calibration's discharging | `--verify-adapter` ([SAFETY §4](docs/SAFETY.md)), battery at 30% or more |
| `powerMetrics` | CPU and GPU power on the dashboard | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --power-sample` prints a reading for each |
| `powerMode` | Energy Mode rules | `sudo pmset -c powermode 1`; check System Settings → Battery shows Low Power; then put your usual value back (`pmset -g` shows it) |
| `magsafeLED` | The MagSafe light shows the limit | `--verify-led` ([SAFETY §4](docs/SAFETY.md)): watch the connector's colours |

The `--verify-` checks refuse to run while the helper service runs. Run them like this, with the helper
that came inside the app:

```sh
# Quit Plateau first.
H=/Applications/Plateau.app/Contents/Resources/Helper/com.plateau.helper   # or build/com.plateau.helper
sudo launchctl bootout system/com.plateau.helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-1
sudo install -o root -g wheel -m 755 "$H" /var/tmp/plateau-verify-1/
sudo xattr -c /var/tmp/plateau-verify-1/com.plateau.helper     # a downloaded copy carries macOS's quarantine flag
sudo /var/tmp/plateau-verify-1/com.plateau.helper --verify-macos-limit --i-understand   # or --verify-adapter, --verify-led
sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist
```

Exit code 0 means it passed. With any other result, leave that switch off. SAFETY.md explains each
code.

### 3. Write the policy

List only what passed. `verifiedOn` must name your Mac's stamp, which is the second line of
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

The helper ignores the file unless only root can change it. It also ignores any switch whose stamp
names a different Mac or macOS build. After a macOS update, run the checks again and update the
stamps.

## Updating

- **Downloaded app:** quit Plateau, download the new release, and replace Plateau.app in Applications.
- **Built yourself:** `git pull`, `make test`, quit Plateau, `make install`.
- **Helper:** if the new Plateau carries a different helper, Hardware & Safety says **Installed, from a
  different version of Plateau**. Click **Update helper** and enter your password. Your policy file is
  kept, so the features you switched on stay on.

## Removing Plateau

1. If you installed the helper: open **Hardware & Safety** and click **Remove helper**. It undoes every
   hardware change first, including macOS's limit if Plateau changed it, then removes the helper and
   its policy file.
2. Quit Plateau and move Plateau.app to the Bin (or `make uninstall-app` if you built it).

If the helper can't confirm the charger and charging are back to normal, nothing is removed. The page
says why and offers **Start helper**, so the helper can still put them back. If only macOS's limit or the MagSafe light couldn't be
put back, it also offers **Remove anyway**: then check **System Settings → Battery → Charging**.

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
| A feature shows "Needs helper" or "Off until checked" | That's expected until the helper is installed and the feature's switch is on ([Turn on charge control](#turn-on-charge-control-optional)) |
| The popover doesn't say "Helper connected" | Check the service: `sudo launchctl print system/com.plateau.helper \| grep state` should say `running` |
| The charge limit doesn't seem to hold | Check what macOS holds: `pmset -g battlimit`. macOS applies a lower limit at the next percent change while charging, so give it a minute |
| You want every change undone now | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset` |
| You want all changes off but the helper kept | `sudo rm "/Library/Application Support/Plateau/helper-policy.json" && sudo launchctl kickstart -k system/com.plateau.helper` |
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
`plateau://pause`, `plateau://stop`, `plateau://lowpower/1`, `plateau://awake/60`

Use them in the Shortcuts app with **Open URL**. Any app or web page can open these links, so the ones
that change charging ask Allow or Cancel first.

## For developers

| Folder | What's in it |
|---|---|
| `Sources/Core` | Charging logic, rules, scheduler, history, simulator, write policy, app–helper protocol |
| `Sources/Hardware` | Battery reader (numeric fields only), SMC client, key probe |
| `Sources/Helper` | The root helper: policy, change record and rollback, supervised checks |
| `Sources/App` | Menu-bar popover, dashboard, settings, helper link, screenshot renderer |
| `Sources/Tests` | Swift Testing suites, run as a plain executable by `make test` |
| `scripts/` | The app's root entry point (`plateau-admin.sh`), helper install and uninstall scripts, the launchd file, the icon generator |
| `docs/` | [SAFETY.md](docs/SAFETY.md), [design-language.md](docs/design-language.md), and [HANDOFF-NEXT.md](docs/HANDOFF-NEXT.md), the hardware runbook and results |

To install the helper from Terminal instead of the app (from the `Plateau` folder):

```sh
git status                                  # check nothing unexpected changed in your copy
make helper
shasum -a 256 build/com.plateau.helper      # as yourself, not with sudo; note the checksum
sudo scripts/install-helper.sh <that checksum>
sudo scripts/uninstall-helper.sh            # removes it again; undoes every change first
```

`make app` puts the helper, its launchd file and the three scripts in
`Plateau.app/Contents/Resources/Helper`, and compiles the helper's SHA-256 into the app. The app runs
`plateau-admin.sh` through macOS's administrator prompt, with a clean environment.
`zsh -f scripts/test-admin.sh` (part of `make test`) checks that script's arguments without root.

A Makefile drives `swiftc` directly, because SwiftPM's manifest step fails with some Command Line
Tools installs. Builds go to `build.noindex/`, with `build` as a link to it, so Spotlight doesn't list
every build. `build/Plateau.app/Contents/MacOS/Plateau --render-snapshots <folder>` renders every
screen to PNGs from pretend data. The README banner is drawn from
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
