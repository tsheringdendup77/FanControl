<p align="center">
  <img src="Icon/icon_1024.png" width="160" alt="FanControl icon">
</p>

<h1 align="center">FanControl</h1>

<p align="center">A small, free macOS app to monitor temperatures and control your Mac's fan speeds.</p>

---

## Features

- **Live readings**: fan speed (RPM) and temperatures for CPU, GPU, SSD, battery and Wi-Fi.
- **Three modes per fan**:
  - **Auto**: macOS controls the fan (default).
  - **Constant RPM**: pick a fixed speed with a slider.
  - **Sensor-based**: choose a sensor plus a start and a full-speed temperature, and the fan speeds up smoothly in between.
- **Menu bar control**: one-click **Auto**, **Custom** (your saved speed) and **Max** for all fans.
- **Hardware safety built in** (see [Hardware safety](#hardware-safety)).

## Requirements

- macOS 14 (Sonoma) or later.
- A Mac **with fans**. Tested on an Apple Silicon (M3 Pro) MacBook Pro. Fanless Macs such as the MacBook Air have nothing to control.
- **Apple Command Line Tools**, which are needed to build the app. Full Xcode is not required.
- An **admin password**, needed once to install the helper that changes fan speeds.

## Install

### 1. Install the Command Line Tools (skip if you already have them)

Open **Terminal** and run:

```bash
xcode-select --install
```

Click **Install** in the window that appears and wait for it to finish.

### 2. Download and build

```bash
git clone https://github.com/tsheringdendup77/FanControl.git
cd FanControl
./build.sh
```

The first build takes about a minute. When it prints `Built build/FanControl.app`, it's done.

### 3. Move it to Applications and open it

```bash
mv build/FanControl.app /Applications/
open /Applications/FanControl.app
```

### 4. Install the helper (one time)

In the FanControl window, click **Install Helper** and enter your Mac password.

Reading temperatures works without it, but **changing fan speeds requires root access**, so a small helper is installed at:

```
/Library/Application Support/FanControl/smcfan
```

After that, pick a mode for each fan, or use the fan icon in the menu bar.

> **Tip:** to start FanControl automatically, go to **System Settings → General → Login Items** and add FanControl.

## Updating

```bash
cd FanControl
git pull
./build.sh
rm -rf /Applications/FanControl.app && mv build/FanControl.app /Applications/
```

If the app shows **Install Helper** again after an update, click it so the helper matches the new version.

## Uninstall

1. Quit FanControl from its menu bar icon. This hands the fans back to macOS.
2. Run:

```bash
rm -rf /Applications/FanControl.app
sudo rm -rf "/Library/Application Support/FanControl"
defaults delete local.fancontrol 2>/dev/null
```

## Command-line helper

The helper can also be used directly from Terminal:

```bash
H="/Library/Application Support/FanControl/smcfan"
"$H" list             # show fans: actual / min / max / target RPM and mode
sudo "$H" set 0 4000   # set fan 0 to 4000 RPM (needs sudo; NOT watched,
                       #   run "auto all" when done)
"$H" auto all         # hand all fans back to macOS
"$H" keys T           # dump temperature sensor keys
```

Hardware test: `tests/helper_test.sh` checks the installed helper against your real fans, including the watchdog (app crash and freeze). It takes about 45 seconds, and the fans briefly spin up and end in Auto.

## Troubleshooting

| Problem | Fix |
|---|---|
| "FanControl can't be opened" / unidentified developer | Right-click the app → **Open** → **Open**. This only happens if you got the app from someone else instead of building it yourself. |
| Fan speed doesn't change | Make sure the helper is installed (no yellow banner). The first change on Apple Silicon can take ~5 seconds. |
| Red error "helper was blocked by macOS" | Click **Install Helper** again. |
| Fans show 0 RPM | Normal on Apple Silicon. Fans stay off until the chip gets warm. |
| Fans keep fighting / jumping | Don't run FanControl at the same time as another fan app (e.g. Macs Fan Control). |
| `xcrun: error` when building | Run `xcode-select --install` (step 1). |

## Hardware safety

FanControl is designed so it **can't leave your Mac in a harmful state**, even if the app crashes:

| Protection | How |
|---|---|
| Fans can never be stopped or set too slow | Every speed is limited to the min–max range the Mac itself reports (e.g. 2317–6800 RPM). If that range can't be read or looks wrong, nothing is changed. |
| Only fan settings can be changed | The helper refuses to write anything except the three fan keys (`F<n>Md`, `F<n>Tg`, `Ftst`). |
| App quits, crashes or is force-quit | The helper is a watchdog tied to the app. The moment the app goes away, fans are handed back to macOS. |
| App freezes | The app checks in every 2 s. If it is silent for 10 s, fans are handed back to macOS. |
| Mac gets hot | If the CPU/GPU stays at **100 °C** for a few seconds, or temperatures can't be read at all, every manually controlled fan goes to max until it drops below 90 °C. This is enforced both in the app and in the helper. (Apple Silicon cores normally run in the 90s under load, so the guard doesn't react to short spikes.) |
| Restart | Fan settings live in the SMC's working memory, not permanent storage. A restart always resets them to macOS defaults, and nothing is ever written to the Mac's firmware. |

macOS's own protection also stays active: if the chip gets too hot, macOS slows it down and, in the extreme, shuts the Mac off.

**What to keep in mind**

- Running fans at high speed all the time causes more fan wear and uses more battery than Auto, just as a Mac working hard would. **Sensor-based** mode is the best everyday choice.
- A low *Constant RPM* under heavy load makes the Mac warmer and can slow it down (up to the 100 °C guard).
- The helper is installed *setuid root* so speeds can change without a password prompt each time. Any local user or program can use it to change fan speeds, but only within the limits above.
- This is a hobby project, not an Apple product. Use at your own risk.

**Known limitations**

- **Only click "Install Helper" for a copy of FanControl you trust.** The helper is installed from inside the app, and the app is not signed with an Apple Developer ID. Malware already running on your account could replace the helper inside the app before you install it, and your admin password would then install that program as root. Build it yourself from this repo, and keep it in `/Applications`.
- **Run only one copy at a time.** If two copies run at once (e.g. with fast user switching), they will fight over the fans. Each copy keeps the fans safe, but the speed will jump around.
- If both the app *and* its helper are force-killed together, fans stay at their last speed until FanControl is opened again or the Mac restarts. Everything else (crash, freeze, quit, logout) hands fans back to macOS automatically.


## How it works

| Path | What it does |
|---|---|
| `Sources/CSMC` | C code that reads and writes SMC keys through IOKit |
| `Sources/SMCKit` | Swift wrapper that decodes SMC values (`flt`, `ui8`, `fpe2`, …) |
| `Sources/smcfan` | The privileged helper CLI (`list`, `set`, `auto`, `keys`) |
| `Sources/FanControl` | The SwiftUI app: main window and menu bar |
| `Icon/make_icon.swift` | Draws the app icon |
| `build.sh` | Builds everything and packages `FanControl.app` |

On Apple Silicon, the helper sets the SMC's `Ftst` key to unlock manual mode (`F<n>Md = 1`). It then writes the target speed to `F<n>Tg`. Going back to Auto resets both.
