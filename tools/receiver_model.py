#!/usr/bin/env python3
"""Line-by-line Python mirror of the Swift receiver algorithms (LevelClassifier,
SymbolClock, StreamDecoder) used to validate the algorithm design on a host
without a Swift compiler. SOFTWARE MODEL ONLY: synthetic inputs, never optical
measurements, never shipped in the app. Run: python3 -I tools/receiver_model.py
"""
import math, random, struct, binascii, sys

SYNC = [(0xD391C5A7 >> (31 - i)) & 1 == 1 for i in range(32)]
def alternating(n): return [i % 2 == 0 for i in range(n)]
ACQ = [False]*8 + [True]*8 + alternating(16) + SYNC
PRE = alternating(16) + SYNC

def prbs(seed, n):
    x = seed; out = []
    for _ in range(n):
        x ^= (x << 13) & 0xffffffff; x ^= x >> 17; x ^= (x << 5) & 0xffffffff; x &= 0xffffffff
        out.append(x & 255)
    return out
def crc(b): return binascii.crc_hqx(bytes(b), 0xffff)
def frame(tag, seq, total, payload):
    b = list(struct.pack('>BBHHHB', 1, 1, tag, seq, total, len(payload))) + list(payload)
    c = crc(b); return b + [c >> 8, c & 255]
def bits(bs): return [((x >> (7 - i)) & 1) == 1 for x in bs for i in range(8)]
def enc(bitlist, code):
    if code == 'NRZ': return list(bitlist)
    out = []
    for b in bitlist: out += [b, not b]
    return out
def dec(symbols, code):
    if code == 'NRZ': return list(symbols)
    out = []
    for i in range(0, len(symbols) - 1, 2):
        a, b = symbols[i], symbols[i+1]
        out.append(a if (a is not None and b is not None and a != b) else None)
    return out
def tobytes(bl):
    if len(bl) % 8: return None
    return [sum((1 << (7 - j)) for j in range(8) if bl[i+j]) for i in range(0, len(bl), 8)]
def tag_of(test_id): return crc(test_id.encode())

def fit_framed(rate, sec, n, code):
    f = 1 if code == 'NRZ' else 2
    budget = math.floor(rate*sec); per = 48 + 8*(11+n)*f
    return max(0, (budget-72)//per)
def fit_raw(rate, sec, pattern, code):
    budget = math.floor(rate*sec); avail = max(0, budget-72)
    if pattern in ('alternating', 'long_runs'): return avail, avail
    f = 1 if code == 'NRZ' else 2
    nbytes = avail // (8*f); return nbytes*8*f, nbytes*8

def plan(cfg):
    syms = list(ACQ); frames = []; raw = []; rawbits = []
    if cfg['pattern'] == 'framed':
        count = fit_framed(cfg['rate'], cfg['seconds'], cfg['payload'], cfg['code'])
        stream = prbs(cfg['seed'], count*cfg['payload'])
        for s in range(count):
            p = stream[s*cfg['payload']:(s+1)*cfg['payload']]
            fr = frame(tag_of(cfg['id']), s, count, p); frames.append(p)
            syms += PRE + enc(bits(fr), cfg['code'])
    else:
        nsym, nbits = fit_raw(cfg['rate'], cfg['seconds'], cfg['pattern'], cfg['code'])
        if cfg['pattern'] == 'alternating': raw = alternating(nsym)
        elif cfg['pattern'] == 'long_runs': raw = [((i // 16) % 2) == 0 for i in range(nsym)]
        else:
            rawbits = bits(prbs(cfg['seed'], nbits // 8)); raw = enc(rawbits, cfg['code'])
        syms += raw
    syms += [False]*8
    return dict(symbols=syms, frames=frames, raw=raw, rawbits=rawbits)

class Classifier:
    def __init__(self, window, min_contrast=0.04, hyst=0.15):
        self.window = max(0.5, window); self.minc = min_contrast; self.h = hyst
        self.t = []; self.v = []; self.head = 0; self.low = None; self.high = None; self.last = -1e18
    def classify(self, time, sig):
        self.t.append(time); self.v.append(sig)
        while self.head < len(self.t) and self.t[self.head] < time - self.window: self.head += 1
        if time - self.last >= 1/30 or self.low is None:
            act = sorted(self.v[self.head:])
            if len(act) >= 6:
                self.low = pct(act, .05); self.high = pct(act, .95)
            else: self.low = self.high = None
            self.last = time
        if self.low is None or len(self.v) - self.head < 6: return 'U'
        span = self.high - self.low
        if span < self.minc: return 'U'
        mid = self.low + span/2; tl = mid - self.h*span; th = mid + self.h*span
        return 'ON' if sig >= th else ('OFF' if sig <= tl else 'U')
def pct(s, p):
    if len(s) == 1: return s[0]
    pos = p*(len(s)-1); lo = int(math.floor(pos)); hi = min(lo+1, len(s)-1); fr = pos - lo
    return s[lo] + (s[hi]-s[lo])*fr

class Clock:
    def __init__(self, rate, drift=0.03):
        self.T0 = 1/rate; self.T = self.T0; self.drift = drift; self.locked = False
        self.origin = 0.0; self.oidx = 0; self.next = 0; self.pt = []; self.ps = []
        self.lkt = 0.0; self.lkv = None; self.lastb = None; self.empty = 0; self.since = 0
    def start(self, k): return self.origin + (k - self.oidx)*self.T
    def reset(self):
        self.locked = False; self.pt = []; self.ps = []; self.lastb = None; self.empty = 0; self.since = 0; self.T = self.T0
    def push(self, t, s):
        ev = []
        if s != 'U':
            v = s == 'ON'
            if self.lkv is not None and self.lkv != v and t > self.lkt:
                ev += self.trans(self.lkt, t)
            self.lkv = v; self.lkt = t
        if self.locked:
            self.pt.append(t); self.ps.append(s); ev += self.fin(t)
        return ev
    def trans(self, a, b):
        m = (a+b)/2; w = b - a
        if not self.locked:
            if w > self.T: return []
            self.locked = True; self.origin = m; self.oidx = 0; self.next = 0; self.lastb = (0, m)
            self.empty = 0; self.since = 0; self.pt = []; self.ps = []
            return [('locked', m)]
        j = self.oidx + round_half_away((m - self.origin)/self.T)
        pred = self.start(j); e = m - pred; g = 0.5*max(0, 1 - w/self.T)
        if w < 0.5*self.T:
            if self.lastb is None:
                self.lastb = (j, m)
            elif j - self.lastb[0] >= 16:
                meas = (m - self.lastb[1])/(j - self.lastb[0]); up = self.T + 0.25*(meas - self.T)
                self.T = min(max(up, self.T0*(1-self.drift)), self.T0*(1+self.drift))
                self.lastb = (j, m)
        self.origin = pred + g*e; self.oidx = j; self.since = 0
        return []
    def fin(self, t):
        ev = []
        while self.locked and t >= self.start(self.next+1) + 0.15*self.T:
            st = self.start(self.next); lo = st + .15*self.T; hi = st + .85*self.T
            on = off = 0
            for tt, ss in zip(self.pt, self.ps):
                if lo <= tt <= hi:
                    if ss == 'ON': on += 1
                    elif ss == 'OFF': off += 1
            v = None
            if on and not off: v = True
            elif off and not on: v = False
            elif on and off:
                if on >= 2*off: v = True
                elif off >= 2*on: v = False
            ev.append(('sym', v, st))
            self.empty = self.empty + 1 if on + off == 0 else 0
            self.since += 1; self.next += 1
            keep = self.start(self.next)
            idx = next((i for i, x in enumerate(self.pt) if x >= keep), None)
            if idx is None: self.pt = []; self.ps = []
            else: self.pt = self.pt[idx:]; self.ps = self.ps[idx:]
            if self.empty >= 4: ev.append(('lost', st)); self.reset()
            elif self.since >= 64: ev.append(('lost', st)); self.reset()
        return ev
def round_half_away(x): return int(math.floor(x + 0.5)) if x >= 0 else -int(math.floor(-x + 0.5))

class Decoder:
    def __init__(self, pattern, code, tag, npk, nraw):
        self.pattern = pattern; self.code = code; self.tag = tag; self.npk = npk; self.nraw = nraw
        self.phase = 'search'; self.acq = False; self.buf = []; self.base = 0; self.scan = 0
        self.cs = 0; self.se = 0; self.rawnext = 0; self.ev = []
    def end(self): return self.base + len(self.buf)
    def sym(self, i): return self.buf[i - self.base]
    def push(self, e):
        if e[0] == 'locked': return
        if e[0] == 'lost':
            if self.phase == 'frame': self.ev.append(('packet', 'incomplete', -1, None, None)); self.phase = 'search'
            elif self.phase == 'raw': self.phase = 'rawlost'
            self.ev.append(('lost',)); self.base = self.end(); self.buf = []; self.scan = self.base; return
        self.buf.append(e); self.process()
    def process(self):
        prog = True
        while prog:
            prog = False
            if self.phase == 'search':
                while self.scan + 32 <= self.end():
                    if all(self.sym(self.scan+k)[1] == SYNC[k] for k in range(32)):
                        self.cs = self.scan; self.se = self.scan + 32
                        if not self.acq: self.acq = True; self.ev.append(('acq', self.sym(self.se-1)[2]))
                        if self.pattern != 'framed':
                            if self.rawnext == 0: self.phase = 'raw'; self.rawnext = self.se
                        else: self.phase = 'frame'
                        prog = True; break
                    self.scan += 1
            elif self.phase == 'frame':
                prog = self.read()
            elif self.phase == 'raw':
                while self.rawnext < self.end():
                    i = self.rawnext - self.se
                    if i >= self.nraw: self.phase = 'rawdone'; break
                    s = self.sym(self.rawnext); self.ev.append(('raw', i, s[1])); self.rawnext += 1
                if self.phase == 'raw' and self.rawnext - self.se >= self.nraw: self.phase = 'rawdone'
    def reject(self):
        self.phase = 'search'; self.scan = self.cs + 1; self.ev.append(('reject',)); return True
    def read(self):
        f = 1 if self.code == 'NRZ' else 2; hs = 9*8*f
        if self.end() < self.se + hs: return False
        hb = dec([self.sym(i)[1] for i in range(self.se, self.se+hs)], self.code)
        if any(b is None for b in hb): return self.reject()
        h = tobytes(hb)
        v, ty, tag, seq, tot, n = struct.unpack('>BBHHHB', bytes(h))
        if v != 1 or ty != 1 or not 1 <= n <= 32 or not seq < tot: return self.reject()
        if tag != self.tag or tot != self.npk: return self.reject()
        fs = (11+n)*8*f
        if self.end() < self.se + fs: return False
        bl = dec([self.sym(i)[1] for i in range(self.se, self.se+fs)], self.code)
        pb = bl[72:72+8*n]
        if any(b is None for b in bl): st = 'erasure'; pay = None
        else:
            by = tobytes(bl)
            ok = crc(by[:-2]) == (by[-2] << 8 | by[-1])
            st = 'valid' if ok else 'crc'; pay = by[9:9+n]
        self.ev.append(('packet', st, seq, pay, pb)); self.phase = 'search'; self.scan = self.se + fs
        return True

def camera(symbols, rate, fps=60, exposure=1e-3, off=0.2, on=0.8, noise=0.01, jitter=5e-4, drop=0.0,
           drift=0.0, tx_start=1.5, after=2.0, blocked=False, seed=7):
    rng = random.Random(seed); T = (1/rate)*(1+drift)
    total = tx_start + len(symbols)*T + after; t = 0.0; out = []
    def frac(a, b):
        if blocked or b <= tx_start: return 0.0
        first = max(0, int(math.floor((a-tx_start)/T))); last = min(len(symbols)-1, int(math.floor((b-tx_start)/T)))
        cov = 0.0
        for i in range(first, last+1):
            if symbols[i]:
                s = tx_start + i*T; e = s + T; cov += max(0, min(b, e) - max(a, s))
        return cov / max(b-a, 1e-9)
    while t < total:
        pts = t + rng.uniform(-jitter, jitter)
        if rng.random() >= drop:
            l = off + (on-off)*frac(pts, pts+exposure) + noise*rng.gauss(0, 1)
            out.append((1000+pts, min(max(l, 0), 1)))
        t += 1/fps
    return out, exposure

def run(cfg, tx_cfg=None, **cam):
    txp = plan(tx_cfg or cfg); rxp = plan(cfg)
    frames, exp = camera(txp['symbols'], (tx_cfg or cfg)['rate'], **cam)
    cl = Classifier(max(2.0, 48/cfg['rate'])); ck = Clock(cfg['rate'])
    npk = len(rxp['frames']); nraw = len(rxp['raw'])
    d = Decoder(cfg['pattern'], cfg['code'], tag_of(cfg['id']), npk, nraw)
    for pts, l in frames:
        st = cl.classify(pts + exp/2, l)
        for e in ck.push(pts + exp/2, st): d.push(e)
    return d, rxp

def framed_summary(d, rxp):
    correct = set(); wrong = 0; crcf = 0; era = 0
    for e in d.ev:
        if e[0] == 'packet':
            if e[1] == 'valid':
                if e[3] == rxp['frames'][e[2]]: correct.add(e[2])
                else: wrong += 1
            elif e[1] == 'crc': crcf += 1
            elif e[1] == 'erasure': era += 1
    return len(correct), wrong, crcf, era

def raw_summary(d, rxp):
    obs = {e[1]: e[2] for e in d.ev if e[0] == 'raw'}
    subs = sum(1 for i, r in enumerate(rxp['raw']) if obs.get(i) is not None and obs[i] != r)
    dec_ = sum(1 for i in range(len(rxp['raw'])) if obs.get(i) is not None)
    return subs, dec_, len(rxp['raw'])

def main():
    ok = True
    def check(name, cond, detail):
        nonlocal ok
        print(('PASS ' if cond else 'FAIL ') + name + ' :: ' + detail); ok &= bool(cond)
    base = dict(id='SYN1', seed=5, rate=10, code='NRZ', pattern='framed', seconds=60, payload=8)
    d, p = run(base); c = framed_summary(d, p)
    check('clean framed NRZ 10/s @60fps', c[0] == len(p['frames']) > 0, f'correct {c[0]}/{len(p["frames"])}, wrong/crc/erasure {c[1:]}')
    m = dict(base, code='Manchester', rate=20)
    d, p = run(m, fps=120); c = framed_summary(d, p)
    check('clean framed Manchester 20/s @120fps', c[0] == len(p['frames']) > 0, f'correct {c[0]}/{len(p["frames"])}, {c[1:]}')
    tx = dict(base, seed=777)
    d, p = run(base, tx_cfg=tx); c = framed_summary(d, p)
    check('unknown payload decoded, mismatch flagged', c[0] == 0 and c[1] == len(p['frames']), f'correct {c[0]}, wrong {c[1]}')
    d, p = run(base, blocked=True); c = framed_summary(d, p)
    check('blocked path: no acquisition, no packets', (not d.acq) and c == (0, 0, 0, 0), f'acq {d.acq}, {c}')
    d, p = run(base, jitter=0.002, drop=0.03, drift=0.01, noise=0.03); c = framed_summary(d, p)
    check('jitter+drops+1% drift 10/s @60fps', c[0] >= len(p['frames']) - 1, f'correct {c[0]}/{len(p["frames"])}, {c[1:]}')
    lr = dict(id='LR', seed=1, rate=20, code='NRZ', pattern='long_runs', seconds=30, payload=8)
    d, p = run(lr, fps=120, drift=0.015); s = raw_summary(d, p)
    check('long runs 20/s, 1.5% drift @120fps', d.acq and s[1] > 0 and s[0]/s[1] < 0.01, f'subs {s[0]}/{s[1]} decided of {s[2]}')
    pr = dict(id='PR', seed=3, rate=10, code='Manchester', pattern='prbs', seconds=30, payload=8)
    d, p = run(pr, fps=60); s = raw_summary(d, p)
    check('PRBS Manchester raw 10/s @60fps', d.acq and s[0] == 0 and s[1] == s[2], f'subs {s[0]}, decided {s[1]}/{s[2]}')
    us = dict(id='US', seed=1, rate=100, code='NRZ', pattern='alternating', seconds=15, payload=8)
    d, p = run(us, fps=30); s = raw_summary(d, p)
    check('undersampled 100/s @30fps -> erasures, not invented', s[1] < 0.5*s[2], f'decided {s[1]}/{s[2]}')
    for rate, fps in ((40, 240), (60, 240), (100, 240), (40, 120), (20, 60)):
        cfg = dict(base, rate=rate, seconds=30, payload=16)
        d, p = run(cfg, fps=fps, jitter=0.0003); c = framed_summary(d, p)
        print(f'INFO framed NRZ {rate}/s @{fps}fps (synthetic): correct {c[0]}/{len(p["frames"])} other {c[1:]}')
    d, p = run(dict(base, rate=100, seconds=30, payload=16), fps=240, jitter=0.0003); c = framed_summary(d, p)
    check('framed NRZ 100/s @240fps (2.4 samples/symbol)', c[0] == len(p['frames']) > 0, f'correct {c[0]}/{len(p["frames"])}')
    d, p = run(dict(lr, rate=40), fps=240, drift=0.025, jitter=0.0005); s = raw_summary(d, p)
    check('long runs 40/s, 2.5% drift @240fps', d.acq and s[0]/max(s[1],1) < 0.01, f'subs {s[0]}/{s[1]} of {s[2]}')
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    main()
