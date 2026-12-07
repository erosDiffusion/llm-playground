#!/usr/bin/env python3
"""Web-GUI test beacon daemon for Samsung SSG-4100GB (and 3DSP-generation) active 3D glasses.

Runs inside the NET_RAW container on the host's hci0. It keeps the adapter posing as a
Bluetooth 3D display (class 0x00043C + Broadcom 3D EIR, inquiry+page scan, synchronization
train) so the glasses can associate at any time, and broadcasts the shutter-timing beacon
with a selectable test pattern. The web GUI (served on :8321) lets you switch patterns and
watch association events live.

Test patterns (all periods kept under the 32768 us counter limit):
    open      both lenses ~always open          -> screen looks normal
    blackout  both lenses ~always closed        -> screen looks pitch black
    blink1    open <-> blackout at 1 Hz         -> screen pulses black/normal  (primary test)
    blink2    open <-> blackout at 2 Hz
    leftonly  left open, right closed           -> right eye sees black
    rightonly right open, left closed           -> left eye sees black
    alt3d     classic 59.94 Hz L/R alternation -> screen looks dark/flickery
    clear2d   spec 2D marker (left open offset 0xFFFF), both lenses open
    off       idle: 2D marker beacon, both lenses open — the broadcast and sync train
              are NEVER torn down, so the glasses can associate at any moment
"""
import json
import os
import socket
import struct
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import bt3dd
from bt3dd import (HCISocket, op, beacon_payload, grid_reference, setup, csb_start,
                   restore, tune_scans, restore_scans, read_clock, packet_mask,
                   EV_SYNC_TRAIN_COMPLETE)

PORT = 8321
P = 32700  # safe period (us) for the simple patterns; < 32768 counter limit
WBG = os.environ.get('WBG_DIR', '/wbg')   # shared mount with the host-side demo watcher

MODES = {
    'open':      (P, 0, 100, 32600, 100, 32600),
    'blackout':  (P, 0, 600, 700, 600, 700),
    'leftonly':  (P, 0, 600, 32100, 32200, 32600),
    'rightonly': (P, 0, 32200, 32600, 600, 32100),
    # same 32.7 ms period as everything else — switching period would break the glasses' lock
    'alt3d':     (P, 0, 600, 15750, 16950, 32100),
    'clear2d':   (P, 0, 0xFFFF, 32600, 100, 32600),
}
BLINK_PERIOD = {'blink1': 0.5, 'blink2': 0.25}  # seconds per half-cycle


class Cfg:
    """Defaults matching bt3dd.py's argparse defaults (setup/csb_start read these)."""
    cod = 0x00043C
    eir_flags = 0x01
    tx_power = 4
    path_loss = 100
    name = ''
    interlaced = False
    train_interval = 0x0080
    csb_interval = 0x0080
    service_data = 0
    packet = 'DM1'
    retx = None
    afh_assess = 0   # FREEZE the CSB channel map (opus 2026-12-07: event 0x55 = the controller's
                     # own interference assessment kept rewriting the 79-channel map mid-session;
                     # locked glasses keep the old map and then miss every beacon = "hit or miss")
    afh_all = True
    data_first = False
    fragment = 3
    train_timeout = 192000


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.mode = 'off'
        self.mode_since = time.monotonic()
        self.started = time.monotonic()
        self.events = deque(maxlen=240)   # 60 was eaten alive by slider hellos + AFH churn
        self.afh_n = None                 # last logged CSB map channel count (throttle)
        self.counts = {'inq': 0, 'page': 0, 'train': 0}
        self.last_search = None
        self.last_page = None
        self.adapter_ok = False
        self.error = None
        self.invert = True   # SSG-4100GB reads the window fields swapped — user-verified
                             # 2026-12-06: with INVERT, red-in-front/blue-behind = correct depth
        self.stereo = {'active': False, 'period_us': 16667, 'lastL': None, 'lastR': None,
                       'frames': 0, 'skew': None, 't0': None}
        # live per-lens kill (phone "hide L / hide R" buttons): force that lens CLOSED
        # while stereo runs -> user sees ONLY the other eye, no cover-test needed.
        self.lens = {'L': False, 'R': False}
        self.shift_logged = None
        self.last_csb = None
        self.csb = False


STATE = State()
CFG = Cfg()
STEREO_GUARD_US = 300   # lens opens 300 us after the display switch


def udp_loop():
    """Listen for the stereo renderer's hello/switch/bye reports on 127.0.0.1:8399."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(('0.0.0.0', 8399))
    s.settimeout(1.0)
    while True:
        try:
            data, _ = s.recvfrom(2048)
        except socket.timeout:
            continue
        except OSError:
            return
        try:
            msg = json.loads(data)
            if not isinstance(msg, dict):
                continue
        except ValueError:
            continue
        t = msg.get('type')
        rx = time.time()
        try:
            if t == 'hello':
                try:
                    pf = float(msg['period_us'])
                except (KeyError, TypeError, ValueError):
                    log_event('STEREO: hello without valid period_us - IGNORED')
                    continue
                if not 8000 <= pf <= 32700:
                    log_event('STEREO: hello period %.1f us outside 8000..32700 - IGNORED' % pf)
                    continue
                # shift_us: manual sync-delay knob (user asked 2026-12-07 to be able to
                # slide the lens windows over the display pipeline latency). Added to the
                # stamped sync instant, clamped +-30 ms.
                try:
                    delay = max(-60000, min(60000, int(float(msg.get('shift_us', 0)))))
                except (TypeError, ValueError):
                    delay = 0
                with STATE.lock:
                    was = (STATE.stereo['active'] and abs(STATE.stereo['period_us'] - pf) < 0.05
                           and STATE.stereo.get('delay', 0) == delay)
                    STATE.stereo = {'active': True, 'period_us': pf, 'lastL': None, 'lastR': None,
                                    'frames': 0, 'skew': None, 't0': time.monotonic(), 'origin': None,
                                    'delay': delay}
                # slider sweeps 0.5 ms at a time: log coarsely (>=5 ms move) so the
                # event ring keeps search/page/train events
                if (not was or STATE.shift_logged is None
                        or abs(delay - STATE.shift_logged) >= 5000):
                    log_event('STEREO: hello period %.1f us shift %d us' % (pf, delay))
                    STATE.shift_logged = delay
            elif t == 'switch':
                with STATE.lock:
                    st = STATE.stereo
                    if st['active']:
                        st['frames'] += 1
                        try:
                            ep = float(msg.get('epoch'))
                        except (TypeError, ValueError):
                            ep = rx
                        if abs(rx - ep) > 5.0:
                            ep = rx          # foreign clock or ms-units -> arrival time, no skew
                        else:
                            d = rx - ep      # transit + clock error; slowly-forgetting min
                            st['skew'] = d if st.get('skew') is None else min(st['skew'] + 1e-6, d)
                            ep += st['skew']
                        if str(msg.get('eye', '')).upper().startswith('L'):
                            st['lastL'] = ep
                        else:
                            st['lastR'] = ep
            elif t == 'lens':
                eye = str(msg.get('eye', '')).upper()[:1]
                mode = str(msg.get('mode', 'normal'))
                if eye in ('L', 'R'):
                    with STATE.lock:
                        STATE.lens[eye] = (mode == 'closed')
                    log_event('LENS %s -> %s' % (eye, mode))
            elif t == 'bye':
                with STATE.lock:
                    STATE.stereo['active'] = False
                    STATE.lens['L'] = STATE.lens['R'] = False  # session over = both lenses normal
                log_event('STEREO: renderer stopped')
        except Exception as e:
            log_event('udp msg error: %s: %s' % (type(e).__name__, e))


def payload_for(mode, t_mode):
    if mode in BLINK_PERIOD:
        half = BLINK_PERIOD[mode]
        sub = 'open' if int(t_mode / half) % 2 == 0 else 'blackout'
        return MODES[sub], sub
    if mode == 'clear2d' and STATE.invert:
        return MODES['open'], 'open'   # 0xFFFF marker must not be inverted
    return MODES[mode], mode


def apply_invert(pay):
    """Some SSG-4100GB firmware reads the window fields swapped (close first, open second)."""
    if not STATE.invert:
        return pay
    return (pay[0], pay[1], pay[3], pay[2], pay[5], pay[4])


def log_event(text):
    STATE.events.append('%7.1f s  %s' % (time.monotonic() - STATE.started, text))


# ---------------------------------------------------------------- daemon thread

def beacon_loop():
    h = HCISocket(0)
    try:
        print('configuring hci0 as 3D display ...', flush=True)
        setup(h, CFG)
        old_scans = tune_scans(h)
        h.cmd(op(3, 0x1A), bytes([3]), 'scan enable')
        csb_start(h, CFG)
        st, _ = h.cmd(op(1, 0x43), b'', 'start sync train')
        print('  sync train start status 0x%02X' % st, flush=True)
        STATE.adapter_ok = True
        log_event('adapter configured as 3D display; sync train running')
    except Exception as e:  # controller died or refused
        STATE.adapter_ok = False
        STATE.error = '%s: %s' % (type(e).__name__, e)
        log_event('SETUP FAILED: %s' % STATE.error)
        return

    origin = read_clock(h)
    last_period = None
    next_update = 0.0
    fails = 0
    csb_active = True      # setup() above already ran csb_start + sync train: the broadcast is
                           # NEVER torn down anymore — glasses may associate at any time and the
                           # train must be up for them to lock (0x0C = Command Disallowed when not)
    STATE.csb = True
    next_cod_check = 0.0

    def ensure_csb():
        nonlocal csb_active, origin, last_period
        if not csb_active:
            csb_start(h, CFG)
            st, _ = h.cmd(op(1, 0x43), b'', 'start sync train')
            log_event('beacon restarted (train status 0x%02X)' % st)
            csb_active = True
            STATE.csb = True
        origin = read_clock(h)
        last_period = None

    # NOTE: there is deliberately no stop_csb here anymore — tearing the broadcast down
    # killed the train (train-start then answers 0x0C Command Disallowed) and dropped any
    # glasses that had locked on; the idle state is the 2D marker beacon instead.

    while True:
        try:
            now = time.monotonic()
            with STATE.lock:
                mode = STATE.mode
            if mode == 'off' and not STATE.stereo['active']:
                # idle = 2D marker beacon (both lenses open), like the production mister_bt3d:
                # the train/broadcast stay up so glasses can lock ANY time, and a bye or
                # mode-off never drops glasses that already locked on.
                if not csb_active:
                    ensure_csb()
                if now >= next_update:
                    data = beacon_payload(0, 0, 0xFFFF, 0, 0, 0, 0, 0)   # 2D marker
                    STATE.last_csb = data.hex()
                    h.cmd(op(3, 0x76), struct.pack('<BBB', 1, CFG.fragment, len(data)) + data, 'csb data')
                    next_update = now + 0.5
            else:
                if not csb_active:
                    ensure_csb()
                st = STATE.stereo
                if st['active']:
                    # stereo demo: windows fixed; sync instant stamped to the renderer's REAL switch
                    # times once they arrive, else a free-running grid at the same period
                    # period arrives as a float (phone refines on the MEAN of rAF deltas:
                    # the 15-bit us field + 1/256-us fraction gives sub-ppm announce - the
                    # glasses free-run, so announce-vs-screen beat was the flickervibration)
                    P_f = st['period_us']
                    P_us = int(P_f)
                    pfrac = int(round((P_f - P_us) * 256.0))
                    if pfrac >= 256:
                        P_us, pfrac = P_us + 1, pfrac - 256
                    half = P_f / 2.0
                    # 'closed lens' = NARROW 100 us window (600..700), the user-verified
                    # 'blackout' encoding - a ZERO window is NOT black on this firmware
                    # (reference emitter never uses zero either). Apply BEFORE invert.
                    lo0, lc0 = STEREO_GUARD_US, int(half - STEREO_GUARD_US)
                    ro0, rc0 = int(half + STEREO_GUARD_US), int(P_f - STEREO_GUARD_US)
                    if STATE.lens['L']:
                        lo0, lc0 = 600, 700
                    if STATE.lens['R']:
                        ro0, rc0 = 600, 700
                    pay = apply_invert((P_us, pfrac, lo0, lc0, ro0, rc0))
                    lo, lc, ro, rc = pay[2], pay[3], pay[4], pay[5]
                else:
                    pay, sub = payload_for(mode, now - STATE.mode_since)
                    pay = apply_invert(pay)
                    lo, lc, ro, rc = pay[2], pay[3], pay[4], pay[5]
                    P_us, frac = pay[0], pay[1]
                if now >= next_update:
                    if st['active']:
                        if st.get('origin') is None:
                            st['origin'] = read_clock(h)
                        if st.get('lastL') and time.time() - st['lastL'] < 2.0:
                            t_ref = time.time()
                            clk_ref = read_clock(h)
                            # lastL/t_ref are unix-seconds floats (the relay already maps the
                            # phone's perf-clock to this box's clock); the BT clock ticks at
                            # 3200 Hz — cast BEFORE the mask (float & int raised TypeError and
                            # killed the loop once). Keep the sub-tick remainder as the phase
                            # fraction instead of throwing it away (opus C: <=312 us of jitter).
                            tk = clk_ref + (st['lastL'] + st.get('delay', 0) / 1e6 - t_ref) * 3200.0
                            c = int(tk // 1)
                            clk, phase = c & 0x0FFFFFFF, min(312, int((tk - c) * 312.5))
                        else:
                            clk, phase = grid_reference(st['origin'], read_clock(h), P_f)
                        data = beacon_payload(clk, phase, lo, lc, ro, rc, P_us, pfrac)
                    else:
                        period_exact = P_us + frac / 256.0
                        if P_us != last_period:
                            origin = read_clock(h)
                            last_period = P_us
                        clk2, phase = grid_reference(origin, read_clock(h), period_exact)
                        data = beacon_payload(clk2, phase, lo, lc, ro, rc, P_us, frac)
                    STATE.last_csb = data.hex()
                    h.cmd(op(3, 0x76), struct.pack('<BBB', 1, CFG.fragment, len(data)) + data, 'csb data')
                    # stereo: re-anchor to the newest L switch every 40 ms (halves the
                    # phase slip when the announced P is slightly off the screen cycle)
                    next_update = now + (0.04 if st['active'] else 0.08)
            if now >= next_cod_check:
                # THE hit-or-miss killer (2026-12-07, vendor reads): bluez/blueman/obexd leave
                # the adapter scan-enable at 0/1 (inquiry answer yes, PAGE SCAN NO) -> glasses
                # search, page, get no page response, give up (never a 0x54 again). Vendor
                # write op(3,0x1A)=3 is idempotent: re-ASSERT blindly every 5 s; CoD+EIR are
                # vendor-readable (0x23/0x51 - standard reads are Unknown on this Broadcom)
                # and re-applied only when actually overwritten.
                next_cod_check = now + 5.0
                h.cmd(op(3, 0x1A), bytes([3]), 'scan enable assert')
                want = bt3dd.eir_3dd(CFG).rstrip(bytes([0]))
                bad = []
                cs, cd = h.cmd(op(3, 0x23), b'', 'read cod')
                if cs == 0 and len(cd) >= 4 and int.from_bytes(cd[1:4], 'little') != CFG.cod:
                    bad.append('cod 0x%06X' % int.from_bytes(cd[1:4], 'little'))
                es, ed = h.cmd(op(3, 0x51), b'', 'read eir')
                if es == 0 and bytes(ed[2:2 + len(want)]) != want:
                    bad.append('eir')
                if bad:
                    log_event('IDENTITY overwritten (%s) - re-applying' % '+'.join(bad))
                    h.cmd(op(3, 0x24), CFG.cod.to_bytes(3, 'little'), 'cod assert')
                    h.cmd(op(3, 0x52), bytes([1]) + bt3dd.eir_3dd(CFG), 'eir assert')
            ev = h.pump(0.02)
            if ev:
                code, data = ev
                if code == 0x56:
                    STATE.counts['inq'] += 1
                    STATE.last_search = now
                    lap = int.from_bytes(data[0:3], 'little') if len(data) >= 3 else 0
                    rssi = data[3] - 256 if len(data) >= 4 and data[3] > 127 else (data[3] if len(data) >= 4 else None)
                    log_event('GLASSES SEARCHING (inquiry LAP %06X, rssi %s dBm)' % (lap, rssi))
                elif code == 0x54:
                    STATE.counts['page'] += 1
                    STATE.last_page = now
                    # the aborted page IS the glasses' "start the train" trigger (bt3dd --train
                    # onpage semantics): answer with a fresh train so they can lock NOW
                    if not csb_active:
                        ensure_csb()
                    tst, _ = h.cmd(op(1, 0x43), b'', 'start sync train')
                    log_event('GLASSES PAGED US -> sync train (0x%02X)' % tst)
                elif code == EV_SYNC_TRAIN_COMPLETE:
                    STATE.counts['train'] += 1
                    if csb_active:
                        st, _ = h.cmd(op(1, 0x43), b'', 'start sync train')
                        log_event('sync train ended (ev status 0x%02X) -> restarted (0x%02X)'
                                  % (data[0] if data else 0xFF, st))
                elif code == 0x55:
                    n = bin(int.from_bytes(data[:10], 'little')).count('1')
                    # coexistence re-evaluates constantly; only noteworthy collapses matter
                    if STATE.afh_n is None or abs(n - STATE.afh_n) >= 10:
                        log_event('CSB AFH map change: %d/79 ch' % n)
                    STATE.afh_n = n
                elif code != 0x0E and code != 0x13:
                    log_event('event 0x%02X %s' % (code, data.hex()))
            fails = 0
        except TimeoutError:
            fails += 1
            log_event('!! controller not responding (%d)' % fails)
            if fails > 10:
                STATE.adapter_ok = False
                STATE.error = 'controller unresponsive'
                log_event('GIVING UP on controller')
                return
            time.sleep(0.3)
        except Exception as e:
            log_event('loop error: %s: %s' % (type(e).__name__, e))
            time.sleep(0.3)


# ---------------------------------------------------------------- HTTP server

HTML_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'testgui.html')


def _demo_state():
    try:
        with open(os.path.join(WBG, 'DEMO_STATE')) as f:
            return f.read().strip()
    except OSError:
        return 'unknown'


def _demo_request(name, content='1'):
    path = os.path.join(WBG, name)
    if not os.path.isdir(WBG):
        return False
    with open(path, 'w') as f:
        f.write(content)
    return True


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # keep stdout quiet-ish
        pass

    def _send(self, code, body, ctype='application/json'):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/':
            try:
                with open(HTML_PATH, 'rb') as f:
                    self._send(200, f.read(), 'text/html; charset=utf-8')
            except OSError:
                self._send(500, 'testgui.html not found', 'text/plain')
        elif path == '/status':
            now = time.monotonic()
            self._send(200, json.dumps({
                'mode': STATE.mode,
                'invert': STATE.invert,
                'stereo': STATE.stereo['active'],
                'stereo_frames': STATE.stereo['frames'],
                'stereo_period_us': (round(STATE.stereo['period_us'], 1)
                                     if STATE.stereo['active'] else None),
                'stereo_shift_us': (STATE.stereo.get('delay', 0)
                                    if STATE.stereo['active'] else None),
                'lens': dict(STATE.lens),
                'last_csb': STATE.last_csb,
                'switch_hz': (round(STATE.stereo['frames'] / max(1e-9, now - STATE.stereo['t0']), 1)
                              if (STATE.stereo['active'] and STATE.stereo.get('t0')) else None),
                'skew_ms': (round(STATE.stereo['skew'] * 1000, 1)
                            if STATE.stereo.get('skew') is not None else None),
                'csb': STATE.csb,
                'demo': _demo_state(),
                'uptime': round(now - STATE.started, 1),
                'adapter_ok': STATE.adapter_ok,
                'error': STATE.error,
                'counts': dict(STATE.counts),
                'last_search_ago': round(now - STATE.last_search, 1) if STATE.last_search else None,
                'last_page_ago': round(now - STATE.last_page, 1) if STATE.last_page else None,
                'events': list(STATE.events),
            }))
        else:
            self._send(404, '{"error":"not found"}')

    def do_POST(self):
        path = self.path.split('?')[0]
        length = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(length) if length else b''
        try:
            req = json.loads(body) if body else {}
        except ValueError:
            req = {}
        if path == '/mode':
            mode = req.get('mode', '')
            if mode == 'off':
                with STATE.lock:
                    STATE.mode = 'off'
                self._send(200, '{"ok":true}')
            elif mode in MODES or mode in BLINK_PERIOD:
                with STATE.lock:
                    STATE.mode = mode
                    STATE.mode_since = time.monotonic()
                log_event('mode -> %s' % mode)
                self._send(200, '{"ok":true}')
            else:
                self._send(400, '{"error":"unknown mode %r"}' % mode)
        elif path == '/stereo/start':
            scene = str(req.get('scene', 'stars'))
            if scene not in ('stars', 'anim', 'video'):
                scene = 'stars'
            okk = _demo_request('DEMO_SCENE', scene) and _demo_request('DEMO_START')
            self._send(200 if okk else 500, '{"ok":%s,"scene":"%s"}' % ('true' if okk else 'false', scene))
        elif path == '/stereo/stop':
            okk = _demo_request('DEMO_STOP')
            self._send(200 if okk else 500, '{"ok":%s}' % ('true' if okk else 'false'))
        elif path == '/stop':
            with STATE.lock:
                STATE.mode = 'off'
            self._send(200, '{"ok":true}')
        elif path == '/invert':
            on = bool(req.get('on', not STATE.invert))
            with STATE.lock:
                STATE.invert = on
            log_event('encoding invert -> %s' % ('INVERTED' if on else 'normal'))
            self._send(200, '{"ok":true,"invert":%s}' % ('true' if on else 'false'))
        else:
            self._send(404, '{"error":"not found"}')


def main():
    t = threading.Thread(target=beacon_loop, daemon=True)
    t.start()
    u = threading.Thread(target=udp_loop, daemon=True)
    u.start()
    srv = ThreadingHTTPServer(('0.0.0.0', PORT), Handler)
    print('glasses test app on http://127.0.0.1:%d/' % PORT, flush=True)
    srv.serve_forever()


if __name__ == '__main__':
    main()