// Renders video.html frame by frame in headless Chrome through the DevTools protocol (no dependencies).
// Usage: node capture.mjs frames <outDir> [fps] [duration]
//        node capture.mjs stills <outDir> t1 t2 ...
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { resolve, join } from 'node:path';

const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const here = resolve(import.meta.dirname);
const [mode, outDir, ...rest] = process.argv.slice(2);
mkdirSync(outDir, { recursive: true });
const profile = join(here, 'chrome-profile');
const port = 9339;

const chrome = spawn(CHROME, [
  '--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`,
  '--hide-scrollbars', '--force-device-scale-factor=1', '--window-size=1920,1080',
  '--allow-file-access-from-files', '--no-first-run', '--no-default-browser-check', '--mute-audio', 'about:blank',
], { stdio: 'ignore' });

const sleep = ms => new Promise(r => setTimeout(r, ms));
let target;
for (let i = 0; i < 100 && !target; i++) {
  try {
    const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
    target = list.find(t => t.type === 'page');
  } catch { await sleep(100); }
}
if (!target) { chrome.kill(); throw new Error('Chrome did not start'); }

const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
let id = 0; const pending = new Map(); const events = [];
ws.onmessage = m => {
  const msg = JSON.parse(m.data);
  if (msg.id && pending.has(msg.id)) { const { res, rej } = pending.get(msg.id); pending.delete(msg.id); msg.error ? rej(new Error(JSON.stringify(msg.error))) : res(msg.result); }
  else if (msg.method) events.push(msg);
};
const send = (method, params = {}, ms = 15000) => new Promise((res, rej) => {
  const i = ++id;
  const timer = setTimeout(() => { pending.delete(i); rej(new Error(`${method} timed out`)); }, ms);
  pending.set(i, { res: v => { clearTimeout(timer); res(v); }, rej: e => { clearTimeout(timer); rej(e); } });
  ws.send(JSON.stringify({ id: i, method, params }));
});
const evaluate = async expr => {
  const r = await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails));
  return r.result.value;
};

try {
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 1920, height: 1080, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: 'file://' + join(here, 'video.html') });
  for (let i = 0; i < 200 && !events.some(e => e.method === 'Page.loadEventFired'); i++) await sleep(50);
  await evaluate('window.__ready');
  const errs = events.filter(e => e.method === 'Runtime.exceptionThrown');
  if (errs.length) throw new Error(JSON.stringify(errs[0].params.exceptionDetails));

  const shoot = async (t, file, format) => {
    await evaluate(`render(${t}); true`);
    const shot = await send('Page.captureScreenshot', format === 'png' ? { format: 'png' } : { format: 'jpeg', quality: 95 });
    writeFileSync(file, Buffer.from(shot.data, 'base64'));
  };

  if (mode === 'stills') {
    for (const t of rest) await shoot(Number(t), join(outDir, `t${Number(t).toFixed(2)}.png`), 'png');
  } else {
    const fps = Number(rest[0] ?? 30), dur = Number(rest[1] ?? 22), from = Number(rest[2] ?? 0);
    const n = Math.round(fps * dur);
    const t0 = Date.now();
    for (let f = from; f < n; f++) {
      await shoot(f / fps, join(outDir, `f${String(f).padStart(4, '0')}.jpg`), 'jpeg');
      if (f % 60 === 0) console.log(`frame ${f}/${n} (${((Date.now() - t0) / 1000).toFixed(1)}s)`);
    }
  }
} finally {
  ws.close();
  chrome.kill();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
