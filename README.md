# Plateau

Plateau is a menu-bar app for looking after a Mac's battery. It shows the charge, health,
temperature and power flow, keeps a 7-day history, runs schedules, and can set a charge limit,
discharge to a target, top up to 100% and calibrate. Everything runs on your Mac. There's no account,
no network access and no analytics.

It's an original app in the same category as the other app, with its own name, design and code. Don't run
both: they change the same settings.

## What works on your Mac

Plateau has two parts.

- **The app** reads the battery and shows everything. It needs no password and changes nothing on its
  own.
- **The helper** is an optional background service that runs as root. It's the only part that can
  change charging, and it does only what a policy file you write allows. A feature is switched on
  only after it has been checked on your Mac: a key or setting that worked on one Mac proves nothing
  about another.

| Feature | Without the helper | With the helper, once checked on your Mac |
|---|---|---|
| Battery level, health, cycles, temperature, history, dashboard | ✅ | ✅ |
| Power flow (charger, Mac, battery) | ✅ approximate | ✅ approximate |
| Schedules, Keep awake, `plateau://` links | ✅ | ✅ |
| macOS's own Charge Limit (80–100%) | Shown, read-only | Set from Plateau (`macOSChargeLimit`) |
| Top up to 100% | — | Lifts macOS's limit, then puts it back (`macOSChargeLimit`) |
| Discharge, automatic discharge | — | Runs from the battery while plugged in (`adapterControl`) |
| Calibration | — | Needs `adapterControl` and `macOSChargeLimit`; not yet run on a real battery |
| Energy Mode rules (Low Power, High Power) | Shown, read-only | Switches Energy Mode (`powerMode`) |
| CPU and GPU power | — | One sample at a time (`powerMetrics`) |
| MagSafe light | — | Only after `--verify-led` passes (`magsafeLED`); it hasn't passed on any Mac yet |
| Sailing, heat protection, stop charging on sleep, limits below 80% | — | Only on a Mac with an SMC key that pauses charging. The development Mac has none (SAFETY §1a), so there these stay off. |

Plateau has been built and checked on one Mac, a Mac16,7 (Apple silicon) on macOS 27.3. There, every
feature in the right-hand column except calibration and the MagSafe light was checked by hand with the
charger connected. On your Mac, the app's **Hardware & Safety** page lists what's available, what's
off and why.

## What you need

- An Apple silicon Mac on macOS 14 or later. Intel Macs aren't supported (the build targets arm64).
  macOS's own Charge Limit, which Plateau sets, arrived in macOS 26.4.
- The Command Line Tools with Swift 6, installed with `xcode-select --install`. Xcode isn't needed.
  `swiftc --version` should report Swift 6 or later.
- Access to this repository. It's private: ask the owner to add you.
- An admin account, but only if you install the helper.
- The other app, if you use it, quit and out of your login items. Plateau and its helper refuse to change
  anything while the other app runs.

## 1. Get the code

```sh
git clone git@github.com:HrithikDalal/Plateau.git
cd Plateau
```

## 2. Build and test

```sh
make test     # every test, on synthetic data and a fake SMC; touches no hardware and no installed helper
make app      # builds build/Plateau.app, ad-hoc signed
```

Every test should pass. Don't go on if any failed.

Builds go to `build.noindex/`, with `build` as a link to it, so Spotlight doesn't list a copy of the
app after every build.

## 3. Try it without touching anything

```sh
open build/Plateau.app --args --simulation-only
```

This runs on a simulated battery and never reads or writes the real hardware, so you can try
Discharge, Top up, calibration and the rules. Every screen says it's a simulation. Quit it from its
menu when you're done.

## 4. Install the app

```sh
make install          # copies it to /Applications/Plateau.app; no sudo
open /Applications/Plateau.app
```

The battery readout appears in the menu bar. Click it for the popover; **Dashboard** opens the full
window. To start Plateau when you log in, turn on **Open at login** in Settings.

If /Applications isn't writable for you, use `make install INSTALL_DIR=~/Applications`.

At this point Plateau monitors the battery and shows macOS's own Charge Limit, which you set in System
Settings → Battery. That's all many people need. The rest of this page is optional.

## 5. Install the helper (optional, needs your password)

Read [docs/SAFETY.md](docs/SAFETY.md) first. It explains what the helper can write, how it undoes its
changes, and the evidence behind each feature.

The helper is installed only from a build whose checksum you give, so the script can't install a
different file from the one you built:

```sh
git status                                   # nothing unexpected changed in your copy
make helper
shasum -a 256 build/com.plateau.helper       # as yourself, not with sudo: note the checksum
sudo scripts/install-helper.sh <that checksum>
```

The script shows the helper's version and the launchd file, and asks before installing. It should end
with "Installed and running". Plateau's popover then says **Helper connected**.

With no policy file, the helper reads the battery but writes nothing. Whatever it has changed, it puts
back when the app quits, crashes or stops answering, before the Mac sleeps, and when it starts up.
Before you add a policy, see what this Mac has:

```sh
build/com.plateau.helper --probe      # read-only: which keys this Mac has
build/com.plateau.helper --version    # its second line is this Mac's stamp, e.g. "Mac16,7 macOS 26C62"
```

## 6. Switch on features, one at a time

Each feature has its own switch in `/Library/Application Support/Plateau/helper-policy.json`. Switch
one on only after its check has passed on your Mac. Each check needs the charger connected, the other app
quit, the lid open and a few minutes at the Mac.

| Switch | What it allows | The check |
|---|---|---|
| `macOSChargeLimit` | Setting macOS's limit, Top up, calibration's charging | `--verify-macos-limit` (SAFETY §4b): battery at 80–85% and not charging |
| `adapterControl` | Discharge, automatic discharge, calibration's discharging | `--verify-adapter` (SAFETY §4): battery at 30% or more |
| `powerMetrics` | CPU and GPU power | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --power-sample` prints a reading for each |
| `powerMode` | Energy Mode rules | `sudo pmset -c powermode 1`; check that System Settings → Battery shows Low Power; then put back your usual value (`pmset -g` shows it; 2 is High Power, 0 Automatic) |
| `magsafeLED` | The MagSafe light | `--verify-led` (SAFETY §4): watch the connector change colour |

The `--verify-` checks refuse to run beside the helper service. Stop the service, run the check from a
root-owned copy of the helper, then start the service again:

```sh
# Quit Plateau first.
sudo launchctl bootout system/com.plateau.helper
sudo install -d -o root -g wheel -m 755 /var/tmp/plateau-verify-1
sudo install -o root -g wheel -m 755 build/com.plateau.helper /var/tmp/plateau-verify-1/
sudo /var/tmp/plateau-verify-1/com.plateau.helper --verify-macos-limit --i-understand   # or --verify-adapter
sudo launchctl bootstrap system /Library/LaunchDaemons/com.plateau.helper.plist
```

Exit code 0 means PASS. With any other result, leave that switch off; SAFETY.md explains each code.

Then write the policy, listing only what passed. Under `verifiedOn`, put the stamp `--version` printed:

```sh
sudo tee "/Library/Application Support/Plateau/helper-policy.json" >/dev/null <<'JSON'
{ "macOSChargeLimit": true, "adapterControl": true,
  "evidence":   { "macOSChargeLimit": "--verify-macos-limit PASS <date>",
                  "adapterControl":   "--verify-adapter PASS <date>" },
  "verifiedOn": { "macOSChargeLimit": "<this Mac's stamp>",
                  "adapterControl":   "<this Mac's stamp>" } }
JSON
sudo chown root:wheel "/Library/Application Support/Plateau/helper-policy.json"
sudo chmod 644 "/Library/Application Support/Plateau/helper-policy.json"
sudo launchctl kickstart -k system/com.plateau.helper
```

The helper ignores the file unless root owns it and only root can write it. It also ignores a switch
whose `verifiedOn` stamp doesn't match this Mac and its macOS build. After a macOS update the stamp
changes: run the checks again, then update the stamps.

## Updating

```sh
git pull
make test
# Quit Plateau, then:
make install
```

If the update changed the helper's code, the app's Hardware & Safety page says the helper is from
different code. Install it again as in step 5, with the new checksum. Your policy file is kept.

## Removing Plateau

```sh
sudo scripts/uninstall-helper.sh   # only if you installed the helper; it undoes every change first
make uninstall-app                 # quit Plateau first
```

The uninstall script stops without removing anything if it can't confirm the charger and charging are
back to normal. If Plateau had changed macOS's Charge Limit, the script puts the original back first.
You can check the limit in System Settings → Battery at any time.

## If something looks wrong

| You see | Do this |
|---|---|
| "the other app is running" | Quit the other app and take it out of your login items |
| The popover doesn't say "Helper connected" | `sudo launchctl print system/com.plateau.helper` shows whether it runs; its log is `/var/log/com.plateau.helper.log` |
| You're unsure what Plateau has changed | `/Library/PrivilegedHelperTools/com.plateau.helper --record` (read-only) |
| You want every change undone now | `sudo /Library/PrivilegedHelperTools/com.plateau.helper --reset` |
| You want all writes off but the helper kept | `sudo rm "/Library/Application Support/Plateau/helper-policy.json" && sudo launchctl kickstart -k system/com.plateau.helper` |
| Several Plateau entries in Spotlight or Launchpad | Delete copies of `Plateau.app` outside /Applications; a restart clears the list |

## Shortcuts and links

`plateau://limit/80`, `plateau://discharge/50`, `plateau://topup`, `plateau://calibrate`,
`plateau://pause`, `plateau://stop`, `plateau://lowpower/1`, `plateau://awake/60`

Use them from Shortcuts with **Open URL**. Any app or web page can open these links, so the ones that
change charging ask Allow or Cancel first.

## For developers

| Folder | What's in it |
|---|---|
| `Sources/Core` | Charging logic, rules, scheduler, history, simulator, write policy, app–helper protocol |
| `Sources/Hardware` | Battery reader (numeric fields only), SMC client, key probe |
| `Sources/Helper` | The root helper: policy, change record and rollback, supervised checks |
| `Sources/App` | Menu-bar popover, dashboard, settings, helper link, screenshot renderer |
| `Sources/Tests` | Swift Testing suites, run as a plain executable by `make test` |
| `scripts/` | Helper install and uninstall scripts, the launchd file, the icon generator |
| `docs/` | [SAFETY.md](docs/SAFETY.md), [design-language.md](docs/design-language.md), and [HANDOFF-NEXT.md](docs/HANDOFF-NEXT.md), the hardware runbook and results |

A Makefile drives `swiftc` directly, because SwiftPM's manifest step fails with some Command Line
Tools installs. `build/Plateau.app/Contents/MacOS/Plateau --render-snapshots /tmp/plateau-shots`
renders every screen to PNGs from synthetic data.
