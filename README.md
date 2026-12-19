# Stream Deck Lights Out

Keeps an Elgato Stream Deck bright while your PC session runs and fully dark when it shuts down or logs out. It fills the gap OpenDeck leaves behind: OpenDeck exits at shutdown without touching the device (its `PowerState::Shutdown` handler is empty upstream), and USB standby power keeps the last rendered page lit all night.

Companion project to [rodecaster-lights-out](https://github.com/akeakeakeake/rodecaster-lights-out). Same idea, different glowing rock.

## Platform support

| OS | Status |
|---|---|
| Linux (systemd user session) | Tested, Arch-based distro on KDE Wayland |
| macOS | LaunchAgent installer included (best-effort), untested |
| Windows | Service wrapper included (compiled at install time), untested |

## Supported devices

Classic-family 15-key decks speaking Elgato's documented HID protocol ([docs.elgato.com/streamdeck/hid](https://docs.elgato.com/streamdeck/hid)):

| Model | PID |
|---|---|
| Stream Deck 2019 | 0x006D |
| Stream Deck Mk.2 | 0x0080 |
| Stream Deck Mk.2 (scissor keys) | 0x00A5 |
| Stream Deck 15-Key Module | 0x00B9 |

The 2017 original (PID 0x0060) uses an undocumented legacy protocol and is deliberately excluded. The XL, Neo and Plus families use different report layouts and are not covered; PRs welcome. Verified on a Stream Deck 2019 with firmware AP2 1.03.000.

## Quick install (Linux)

```sh
curl -fsSL https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install.sh | bash
```

Fetches the code, installs dependencies, adds a udev rule only if no existing one covers the deck's USB access, and enables the service. Re-running updates an existing install. Prefer to see what it does first? Read `install.sh`, then run it, or follow the manual steps below.

## Quick install (macOS)

```sh
curl -fsSL https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install-mac.sh | bash
```

Fetches the code, installs dependencies and registers a LaunchAgent that starts the daemon at GUI login and darkens the deck at logout/shutdown. Needs no admin rights. Untested on real hardware; details and manual steps in the macOS section below.

## Quick install (Windows)

From an **elevated** PowerShell (Node.js LTS must be installed first):

```powershell
irm https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install-service.ps1 | iex
```

Fetches the code, compiles the small service wrapper from source with the .NET compiler that ships with Windows, and registers the service. Untested on real hardware; caveats in the Windows section below.

## Requirements

- Node.js >= 20 (tested on v26) and npm
- Linux with `systemctl --user` and `graphical-session.target` (standard in KDE and GNOME sessions)
- OpenDeck installed; the service unit orders itself after `opendeck.service`, adjust that line if your install differs
- HID access to the deck: most distro setups already grant it via logind's uaccess; if you get EACCES, see install step 2

## Install

```bash
# 1. Get the code + dependencies
git clone https://github.com/akeakeakeake/streamdeck-lights-out ~/.local/share/streamdeck-lights-out
cd ~/.local/share/streamdeck-lights-out
npm install

# 2. Grant USB access (only needed if you get EACCES on /dev/hidraw*)
sudo cp udev/50-streamdeck.rules /etc/udev/rules.d/
sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=hidraw --action=add
# then unplug/replug the deck's USB cable once

# 3. Install the service (starts at login, darkens at logout/shutdown)
mkdir -p ~/.config/systemd/user
cp systemd/streamdeck-lights-out.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now streamdeck-lights-out.service
```

Manage it with `systemctl --user status/restart streamdeck-lights-out`. Logs live in `journalctl --user -u streamdeck-lights-out`.

## Other platforms (best-effort, untested)

### macOS

The daemon is plain Node plus node-hid and runs on macOS as-is. No udev-style step is needed (vendor HID collections require no special permission there). A LaunchAgent replicates the systemd behaviour: starts at GUI login (`RunAtLoad`), stays alive (`KeepAlive`), and receives SIGTERM at logout/shutdown, which triggers the blackout. On macOS there is no `/proc` to poll for OpenDeck, so the blackout always runs in full there, which is what you want at a real logout anyway.

**One-shot installer** (untested; review `install-mac.sh` first if you like):

```sh
curl -fsSL https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install-mac.sh | bash
```

Or manually:

1. Clone to `~/.local/share/streamdeck-lights-out` and `npm install` there
2. `cp macos/com.streamdeck-lights-out.plist ~/Library/LaunchAgents/`
3. `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.streamdeck-lights-out.plist`

Logs go to `/tmp/streamdeck-lights-out.log`. If your deck misbehaves, please open an issue with your macOS version and the log; real-hardware feedback is what turns this from "best-effort" into "supported".

### Windows

The daemon is plain Node plus node-hid and runs on Windows as-is; the lifecycle piece has exactly one install method: a small Windows service. Windows kills session processes at power-off without any signal, so the wrapper (`windows/StreamDeckLightsOutService.cs`) runs the daemon from boot, restarts it if it dies, and catches `SERVICE_CONTROL_SHUTDOWN`: it kills the resident daemon, then runs its one-shot mode before power-off:

```
node streamdeck-lights-out.mjs --darken-once
```

(fills the LCD black and zeroes the backlight; on Windows there is no `/proc` to poll for OpenDeck, so the one-shot always does the full blackout, which is what you want at a real shutdown). The wrapper is compiled locally with the .NET Framework compiler that ships with every Windows 10/11 machine, nothing third-party is downloaded.

Install from an elevated PowerShell 5.1+, inside a clone of this repo (Node.js LTS must be installed first):

```powershell
powershell -ExecutionPolicy Bypass -File install-service.ps1
```

The script fetches code and dependencies when nothing is installed yet, compiles the wrapper with `csc.exe`, registers and starts the service, and is safe to re-run for updates. There is also a one-liner for an elevated shell:

```powershell
irm https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install-service.ps1 | iex
```

Caveats, all honest and none tested on real hardware:

- SCM allows stopping services only a few seconds at shutdown. The wrapper budgets ~4 seconds for darkening; if that is not enough (or the deck is off), the deck simply stays lit until the next boot, no worse than not installing anything.
- With Fast Startup the shutdown path may differ; worst case the deck stays lit until the next boot.
- Service logs live in `C:\ProgramData\streamdeck-lights-out\service.log` (the service runs as SYSTEM). The daemon is stateless: brightness values only, nothing to save or restore.
- Try it without installing: `StreamDeckLightsOutService.exe --console <repo-dir>` and press Ctrl+C; that runs the exact shutdown sequence on demand.

## How it works

- Protocol: Elgato's official Stream Deck HID API. Two feature reports do everything: `0x03 / 0x05` fills the LCD with a color, `0x03 / 0x08` sets backlight brightness from 0 to 100. Reports are zero-padded to 32 bytes per spec. USB access goes through node-hid (MIT).
- Lifecycle: the unit is ordered `Before=opendeck.service`, so at shutdown systemd stops OpenDeck first and it releases the USB device; this service then receives SIGTERM and does the blackout. At login, the daemon re-asserts brightness after an 8 second delay.
- Safety rule: the LCD is only filled black when opendeck is confirmed gone. If OpenDeck is still running (a manual restart of this service), only the backlight goes to 0 and the framebuffer survives; the incoming instance relights it seconds later. See quirk 2.
- Knobs: `SD_BRIGHTNESS` environment variable (default 100) sets the login brightness. One-shot modes for testing or repair: `node streamdeck-lights-out.mjs --darken-once` and `--brighten-once`, with the same safety rule applied.
- Manual restart behaviour: the deck goes dark for roughly 8 to 12 seconds, icons survive, then it relights on its own.

## Known quirks

1. Upstream OpenDeck has no lights-out at shutdown. Its settings only include `sleep_when_computer_locked` and `sleep_timeout_minutes`, and the shutdown power event is an empty handler by design. This daemon exists to fill that gap.
2. Never fill the LCD black while OpenDeck is still rendering: OpenDeck repaints keys only on state changes, so a fill leaves them blank until something happens to redraw them. During development a manual restart of this service blanked a whole deck once; hence the "only fill when opendeck is gone" rule.
3. OpenDeck does not re-assert brightness when it connects a Classic-family deck (only Plus-family devices get the wake treatment after resume), so the login relight step is required: without it, a deck blacked out by the previous shutdown would stay unlit until someone notices.
4. An ungraceful power loss (power cut, held power button) means this handler never runs and the deck keeps its last page lit. The fallbacks are OpenDeck's lock-sleep for locked nights and `sleep_timeout_minutes` for idle dimming.
5. OpenDeck enumerates HID devices once at startup and never retries. On a cold boot the deck can miss that window (hidraw node not usable yet), leaving a lit-but-dead deck until someone restarts OpenDeck. The optional `opendeck.service` installed by this repo runs `systemd/wait-for-streamdeck.sh` as `ExecStartPre`: it polls until an Elgato deck node exists and is readable/writable (max `SDLO_WAIT_SECS`, default 30, then starts anyway), so the first enumeration succeeds.

## Troubleshooting

- EACCES on `/dev/hidraw*`: install the udev rule (install step 2), reload, replug the deck.
- The journal shows `Permission denied` when the blackout runs at shutdown, although everything works during the day: your access rules are most likely uaccess-only (the opendeck package ships exactly those), and logind strips session ACLs during teardown before the blackout handler runs. Fix it with a static group rule that does not depend on session state, e.g. `/etc/udev/rules.d/45-streamdeck-static.rules`:

  ```
  KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0fd9", MODE="0660", GROUP="yourgroup"
  ```

  (`id -gn` tells you the group), then `sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=hidraw --action=add`. The daemon retries a few times on its own, but a static grant is what makes shutdown deterministic.
- Deck still lit after shutdown: check `systemctl --user status streamdeck-lights-out` and `journalctl --user -u streamdeck-lights-out -n 20`. The unit must be enabled, and the blackout log lines appear when it stops.
- Deck dark after login and staying dark: is the service active, and does the journal show a `backlight -> N` line about 8 seconds after login? If not, run `node streamdeck-lights-out.mjs --brighten-once` by hand and read the error.
- Icons blank but backlight on: something wiped the framebuffer while OpenDeck was alive; restart OpenDeck (`systemctl --user restart opendeck`) to force a full repaint.
- Deck lit but unresponsive after login: OpenDeck likely missed the device at startup (it never retries). `systemctl --user restart opendeck` forces a reconnect and repaint; installing this repo's `opendeck.service` prevents the miss at boot via the wait script.

## License

MIT. The protocol bytes come from Elgato's published documentation; no reverse-engineered or vendored third-party code is included. USB access via node-hid (MIT).
