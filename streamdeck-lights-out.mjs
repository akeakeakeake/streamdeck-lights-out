#!/usr/bin/env node
// streamdeck-lights-out.mjs
//
// Keeps the Stream Deck in sync with the session: bright while you're at the
// PC, fully dark when it goes down. OpenDeck exits at shutdown without
// touching the device (its power_events.rs literally ignores Shutdown), and
// USB standby power keeps the last rendered page lit all night, so this
// daemon does the part OpenDeck won't:
//
//   login   -> re-assert backlight brightness; OpenDeck does not restore it
//              for Classic-family decks after a dark shutdown, so without
//              this the deck would stay unlit until someone notices
//   SIGTERM -> wait for opendeck to release the device, set backlight to 0,
//              then exit. The LCD is only filled black when opendeck is
//              already gone (real shutdown): OpenDeck repaints keys solely on
//              state changes, so filling the screen while it is still alive
//              wipes every key and leaves them blank until something happens
//              to redraw them. A manual restart once blanked the deck that way.
//
// Protocol: Elgato Stream Deck HID API, Classic family
// (https://docs.elgato.com/streamdeck/hid). Feature reports are 32 bytes,
// zero padded, report ID first:
//   0x03 / cmd 0x05 / R,G,B    fill LCD with color
//   0x03 / cmd 0x08 / 0-100    set backlight brightness
//
// Modes:
//   default          resident daemon (login restore + shutdown blackout)
//   --darken-once    run the blackout sequence once and exit (test/repair)
//   --brighten-once  restore brightness once and exit (test/repair)

import { createRequire } from 'node:module';
import { readdirSync, readFileSync } from 'node:fs';

const require = createRequire(import.meta.url);
const HID = require('node-hid');

const VID = 0x0fd9;
// Classic-family PIDs that speak this protocol. The 2017 original (0x0060)
// uses a different legacy protocol, so it is deliberately not in the list.
const PIDS = new Set([0x006d, 0x0080, 0x00a5, 0x00b9]);

const envBrightness = Number(process.env.SD_BRIGHTNESS);
const BRIGHTNESS_ON = clamp(Number.isFinite(envBrightness) ? envBrightness : 100, 0, 100);
const STARTUP_DELAY_MS = 8_000;  // give OpenDeck time to connect and render first
const OPENDECK_WAIT_MS = 4_000;  // let opendeck exit before we touch the device
const HARD_EXIT_MS = 12_000;     // must stay below the unit's TimeoutStopSec
const OPEN_RETRIES = 3;          // teardown races can strip access briefly
const OPEN_RETRY_DELAY_MS = 500;

function clamp(n, lo, hi) {
	return Math.min(hi, Math.max(lo, n));
}

function log(msg) {
	console.log(`[streamdeck-lights-out] ${msg}`);
}

function sleep(ms) {
	return new Promise((resolve) => setTimeout(resolve, ms));
}

function findDeck() {
	for (const d of HID.devices()) {
		if (d.vendorId === VID && PIDS.has(d.productId)) return d;
	}
	return null;
}

async function openDeck() {
	let lastErr = null;
	for (let attempt = 1; attempt <= OPEN_RETRIES; attempt++) {
		const d = findDeck();
		if (!d) return null;
		try {
			log(`opening ${d.product ?? 'Stream Deck'} at ${d.path}`);
			return new HID.HID(d.path);
		} catch (err) {
			// A shutdown teardown can strip access right before our handler
			// runs (e.g. logind dropping uaccess ACLs); retry briefly in case
			// it comes back, then let the caller report the failure cleanly.
			lastErr = err;
			if (attempt < OPEN_RETRIES) await sleep(OPEN_RETRY_DELAY_MS);
		}
	}
	throw lastErr;
}

function sendFeature(dev, bytes) {
	const buf = Buffer.alloc(32); // spec: pad feature reports to 32 bytes
	for (let i = 0; i < bytes.length; i++) buf[i] = bytes[i];
	dev.sendFeatureReport(buf);
}

async function darken({ fillBlack }) {
	let dev;
	try {
		dev = await openDeck();
	} catch (err) {
		log(`darken failed: cannot open the deck (${err.message}), it will stay lit`);
		return false;
	}
	if (!dev) {
		log('no deck present, nothing to darken');
		return true;
	}
	try {
		if (fillBlack) sendFeature(dev, [0x03, 0x05, 0x00, 0x00, 0x00]);
		sendFeature(dev, [0x03, 0x08, 0x00]); // backlight off
		log(fillBlack ? 'LCD black, backlight 0' : 'backlight 0 (content preserved)');
		return true;
	} catch (err) {
		log(`darken failed: ${err.message}`);
		return false;
	} finally {
		dev.close();
	}
}

async function brighten() {
	let dev;
	try {
		dev = await openDeck();
	} catch (err) {
		log(`brighten failed: cannot open the deck (${err.message})`);
		return false;
	}
	if (!dev) {
		log('no deck present, nothing to brighten');
		return true;
	}
	try {
		sendFeature(dev, [0x03, 0x08, Math.round(BRIGHTNESS_ON)]);
		log(`backlight -> ${BRIGHTNESS_ON}`);
		return true;
	} catch (err) {
		log(`brighten failed: ${err.message}`);
		return false;
	} finally {
		dev.close();
	}
}

function opendeckRunning() {
	// /proc polling is Linux-only. Elsewhere (macOS, Windows) the caller
	// cannot tell whether OpenDeck is alive, so assume it is gone: the
	// Windows service wrapper only invokes --darken-once at real shutdown,
	// after it killed the resident daemon, and a full blackout is wanted.
	if (process.platform !== 'linux') return false;
	try {
		return readdirSync('/proc').some((pid) => {
			if (!/^\d+$/.test(pid)) return false;
			try {
				return readFileSync(`/proc/${pid}/comm`, 'utf8').trim() === 'opendeck';
			} catch {
				return false; // process vanished between readdir and read
			}
		});
	} catch {
		return false;
	}
}

async function waitForOpenDeckExit() {
	const deadline = Date.now() + OPENDECK_WAIT_MS;
	while (Date.now() < deadline) {
		if (!opendeckRunning()) return true;
		await sleep(200);
	}
	return false;
}

const mode = process.argv[2];
if (mode === '--darken-once') {
	// Manual mode: same rule as the daemon, never wipe a live framebuffer
	const ok = await darken({ fillBlack: !opendeckRunning() });
	process.exit(ok ? 0 : 1);
}
if (mode === '--brighten-once') {
	const ok = await brighten();
	process.exit(ok ? 0 : 1);
}

// Resident daemon: restore brightness shortly after login, blackout when
// systemd stops the session. The unit orders us to stop *after* opendeck,
// and the wait loop below is the belt-and-braces version of the same idea.
process.on('SIGTERM', async () => {
	log('SIGTERM received, darkening on the way out');
	// Hard deadline so we exit cleanly instead of being SIGKILLed mid-write
	setTimeout(() => {
		log('hard exit timeout');
		process.exit(0);
	}, HARD_EXIT_MS).unref();

	const opendeckGone = await waitForOpenDeckExit();
	if (!opendeckGone) {
		// Almost certainly a manual restart of us rather than a shutdown:
		// keep the framebuffer intact, only kill the backlight. The incoming
		// instance restores it seconds later.
		log(`opendeck still running after ${OPENDECK_WAIT_MS}ms, preserving content`);
	}
	const ok = await darken({ fillBlack: opendeckGone });
	// Exit non-zero when the blackout did not land, so the journal records
	// the failure honestly instead of a clean-looking stop
	process.exit(ok ? 0 : 1);
});

// Nothing else holds the event loop open while idle
setInterval(() => {}, 60_000);

log(`daemon up, brightness target ${BRIGHTNESS_ON}`);
setTimeout(() => {
	brighten().catch((err) => log(`startup brighten failed: ${err.message}`));
}, STARTUP_DELAY_MS).unref();