#!/usr/bin/env bash
#
# Stream Deck Lights Out - one-shot installer
#
# Usage (from the repo, or downloaded):
#   curl -fsSL https://github.com/akeakeakeake/streamdeck-lights-out/releases/latest/download/install.sh | bash
#   bash install.sh          # when run from inside a clone of the repo
#
# What it does:
#   1. Fetches the code into ~/.local/share/streamdeck-lights-out (or updates it)
#   2. npm install (node-hid, prebuilt binaries - no compiler needed)
#   3. Installs the udev rule for USB HID access only if no existing rule
#      already covers the deck (asks for admin rights once, if needed)
#   4. Installs + enables the systemd user service (starts at login)
#   5. If OpenDeck is present (/usr/bin/opendeck), installs + enables its
#      user service too, with a boot wait so the deck is claimed on first try
#
# Safe to re-run: it updates an existing install and restarts the service.
# Set SDLO_SKIP_SUDO=1 to skip the privileged udev step (prints manual commands).

set -euo pipefail

REPO="akeakeakeake/streamdeck-lights-out"
BRANCH="${SDLO_BRANCH:-main}"
INSTALL_DIR="$HOME/.local/share/streamdeck-lights-out"
UNIT_NAME="streamdeck-lights-out.service"
SKIP_SUDO="${SDLO_SKIP_SUDO:-0}"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- platform guard
case "$(uname -s)" in
	Linux) ;;
	Darwin)
		warn "This installer is Linux-only (systemd + udev)."
		warn "macOS (best-effort, untested):"
		warn "  curl -fsSL https://github.com/$REPO/releases/latest/download/install-mac.sh | bash"
		exit 1 ;;
	MINGW*|MSYS*|CYGWIN*|Windows_NT)
		warn "This installer is Linux-only (systemd + udev)."
		warn "Windows (service wrapper included; untested; run from an elevated shell):"
		warn "  irm https://github.com/$REPO/releases/latest/download/install-service.ps1 | iex"
		exit 1 ;;
	*)
		die "unsupported OS: $(uname -s)" ;;
esac

# ---------------------------------------------------------------- sanity checks
command -v node >/dev/null 2>&1 || die "node not found: install Node.js >= 20 first (e.g. 'sudo pacman -S nodejs' or 'sudo apt install nodejs npm')"
NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
[ "$NODE_MAJOR" -ge 20 ] || die "Node.js >= 20 required (found $(node -v))"
command -v npm >/dev/null 2>&1 || die "npm not found: install it alongside Node.js"

# Where do we get the source? Prefer a local clone, else download.
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || SRC_DIR=""
HAVE_LOCAL_SRC=0
if [ -n "$SRC_DIR" ] && [ -f "$SRC_DIR/streamdeck-lights-out.mjs" ] && [ -d "$SRC_DIR/systemd" ]; then
	HAVE_LOCAL_SRC=1
fi

# ---------------------------------------------------------------- fetch source
fetch_source() {
	if [ "$HAVE_LOCAL_SRC" = 1 ]; then
		log "copying from local clone ($SRC_DIR)"
		mkdir -p "$INSTALL_DIR"
		cp -r "$SRC_DIR"/. "$INSTALL_DIR"/
	elif command -v git >/dev/null 2>&1; then
		log "cloning https://github.com/$REPO"
		git clone --depth 1 --branch "$BRANCH" "https://github.com/$REPO" "$INSTALL_DIR"
	elif command -v curl >/dev/null 2>&1; then
		log "downloading source tarball (git not found)"
		mkdir -p "$INSTALL_DIR"
		curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/$BRANCH" | tar xz --strip-components=1 -C "$INSTALL_DIR"
	else
		die "neither git nor curl available: cannot fetch the source"
	fi
}

if [ -d "$INSTALL_DIR/.git" ]; then
	log "updating existing install in $INSTALL_DIR"
	git -C "$INSTALL_DIR" pull --ff-only
elif [ -d "$INSTALL_DIR" ] && [ -f "$INSTALL_DIR/streamdeck-lights-out.mjs" ]; then
	log "install directory already present: refreshing it in place"
	fetch_source
elif [ -d "$INSTALL_DIR" ]; then
	BACKUP="$INSTALL_DIR.bak.$(date +%s)"
	warn "$INSTALL_DIR exists but doesn't look like this project: moving it aside to $BACKUP"
	mv "$INSTALL_DIR" "$BACKUP"
	fetch_source
else
	fetch_source
fi

# ---------------------------------------------------------------- dependencies
log "installing npm dependencies (node-hid)"
(cd "$INSTALL_DIR" && npm install --omit=dev --no-audit --no-fund --loglevel=error)

# ---------------------------------------------------------------- udev rule
UDEV_SRC="$INSTALL_DIR/udev/50-streamdeck.rules"
existing_access() {
	grep -rls '0fd9' /etc/udev/rules.d/ /usr/lib/udev/rules.d/ /lib/udev/rules.d/ 2>/dev/null | head -1
}
if [ "$SKIP_SUDO" = 1 ]; then
	warn "SDLO_SKIP_SUDO=1: skipping udev rule. Run manually if the deck is not accessible:"
	warn "  sudo cp $UDEV_SRC /etc/udev/rules.d/"
	warn "  sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=hidraw --action=add"
elif [ -f /etc/udev/rules.d/50-streamdeck.rules ]; then
	log "udev rule already installed: skipping"
elif ACCESS_RULE="$(existing_access)"; then
	if [ -n "$ACCESS_RULE" ]; then
		log "an existing udev rule already covers the deck ($ACCESS_RULE): skipping"
	else
		log "no USB access rule found for the deck; installing one (you may be prompted for admin rights)"
		if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
			sudo cp "$UDEV_SRC" /etc/udev/rules.d/50-streamdeck.rules
			sudo udevadm control --reload
			sudo udevadm trigger --subsystem-match=hidraw --action=add
		elif command -v pkexec >/dev/null 2>&1; then
			pkexec cp "$UDEV_SRC" /etc/udev/rules.d/50-streamdeck.rules
			pkexec udevadm control --reload
			pkexec udevadm trigger --subsystem-match=hidraw --action=add
		else
			warn "could not get admin rights: run manually:"
			warn "  sudo cp $UDEV_SRC /etc/udev/rules.d/"
			warn "  sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=hidraw --action=add"
		fi
		log "unplug and replug the deck's USB cable once so the rule takes effect"
	fi
fi

# ---------------------------------------------------------------- systemd unit
log "installing systemd user service"
mkdir -p "$HOME/.config/systemd/user"
cp "$INSTALL_DIR/systemd/$UNIT_NAME" "$HOME/.config/systemd/user/"
if systemctl --user daemon-reload 2>/dev/null; then
	if ! systemctl --user enable "$UNIT_NAME" 2>/dev/null; then
		warn "could not enable the unit: is a systemd user session available?"
	fi
	# restart covers both first start and re-runs of this installer
	if ! systemctl --user restart "$UNIT_NAME" 2>/dev/null; then
		warn "service failed to start: check journalctl --user -u $UNIT_NAME -n 20"
	fi
else
	warn "systemd user session not reachable here (container? chroot?): start it manually:"
	warn "  systemctl --user daemon-reload && systemctl --user enable --now $UNIT_NAME"
fi

# ---------------------------------------------------------------- opendeck unit (optional)
OPENDECK_UNIT="opendeck.service"
if [ -x /usr/bin/opendeck ]; then
	log "installing OpenDeck user service (+ boot device-wait)"
	cp "$INSTALL_DIR/systemd/$OPENDECK_UNIT" "$HOME/.config/systemd/user/"
	if systemctl --user daemon-reload 2>/dev/null; then
		systemctl --user enable "$OPENDECK_UNIT" 2>/dev/null || warn "could not enable $OPENDECK_UNIT"
		systemctl --user restart "$OPENDECK_UNIT" 2>/dev/null || warn "opendeck failed to start: journalctl --user -u $OPENDECK_UNIT -n 20"
	fi
else
	log "/usr/bin/opendeck not found: skipping OpenDeck unit"
fi

# ---------------------------------------------------------------- done
cat <<EOF

$(printf '\033[1;32m==>\033[0m') Stream Deck Lights Out installed.

  - The deck lights up at every login and goes fully dark at shutdown/logout.
  - The daemon is stateless: brightness values only, nothing to save or restore.
  - Watch it live:  journalctl --user -u $UNIT_NAME -f
  - Uninstall:
      systemctl --user disable --now $UNIT_NAME
      rm ~/.config/systemd/user/$UNIT_NAME
      rm -rf $INSTALL_DIR
      sudo rm /etc/udev/rules.d/50-streamdeck.rules   # optional

Note: the unit orders itself after opendeck.service. If your OpenDeck runs
under a different unit name, adjust the Before= line in
~/.config/systemd/user/$UNIT_NAME.

EOF