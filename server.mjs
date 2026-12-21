#!/usr/bin/env node
// OpenCode Mobile — tiny zero-dependency launcher/PWA for OpenCode.
// Starts the OpenCode service when needed, mints a pair link and opens the web app.
//
// Оптимизировано в 1.3–1.4:
//  - статус сервиса берётся напрямую по HTTP из ~/.local/state/opencode/service.json
//    (без запуска процесса opencode на каждый опрос страницы);
//  - отрицательный/положительный кэш статуса + dedupe одновременных запросов;
//  - gzip/ETag/304 для HTML/JS/manifest, immutable-кэш иконок;
//  - service worker v2 с очисткой старых кэшей и только GET-запросами;
//  - кроссплатформенный запуск CLI (Linux, macOS, Windows, Termux).

import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import https from "node:https";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";

const PORT = Number(process.env.PAD_PORT || process.env.PORT || 4719);
const HOST = process.env.PAD_HOST || "127.0.0.1";
const BIN = process.env.OPENCODE_BIN || "opencode";
const APP_DIR = path.dirname(fileURLToPath(import.meta.url));
const DIR = process.env.PAD_DIR || process.cwd();
const HOME = process.env.HOME || os.homedir();
const ANSI = /\x1b\[[0-9;]*[a-zA-Z]/g;
const IS_WIN = process.platform === "win32";
const VERSION = "1.4";
const STATE_FILE =
  process.env.OPENCODE_STATE_FILE ||
  path.join(process.env.XDG_STATE_HOME || path.join(HOME, ".local", "state"), "opencode", "service.json");

const execWith = (bin, args, timeout = 15000) =>
  new Promise((resolve) => {
    execFile(
      bin,
      args,
      { cwd: DIR, timeout, env: process.env, maxBuffer: 4 * 1024 * 1024, shell: IS_WIN, windowsHide: true },
      (err, stdout = "", stderr = "") => {
        const clean = (s) => String(s).replace(ANSI, "").trim();
        resolve({
          ok: !err,
          code: err?.code ?? 0,
          errno: err?.code === "ENOENT" ? "ENOENT" : "",
          stdout: clean(stdout),
          stderr: clean(stderr),
          error: err ? clean(err.message) : "",
        });
      },
    );
  });

let resolvedBin = BIN;
const exec = (args, timeout = 15000) => execWith(resolvedBin, args, timeout);

function binCandidates() {
  if (process.env.OPENCODE_BIN) return [process.env.OPENCODE_BIN];
  return [
    ...new Set([
      BIN,
      path.join(HOME, ".opencode", "bin", "opencode"),
      path.join(HOME, ".local", "bin", "opencode"),
      "/usr/local/bin/opencode",
    ]),
  ];
}

function isTermux() {
  return process.platform === "android" || /com\.termux/.test(process.env.PREFIX || "");
}

function cliHint(cli) {
  const termux = isTermux()
    ? " В Termux официальный OpenCode v2 не ставится нативно — запусти лаунчер внутри proot-дистрибутива (см. README, ./install-termux.sh --proot ...)."
    : "";
  if (!cli.available) {
    return (
      `OpenCode CLI не найден (${BIN}). Установи OpenCode v2: ` +
      `curl -fsSL https://opencode.ai/v2/install | bash ` +
      `(или npm install -g @opencode/cli), либо укажи путь в OPENCODE_BIN.${termux}`
    );
  }
  return (
    `Найден OpenCode ${cli.version || "неизвестной версии"} без команды «service». ` +
    `Лаунчеру нужен OpenCode v2: curl -fsSL https://opencode.ai/v2/install | bash ` +
    `(или npm install -g @opencode/cli).${termux}`
  );
}

let cliCache = { at: 0, value: null };
async function detectCli({ force = false } = {}) {
  const now = Date.now();
  if (!force && cliCache.value && now - cliCache.at < 30000) return cliCache.value;
  let best = { available: false, compatible: false, path: null, version: "", error: "" };
  for (const bin of binCandidates()) {
    const vr = await execWith(bin, ["--version"], 4000);
    if (!vr.ok) {
      if (!best.error) best.error = vr.errno || vr.error || vr.stderr || "not-found";
      continue;
    }
    const version = (`${vr.stdout}\n${vr.stderr}`.match(/\d+\.\d+\.\d+(?:[-+][\w.-]+)?/) || [""])[0];
    const hr = await execWith(bin, ["service", "--help"], 4000);
    const help = `${hr.stdout}\n${hr.stderr}`;
    const hasService = hr.ok && (/service\s+<subcommand>/i.test(help) || /Manage the background server/i.test(help));
    const major = version ? Number(version.split(".")[0]) : 0;
    const compatible = hasService && (!major || major >= 2);
    best = { available: true, compatible, path: bin, version, error: compatible ? "" : "unsupported-cli" };
    if (compatible) break;
  }
  if (best.compatible && best.path) resolvedBin = best.path;
  cliCache = { at: Date.now(), value: best };
  return best;
}

// ---------- OpenCode helpers (fast path via HTTP, CLI fallback) ----------

function readServiceState() {
  try {
    const j = JSON.parse(fs.readFileSync(STATE_FILE, "utf8"));
    if (!j || !j.url) return null;
    return { url: j.url, password: j.password || "", version: j.version, pid: j.pid };
  } catch {
    return null;
  }
}

function httpJson(url, headers, timeout = 900) {
  return new Promise((resolve) => {
    let u;
    try {
      u = new URL(url);
    } catch {
      return resolve(null);
    }
    const mod = u.protocol === "https:" ? https : http;
    let done = false;
    const finish = (v) => {
      if (done) return;
      done = true;
      resolve(v);
    };
    const req = mod.request(
      u,
      {
        method: "GET",
        headers: {
          accept: "application/json",
          "user-agent": `opencode-mobile/${VERSION}`,
          ...headers,
        },
        timeout,
      },
      (res) => {
        if (res.statusCode < 200 || res.statusCode >= 300) {
          res.resume();
          return finish(null);
        }
        let data = "";
        res.setEncoding("utf8");
        res.on("data", (c) => {
          if (data.length < 262144) data += c;
        });
        res.on("end", () => {
          try {
            finish(JSON.parse(data));
          } catch {
            finish(null);
          }
        });
      },
    );
    req.on("timeout", () => {
      req.destroy();
      finish(null);
    });
    req.on("error", () => finish(null));
    req.end();
  });
}

async function probeService() {
  const st = readServiceState();
  if (!st) return null;
  const headers = {};
  if (st.password) {
    headers.authorization = "Basic " + Buffer.from(`opencode:${st.password}`).toString("base64");
  }
  let infoUrl;
  try {
    infoUrl = new URL("/api/info", st.url).toString();
  } catch {
    return null;
  }
  const j = await httpJson(infoUrl, headers, 900);
  if (!j || !j.version) return null;
  return {
    running: true,
    version: j.version || st.version,
    pid: j.pid || st.pid,
    urls: Array.isArray(j.urls) && j.urls.length ? j.urls : [st.url],
  };
}

let infoCache = { at: 0, value: null };
let infoInFlight = null;
let lastCliAt = 0;

async function getInfo({ force = false, allowCli = true } = {}) {
  const now = Date.now();
  if (infoCache.value && !force) {
    const ttl = infoCache.value.running ? 4000 : 3000;
    if (now - infoCache.at < ttl) return infoCache.value;
  }
  if (infoInFlight) return infoInFlight;
  infoInFlight = (async () => {
    const fast = await probeService();
    if (fast) {
      infoCache = { at: Date.now(), value: fast };
      return fast;
    }
    const cliInterval = readServiceState() ? 15000 : 5000;
    if (allowCli && Date.now() - lastCliAt >= cliInterval) {
      lastCliAt = Date.now();
      const r = await exec(["api", "get", "/api/info"], 3000);
      if (r.ok) {
        try {
          const j = JSON.parse(r.stdout);
          const value = {
            running: true,
            version: j.version,
            pid: j.pid,
            urls: j.urls || [],
          };
          infoCache = { at: Date.now(), value };
          return value;
        } catch {}
      }
    }
    const value = { running: false };
    infoCache = { at: Date.now(), value };
    return value;
  })().finally(() => {
    infoInFlight = null;
  });
  return infoInFlight;
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function ensureService() {
  let info = await getInfo({ force: true });
  if (info.running) return { info, started: false };
  // Запускаем CLI и одновременно опрашиваем сервис: некоторые версии
  // `opencode service start` не возвращают управление, хотя сервер уже поднят.
  let startRes = null;
  const startPromise = exec(["service", "start"], 20000).then((r) => {
    startRes = r;
    return r;
  });
  for (let i = 0; i < 80; i++) {
    await sleep(i < 4 ? 150 : 250);
    const fast = await probeService();
    if (fast) {
      infoCache = { at: Date.now(), value: fast };
      return { info: fast, started: true };
    }
    // Если сервис не пишет service.json (нестандартный запуск/старая версия) —
    // изредка проверяем через CLI, но не на каждом шаге.
    if ((i === 1 || i === 10 || i === 24 || i === 50) && !readServiceState()) {
      const x = await getInfo({ force: true });
      if (x.running) return { info: x, started: true };
    }
  }
  startRes = startRes || (await startPromise);
  const startError = startRes.ok
    ? ""
    : (startRes.stderr || startRes.stdout || startRes.error || "")
        .split(/\r?\n/)
        .map((s) => s.trim())
        .filter(Boolean)
        .slice(-2)
        .join(" ")
        .slice(0, 240);
  return { info: { running: false }, started: false, startError };
}

async function mintPairLink() {
  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await exec(["pair"], 20000);
    const m = `${r.stdout}\n${r.stderr}`.match(
      /https?:\/\/[^\s"'<>]+\/auth\/connect\/[A-Za-z0-9_-]+/,
    );
    if (m) return m[0];
    // Pair failed -> maybe the service died; try to start it once.
    if (attempt === 0) await ensureService();
  }
  throw new Error("Не удалось получить ссылку подключения (opencode pair).");
}

let opening = null;
function openApp() {
  if (!opening) {
    opening = (async () => {
      const cli = await detectCli();
      if (!cli.available || !cli.compatible) {
        throw new Error(cliHint(cli));
      }
      const { info, started, startError } = await ensureService();
      if (!info.running) {
        const detail = startError ? ` (${startError})` : "";
        throw new Error(
          `Сервис OpenCode не запустился${detail}. Проверь: ${resolvedBin} service start`,
        );
      }
      const url = await mintPairLink();
      return { url, started, version: info.version };
    })().finally(() => {
      opening = null;
      infoCache = { at: 0, value: null };
    });
  }
  return opening;
}

// ---------- Icons (pure JS PNG, no deps) ----------

const crcTable = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = crcTable[(c ^ buf[i]) & 255] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, "ascii"), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}

function distSeg(px, py, x1, y1, x2, y2) {
  const dx = x2 - x1;
  const dy = y2 - y1;
  const l2 = dx * dx + dy * dy || 1;
  let t = ((px - x1) * dx + (py - y1) * dy) / l2;
  t = Math.max(0, Math.min(1, t));
  const qx = x1 + t * dx;
  const qy = y1 + t * dy;
  return Math.hypot(px - qx, py - qy);
}

function rounded(px, py, x, y, w, h, r) {
  const cx = Math.max(x + r, Math.min(px, x + w - r));
  const cy = Math.max(y + r, Math.min(py, y + h - r));
  return Math.hypot(px - cx, py - cy) <= r || (px >= x && px <= x + w && py >= y && py <= y + h);
}

function makeIcon(size) {
  const raw = Buffer.alloc((size * 4 + 1) * size);
  const s = size / 512;
  const P = { x: 92 * s, y: 132 * s, w: 328 * s, h: 248 * s, r: 44 * s };
  const stroke = 22 * s;
  const chev = [
    [176 * s, 210 * s, 248 * s, 256 * s],
    [248 * s, 256 * s, 176 * s, 302 * s],
  ];
  const under = [292 * s, 302 * s, 352 * s, 302 * s];
  let o = 0;
  for (let y = 0; y < size; y++) {
    raw[o++] = 0;
    for (let x = 0; x < size; x++) {
      const t = (x / size) * 0.6 + (y / size) * 0.4;
      let r = Math.round(9 + t * 12);
      let g = Math.round(14 + t * 20);
      let b = Math.round(30 + t * 42);
      const inPanel = rounded(x, y, P.x, P.y, P.w, P.h, P.r);
      if (inPanel) {
        r = 18;
        g = 28;
        b = 52;
      }
      let d = Infinity;
      for (const [x1, y1, x2, y2] of chev) d = Math.min(d, distSeg(x, y, x1, y1, x2, y2));
      if (d <= stroke * 0.62) {
        r = 74;
        g = 222;
        b = 162;
      }
      const du = distSeg(x, y, under[0], under[1], under[2], under[3]);
      if (du <= stroke * 0.62) {
        r = 96;
        g = 165;
        b = 250;
      }
      raw[o++] = r;
      raw[o++] = g;
      raw[o++] = b;
      raw[o++] = 255;
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0);
  ihdr.writeUInt32BE(size, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  const idat = zlib.deflateSync(raw, { level: 9 });
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr),
    chunk("IDAT", idat),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

const ICONS = { 192: makeIcon(192), 512: makeIcon(512) };

// ---------- PWA assets ----------

const MANIFEST = JSON.stringify({
  name: "OpenCode Mobile",
  short_name: "OpenCode Mobile",
  description: "Лаунчер OpenCode",
  start_url: "/",
  scope: "/",
  display: "standalone",
  orientation: "any",
  background_color: "#0b1020",
  theme_color: "#0b1020",
  icons: [
    { src: "/icon-192.png", sizes: "192x192", type: "image/png", purpose: "any" },
    { src: "/icon-512.png", sizes: "512x512", type: "image/png", purpose: "any maskable" },
  ],
});

const SW = `const C='ocpad-v3';
self.addEventListener('install',e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll(['/','/manifest.webmanifest','/icon-192.png'])))});
self.addEventListener('activate',e=>e.waitUntil((async()=>{for(const k of await caches.keys())if(k!==C)await caches.delete(k);await self.clients.claim()})()));
self.addEventListener('fetch',e=>{
 if(e.request.method!=='GET')return;
 const u=new URL(e.request.url);
 if(u.origin!==location.origin||u.pathname.startsWith('/api/')||u.pathname==='/go')return;
 e.respondWith(fetch(e.request).then(r=>{if(r.ok){const cl=r.clone();caches.open(C).then(c=>c.put(e.request,cl))}return r}).catch(async()=>{const r=await caches.match(e.request);if(r)return r;if(e.request.mode==='navigate')return (await caches.match('/'))||Response.error();return Response.error()}));
});`;

const PAGE = `<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>OpenCode Mobile</title>
<link rel="manifest" href="/manifest.webmanifest">
<meta name="theme-color" content="#0b1020">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<link rel="apple-touch-icon" href="/icon-192.png">
<link rel="icon" href="/icon-192.png">
<style>
:root{color-scheme:dark;--bg:#0b1020;--card:#141b30;--card2:#101728;--line:#243050;--txt:#e8eefc;--mut:#8b97b5;--ok:#4ae3a2;--warn:#f5b454;--acc:#5b9bfa}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html,body{margin:0;min-height:100%;background:var(--bg);color:var(--txt);font:16px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
body{display:flex;justify-content:center;padding:max(22px,env(safe-area-inset-top)) 18px calc(22px + env(safe-area-inset-bottom))}
.wrap{width:100%;max-width:480px;display:flex;flex-direction:column;gap:16px}
header{display:flex;align-items:center;gap:12px}
header img{width:52px;height:52px;border-radius:14px}
h1{font-size:22px;margin:0;letter-spacing:-.02em}
.sub{color:var(--mut);font-size:13px}
.layout{display:flex;flex-direction:column;gap:16px}
.card{background:var(--card);border:1px solid var(--line);border-radius:20px;padding:18px}
.status{display:flex;align-items:center;gap:10px;font-size:14px;color:var(--mut);min-height:22px}
.dot{width:10px;height:10px;border-radius:50%;background:var(--warn);box-shadow:0 0 0 4px #f5b45422;flex:none}
.dot.on{background:var(--ok);box-shadow:0 0 0 4px #4ae3a222}
.dot.off{background:#f06a6a;box-shadow:0 0 0 4px #f06a6a22}
button.go{width:100%;margin-top:16px;padding:18px;border:0;border-radius:16px;background:linear-gradient(180deg,#6aa7ff,#4b86ee);color:#fff;font:600 18px/1.2 inherit;cursor:pointer;transition:transform .08s,opacity .15s;touch-action:manipulation;min-height:58px}
button.go:active{transform:scale(.985)}
button.go[disabled]{opacity:.55;cursor:default}
.msg{margin-top:12px;font-size:13px;color:var(--warn);min-height:18px;word-break:break-word}
.hint{font-size:13px;color:var(--mut)}
.meta{display:grid;grid-template-columns:auto 1fr;gap:6px 14px;font-size:13px;margin-top:6px}
.meta b{font-weight:500;color:var(--mut)}
.meta span{overflow-wrap:anywhere}
.kbd{font:12px ui-monospace,monospace;background:#0b1020;border:1px solid var(--line);border-radius:6px;padding:1px 6px}
details summary{cursor:pointer;font-size:14px;color:var(--acc);padding:4px 0;min-height:28px}
details p,details ol{font-size:13px;color:var(--mut);padding-left:18px}
.banner{display:none;background:#1a2a1f;border:1px solid #2c5a3f;color:#9fe8bf;border-radius:14px;padding:12px 14px;font-size:13px;align-items:center;gap:10px;justify-content:space-between}
.banner button{background:#2c5a3f;border:0;color:#dfffea;border-radius:9px;padding:7px 11px;font-size:12px;flex:none;min-height:36px}
@media(display-mode:standalone){.banner{display:none!important}}
@media(min-width:780px){
  body{align-items:flex-start;padding-top:max(38px,env(safe-area-inset-top))}
  .wrap{max-width:920px;gap:20px}
  header img{width:58px;height:58px}
  h1{font-size:26px}
  .layout{display:grid;grid-template-columns:1.08fr .92fr;align-items:start;gap:18px}
  .card{padding:20px}
  button.go{font-size:19px;padding:20px}
  .side{display:flex;flex-direction:column;gap:16px}
}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <img src="/icon-192.png" alt="">
    <div>
      <h1>OpenCode Mobile</h1>
      <div class="sub">Запуск OpenCode в один тап</div>
    </div>
  </header>

  <div class="banner" id="banner">
    <span>Добавь страницу на главный экран — откроется как приложение.</span>
    <button id="installBtn" type="button">Установить</button>
  </div>

  <div class="layout">
    <div class="card">
      <div class="status" aria-live="polite"><span class="dot" id="dot"></span><span id="st">Проверяю сервис…</span></div>
      <button class="go" id="go" disabled>Открыть OpenCode</button>
      <div class="msg" id="msg"></div>
    </div>

    <div class="side">
      <div class="card">
        <div class="meta">
          <b>Версия</b><span id="ver">—</span>
          <b>Папка</b><span id="dir">—</span>
        </div>
      </div>

      <div class="card">
        <details>
          <summary>Как пользоваться</summary>
          <ol>
            <li>Нажми «Открыть OpenCode» — запустится сервис и откроется веб-интерфейс.</li>
            <li>В браузере выбери «Установить приложение» / «На главный экран».</li>
            <li>Вернись на эту страницу и тоже добавь её на главный экран.</li>
          </ol>
          <p>Всё работает локально на устройстве. Если открываешь с другого устройства в сети — запусти сервер с <span class="kbd">PAD_HOST=0.0.0.0</span>.</p>
        </details>
      </div>
    </div>
  </div>
</div>
<script>
const $=id=>document.getElementById(id);
let busy=false,inFlight=false,cliBad=false;
async function refresh(){
  if(inFlight||busy)return;
  inFlight=true;
  try{
    const r=await fetch('/api/status',{cache:'no-store'});
    const j=await r.json();
    const on=!!j.running;
    const cli=j.cli||{};
    cliBad=cli.available===false||cli.compatible===false;
    $('dot').className='dot '+(on?'on':'off');
    if(on){
      $('st').textContent='Сервис работает'+(j.version?' · v'+j.version:'');
      $('msg').textContent='';
    }else if(cliBad){
      $('st').textContent=cli.available===false
        ?'OpenCode CLI не найден'
        :'Нужен OpenCode v2'+(cli.version?' (найден '+cli.version+')':'');
      $('msg').textContent=cli.hint||'';
    }else{
      $('st').textContent='Сервис не запущен — запущу при нажатии';
      $('msg').textContent='';
    }
    $('ver').textContent=j.version||'—';
    $('dir').textContent=j.dir||'—';
  }catch(e){
    $('dot').className='dot off';
    $('st').textContent='Сервер лаунчера недоступен';
  }finally{
    inFlight=false;
    $('go').disabled=busy||cliBad;
  }
}
async function openApp(){
  if(busy)return;
  busy=true;$('go').disabled=true;$('msg').textContent='';
  $('go').textContent='Запускаю…';
  try{
    const r=await fetch('/api/open',{method:'POST'});
    const j=await r.json();
    if(!r.ok||!j.url)throw new Error(j.error||('Ошибка '+r.status));
    $('go').textContent='Открываю…';
    location.href=j.url;
  }catch(e){
    $('msg').textContent=e.message||String(e);
    busy=false;$('go').textContent='Открыть OpenCode';$('go').disabled=false;
  }
}
$('go').addEventListener('click',openApp);
document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh();});
let installEvt=null;
addEventListener('beforeinstallprompt',e=>{e.preventDefault();installEvt=e;$('banner').style.display='flex';});
$('installBtn').addEventListener('click',async()=>{
  if(!installEvt){$('banner').style.display='none';try{localStorage.setItem('banner-off','1')}catch(e){}return;}
  try{installEvt.prompt();await installEvt.userChoice;}catch(e){}
  installEvt=null;$('banner').style.display='none';
  try{localStorage.setItem('banner-off','1')}catch(e){}
});
if(matchMedia('(display-mode: standalone)').matches===false && !window.navigator.standalone){
  if(!localStorage.getItem('banner-off'))$('banner').style.display='flex';
}
refresh();setInterval(()=>{if(!document.hidden)refresh();},8000);
if('serviceWorker' in navigator)addEventListener('load',()=>navigator.serviceWorker.register('/sw.js').catch(()=>{}));
</script>
</body>
</html>`;

const PAGE_BUF = Buffer.from(PAGE);
const PAGE_GZ = zlib.gzipSync(PAGE_BUF, { level: 9 });
const PAGE_ETAG = '"' + createHash("sha1").update(PAGE_BUF).digest("hex").slice(0, 16) + '"';
const MANIFEST_BUF = Buffer.from(MANIFEST);
const MANIFEST_GZ = zlib.gzipSync(MANIFEST_BUF, { level: 9 });
const SW_BUF = Buffer.from(SW);
const SW_GZ = zlib.gzipSync(SW_BUF, { level: 9 });

// ---------- HTTP server ----------

function json(res, code, body) {
  const data = JSON.stringify(body);
  res.writeHead(code, {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
  });
  res.end(data);
}

function sendAsset(req, res, { data, gz, type, etag, cache = "no-cache" }) {
  if (etag && req.headers["if-none-match"] === etag) {
    res.writeHead(304, { etag, "cache-control": cache });
    return res.end();
  }
  const headers = {
    "content-type": type,
    "cache-control": cache,
    "x-content-type-options": "nosniff",
  };
  if (etag) headers.etag = etag;
  const gzipOk = gz && /\bgzip\b/.test(String(req.headers["accept-encoding"] || ""));
  const body = gzipOk ? gz : data;
  if (gzipOk) headers["content-encoding"] = "gzip";
  headers["content-length"] = body.length;
  res.writeHead(200, headers);
  if (req.method === "HEAD") return res.end();
  res.end(body);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, "http://localhost");
  const p = url.pathname;

  try {
    if ((req.method === "GET" || req.method === "HEAD") && p === "/") {
      return sendAsset(req, res, {
        data: PAGE_BUF,
        gz: PAGE_GZ,
        etag: PAGE_ETAG,
        type: "text/html; charset=utf-8",
        cache: "no-cache",
      });
    }
    if ((req.method === "GET" || req.method === "HEAD") && p === "/manifest.webmanifest") {
      return sendAsset(req, res, {
        data: MANIFEST_BUF,
        gz: MANIFEST_GZ,
        etag: '"ocpad-manifest-1"',
        type: "application/manifest+json; charset=utf-8",
        cache: "public, max-age=3600",
      });
    }
    if ((req.method === "GET" || req.method === "HEAD") && p === "/sw.js") {
      return sendAsset(req, res, {
        data: SW_BUF,
        gz: SW_GZ,
        etag: '"ocpad-sw-3"',
        type: "text/javascript; charset=utf-8",
        cache: "no-cache",
      });
    }
    if ((req.method === "GET" || req.method === "HEAD") &&
        (p === "/icon-192.png" || p === "/icon-512.png")) {
      const size = p.includes("192") ? 192 : 512;
      return sendAsset(req, res, {
        data: ICONS[size],
        type: "image/png",
        etag: `"ocpad-icon-${size}-1"`,
        cache: "public, max-age=86400, immutable",
      });
    }
    if (req.method === "GET" && p === "/api/status") {
      const [info, cli] = await Promise.all([getInfo(), detectCli()]);
      const cliOut = {
        available: cli.available,
        compatible: cli.compatible,
        version: cli.version,
        path: cli.path,
      };
      if (!info.running && (!cli.available || !cli.compatible)) cliOut.hint = cliHint(cli);
      return json(res, 200, { ...info, dir: DIR, host: HOST, port: PORT, cli: cliOut });
    }
    if (req.method === "POST" && p === "/api/open") {
      try {
        const out = await openApp();
        return json(res, 200, out);
      } catch (e) {
        return json(res, 500, { error: e.message || String(e) });
      }
    }
    if (req.method === "GET" && p === "/go") {
      try {
        const out = await openApp();
        res.writeHead(302, { location: out.url, "cache-control": "no-store" });
        return res.end();
      } catch (e) {
        res.writeHead(500, { "content-type": "text/plain; charset=utf-8" });
        return res.end(e.message || String(e));
      }
    }
    if (req.method === "GET" && p === "/api/info") {
      return json(res, 200, {
        name: "opencode-mobile",
        version: VERSION,
        app: APP_DIR,
        dir: DIR,
        host: HOST,
        port: PORT,
        pid: process.pid,
      });
    }
    res.writeHead(404, {
      "content-type": "text/plain; charset=utf-8",
      "x-content-type-options": "nosniff",
    });
    res.end("not found");
  } catch (e) {
    res.writeHead(500, { "content-type": "text/plain; charset=utf-8" });
    res.end(String(e?.stack || e));
  }
});

server.keepAliveTimeout = 65_000;
server.headersTimeout = 70_000;
server.on("clientError", (_err, socket) => {
  try {
    socket.end("HTTP/1.1 400 Bad Request\r\n\r\n");
  } catch {}
});

for (const sig of ["SIGINT", "SIGTERM"]) {
  process.on(sig, () => {
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 500).unref();
  });
}

server.listen(PORT, HOST, () => {
  console.log(`OpenCode Mobile: http://${HOST === "0.0.0.0" ? "127.0.0.1" : HOST}:${PORT}`);
  console.log(`Папка: ${DIR}`);
  console.log(`Сервис OpenCode: ${BIN}`);
  detectCli().then((cli) => {
    if (!cli.available) {
      console.log("⚠ OpenCode CLI не найден. Запусти ./start.sh --doctor для диагностики.");
    } else if (!cli.compatible) {
      console.log(`⚠ Найден OpenCode ${cli.version || "старой версии"} без команды service (нужен OpenCode v2).`);
    }
  });
});
