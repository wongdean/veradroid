#!/usr/bin/env python3
"""Native veradroid-epd test (tests/epd-test.sh): display/epd.c built for the host with tests/epd/fbinkstub.c (no panel;
the stub's wait sleeps like a PW6 panel). Frames are written into the shared buffer and posted on the FIFO the way
hwcomposer.kindle does; the checks read the bridge's own refresh log (ctl/timing on).
Checks: touch scroll mode (DU, or A2 with SCROLLWFM 1, during the drag, one REAGL FULL cleanup after, a drag without frames leaves the next page
alone, style 2 holds everything until the end), page counting only after input (FLIPINPUT / FLIPCOUNT), FAST, FREEZE,
the H hint, NEWWIN, GCN, the page-turn merge window (TURNHOLD), and that unknown lines are ignored.
usage: run.py EPD_BINARY"""
import os, re, subprocess, sys, tempfile, time

W, H = 1272, 1696
PAGE = W * H * 4
REF = re.compile(r'^\[(\d+)\] epd: (\d+)x(\d+)\+(\d+)\+(\d+) mode=(\d+) wfm=(\d+) full=(\d+) flash=(\d+)')
WFM_DU, WFM_GC16, WFM_A2, WFM_GL16, WFM_REAGL = 1, 2, 4, 5, 6
fails = 0


def check(cond, msg):
    global fails
    print(('  ok   ' if cond else '  FAIL ') + msg)
    if not cond: fails += 1


class Bridge:
    def __init__(self, binary, extra=()):
        self.d = tempfile.mkdtemp(prefix='epdt-')
        self.shm = os.path.join(self.d, 'fb'); self.fifo = os.path.join(self.d, 'epd.fifo'); self.ctl = os.path.join(self.d, 'ctl')
        os.mkdir(self.ctl); open(os.path.join(self.ctl, 'timing'), 'w').close()
        with open(self.shm, 'wb') as f: f.write(b'\xff' * PAGE * 2)
        os.mkfifo(self.fifo)
        self.log = open(os.path.join(self.d, 'log'), 'w+')
        args = [binary, 'run', self.shm, self.fifo, self.ctl, '--w', str(W), '--h', str(H), '--contrast', '1.0', '--dither', '0',
                '--flash', '0', '--mode', '3', '--settle', '120', '--hold', '70', '--reagl-min', '30', '--anim-mode', '0'] + list(extra)
        self.p = subprocess.Popen(args, stderr=self.log, stdout=self.log)
        self.w = os.open(self.fifo, os.O_WRONLY)
        self.step = 0
        time.sleep(0.4)
        self.page(0, full=True); time.sleep(0.6)     # the first frame is drawn whole

    def send(self, *lines):
        os.write(self.w, ''.join(l + '\n' for l in lines).encode())

    def fill(self, y0, y1, x0=0, x1=W):
        """new content in rows y0..y1: text-like stripes that move every step (pixels change both ways)"""
        self.step += 1
        with open(self.shm, 'r+b') as f:
            for y in range(y0, y1):
                v = 0 if (y + self.step * 7) % 24 < 6 else 255
                row = bytes([v, v, v, 255]) * (x1 - x0)
                f.seek(y * W * 4 + x0 * 4); f.write(row)

    def page(self, n=0, full=False, small=False):
        if small: self.fill(800, 850, 600, 660)
        else: self.fill(0, H)
        self.send('P %d' % n)

    def mark(self):
        self.log.flush(); return os.path.getsize(self.log.name)

    def refreshes(self, since):
        self.log.flush()
        with open(self.log.name) as f:
            f.seek(since); txt = f.read()
        out = []
        for l in txt.splitlines():
            m = REF.match(l)
            if m: out.append(dict(t=int(m[1]), w=int(m[2]), h=int(m[3]), x=int(m[4]), y=int(m[5]), wfm=int(m[7]), full=int(m[8]), flash=int(m[9])))
        return out, txt

    def close(self):
        try: self.send('QUIT')
        except OSError: pass
        try: self.p.wait(timeout=3)
        except subprocess.TimeoutExpired: self.p.kill()
        if '-k' not in sys.argv: subprocess.call(['rm', '-rf', self.d])


def scroll(b, frames=6, gap=0.06, after=0.0):
    b.send('SCROLL 1'); time.sleep(0.02)
    for _ in range(frames): b.page(); time.sleep(gap)
    b.send('SCROLL 0')
    time.sleep(after)


def main():
    binary = sys.argv[1]
    print('== touch scroll mode')
    b = Bridge(binary, ['--scroll-delay', '1000'])
    m = b.mark(); scroll(b, 6, 0.06); time.sleep(1.6)
    r, txt = b.refreshes(m)
    du = [x for x in r if x['wfm'] == WFM_DU]
    clean = [x for x in r if x['wfm'] == WFM_REAGL and x['full']]
    check(len(du) >= 2 and all(x['wfm'] == WFM_DU for x in r[:len(du)]), f'drag frames go out as DU ({[x["wfm"] for x in r]})')
    check(len(clean) == 1 and r[-1] is clean[0] and 'scroll cleanup' in txt, 'one REAGL FULL cleanup after the drag, last')
    check(clean and clean[0]['t'] - du[-1]['t'] >= 1000, f'cleanup about SCROLLDELAY (1000 ms) after the last DU frame ({clean[0]["t"] - du[-1]["t"] if clean and du else "-"} ms)')
    check('flip new' not in txt and r and not any(x['flash'] for x in r), 'scroll frames are not page flips, no flash')
    # a drag during which the app drew nothing: the next page keeps its normal waveform
    m = b.mark(); b.send('SCROLL 1'); time.sleep(0.05); b.send('SCROLL 0'); time.sleep(0.1); b.page(); time.sleep(1.4)
    r, txt = b.refreshes(m)
    check(r and r[0]['wfm'] != WFM_DU and 'scroll cleanup' not in txt, f'drag without frames: the page after it is not DU ({[x["wfm"] for x in r]})')
    # SCROLLDELAY 0: hints ignored
    b.send('SCROLLDELAY 0'); time.sleep(0.05)
    m = b.mark(); scroll(b, 4, 0.3); time.sleep(1.4)
    r, txt = b.refreshes(m)
    check(r and not any(x['wfm'] == WFM_DU for x in r) and 'scroll' not in txt.replace('SCROLLDELAY', ''), f'SCROLLDELAY 0: no DU, no scroll handling ({[x["wfm"] for x in r]})')
    # SCROLLDU (burst fast mode, per-app) still works without input before the frames (FLIPINPUT must not hide them)
    b.send('SET 1.0 0 10 0 3 120', 'SCROLLDU 300'); time.sleep(0.05)     # KFB_FLASH 10 as on the devices
    m = b.mark()
    for _ in range(4): b.page(); time.sleep(0.3)
    time.sleep(1.0)
    r, txt = b.refreshes(m)
    check('burst: DU' in txt and any(x['wfm'] == WFM_DU for x in r), f'SCROLLDU 300 without SCROLL hints: burst frames in DU ({[x["wfm"] for x in r]})')
    # SCROLLDU with KFB_FLASH=0 (fresh bridge so last_big_ms starts unset) must still enter DU burst and clean up
    b0 = Bridge(binary, ['--flash', '0', '--scroll-du', '300'])
    m0 = b0.mark()
    for _ in range(4): b0.page(); time.sleep(0.3)
    time.sleep(1.0)
    r0, txt0 = b0.refreshes(m0)
    check('burst: DU' in txt0 and any(x['wfm'] == WFM_DU for x in r0),
          f'SCROLLDU 300 with KFB_FLASH=0: burst frames in DU ({[x["wfm"] for x in r0]})')
    check(r0 and r0[-1]['wfm'] in (WFM_REAGL, WFM_GL16) and not r0[-1]['flash'],
          f'SCROLLDU 300 with KFB_FLASH=0: 16-gray cleanup after idle ({[(x["wfm"], x["flash"]) for x in r0]})')
    # SCROLLDU with non-page_like large updates (NOFLIP hint) when flash_every > 0 still enters DU burst without counting flips
    b0.send('SET 1.0 0 2 0 3 120', 'SCROLLDU 300'); time.sleep(0.7)
    m0 = b0.mark()
    b0.send('NOFLIP 2000', 'TOUCH')
    for _ in range(4): b0.page(); time.sleep(0.3)
    time.sleep(1.0)
    r0, txt0 = b0.refreshes(m0)
    check('burst: DU' in txt0 and any(x['wfm'] == WFM_DU for x in r0) and not any(x['flash'] for x in r0),
          f'SCROLLDU 300 with non-page_like (NOFLIP): burst DU, no flash ({[(x["wfm"], x["flash"]) for x in r0]})')
    b0.close()
    b.send('SCROLLDU 0', 'SCROLLDELAY 1000', 'SET 1.0 0 0 0 3 120')
    # style 2: nothing during the drag, one REAGL after
    b.send('SCROLLSTYLE 2'); time.sleep(0.05)
    m = b.mark(); b.send('SCROLL 1'); time.sleep(0.02)
    for _ in range(5): b.page(); time.sleep(0.08)
    time.sleep(0.3); r1, _ = b.refreshes(m)
    b.send('SCROLL 0'); time.sleep(1.0)
    r, txt = b.refreshes(m)
    check(not r1, f'style 2: nothing drawn while the finger drags ({len(r1)} refreshes)')
    check(len(r) == 1 and r[0]['wfm'] == WFM_REAGL, f'style 2: one REAGL after the lift ({[x["wfm"] for x in r]})')
    b.send('SCROLLSTYLE 1')
    # SCROLLWFM 1: the drag frames go out as A2, the cleanup is still one REAGL FULL; RT is accepted and changes nothing visible
    b.send('SCROLLWFM 1', 'RT 0'); time.sleep(0.05)
    m = b.mark(); scroll(b, 6, 0.06); time.sleep(1.6)
    r, txt = b.refreshes(m)
    a2 = [x for x in r if x['wfm'] == WFM_A2]
    check(len(a2) >= 2 and not any(x['wfm'] == WFM_DU for x in r), f'SCROLLWFM 1: drag frames in A2, none in DU ({[x["wfm"] for x in r]})')
    check(r and r[-1]['wfm'] == WFM_REAGL and r[-1]['full'], 'SCROLLWFM 1: still one REAGL FULL cleanup at the end')
    b.send('SCROLLWFM 0'); time.sleep(0.05)
    m = b.mark(); b.page(); time.sleep(0.5)
    r, txt = b.refreshes(m)
    check(r and not any(x['wfm'] == WFM_A2 for x in r), f'SCROLLWFM 1 only applies to touch scrolls: a page outside a drag is not A2 ({[x["wfm"] for x in r]})')
    b.close()

    print('== page counting only after input (KFB_FLASH 2)')
    b = Bridge(binary, ['--flash', '2'])
    m = b.mark()
    for _ in range(4): b.page(); time.sleep(1.2)
    r, txt = b.refreshes(m)
    check(not any(x['flash'] for x in r) and txt.count('flip not counted (no input') >= 3, 'large changes with no input before them: not counted, no flash')
    m = b.mark()
    for _ in range(4): b.send('TOUCH'); time.sleep(0.1); b.page(); time.sleep(1.2)
    r, txt = b.refreshes(m)
    check(sum(x['flash'] for x in r) >= 1, f'page turns after TOUCH: counted, flash on the 2nd ({sum(x["flash"] for x in r)} flashes)')
    b.send('FLIPCOUNT 0'); m = b.mark()
    for _ in range(4): b.send('DIR 2'); time.sleep(0.1); b.page(); time.sleep(1.2)
    r, txt = b.refreshes(m)
    check(not any(x['flash'] for x in r), 'FLIPCOUNT 0 (home screen): no flash')
    b.send('FLIPCOUNT 1', 'FLIPINPUT 0'); m = b.mark()
    for _ in range(4): b.page(); time.sleep(1.2)
    r, txt = b.refreshes(m)
    check(sum(x['flash'] for x in r) >= 1, 'FLIPINPUT 0: every large change counts again')
    b.close()

    print('== FAST / FREEZE / H / NEWWIN / GCN')
    b = Bridge(binary)
    m = b.mark(); b.send('FAST 600'); time.sleep(0.02)
    for _ in range(4): b.page(); time.sleep(0.12)
    time.sleep(0.4); b.send('FAST 0'); time.sleep(1.6)
    r, txt = b.refreshes(m)
    check(r and r[0]['wfm'] == WFM_DU and r[-1]['wfm'] == WFM_REAGL and r[-1]['full'] and 'scroll cleanup' in txt,
          f'FAST: DU frames, then one cleanup ({[x["wfm"] for x in r]})')
    m = b.mark(); b.send('FREEZE 600'); time.sleep(0.02)
    for _ in range(4): b.page(); time.sleep(0.1)
    r1, _ = b.refreshes(m); time.sleep(0.8)
    r, txt = b.refreshes(m)
    check(not r1 and len(r) == 1, f'FREEZE: nothing during it, one refresh after ({len(r1)} / {len(r)})')
    m = b.mark(); b.send('FREEZE 5000'); b.page(); time.sleep(0.2); b.send('FREEZE 0'); time.sleep(0.6)
    r, _ = b.refreshes(m)
    check(len(r) == 1, f'FREEZE 0 ends it at once ({len(r)} refresh)')
    m = b.mark(); b.send('H D', 'H R'); b.page(); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and r[0]['wfm'] == WFM_REAGL, f'H D + H R before a frame: REAGL wins ({[x["wfm"] for x in r]})')
    m = b.mark(); b.send('H F'); b.page(small=True); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and r[0]['flash'] == 1, f'H F: the frame is a full flash ({[(x["wfm"], x["flash"]) for x in r]})')
    m = b.mark(); b.send('H D 0 0 400 300'); b.page(small=True); time.sleep(0.8)
    r, _ = b.refreshes(m)
    covers = any(x['w'] >= 400 and x['h'] >= 300 for x in r) or (len(r) >= 2)
    check(r and all(x['wfm'] == WFM_DU for x in r) and covers, f'H D with a rectangle: DU, the rectangle refreshed too ({[(x["w"], x["h"], x["wfm"]) for x in r]})')
    m = b.mark(); b.send('H D'); time.sleep(0.7); b.page(); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and r[0]['wfm'] != WFM_DU, f'a hint older than 500 ms is dropped ({[x["wfm"] for x in r]})')
    m = b.mark(); b.send('NEWWIN'); time.sleep(0.05); b.page(); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and r[0]['flash'] == 1, 'NEWWIN: the next large frame is a full flash')
    b.send('GCN 3'); m = b.mark()
    for _ in range(4): b.fill(300, 600); b.send('P 0'); time.sleep(0.9)
    r, txt = b.refreshes(m)
    check(sum(x['flash'] for x in r) == 1 and 'GCN 3 reached' in txt, f'GCN 3: one flash after 3 non-page refreshes ({sum(x["flash"] for x in r)})')
    m = b.mark(); b.send('NOSUCHCOMMAND 1', 'H', 'FREEZE x', 'FAST'); b.page(); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and b.p.poll() is None, 'unknown / malformed lines are ignored, frames still drawn')
    b.close()

    print('== page-turn merge window (TURNHOLD)')
    gotp = lambda txt: [int(x) for x in re.findall(r'^\[(\d+)\] epd: got P', txt, re.M)]
    def anim_turn(b, frames=5, gap=0.06):
        for _ in range(frames): b.page(); time.sleep(gap)
    b = Bridge(binary)
    time.sleep(0.5); m = b.mark(); anim_turn(b); time.sleep(1.2)
    r, _ = b.refreshes(m)
    check(len(r) >= 2, f'TURNHOLD 0 (default): an animated turn whose first frame is a whole page is drawn more than once ({len(r)})')
    b.send('TURNHOLD 150'); time.sleep(0.6)
    m = b.mark(); anim_turn(b); time.sleep(1.2)
    r, txt = b.refreshes(m); p = gotp(txt)
    check(len(r) == 1, f'TURNHOLD 150: the same animated turn is one refresh ({len(r)})')
    check(r and p and r[0]['t'] - p[-1] >= 140, f'TURNHOLD 150: drawn once the frames stopped for 150 ms ({r[0]["t"] - p[-1] if r and p else "-"} ms after the last frame)')
    time.sleep(0.6); m = b.mark(); b.page(); time.sleep(0.8)
    r, txt = b.refreshes(m); p = gotp(txt)
    check(len(r) == 1 and p and r[0]['t'] - p[0] >= 140, f'TURNHOLD 150: a turn without animation waits the window ({r[0]["t"] - p[0] if r and p else "-"} ms)')
    time.sleep(0.6); m = b.mark(); b.page(small=True); time.sleep(0.6)
    r, txt = b.refreshes(m); p = gotp(txt)
    check(r and p and r[0]['t'] - p[0] < 140, f'TURNHOLD 150: a small change is not held by it ({r[0]["t"] - p[0] if r and p else "-"} ms)')
    b.send('TURNHOLD 0'); time.sleep(0.6)
    m = b.mark(); b.page(); time.sleep(0.8)
    r, txt = b.refreshes(m); p = gotp(txt)
    check(len(r) == 1 and p and r[0]['t'] - p[0] < 140, f'TURNHOLD 0: a page goes out at once again ({r[0]["t"] - p[0] if r and p else "-"} ms)')
    b.close()

    print('== text edges (docs/text-sharpness.md)')
    stub = lambda txt: [tuple(int(v) for v in re.match(r'stub: wfm=(\d+) dither=(\d+) full=(\d+)', l).groups()) for l in txt.splitlines() if l.startswith('stub: wfm=')]
    b = Bridge(binary)
    b.send('SET 1.0 3 0 0 1 40'); time.sleep(0.8)      # 灰度最准, hardware dithering on
    m = b.mark(); b.page(); time.sleep(1.0)
    _, txt = b.refreshes(m); s = stub(txt)
    check(s and all(d == 0 for _, d, _ in s), f'a text page goes out without hardware dithering ({s})')
    with open(b.shm, 'r+b') as f:      # a 320x320 mid-gray block: a picture
        for y in range(400, 720):
            f.seek(y * W * 4 + 400 * 4); f.write(bytes([128, 128, 128, 255]) * 320)
    m = b.mark(); b.send('P 0 400 720'); time.sleep(1.0)
    r, txt = b.refreshes(m); s = stub(txt)
    check(s and all(d != 0 for _, d, _ in s), f'a picture keeps the hardware dithering ({s})')
    check(r and all(x['wfm'] == WFM_GL16 and x['flash'] == 0 for x in r), f'ui_mode=1 non-page-turn uses non-flashing GL16, never GC16 ({[(x["wfm"], x["flash"]) for x in r]})')
    m = b.mark(); b.page(small=True); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and all(x['wfm'] == WFM_GL16 and x['flash'] == 0 for x in r), f'ui_mode=1 small update (menu/book-open) uses GL16 without black flash ({[(x["wfm"], x["flash"]) for x in r]})')
    b.send('SET 1.0 0 0 0 0 40', 'CLEAN 300'); time.sleep(0.8)   # 均衡: small changes DU, CLEAN pass after them
    # since 1.82 (Wave 52) the CLEAN pass only follows a change of at least 4% of the screen (15% in the fastest mode): a ~15 % band here
    m = b.mark(); b.fill(800, 1000); b.send('P 0'); time.sleep(1.4)
    r, txt = b.refreshes(m); s = stub(txt)
    cl = [x for x in s if x[0] == 5]
    check(r and r[0]['wfm'] == 1 and cl and all(f == 1 for _, _, f in cl), f'CLEAN after a DU change is GL16 FULL ({s})')
    m = b.mark(); b.page(small=True); time.sleep(1.4)
    r, txt = b.refreshes(m); s = stub(txt)
    check(r and not [x for x in s if x[0] == 5], f'a tiny DU change (below 4% of the screen) gets no CLEAN pass ({s})')
    b.close()

    print('== night/tinted-paper no-flash & ui_mode=2 single-box page-turn merge')
    b = Bridge(binary)
    # Night mode (#303030 bg + light text) and tinted eye-care beige (#CDC3AE bg + dark text):
    # must NOT be flagged as giant photos (no QPASS double-flash, no hardware dithering on text)
    b.send('SET 1.0 3 0 0 2 40', 'QPASS 300'); time.sleep(0.6)    # ui_mode=2 (fastest), dither on, QPASS on
    for label, bg, fg in [('night mode #303030', 48, 210), ('tinted beige #CDC3AE', 200, 20)]:
        with open(b.shm, 'r+b') as f:
            for y in range(H):
                v = fg if (y % 40) < 6 else bg
                f.seek(y * W * 4); f.write(bytes([v, v, v, 255]) * W)
        m = b.mark(); b.send('P 0'); time.sleep(0.9)
        r, txt = b.refreshes(m); s = stub(txt)
        check(len(r) == 1 and r[0]['wfm'] == WFM_DU and r[0]['flash'] == 0,
              f'{label} in ui_mode=2: single DU refresh, no QPASS double-flash ({[(x["wfm"], x["full"]) for x in r]})')
        check('epd: picture' not in txt and all(d == 0 for _, d, _ in s),
              f'{label}: flat text background not misclassified as photo ({s})')
    # ui_mode=2 (fastest/extreme) multi-strip page turn: 5 separate horizontal text bands (>48px gaps)
    # must merge into ONE atomic DU bounding box instead of 5 staggered strip refreshes
    with open(b.shm, 'r+b') as f:
        f.write(b'\xff' * PAGE)
    b.send('P 0'); time.sleep(0.6)
    with open(b.shm, 'r+b') as f:
        for band in range(5):
            y0 = 100 + band * 300
            for y in range(y0, y0 + 180):
                v = 0 if (y % 20) < 6 else 255
                f.seek(y * W * 4); f.write(bytes([v, v, v, 255]) * W)
    m = b.mark(); b.send('P 0'); time.sleep(0.6)
    r, txt = b.refreshes(m)
    check(len(r) == 1 and r[0]['wfm'] == WFM_DU and r[0]['h'] >= 1300,
          f'ui_mode=2 multi-strip page turn merges into 1 atomic DU box ({[(x["w"], x["h"], x["wfm"]) for x in r]})')
    b.close()
    print('== hardware swipe guard (KFB_SWIPE / SWIPEOK, automatic switch-off)')
    b = Bridge(binary)
    time.sleep(0.5); m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' in txt, 'SWIPE one-shot: the next page is a swipe')
    b.send('SWIPEOK 0'); time.sleep(0.3)
    m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt and re.search(r'epd: \d+x\d+', txt), 'SWIPEOK 0: SWIPE ignored, the page is a normal refresh')
    b.send('ANIM 2 2 12 45'); time.sleep(0.3)
    m = b.mark(); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt, 'SWIPEOK 0: ANIM page turns are not swiped either')
    b.close()
    b = Bridge(binary, ['--swipe', '0'])
    time.sleep(0.5); m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt, '--swipe 0: SWIPE ignored from the start')
    b.close()
    os.environ['STUB_SWIPE_HANG'] = '1'
    b = Bridge(binary)
    time.sleep(0.5); m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.3); b.page(small=True); time.sleep(3.6)
    r, txt = b.refreshes(m)
    check('swipe did not complete' in txt, 'a swipe that does not complete within 2.5 s is noticed')
    check(any(x['flash'] for x in r), f'... and the panel gets one full refresh ({[(x["wfm"], x["full"], x["flash"]) for x in r]})')
    m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt, 'after that, swipes are paused')
    check('strike 1/3, swipes paused' in b.refreshes(0)[1], 'one slow swipe only pauses swipes (strike 1/3), not off for the run')
    b.close()
    b = Bridge(binary)    # two swipes of one burst that both hang: one strike, not two (KT6 emulator: 3 swipes in flight)
    time.sleep(0.5); m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.15); b.send('SWIPE 2 2'); b.page(); time.sleep(7.5)
    _, txt = b.refreshes(m)
    check('strike 1/3' in txt and 'strike 2/3' not in txt, 'two hung swipes of one burst count as one strike')
    b.close()
    del os.environ['STUB_SWIPE_HANG']
    print('== a hung swipe is bounded: strike from the main loop at ~2.5 s, one in flight, pause (fix/input-display-1126)')
    os.environ['STUB_SWIPE_HANG'] = '8000'
    b = Bridge(binary, ['--mode', '0'])
    time.sleep(0.5); b.send('ANIM 1 2 12 45'); time.sleep(0.3)
    m = b.mark(); b.page(); t0 = time.monotonic(); time.sleep(1.0)
    b.page(); time.sleep(2.2)                     # a page turn while the first swipe still hangs
    r, txt = b.refreshes(m)
    check(txt.count('stub: swipe refresh') == 1, f'only one swipe in flight: the page turn during the hang is not swiped ({txt.count("stub: swipe refresh")})')
    check('still running, rc=0): strike 1/3, swipes paused' in txt, 'the main loop strikes before the hung wait returns')
    check(any(x['flash'] for x in r), f'... with one full refresh within ~3 s of the swipe ({[(x["wfm"], x["full"], x["flash"]) for x in r]})')
    m = b.mark(); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt, 'paused: the next page turn is not swiped')
    time.sleep(6.0)
    _, txt = b.refreshes(0)
    check('the hung swipe finished' in txt and 'strike 2/3' not in txt, 'when the hung wait finally returns: no second strike')
    b.close()
    del os.environ['STUB_SWIPE_HANG']
    print('== KFB_SWIPE=2 (KT6): page-turn animation yes, desktop one-shots no (fix/input-display-1126)')
    b = Bridge(binary, ['--swipe', '2', '--mode', '0'])
    time.sleep(0.5); m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' not in txt, 'SWIPEOK 2: SWIPE one-shot ignored')
    b.send('ANIM 1 2 12 45'); time.sleep(0.3)
    m = b.mark(); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' in txt, 'SWIPEOK 2: the user\'s page-turn animation (ANIM 1) is swiped')
    b.send('SWIPEOK 1'); time.sleep(0.3)
    m = b.mark(); b.send('SWIPE 2 2'); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' in txt, 'SWIPEOK 1 again: one-shots back')
    b.close()

    print('== forced redraws are never swiped (fix/input-display-1126)')
    b = Bridge(binary, ['--mode', '0'])
    time.sleep(0.5); b.send('ANIM 1 2 12 45'); time.sleep(0.3)
    m = b.mark(); b.page(); time.sleep(0.8)
    _, txt = b.refreshes(m)
    check('stub: swipe refresh' in txt, 'ANIM 1: a page turn is swiped')
    m = b.mark(); b.send('SET 1.0 0 0 1 0 120 0 0'); time.sleep(0.8)
    r, txt = b.refreshes(m)
    check(r and 'stub: swipe refresh' not in txt, f'SET with invert on: the whole-screen redraw is not swiped ({[(x["w"], x["h"], x["wfm"]) for x in r]})')
    m = b.mark(); b.send('REDRAW'); time.sleep(0.8)
    r, txt = b.refreshes(m)
    check(r and 'stub: swipe refresh' not in txt, 'REDRAW is not swiped')
    b.close()
    print('== invert: no FULL 16-gray refresh of the black page except a real flash (fix/input-display-1126)')
    for extra, what in [(['--mode', '0', '--clean', '300', '--pace', '1'], 'KFB_SMOOTH=2 style (REAGL turns + GL16 clean-up)'),
                        (['--mode', '1'], 'best gray (REAGL turns)')]:
        b = Bridge(binary, ['--invert', '1'] + extra)
        time.sleep(0.5); m = b.mark()
        for _ in range(3): b.page(); time.sleep(0.7)
        b.page(small=True); time.sleep(1.0)
        r, txt = b.refreshes(m)
        fulls = [x for x in r if x['full']]
        check(r and not fulls, f'invert, {what}: page turns and clean-ups never FULL ({[(x["w"], x["h"], x["wfm"], x["full"]) for x in r]})')
        m = b.mark(); b.page(); b.send('P 0 F'); time.sleep(0.8)
        r, txt = b.refreshes(m)
        check(any(x['flash'] for x in r), f'invert, {what}: an explicit full refresh still flashes')
        b.close()
    # inverted touch scroll cleanup: must push non-flashing GL16 PARTIAL (full=0), never skip or flash
    b = Bridge(binary, ['--invert', '1', '--scroll-delay', '400'])
    time.sleep(0.5); m = b.mark(); scroll(b, 5, 0.06); time.sleep(1.0)
    r, txt = b.refreshes(m)
    check('scroll cleanup' in txt and r and r[-1]['wfm'] == WFM_GL16 and r[-1]['full'] == 0 and not any(x['full'] for x in r),
          f'invert scroll cleanup: pushes non-flashing GL16 PARTIAL ({[(x["wfm"], x["full"]) for x in r]})')
    b.close()
    b = Bridge(binary, ['--invert', '0', '--mode', '0', '--reagl-min', '30'])
    time.sleep(0.5); m = b.mark(); b.page(); time.sleep(0.8)
    r, _ = b.refreshes(m)
    check(r and r[0]['wfm'] == WFM_REAGL and r[0]['full'], f'not inverted: page turns stay REAGL FULL ({[(x["wfm"], x["full"]) for x in r]})')
    b.close()

    print('== Colorsoft 32bpp CFA color pipeline (standard / vivid / chroma diff / B&W toggle)')
    os.environ['STUB_COLOR'] = '1'
    b = Bridge(binary, ['--color', '1'])
    # Paint a colored red block (R=220,G=80,B=80 -> luma ~115) and verify 32bpp RGBA + GLRC16/GCC16 output
    with open(b.shm, 'r+b') as f:
        row_red = bytes([220, 80, 80, 255]) * W
        for y in range(200, 600):
            f.seek(y * W * 4); f.write(row_red)
    m = b.mark(); b.send('P 0 F'); time.sleep(0.6)
    r, txt = b.refreshes(m)
    check(len(r) == 1 and r[0]['flash'] == 1 and 'bpp=4' in txt,
          f'Colorsoft FULL sends 32bpp RGBA with GCC16 flash ({[(x["wfm"], x["full"], x["flash"]) for x in r]})')
    # Pure chroma change with identical luminance: R=220,G=80,B=80 (y=115) -> R=40,G=165,B=165 (y=115)
    with open(b.shm, 'r+b') as f:
        row_cyan = bytes([40, 165, 165, 255]) * W
        for y in range(200, 600):
            f.seek(y * W * 4); f.write(row_cyan)
    m = b.mark(); b.send('P 0 R'); time.sleep(0.6)
    r, txt = b.refreshes(m)
    check(len(r) == 1 and r[0]['h'] >= 400 and 'bpp=4 px0=40,165,165,255' in txt,
          f'Colorsoft pure-chroma diff (equal luma) detected and pushed as 32bpp RGBA ({r})')
    # Both colors below have Y8=127. No DU refresh is needed, but settling must still restore the new chroma.
    m = b.mark(); b.send('SCROLL 1')
    with open(b.shm, 'r+b') as f:
        f.seek(200 * W * 4); f.write(bytes([220, 88, 88, 255]) * W * 400)
    b.send('P 0 200 600'); time.sleep(0.25)
    check(not b.refreshes(m)[0], 'Colorsoft scroll skips equal-luma DU refresh')
    b.send('SCROLL 0'); time.sleep(0.9)
    r, txt = b.refreshes(m)
    check(len(r) == 1 and 'scroll cleanup' in txt and 'bpp=4 px0=220,88,88,255' in txt,
          'Colorsoft scroll restores equal-luma chroma at settle')
    # Vivid mode (COLOR 2) boosts saturation around luma
    m = b.mark(); b.send('COLOR 2'); time.sleep(0.6)
    r, txt = b.refreshes(m)
    check('color mode 1 -> 2' in txt and 'bpp=4' in txt and len(r) == 1 and r[0]['flash'] == 0,
          f'COLOR 2 vivid triggers non-flashing GLRC16 redraw ({r})')
    # Check vivid boosted RGB pixel on a fresh colored patch (R=200,G=100,B=100, y=129 -> dr=+71 -> R'=221,G'=91,B'=91)
    with open(b.shm, 'r+b') as f:
        row_p = bytes([200, 100, 100, 255]) * W
        for y in range(700, 900):
            f.seek(y * W * 4); f.write(row_p)
    m = b.mark(); b.send('P 0 R'); time.sleep(0.6)
    r, txt = b.refreshes(m)
    check('px0=221,91,91,255' in txt, f'COLOR 2 vivid boosts chroma +30% ({[l for l in txt.splitlines() if "px0=" in l]})')
    # Switch to B&W mode (COLOR 0) -> enables SKIP_CFA
    m = b.mark(); b.send('COLOR 0'); time.sleep(0.5)
    _, txt = b.refreshes(m)
    check('color mode 2 -> 0 (cfa_skip=1)' in txt, 'COLOR 0 switches Colorsoft to B&W SKIP_CFA mode')
    b.close()
    del os.environ['STUB_COLOR']

    print('== LAUNCH badge clear on dark app top & immediate restore on LAUNCH 0')
    BADGE_RE = re.compile(r'epd: badge (\d+)x(\d+)\+(\d+)\+(\d+) -> 0')
    def fill_solid(b, val, y0=0, y1=H):
        with open(b.shm, 'r+b') as f:
            row = bytes([val, val, val, 255]) * W
            for y in range(y0, y1):
                f.seek(y * W * 4); f.write(row)
    def covers_badge(refreshes, bx, by, bw, bh):
        return any(r['x'] <= bx and r['y'] <= by and r['x'] + r['w'] >= bx + bw and r['y'] + r['h'] >= by + bh for r in refreshes)

    b = Bridge(binary)
    # 1) White desktop -> LAUNCH -> blank frame held >600ms -> badge drawn -> dark app (black top ~255==0) arrives
    fill_solid(b, 255)
    b.send('P 0 F'); time.sleep(0.5)
    m = b.mark()
    b.send('LAUNCH 3000')
    fill_solid(b, 255)
    b.send('P 0'); time.sleep(0.85)
    _, txt = b.refreshes(m)
    bm = BADGE_RE.search(txt)
    check(bm is not None, f'LAUNCH >600ms draws loading badge ({txt.strip().splitlines()[-3:]})')
    if bm:
        bw, bh, bx, by = int(bm[1]), int(bm[2]), int(bm[3]), int(bm[4])
        # New frame: pure black (0) strictly inside the badge rect (collides with old ~255 == 0!),
        # surrounding top stays white (255, unchanged vs prev_y8), and content is below so !page_blank.
        with open(b.shm, 'r+b') as f:
            blk = bytes([0, 0, 0, 255]) * bw
            for y in range(by, by + bh):
                f.seek((y * W + bx) * 4); f.write(blk)
        b.fill(min(H, by + bh + 200), H)
        m = b.mark(); b.send('P 0'); time.sleep(0.6)
        r, txt = b.refreshes(m)
        check(covers_badge(r, bx, by, bw, bh),
              f'white->badge->black-in-badge-rect refreshes badge {bw}x{bh}+{bx}+{by} ({[(x["w"], x["h"], x["x"], x["y"]) for x in r]})')

    # 2) LAUNCH 0 cancels active loading badge -> bg_restore() restores badge rect immediately without new frame
    fill_solid(b, 255)
    b.send('P 0 F'); time.sleep(0.5)
    m = b.mark()
    b.send('LAUNCH 3000')
    fill_solid(b, 255)
    b.send('P 0'); time.sleep(0.85)
    _, txt = b.refreshes(m)
    bm = BADGE_RE.search(txt)
    check(bm is not None, 'second LAUNCH >600ms draws loading badge before LAUNCH 0')
    if bm:
        bw, bh, bx, by = int(bm[1]), int(bm[2]), int(bm[3]), int(bm[4])
        m = b.mark(); b.send('LAUNCH 0'); time.sleep(0.4)
        r, txt = b.refreshes(m)
        check(covers_badge(r, bx, by, bw, bh),
              f'LAUNCH 0 immediately restores badge rect {bw}x{bh}+{bx}+{by} ({[(x["w"], x["h"], x["x"], x["y"]) for x in r]})')
    b.close()

    print('== Y8 zerocopy: PACE + multi-strip merge gap rows & h<8 expansion (no stale cur_y8 / prev_y8 pollution)')
    os.environ['STUB_CHECK_ROW'] = '500'
    b = Bridge(binary, ['--y8', '1', '--lightf', '0', '--pace', '1', '--hold', '0'])
    y8path = os.path.join(b.d, 'fb.y8')
    def y8_write_rows(y0, y1, val):
        with open(y8path, 'r+b') as f:
            row = bytes([val]) * W
            for y in range(y0, y1):
                f.seek(y * W); f.write(row)
    def y8_write_stripes(y0, y1, step):
        with open(y8path, 'r+b') as f:
            for y in range(y0, y1):
                v = 0 if (y + step * 7) % 24 < 6 else 255
                f.seek(y * W); f.write(bytes([v]) * W)
    with open(y8path, 'wb') as f: f.write(b'\xff' * (W * H))
    # Baseline Y8 full frame (255 -> prev_y8 = 255, cur_y8 = 255)
    b.send('Y F'); time.sleep(0.5)
    # 1) Push full-screen Y8 frame (200) so panel is busy for ~205ms (triggers PACE on immediate follow-up)
    y8_write_rows(0, H, 200)
    b.send('Y'); time.sleep(0.03)
    # 2) While panel is busy, write dark band 30 in gap rows [400, 600) and send Y -> hits PACE (return 2)
    y8_write_rows(400, 600, 30)
    b.send('Y'); time.sleep(0.03)
    # 3) Restore gap rows [400, 600) back to 200 (matches prev_y8) and draw two far-apart strips [100,320) & [700,1200)
    #    whose area > reagl_min (30%) so epd merges them into one bounding box [100, 1200) covering gap [400, 600).
    m = b.mark()
    y8_write_rows(400, 600, 200)
    y8_write_stripes(100, 320, 1)
    y8_write_stripes(700, 1200, 2)
    b.send('Y'); time.sleep(0.7)
    b.send('VERIFY'); time.sleep(0.2)
    r, txt = b.refreshes(m)
    merged = [x for x in r if x['y'] <= 100 and x['y'] + x['h'] >= 1200]
    row500 = [l for l in txt.splitlines() if l.startswith('stub: row=500 ')]
    check(len(merged) >= 1, f'Y8 zerocopy multi-strip merge emitted bounding box covering [100,1200) ({r})')
    check(row500 and all('px=200' in l for l in row500),
          f'Y8 zerocopy merged gap row 500 uses latest fb.y8 (px=200), not stale PACE frame ({row500})')
    check('verify page=3: panel picture matches' in txt,
          f'Y8 zerocopy merged refresh leaves zero prev_y8 pollution ({[l for l in txt.splitlines() if "verify" in l]})')
    b.close()

    # 4) h < 8 row expansion under Y8 zerocopy after PACE
    os.environ['STUB_CHECK_ROW'] = '1505'
    b = Bridge(binary, ['--y8', '1', '--lightf', '0', '--pace', '1', '--hold', '0'])
    y8path = os.path.join(b.d, 'fb.y8')
    with open(y8path, 'wb') as f: f.write(b'\xc8' * (W * H))
    b.send('Y F'); time.sleep(0.5)
    # Trigger busy on [1496, 1520), then PACE a frame that puts stale 40 on row 1505
    y8_write_rows(1496, 1520, 210)
    b.send('Y'); time.sleep(0.03)
    y8_write_rows(1504, 1508, 40)
    b.send('Y'); time.sleep(0.03)
    # Restore [1504, 1508) to 210 and change only 2 rows [1500, 1502) -> h=2 < 8 expands to [1500, 1508)
    m = b.mark()
    y8_write_rows(1504, 1508, 210)
    y8_write_rows(1500, 1502, 50)
    b.send('Y'); time.sleep(0.7)
    b.send('VERIFY'); time.sleep(0.2)
    r, txt = b.refreshes(m)
    row1505 = [l for l in txt.splitlines() if l.startswith('stub: row=1505 ')]
    check(row1505 and all('px=210' in l for l in row1505),
          f'Y8 zerocopy h<8 expanded row 1505 uses latest fb.y8 (px=210), not stale PACE frame ({row1505})')
    check('verify page=3: panel picture matches' in txt,
          f'Y8 zerocopy h<8 expanded refresh leaves zero prev_y8 pollution ({[l for l in txt.splitlines() if "verify" in l]})')
    b.close()
    del os.environ['STUB_CHECK_ROW']

    print('== MTK hardware swipe / disjoint UI ripples / lazy single cover skip spurious QPASS')
    b = Bridge(binary, ['--mode', '1'])
    b.send('ANIM 1 2 12 45', 'QPASS 300'); time.sleep(0.4)
    # 1) Disjoint bottom button ripple in busyq right before full-screen swipe with picture at [224, 544)
    with open(b.shm, 'r+b') as f:
        for y in range(1360, 1432):
            f.seek(y * W * 4 + 800 * 4); f.write(bytes([0, 0, 0, 255]) * 128)
    b.send('P 0'); time.sleep(0.05)
    b.fill(0, 1300)
    with open(b.shm, 'r+b') as f:      # bookshelf-style cover grid in upper region only (disjoint from [1360, 1432))
        for y in range(224, 544):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([128, 128, 128, 255]) * 640)
    m = b.mark(); b.send('P 0'); time.sleep(0.05)
    # 2) In-flight lazy GL16 cover right behind active MTK swipe + another after settle both skip QPASS
    with open(b.shm, 'r+b') as f:
        for y in range(224, 544):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([96, 96, 96, 255]) * 224)
    b.send('P 0'); time.sleep(1.0)
    with open(b.shm, 'r+b') as f:
        for y in range(224, 544):
            f.seek(y * W * 4 + 280 * 4); f.write(bytes([104, 104, 104, 255]) * 224)
    b.send('P 0'); time.sleep(1.0)
    r, txt = b.refreshes(m)
    check('stub: swipe refresh' in txt and 'epd: quality pass' not in txt,
          f'MTK swipe + disjoint button + in-flight/lazy GL16 covers skip redundant QPASS ({[(x["wfm"], x["full"]) for x in r]})')
    # 3) One dirty (DU) cover + a disjoint clean GL16 cover elsewhere: QPASS covers only the dirty cover, not both
    b.send('ANIM 0 2 12 45', 'HOLD 0', 'SET 1.0 3 0 0 0 40'); time.sleep(0.3)
    with open(b.shm, 'r+b') as f:      # small DU picture at [32..256, 224..480)
        for y in range(224, 480):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([112, 112, 112, 255]) * 224)
    m = b.mark(); b.send('P 0'); time.sleep(0.15)
    b.send('SET 1.0 3 0 0 1 40')       # switch to GL16, send disjoint clean cover at [800..1024, 800..1056)
    with open(b.shm, 'r+b') as f:
        for y in range(800, 1056):
            f.seek(y * W * 4 + 800 * 4); f.write(bytes([96, 96, 96, 255]) * 224)
    b.send('P 0'); time.sleep(1.0)
    r, txt = b.refreshes(m)
    qp = [x for x in r if x['wfm'] == WFM_GL16 and x['full'] == 1]
    check('epd: quality pass' in txt and len(qp) == 1 and qp[0]['w'] < 400 and qp[0]['h'] < 400,
          f'disjoint clean GL16 cover does not bloat dirty DU QPASS box ({[(x["w"], x["h"], x["wfm"], x["full"]) for x in r]})')
    # 4) Genuine 2-step progressive update on the same cover still triggers localized QPASS
    time.sleep(2.1)
    with open(b.shm, 'r+b') as f:
        for y in range(224, 544):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([144, 144, 144, 255]) * 224)
    b.send('P 0'); time.sleep(0.25)
    with open(b.shm, 'r+b') as f:
        for y in range(224, 420):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([80, 80, 80, 255]) * 224)
    m = b.mark(); b.send('P 0'); time.sleep(1.0)
    r, txt = b.refreshes(m)
    qp = [x for x in r if x['wfm'] == WFM_GL16 and x['full'] == 1]
    check('epd: quality pass' in txt and len(qp) == 1 and qp[0]['w'] < 400,
          f'2-step progressive cover load triggers localized QPASS only ({[(x["w"], x["h"], x["wfm"], x["full"]) for x in r]})')
    # 5) IMG 0 disables QPASS completely (no secondary refresh on progressive cover load)
    b.send('IMG 0'); time.sleep(0.2)
    with open(b.shm, 'r+b') as f:
        for y in range(224, 544):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([160, 160, 160, 255]) * 224)
    b.send('P 0'); time.sleep(0.25)
    with open(b.shm, 'r+b') as f:
        for y in range(224, 420):
            f.seek(y * W * 4 + 32 * 4); f.write(bytes([64, 64, 64, 255]) * 224)
    m = b.mark(); b.send('P 0'); time.sleep(1.0)
    r, txt = b.refreshes(m)
    check('epd: quality pass' not in txt,
          f'IMG 0 suppresses secondary image QPASS ({[(x["w"], x["h"], x["wfm"], x["full"]) for x in r]})')
    b.close()

    print('== half-screen bottom sheet (WeRead comments/Thoughts) non-flashing GL16 PARTIAL')
    b = Bridge(binary, ['--mode', '0', '--flash', '10', '--clean', '0', '--qpass', '0'])
    b.page(); time.sleep(0.6)
    m = b.mark()
    for step in range(3):
        b.fill(H // 2, H)
        b.send('P 0')
        time.sleep(0.35)
    time.sleep(0.6)
    r, txt = b.refreshes(m)
    check(len(r) >= 2 and all(x['wfm'] == WFM_GL16 and x['full'] == 0 and x['flash'] == 0 for x in r),
          f'half-screen bottom sheet uses non-flashing GL16 PARTIAL (never REAGL FULL): {[(x["w"], x["h"], x["wfm"], x["full"], x["flash"]) for x in r]}')
    b.close()

    print('FAILED: %d' % fails if fails else 'all passed')
    sys.exit(1 if fails else 0)


main()
