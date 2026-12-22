"""Tạo nhạc nền miễn bản quyền cho mục Video (tự tổng hợp, không dùng mẫu của ai).

Mỗi bài có tempo cố định và phách đầu ở 0 s, nên app biết chính xác vị trí từng phách để khớp nhịp.
Chạy:  python tool/make_music.py   (cần numpy, scipy và ffmpeg trong PATH)
Kết quả: assets/music/<id>.m4a
"""
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np
from scipy import signal

SR = 44100
OUT = os.path.join(os.path.dirname(__file__), '..', 'assets', 'music')
rng = np.random.default_rng(7)


def hz(n):
    return 440.0 * 2 ** ((n - 69) / 12)


def env_exp(n, decay, attack=0.002):
    t = np.arange(n) / SR
    a = np.minimum(1, t / max(attack, 1e-4))
    return a * np.exp(-t / decay)


def lp(x, f, order=2):
    b, a = signal.butter(order, min(f, SR / 2 - 100) / (SR / 2))
    return signal.lfilter(b, a, x)


def hp(x, f, order=2):
    b, a = signal.butter(order, f / (SR / 2), 'high')
    return signal.lfilter(b, a, x)


def bp(x, lo, hi, order=2):
    b, a = signal.butter(order, [lo / (SR / 2), hi / (SR / 2)], 'band')
    return signal.lfilter(b, a, x)


# ---------- nhạc cụ ----------

def kick(punch=1.0, dur=0.45):
    n = int(SR * dur)
    t = np.arange(n) / SR
    f = 42 + 110 * np.exp(-t / 0.035) * punch
    ph = 2 * np.pi * np.cumsum(f) / SR
    x = np.sin(ph) * env_exp(n, 0.22)
    click = lp(rng.standard_normal(n), 3000) * env_exp(n, 0.004) * 0.4
    return np.tanh((x + click) * 1.6) * 0.9


def snare(dur=0.3, tone=185):
    n = int(SR * dur)
    t = np.arange(n) / SR
    noise = bp(rng.standard_normal(n), 1200, 7000) * env_exp(n, 0.09)
    body = np.sin(2 * np.pi * tone * t) * env_exp(n, 0.06)
    return (noise * 0.8 + body * 0.6) * 0.8


def clap(dur=0.35):
    n = int(SR * dur)
    x = np.zeros(n)
    for k, d in enumerate([0, 0.011, 0.022, 0.033]):
        s = int(d * SR)
        m = n - s
        x[s:] += bp(rng.standard_normal(m), 900, 4200) * env_exp(m, 0.012 if k < 3 else 0.11)
    return x * 0.7


def hat(open_=False):
    n = int(SR * (0.35 if open_ else 0.06))
    x = hp(rng.standard_normal(n), 7500, 4) * env_exp(n, 0.12 if open_ else 0.018)
    return x * 0.35


def shaker():
    n = int(SR * 0.12)
    t = np.arange(n) / SR
    e = np.minimum(1, t / 0.02) * np.exp(-t / 0.035)
    return bp(rng.standard_normal(n), 4500, 11000) * e * 0.3


def ep(note, dur, vel=0.6):
    """Đàn điện (FM) kiểu Rhodes."""
    n = int(SR * (dur + 1.2))
    t = np.arange(n) / SR
    f = hz(note)
    idx = 1.8 * np.exp(-t / 0.35) + 0.25
    mod = np.sin(2 * np.pi * f * t) * idx
    x = np.sin(2 * np.pi * f * t + mod) + 0.15 * np.sin(2 * np.pi * 2 * f * t) * np.exp(-t / 0.2)
    rel = np.ones(n)
    r0 = int(SR * dur)
    rel[r0:] = np.exp(-np.arange(n - r0) / SR / 0.25)
    trem = 1 + 0.08 * np.sin(2 * np.pi * 4.5 * t)
    return x * env_exp(n, 1.6, 0.004) * rel * trem * vel * 0.35


def pluck(note, dur=1.6, bright=0.5, vel=0.7):
    """Dây gảy Karplus-Strong (ghi-ta mộc)."""
    f = hz(note)
    N = max(2, int(round(SR / f)))
    total = int(SR * dur)
    buf = lp(rng.uniform(-1, 1, N), 1500 + 6000 * bright, 1)
    out = np.zeros(total)
    out[:N] = buf
    decay = 0.996
    pos = N
    while pos < total:
        m = min(N, total - pos)
        prev = out[pos - N:pos - N + m + 1]
        if len(prev) < m + 1:
            prev = np.append(prev, prev[-1])
        out[pos:pos + m] = decay * 0.5 * (prev[:m] + prev[1:m + 1])
        pos += m
    out = hp(out, 70)
    return out * vel * 0.6


def bass(note, dur, vel=0.8, tone=600):
    n = int(SR * (dur + 0.08))
    t = np.arange(n) / SR
    f = hz(note)
    x = np.sin(2 * np.pi * f * t) + 0.35 * signal.sawtooth(2 * np.pi * f * t)
    x = lp(x, tone)
    e = np.minimum(1, t / 0.005)
    r0 = int(SR * dur)
    e[r0:] *= np.exp(-np.arange(n - r0) / SR / 0.03)
    return x * e * vel * 0.5


def saw_voices(f, t, voices=3, spread=0.012):
    x = np.zeros_like(t)
    for k in range(voices):
        d = 1 + spread * (k - (voices - 1) / 2) / max(1, (voices - 1) / 2)
        x += signal.sawtooth(2 * np.pi * f * d * t + rng.uniform(0, 6.28))
    return x / voices


def pad(notes, dur, cutoff=1400, vel=0.5):
    n = int(SR * (dur + 0.8))
    t = np.arange(n) / SR
    x = sum(saw_voices(hz(m), t) for m in notes) / len(notes)
    x = lp(x, cutoff, 2)
    e = np.minimum(1, t / 0.6)
    r0 = int(SR * dur)
    e[r0:] *= np.exp(-np.arange(n - r0) / SR / 0.3)
    return x * e * vel * 0.5


def stab(notes, dur=0.25, cutoff=3500, vel=0.6):
    n = int(SR * (dur + 0.3))
    t = np.arange(n) / SR
    x = sum(saw_voices(hz(m), t, 5, 0.018) for m in notes) / len(notes)
    x = lp(x, cutoff * (0.4 + 0.6 * np.exp(-0)), 2)
    return x * env_exp(n, dur * 0.8, 0.003) * vel * 0.5


def piano(note, dur, vel=0.6):
    n = int(SR * (dur + 1.5))
    t = np.arange(n) / SR
    f = hz(note)
    x = np.zeros(n)
    for k, a in enumerate([1, .55, .3, .18, .1, .06], start=1):
        fk = f * k * np.sqrt(1 + 0.0004 * k * k)
        x += a * np.sin(2 * np.pi * fk * t) * np.exp(-t / (2.2 / k ** 0.7))
    hammer = lp(rng.standard_normal(n), 2500) * env_exp(n, 0.008) * 0.15
    r0 = int(SR * dur)
    rel = np.ones(n)
    rel[r0:] = np.exp(-np.arange(n - r0) / SR / 0.35)
    return (x * 0.3 + hammer) * env_exp(n, 3.0, 0.002) * rel * vel


def marimba(note, vel=0.6):
    n = int(SR * 0.9)
    t = np.arange(n) / SR
    f = hz(note)
    x = np.sin(2 * np.pi * f * t) * np.exp(-t / 0.35) + 0.25 * np.sin(2 * np.pi * f * 3.93 * t) * np.exp(-t / 0.06)
    return x * env_exp(n, 0.5, 0.001) * vel * 0.45


# ---------- trộn ----------

class Track:
    def __init__(self, bpm, bars):
        self.bpm = bpm
        self.beat = 60 / bpm
        self.n = int(SR * self.beat * 4 * bars) + SR * 2
        self.bus = {}

    def add(self, bus, x, beat, gain=1.0, pan=0.0):
        s = int(round(beat * self.beat * SR))
        if s >= self.n:
            return
        b = self.bus.setdefault(bus, np.zeros((2, self.n)))
        m = min(len(x), self.n - s)
        l = np.cos((pan + 1) * np.pi / 4)
        r = np.sin((pan + 1) * np.pi / 4)
        b[0, s:s + m] += x[:m] * gain * l * 1.414
        b[1, s:s + m] += x[:m] * gain * r * 1.414


def reverb(x, secs=1.6, wet=0.25, tone=5000):
    n = int(SR * secs)
    t = np.arange(n) / SR
    out = np.zeros_like(x)
    for c in range(2):
        ir = lp(rng.standard_normal(n), tone) * np.exp(-t / (secs / 5))
        ir[: int(0.012 * SR)] = 0
        ir /= np.sqrt(np.sum(ir ** 2))
        out[c] = signal.fftconvolve(x[c], ir)[: x.shape[1]]
    return x + out * wet


def duck(x, beats, tr, depth=0.6, rel=0.18):
    """Nén theo trống: hạ âm lượng ngay sau mỗi phách (kiểu EDM)."""
    g = np.ones(x.shape[1])
    for b in beats:
        s = int(b * tr.beat * SR)
        m = min(int(rel * 2.5 * SR), len(g) - s)
        if m <= 0:
            continue
        tt = np.arange(m) / SR
        g[s:s + m] = np.minimum(g[s:s + m], 1 - depth * np.exp(-tt / rel))
    return x * g


def master(tr, mix, fade_in=0.05, fade_out=2.5, crackle=0.0):
    x = sum(mix)
    if crackle:
        n = x.shape[1]
        pops = (rng.random(n) < 0.0004) * rng.standard_normal(n) * 0.6
        hiss = lp(rng.standard_normal(n), 3000) * 0.015
        x = x + crackle * (lp(pops, 4000) + hiss)
    x = np.stack([hp(x[0], 30), hp(x[1], 30)])
    # Cắt đúng độ dài (số ô nhịp) + đuôi ngân 1.5 s, rồi làm nhỏ dần.
    end = int((tr.n - SR * 2) + SR * 1.5)
    x = x[:, :end]
    n = x.shape[1]
    e = np.ones(n)
    fi = int(fade_in * SR)
    e[:fi] = np.linspace(0, 1, fi)
    fo = int(fade_out * SR)
    e[-fo:] = np.linspace(1, 0, fo) ** 1.5
    x = x * e
    rms = np.sqrt(np.mean(x ** 2))
    x = x * (0.16 / max(rms, 1e-6))
    x = np.tanh(x * 1.1) / np.tanh(1.1)
    x = x / max(1e-6, np.max(np.abs(x))) * 0.93
    return x


def write(name, x):
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as d:
        wav = os.path.join(d, 'a.wav')
        with wave.open(wav, 'wb') as w:
            w.setnchannels(2)
            w.setsampwidth(2)
            w.setframerate(SR)
            w.writeframes((np.clip(x.T, -1, 1) * 32767).astype('<i2').tobytes())
        dst = os.path.join(OUT, name + '.m4a')
        subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-i', wav, '-c:a', 'aac', '-b:a', '160k', dst], check=True)
    print(name, f'{x.shape[1] / SR:.1f}s', os.path.getsize(dst) // 1024, 'KB')


# ---------- các bài ----------

def chord(root, kind):
    iv = {'maj7': [0, 4, 7, 11], 'm7': [0, 3, 7, 10], 'maj': [0, 4, 7], 'min': [0, 3, 7], '7': [0, 4, 7, 10], 'add9': [0, 4, 7, 14], 'sus2': [0, 2, 7]}[kind]
    return [root + i for i in iv]


def lofi():
    """Lofi sáng: 84 BPM, Rhodes, trống bụi, tiếng đĩa than."""
    bars = 16
    tr = Track(84, bars)
    prog = [(53, 'maj7'), (52, 'm7'), (50, 'm7'), (55, '7')]  # Fmaj7 Em7 Dm7 G7
    sw = 0.06
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k)
        b0 = bar * 4
        for i, m in enumerate(c):
            tr.add('keys', ep(m + 12, 3.6, 0.5 + 0.05 * i), b0 + 0.02 * i)
        if bar % 2 == 1:
            tr.add('keys', ep(c[-1] + 24, 0.5, 0.35), b0 + 2.5 + sw)
        tr.add('bass', bass(r - 12, 1.4, 0.9, 400), b0)
        tr.add('bass', bass(r - 12 + 7, 0.4, 0.7, 400), b0 + 2.5 + sw)
        if bar >= 1:
            tr.add('drums', kick(0.8), b0)
            tr.add('drums', kick(0.6), b0 + 2.5 + sw, 0.8)
            tr.add('drums', snare(0.35, 200), b0 + 1, 0.8)
            tr.add('drums', snare(0.35, 200), b0 + 3, 0.8)
            for e in range(8):
                tr.add('drums', hat(), b0 + e * 0.5 + (sw if e % 2 else 0), 0.55 if e % 2 else 0.8, 0.25)
    keys = reverb(lp(tr.bus['keys'], 3500) if False else tr.bus['keys'], 1.8, 0.3)
    drums = np.stack([lp(tr.bus['drums'][0], 6000), lp(tr.bus['drums'][1], 6000)])
    return tr, master(tr, [keys * 0.9, tr.bus['bass'] * 0.9, drums * 0.9], crackle=1.0)


def acoustic():
    """Acoustic: 100 BPM, ghi-ta gảy, lắc, trống nhẹ."""
    bars = 20
    tr = Track(100, bars)
    prog = [(55, 'maj'), (50, 'maj'), (52, 'min'), (48, 'add9')]  # G D Em Cadd9
    pattern = [(0, 1), (1, -1), (1.5, 1), (2.5, -1), (3, 1), (3.5, -1)]
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k) + [r + 12]
        b0 = bar * 4
        for pos, d in pattern:
            notes = c if d > 0 else list(reversed(c))
            for i, m in enumerate(notes):
                tr.add('gtr', pluck(m, 1.4, 0.45 if d > 0 else 0.3, 0.55 if pos in (0, 2.5) else 0.4), b0 + pos + i * 0.012, 1.0, -0.25 + 0.1 * i)
        tr.add('bass', bass(r - 24 + (12 if r < 50 else 0), 1.8, 0.7, 350), b0)
        tr.add('bass', bass(r - 24 + (12 if r < 50 else 0) + 7, 1.6, 0.6, 350), b0 + 2)
        if bar >= 2:
            tr.add('drums', kick(0.7), b0, 0.8)
            tr.add('drums', kick(0.7), b0 + 2.5, 0.6)
            tr.add('drums', clap(), b0 + 1, 0.45)
            tr.add('drums', clap(), b0 + 3, 0.45)
            for e in range(8):
                tr.add('drums', shaker(), b0 + e * 0.5, 0.7 if e % 2 else 0.45, 0.4)
    gtr = reverb(tr.bus['gtr'], 1.4, 0.22)
    mix = [gtr, tr.bus['bass'] * 0.8]
    if 'drums' in tr.bus:
        mix.append(reverb(tr.bus['drums'], 0.8, 0.1) * 0.8)
    return tr, master(tr, mix)


def pop():
    """Pop vui: 118 BPM, I–V–vi–IV, arp, vỗ tay."""
    bars = 24
    tr = Track(118, bars)
    prog = [(60, 'maj'), (55, 'maj'), (57, 'min'), (53, 'maj')]  # C G Am F
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k)
        b0 = bar * 4
        tr.add('pad', pad([m for m in c], 3.9, 1800, 0.4), b0)
        arp = [c[0] + 12, c[1] + 12, c[2] + 12, c[1] + 24]
        for s in range(8):
            tr.add('arp', marimba(arp[s % 4], 0.55), b0 + s * 0.5, 1.0, -0.3 if s % 2 else 0.3)
        for s in range(4):
            tr.add('bass', bass(r - 24 + (12 if r < 57 else 0), 0.42, 0.85, 700), b0 + s + 0.0)
            tr.add('bass', bass(r - 24 + (12 if r < 57 else 0) + 12, 0.2, 0.5, 700), b0 + s + 0.5)
        if bar >= 4 or bar % 2 == 1:
            for s in range(4):
                tr.add('drums', kick(1.0), b0 + s)
            tr.add('drums', clap(), b0 + 1, 0.8)
            tr.add('drums', clap(), b0 + 3, 0.8)
            for e in range(8):
                tr.add('drums', hat(e % 2 == 1 and e % 4 == 3), b0 + e * 0.5, 0.6, 0.3)
    beats = [b for b in range(bars * 4)]
    pad_ = duck(reverb(tr.bus['pad'], 2.0, 0.3), beats, tr, 0.45)
    bass_ = duck(tr.bus['bass'], beats, tr, 0.5)
    return tr, master(tr, [pad_ * 0.8, reverb(tr.bus['arp'], 1.2, 0.2) * 0.8, bass_ * 0.9, tr.bus['drums'] * 0.85])


def edm():
    """Nhịp mạnh: 128 BPM, kick 4/4, bass nhảy phách lẻ, stab supersaw."""
    bars = 24
    tr = Track(128, bars)
    prog = [(57, 'min'), (53, 'maj'), (60, 'maj'), (55, 'maj')]  # Am F C G
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k)
        b0 = bar * 4
        drop = bar >= 8
        for s in range(4):
            if bar >= 2:
                tr.add('drums', kick(1.2), b0 + s, 1.0)
            tr.add('bass', bass(r - 24, 0.32, 0.9, 900 if drop else 500), b0 + s + 0.5)
            tr.add('drums', hat(True), b0 + s + 0.5, 0.5, 0.2)
        if bar >= 4:
            tr.add('drums', clap(), b0 + 1, 0.9)
            tr.add('drums', clap(), b0 + 3, 0.9)
        if drop:
            for pos in [0, 0.75, 1.5, 2.5, 3.25]:
                tr.add('stab', stab([m + 12 for m in c], 0.22, 4000, 0.6), b0 + pos)
        else:
            tr.add('stab', pad([m + 12 for m in c], 3.8, 900 + 300 * bar, 0.5), b0)
        for e in range(16):
            if drop or bar >= 4:
                tr.add('drums', hat(), b0 + e * 0.25, 0.35 if e % 2 else 0.5, -0.2)
    beats = [b for b in range(8, bars * 4)]
    stab_ = duck(reverb(tr.bus['stab'], 1.5, 0.25), beats, tr, 0.6)
    bass_ = duck(tr.bus['bass'], beats, tr, 0.3)
    return tr, master(tr, [stab_ * 0.75, bass_ * 0.95, tr.bus['drums'] * 0.9])


def piano_soft():
    """Piano nhẹ: 72 BPM, rải hợp âm, pad nền, không trống."""
    bars = 14
    tr = Track(72, bars)
    prog = [(48, 'add9'), (55, 'maj'), (57, 'm7'), (53, 'maj7')]  # Cadd9 G Am7 Fmaj7
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k)
        b0 = bar * 4
        tr.add('pad', pad([m + 12 for m in c[:3]], 4.0, 900, 0.35), b0)
        tr.add('pno', piano(r - 12, 3.8, 0.55), b0)
        seq = [c[0] + 12, c[1] + 12, c[2] + 12, c[-1] + 12, c[2] + 12, c[1] + 12, c[2] + 24, c[1] + 12]
        for s, m in enumerate(seq):
            tr.add('pno', piano(m, 0.9, 0.38 if s % 2 else 0.45), b0 + s * 0.5, 1.0, -0.2 + 0.05 * s)
        if bar >= 4 and bar % 2 == 0:
            tr.add('pno', piano(c[1] + 24, 1.8, 0.3), b0 + 3)
    return tr, master(tr, [reverb(tr.bus['pno'], 2.2, 0.35), reverb(tr.bus['pad'], 2.5, 0.4) * 0.7])


def summer():
    """Chill hè: 96 BPM, marimba nhiệt đới, vỗ tay, bass ấm."""
    bars = 18
    tr = Track(96, bars)
    prog = [(50, 'm7'), (55, '7'), (48, 'maj7'), (57, 'm7')]  # Dm7 G7 Cmaj7 Am7
    rhythm = [0, 0.75, 1.5, 2.25, 3.0, 3.5]
    for bar in range(bars):
        r, k = prog[bar % 4]
        c = chord(r, k)
        b0 = bar * 4
        for j, pos in enumerate(rhythm):
            m = c[(j * 2) % len(c)] + 12
            tr.add('mar', marimba(m, 0.6), b0 + pos, 1.0, -0.35 if j % 2 else 0.35)
            if j % 3 == 0:
                tr.add('mar', marimba(m + 12, 0.35), b0 + pos + 0.25, 1.0, 0.1)
        tr.add('pad', pad(c, 3.9, 1200, 0.25), b0)
        tr.add('bass', bass(r - 24 if r > 52 else r - 12, 0.7, 0.85, 500), b0)
        tr.add('bass', bass((r - 24 if r > 52 else r - 12) + 7, 0.4, 0.7, 500), b0 + 1.5)
        tr.add('bass', bass(r - 24 if r > 52 else r - 12, 0.4, 0.75, 500), b0 + 2.5)
        if bar >= 2:
            tr.add('drums', kick(0.9), b0, 0.9)
            tr.add('drums', kick(0.9), b0 + 1.5, 0.7)
            tr.add('drums', kick(0.9), b0 + 2.5, 0.8)
            tr.add('drums', clap(), b0 + 1, 0.6)
            tr.add('drums', clap(), b0 + 3, 0.6)
            for e in range(8):
                tr.add('drums', shaker(), b0 + e * 0.5, 0.6, 0.35)
    return tr, master(tr, [reverb(tr.bus['mar'], 1.3, 0.25), tr.bus['pad'] * 0.6, tr.bus['bass'] * 0.85, tr.bus['drums'] * 0.85])


TRACKS = {'lofi': lofi, 'acoustic': acoustic, 'pop': pop, 'edm': edm, 'piano': piano_soft, 'summer': summer}

if __name__ == '__main__':
    only = sys.argv[1:] or list(TRACKS)
    for k in only:
        tr, x = TRACKS[k]()
        write(k, x)
        print('  bpm', tr.bpm)
