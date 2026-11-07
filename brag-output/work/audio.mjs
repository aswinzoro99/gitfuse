// Music + sound effects for the GitFuse video, written as one piece: 120 BPM, D (hook in D minor colour, groove in
// D major), every hit on the beat grid counted from frame 0. Output: 48 kHz stereo 16-bit WAV.
import { writeFileSync } from 'node:fs';

const SR = 48000, DUR = 22.0, N = Math.round(SR * DUR);
const out = process.argv[2] ?? 'music.wav';

let seed = 20261106;
const rnd = () => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296) * 2 - 1;
const mtof = m => 440 * Math.pow(2, (m - 69) / 12);
const S = t => Math.round(t * SR);
const bus = () => [new Float32Array(N), new Float32Array(N)];
const drums = bus(), music = bus(), sfx = bus(), send = bus();
const kicks = [];

class Biquad {
  constructor(type, f, q = 0.707) { this.type = type; this.x1 = this.x2 = this.y1 = this.y2 = 0; this.set(f, q); }
  set(f, q = this.q) {
    this.q = q;
    const w = 2 * Math.PI * Math.min(Math.max(f, 10), SR * 0.45) / SR, c = Math.cos(w), s = Math.sin(w), a = s / (2 * q);
    let b0, b1, b2;
    if (this.type === 'lp') { b0 = (1 - c) / 2; b1 = 1 - c; b2 = (1 - c) / 2; }
    else if (this.type === 'hp') { b0 = (1 + c) / 2; b1 = -(1 + c); b2 = (1 + c) / 2; }
    else { b0 = a; b1 = 0; b2 = -a; }
    const a0 = 1 + a;
    this.b0 = b0 / a0; this.b1 = b1 / a0; this.b2 = b2 / a0; this.a1 = -2 * c / a0; this.a2 = (1 - a) / a0;
  }
  p(x) {
    const y = this.b0 * x + this.b1 * this.x1 + this.b2 * this.x2 - this.a1 * this.y1 - this.a2 * this.y2;
    this.x2 = this.x1; this.x1 = x; this.y2 = this.y1; this.y1 = y; return y;
  }
}

function put(b, i, v, pan = 0, snd = 0) {
  if (i < 0 || i >= N) return;
  const l = Math.cos((pan + 1) * Math.PI / 4) * Math.SQRT2, r = Math.sin((pan + 1) * Math.PI / 4) * Math.SQRT2;
  b[0][i] += v * l; b[1][i] += v * r;
  if (snd) { send[0][i] += v * l * snd; send[1][i] += v * r * snd; }
}
const blep = (t, dt) => t < dt ? (t /= dt, t + t - t * t - 1) : t > 1 - dt ? (t = (t - 1) / dt, t * t + t + t + 1) : 0;

// ------------------------------------------------------------------ drums
function kick(t, vol = 1) {
  kicks.push(t);
  const i0 = S(t), len = S(0.5); let ph = 0;
  for (let k = 0; k < len; k++) {
    const tt = k / SR, f = 46 + 125 * Math.exp(-tt / 0.03);
    ph += 2 * Math.PI * f / SR;
    const env = Math.exp(-tt / 0.24) * Math.min(1, tt / 0.0015);
    let v = Math.tanh(Math.sin(ph) * env * 1.5) / Math.tanh(1.5);
    if (k < S(0.003)) v += rnd() * 0.18 * (1 - k / S(0.003));
    put(drums, i0 + k, v * vol);
  }
}
function clap(t, vol = 1, tone = 1400) {
  const bp = new Biquad('bp', tone, 0.9), hp = new Biquad('hp', 500), i0 = S(t), len = S(0.35);
  for (let k = 0; k < len; k++) {
    const tt = k / SR; let env = 0;
    for (const o of [0, 0.01, 0.021]) if (tt >= o) env = Math.max(env, Math.exp(-(tt - o) / 0.008));
    if (tt >= 0.021) env = Math.max(env, 0.5 * Math.exp(-(tt - 0.021) / 0.1));
    put(drums, i0 + k, bp.p(hp.p(rnd())) * env * vol * 2.4, 0.06, 0.35);
  }
}
function hat(t, vol = 1, decay = 0.03, pan = 0) {
  const hp = new Biquad('hp', 7800, 0.8), i0 = S(t), len = S(decay * 6);
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    put(drums, i0 + k, hp.p(rnd()) * Math.exp(-tt / decay) * Math.min(1, tt / 0.001) * vol, pan, 0.08);
  }
}
function crash(t, vol = 1) {
  const fl = new Biquad('hp', 4200, 0.6), fr = new Biquad('hp', 4200, 0.6), i0 = S(t), len = S(2.6);
  for (let k = 0; k < len; k++) {
    const tt = k / SR, env = Math.exp(-tt / 0.9) * Math.min(1, tt / 0.004) * vol;
    const i = i0 + k; if (i >= N) break;
    drums[0][i] += fl.p(rnd()) * env; drums[1][i] += fr.p(rnd()) * env;
    send[0][i] += fl.y1 * env * 0.2; send[1][i] += fr.y1 * env * 0.2;
  }
}
function subBoom(t, vol = 1) {
  const i0 = S(t), len = S(1.6); let ph = 0;
  for (let k = 0; k < len; k++) {
    const tt = k / SR; ph += 2 * Math.PI * (32 + 40 * Math.exp(-tt / 0.25)) / SR;
    put(drums, i0 + k, Math.sin(ph) * Math.exp(-tt / 0.55) * Math.min(1, tt / 0.003) * vol);
  }
}

// ------------------------------------------------------------------ tonal
function bass(t, m, dur, vol = 1) {
  const f = mtof(m), dt = f / SR, lp = new Biquad('lp', 400, 1.2), i0 = S(t), len = S(dur + 0.06); let ph = 0;
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    if (k % 16 === 0) lp.set(240 + 1100 * Math.exp(-tt / 0.06), 1.2);
    ph += dt; if (ph >= 1) ph -= 1;
    const saw = 2 * ph - 1 - blep(ph, dt);
    const env = Math.min(1, tt / 0.003) * (tt < dur ? 1 : Math.exp(-(tt - dur) / 0.012)) * (0.75 + 0.25 * Math.exp(-tt / 0.08));
    put(music, i0 + k, (lp.p(saw) * 0.55 + Math.sin(2 * Math.PI * ph) * 0.65) * env * vol);
  }
}
function pad(t, notes, dur, vol = 1, opt = {}) {
  const { attack = 0.08, release = 0.35, cut0 = 1600, cut1 = cut0, q = 0.8, snd = 0.45 } = opt;
  notes.forEach((m, ni) => {
    [-0.07, 0, 0.07].forEach((det, vi) => {
      const f = mtof(m + det), dt = f / SR, lp = new Biquad('lp', cut0, q), i0 = S(t), len = S(dur + release * 4);
      const pan = (vi - 1) * 0.45 + (ni % 2 ? 0.08 : -0.08);
      let ph = (ni * 0.37 + vi * 0.21) % 1;
      for (let k = 0; k < len; k++) {
        const tt = k / SR;
        if (k % 32 === 0) lp.set(cut0 + (cut1 - cut0) * Math.min(1, tt / dur), q);
        ph += dt; if (ph >= 1) ph -= 1;
        const saw = 2 * ph - 1 - blep(ph, dt);
        const env = Math.min(1, tt / attack) * (tt < dur ? 1 : Math.exp(-(tt - dur) / release));
        put(music, i0 + k, lp.p(saw) * env * vol * 0.03, pan, snd);
      }
    });
  });
}
// soft FM pluck / bell
function pluck(b, t, m, vol = 1, pan = 0, snd = 0.3, decay = 0.3, index = 1.6) {
  const f = mtof(m), i0 = S(t), len = S(Math.min(decay * 6, 3));
  for (let k = 0; k < len; k++) {
    const tt = k / SR, env = Math.min(1, tt / 0.002) * Math.exp(-tt / decay);
    const mod = Math.sin(2 * Math.PI * f * 2 * tt) * index * Math.exp(-tt / 0.06);
    const v = Math.sin(2 * Math.PI * f * tt + mod) * env + 0.18 * Math.sin(2 * Math.PI * f * 3 * tt) * Math.exp(-tt / 0.03);
    put(b, i0 + k, v * vol, pan, snd);
  }
}
function stab(t, notes, vol = 1) {
  notes.forEach((m, ni) => {
    const f = mtof(m), dt = f / SR, lp = new Biquad('lp', 1500, 1.0), i0 = S(t), len = S(0.9); let ph = ni * 0.3;
    for (let k = 0; k < len; k++) {
      const tt = k / SR; ph += dt; if (ph >= 1) ph -= 1;
      if (k % 32 === 0) lp.set(300 + 1600 * Math.exp(-tt / 0.12));
      const v = Math.tanh(lp.p(2 * ph - 1 - blep(ph, dt)) * 2) * Math.exp(-tt / 0.28) * Math.min(1, tt / 0.002);
      put(music, i0 + k, v * vol * 0.12, (ni - 1.5) * 0.25, 0.5);
    }
  });
}

// ------------------------------------------------------------------ effects
function tick(t, vol = 1, pan = 0, tone = 4200) {
  const bp = new Biquad('bp', tone, 2.2), i0 = S(t), len = S(0.02);
  for (let k = 0; k < len; k++) put(sfx, i0 + k, bp.p(rnd()) * Math.exp(-(k / SR) / 0.0025) * vol * 3, pan);
}
function click(t, vol = 1) {
  tick(t, vol, 0.1, 2600); tick(t + 0.045, vol * 0.55, 0.1, 3200);
  const i0 = S(t), len = S(0.04);
  for (let k = 0; k < len; k++) put(sfx, i0 + k, Math.sin(2 * Math.PI * 190 * k / SR) * Math.exp(-(k / SR) / 0.008) * vol * 0.35, 0.1);
}
function sweep(t0, t1, vol, f0, f1, pan0 = 0, pan1 = 0, q = 1.4, shape = 'bell') {
  const bpl = new Biquad('bp', f0, q), bpr = new Biquad('bp', f0, q), i0 = S(t0), len = S(t1 - t0);
  for (let k = 0; k < len; k++) {
    const p = k / len;
    if (k % 32 === 0) { const f = f0 * Math.pow(f1 / f0, p); bpl.set(f, q); bpr.set(f, q); }
    const env = shape === 'rise' ? Math.pow(p, 2.2) : Math.pow(Math.sin(Math.PI * p), 1.6);
    const pan = pan0 + (pan1 - pan0) * p;
    const i = i0 + k; if (i >= N) break;
    const l = Math.cos((pan + 1) * Math.PI / 4) * Math.SQRT2, r = Math.sin((pan + 1) * Math.PI / 4) * Math.SQRT2;
    sfx[0][i] += bpl.p(rnd()) * env * vol * l; sfx[1][i] += bpr.p(rnd()) * env * vol * r;
    send[0][i] += bpl.y1 * env * vol * 0.3; send[1][i] += bpr.y1 * env * vol * 0.3;
  }
}

// ------------------------------------------------------------------ the score
const B = 0.5; // beat

// Hook, 0–4 s: D pedal pulse, D minor pad opening up, ticking hats, typing on 16ths, the error hit at 2.0, build.
for (let s = 0; s < 3.875; s += B / 2) bass(s, 26 + (Math.round(s / (B / 2)) % 2 ? 12 : 0), 0.16, 0.5);
pad(0, [50, 53, 57, 62], 3.82, 0.85, { attack: 0.5, release: 0.08, cut0: 380, cut1: 2600, q: 1.1 });
for (let s = 0; s < 3.0; s += B / 4) hat(s, (Math.round(s / (B / 4)) % 2 ? 0.07 : 0.12), 0.022, 0.25);
for (let s = 0; s < 1.9; s += B / 4) tick(s, 0.05 + 0.02 * (rnd() + 1) / 2, rnd() * 0.3);
[0, 1, 3].forEach(s => kick(s, s === 0 ? 0.85 : 0.6));
kick(2.0, 1.0); subBoom(2.0, 0.55); stab(2.0, [38, 41, 45, 50], 1.0);
[3.0, 3.25, 3.5, 3.625, 3.75, 3.875].forEach((s, i) => clap(s, 0.16 + i * 0.06, 1200 + i * 180));
sweep(2.3, 3.97, 0.22, 300, 7000, -0.3, 0.3, 1.6, 'rise');

// Groove, 4–18 s: four on the floor, claps on 2 and 4, offbeat hats, octave bass, pads, a soft 8th-note arp.
const CH = [ // [start, end, pad voicing, bass root]
  [4, 6, [57, 62, 66, 69], 38], [6, 8, [54, 59, 62, 66], 35], [8, 10, [55, 59, 62, 67], 31], [10, 12, [57, 61, 64, 69], 33],
  [12, 14, [57, 62, 66, 69], 38], [14, 16, [54, 59, 62, 66], 35], [16, 17, [55, 59, 62, 67], 31], [17, 18, [57, 61, 64, 69], 33],
];
for (const [a, b, v, root] of CH) {
  pad(a, v, b - a - 0.02, 1, { attack: 0.03, release: 0.12, cut0: 2400, cut1: 1500 });
  for (let s = a; s < b - 0.001; s += B) {
    if (s < 17.75) { bass(s, root, 0.2, 0.62); bass(s + B / 2, root + 12, 0.16, 0.5); }
  }
  const arp = [v[1], v[2], v[3], v[1] + 12];
  for (let s = a, j = 0; s < b - 0.001; s += B / 2, j++) pluck(music, s, arp[j % arp.length], 0.045, j % 2 ? 0.35 : -0.35, 0.3, 0.14, 1.2);
}
crash(4.0, 0.2);
[74, 78, 81, 86].forEach((m, i) => pluck(music, 4.0, m, 0.07, (i - 1.5) * 0.3, 0.5, 0.5, 1.4));
for (let s = 4.0; s < 17.999; s += B) {
  if (s <= 17.5) kick(s, 0.92);
  const beatInBar = Math.round((s - 4) / B) % 4;
  if (beatInBar === 1 || beatInBar === 3) clap(s, 0.42);
  hat(s + B / 2, 0.12, 0.06, 0.2);
  hat(s + B / 4, 0.045, 0.018, -0.3); hat(s + 3 * B / 4, 0.045, 0.018, -0.3);
}
clap(17.75, 0.3, 1500); clap(17.875, 0.38, 1700);

// Outro, 18–22 s: the last hit, the D chord ringing out, plucks for the chip chain.
kick(18.0, 1.0); crash(18.0, 0.22); subBoom(18.0, 0.3);
pad(18.0, [50, 57, 62, 66, 69, 74], 2.6, 0.9, { attack: 0.01, release: 0.9, cut0: 2600, cut1: 900, snd: 0.6 });
bass(18.0, 26, 2.2, 0.55);
[74, 78, 81, 86].forEach((m, i) => pluck(music, 18.0, m, 0.07, (i - 1.5) * 0.3, 0.6, 0.6, 1.4));

// Effects (same key, on the grid)
for (let s = 8.5; s < 9.76; s += B / 4) tick(s, 0.035 + 0.015 * (rnd() + 1) / 2, 0.2 + rnd() * 0.15);
[8.5, 10.5, 12.0, 13.5, 15.0, 17.0].forEach(s => click(s, 0.22));
pluck(sfx, 12.0, 81, 0.14, 0.15, 0.35, 0.25, 1.8); pluck(sfx, 12.125, 86, 0.14, 0.2, 0.35, 0.3, 1.8);
[13.75, 14.0, 14.25, 14.5, 14.75].forEach((s, i) => pluck(sfx, s, [78, 81, 83, 86, 90][i], 0.17, 0.25, 0.35, 0.22, 1.6));
[15.5, 15.75, 16.0, 16.25, 16.5].forEach((s, i) => pluck(sfx, s, [74, 78, 79, 83, 86][i], 0.12, 0.2, 0.3, 0.18, 1.4));
[17.125, 17.25, 17.375, 17.5, 17.625].forEach((s, i) => pluck(sfx, s, [76, 81, 85, 88, 93][i], 0.095, 0.3, 0.4, 0.14, 2.0));
[18.5, 18.75, 19.0, 19.25, 19.5].forEach((s, i) => pluck(sfx, s, [74, 76, 78, 81, 86][i], 0.13, (i - 2) * 0.2, 0.45, 0.4, 1.4));
pluck(sfx, 19.75, 81, 0.05, -0.2, 0.6, 0.8, 1.0); pluck(sfx, 19.75, 86, 0.05, 0.2, 0.6, 0.8, 1.0);
sweep(6.7, 7.04, 0.12, 900, 4200, -0.4, 0.4);
sweep(10.52, 11.0, 0.09, 3200, 700, 0.3, 0.1);
sweep(15.02, 15.42, 0.1, 700, 3600, 0.1, 0.3);
sweep(17.72, 18.0, 0.09, 1200, 5200, 0.3, -0.2, 1.4, 'rise');

// ------------------------------------------------------------------ mix
// sidechain from the groove kicks onto the music bus
const duck = new Float32Array(N).fill(1);
for (const kt of kicks) {
  if (kt < 4 || kt >= 18) continue;
  const i0 = S(kt), len = S(0.32);
  for (let k = 0; k < len && i0 + k < N; k++) {
    const tt = k / SR, g = 1 - 0.5 * Math.min(1, tt / 0.004) * Math.exp(-tt / 0.1);
    duck[i0 + k] = Math.min(duck[i0 + k], g);
  }
}

function reverb(inp, wet, room = 0.82, damp = 0.35) {
  const res = bus();
  const combT = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617].map(x => Math.round(x * SR / 44100));
  const apT = [556, 441, 341, 225].map(x => Math.round(x * SR / 44100));
  for (let ch = 0; ch < 2; ch++) {
    const sp = ch ? 23 : 0;
    const combs = combT.map(d => ({ b: new Float32Array(d + sp), i: 0, s: 0 }));
    const aps = apT.map(d => ({ b: new Float32Array(d + sp), i: 0 }));
    const x = inp[ch], o = res[ch];
    for (let i = 0; i < N; i++) {
      const xin = x[i] * 0.03; let y = 0;
      for (const c of combs) { const v = c.b[c.i]; c.s = v * (1 - damp) + c.s * damp; c.b[c.i] = xin + c.s * room; if (++c.i >= c.b.length) c.i = 0; y += v; }
      for (const a of aps) { const v = a.b[a.i]; a.b[a.i] = y + v * 0.5; y = v - y; if (++a.i >= a.b.length) a.i = 0; }
      o[i] = y * wet;
    }
  }
  return res;
}
const rev = reverb(send, 1.0);

const L = new Float32Array(N), R = new Float32Array(N);
for (let i = 0; i < N; i++) {
  const t = i / SR;
  const fade = t > 20.6 ? Math.max(0, 1 - (t - 20.6) / 1.38) : 1;
  const fadeIn = Math.min(1, i / 64);
  L[i] = (drums[0][i] * 0.85 + music[0][i] * duck[i] * 1.6 + sfx[0][i] + rev[0][i] * 0.9) * fade * fadeIn;
  R[i] = (drums[1][i] * 0.85 + music[1][i] * duck[i] * 1.6 + sfx[1][i] + rev[1][i] * 0.9) * fade * fadeIn;
}

if (process.env.STATS) {
  const db = x => (20 * Math.log10(x + 1e-9)).toFixed(1).padStart(6);
  const rms = (b, a, z, gain = 1) => { let e = 0; for (let i = S(a); i < S(z); i++) e += (b[0][i] * gain) ** 2 + (b[1][i] * gain) ** 2; return Math.sqrt(e / (2 * (S(z) - S(a)))); };
  for (const [name, a, z] of [['hook', 0, 4], ['reveal', 4, 7], ['list', 7, 11], ['plan', 11, 15], ['push', 15, 18], ['outro', 18, 21]]) {
    console.log(name.padEnd(7), 'drums', db(rms(drums, a, z, 0.85)), ' music', db(rms(music, a, z, 1.6)), ' sfx', db(rms(sfx, a, z)), ' reverb', db(rms(rev, a, z, 0.9)));
  }
}
// gentle look-ahead limiter, then normalise to -1 dBFS
let peak = 0; for (let i = 0; i < N; i++) peak = Math.max(peak, Math.abs(L[i]), Math.abs(R[i]));
const pre = 1.25 / peak; // drive the loudest hits ~2 dB into the limiter
const ceil = 0.86, la = S(0.004), rel = 1 - Math.exp(-1 / (0.09 * SR)), att = 1 - Math.exp(-1 / (0.0012 * SR));
const req = new Float32Array(N);
for (let i = 0; i < N; i++) { const p = Math.max(Math.abs(L[i]), Math.abs(R[i])) * pre; req[i] = p > ceil ? ceil / p : 1; }
const minAhead = new Float32Array(N);
{ // sliding minimum over [i, i+la]
  const dq = []; let h = 0;
  for (let i = N - 1; i >= 0; i--) {
    while (dq.length > h && req[dq[dq.length - 1]] >= req[i]) dq.pop();
    dq.push(i);
    while (dq[h] > i + la) h++;
    minAhead[i] = req[dq[h]];
  }
}
let g = 1;
for (let i = 0; i < N; i++) {
  const target = minAhead[i];
  g = target < g ? g + (target - g) * att : g + (target - g) * rel;
  L[i] = Math.max(-ceil, Math.min(ceil, L[i] * pre * g)); R[i] = Math.max(-ceil, Math.min(ceil, R[i] * pre * g));
}

const buf = Buffer.alloc(44 + N * 4);
buf.write('RIFF', 0); buf.writeUInt32LE(36 + N * 4, 4); buf.write('WAVE', 8); buf.write('fmt ', 12);
buf.writeUInt32LE(16, 16); buf.writeUInt16LE(1, 20); buf.writeUInt16LE(2, 22); buf.writeUInt32LE(SR, 24);
buf.writeUInt32LE(SR * 4, 28); buf.writeUInt16LE(4, 32); buf.writeUInt16LE(16, 34); buf.write('data', 36); buf.writeUInt32LE(N * 4, 40);
for (let i = 0; i < N; i++) {
  buf.writeInt16LE(Math.round(L[i] * 32767), 44 + i * 4);
  buf.writeInt16LE(Math.round(R[i] * 32767), 46 + i * 4);
}
writeFileSync(out, buf);
console.log(`wrote ${out}: ${DUR}s, pre-gain ${pre.toFixed(2)}`);
