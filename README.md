# Stream Deck Lights Out

Keeps an Elgato Stream Deck bright while your PC session runs and fully dark when it shuts down or logs out. It fills the gap OpenDeck leaves behind: OpenDeck exits at shutdown without touching the device (its `PowerState::Shutdown` handler is empty upstream), and USB standby power keeps the last rendered page lit all night.

Companion project to [rodecaster-lights-out](https://github.com/akeakeakeake/rodecaster-lights-out). Same idea, different glowing rock.

## Platform support

| OS | Status |
|---|---|
| Linux (systemd user session) | Tested, Arch-based distro on KDE Wayland |
| macOS | Should work via a LaunchAgent, untested |
| Windows | Untested; shutdown darkening needs a service wrapper, see below |

## Supported devices

Classic-family 15-key decks speaking Elgato's documented HID protocol ([docs.elgato.com/streamdeck/hid](https://docs.elgato.com/streamdeck/hid)):

| Model | PID |
|---|---|
| Stream Deck 2019 | 0x006D |
| Stream Deck Mk.2 | 0x0080 |
| Stream Deck Mk.2 (scissor keys) | 0x00A5 |
| Stream Deck 15-Key Module | 0x00B9 |

The 2017 original (PID 0x0060) uses an undocumented legacy protocol and is deliberately excluded. The XL, Neo and Plus families use different report layouts and are not covered; PRs welcome. Verified on a Stream Deck 2019 with firmware AP2 1.03.000.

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

The daemon is plain Node plus node-hid and runs on macOS as-is. What is missing is a LaunchAgent plist (`RunAtLoad` plus `KeepAlive`) in `~/Library/LaunchAgents`; launchd sends SIGTERM at logout just like systemd, so the blackout handler should work unchanged. Nobody has tested this; open an issue with your logs if you try it.

### Windows

node-hid works on Windows, so a logon task could restore brightness. The hard part is the same as in the sister project: Windows kills session processes without POSIX signals, so shutdown darkening needs a small service wrapper that catches `SERVICE_CONTROL_SHUTDOWN` and runs the daemon's `--darken-once` mode. rodecaster-lights-out ships such a C# wrapper for its own daemon and the pattern would port over nearly as-is. PRs welcome.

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
4. The deck keeps receiving USB standby power after the PC is off, which is why darkness must be commanded actively instead of assumed. Brightness 0 reads as fully off because LCD keys do not emit light on their own.
5. An ungraceful power loss (power cut, held power button) means this handler never runs and the deck keeps its last page lit. The fallbacks are OpenDeck's lock-sleep for locked nights and `sleep_timeout_minutes` for idle dimming.

## Troubleshooting

- EACCES on `/dev/hidraw*`: install the udev rule (install step 2), reload, replug the deck.
- Deck still lit after shutdown: check `systemctl --user status streamdeck-lights-out` and `journalctl --user -u streamdeck-lights-out -n 20`. The unit must be enabled, and the blackout log lines appear when it stops.
- Deck dark after login and staying dark: is the service active, and does the journal show a `backlight -> N` line about 8 seconds after login? If not, run `node streamdeck-lights-out.mjs --brighten-once` by hand and read the error.
- Icons blank but backlight on: something wiped the framebuffer while OpenDeck was alive; restart OpenDeck (`systemctl --user restart opendeck`) to force a full repaint.

## License

MIT. The protocol bytes come from Elgato's published documentation; no reverse-engineered or vendored third-party code is included. USB access via node-hid (MIT).