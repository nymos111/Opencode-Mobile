import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from "node:fs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const PKG = JSON.parse(readFileSync(path.join(ROOT, "package.json"), "utf8"));

function freePort() {
  return new Promise((resolve, reject) => {
    const s = net.createServer();
    s.once("error", reject);
    s.listen(0, "127.0.0.1", () => {
      const { port } = s.address();
      s.close(() => resolve(port));
    });
  });
}

async function waitFor(url, timeoutMs = 8000) {
  const deadline = Date.now() + timeoutMs;
  let lastErr;
  while (Date.now() < deadline) {
    try {
      const r = await fetch(url);
      if (r.ok) return r;
      lastErr = new Error(`status ${r.status}`);
    } catch (e) {
      lastErr = e;
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw lastErr || new Error("timeout");
}

test("server serves launcher, PWA assets and API", async (t) => {
  const port = await freePort();
  const base = `http://127.0.0.1:${port}`;
  const child = spawn(process.execPath, [path.join(ROOT, "server.mjs")], {
    cwd: ROOT,
    env: {
      ...process.env,
      PAD_PORT: String(port),
      PAD_HOST: "127.0.0.1",
      PAD_DIR: ROOT,
      OPENCODE_BIN: path.join(ROOT, "missing-opencode-binary"),
      OPENCODE_STATE_FILE: path.join(os.tmpdir(), `opencode-pad-missing-${port}.json`),
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let stderr = "";
  child.stderr.on("data", (d) => (stderr += d));
  t.after(() => {
    if (!child.killed) child.kill("SIGTERM");
  });

  try {
    await waitFor(`${base}/api/info`);
  } catch (e) {
    throw new Error(`server did not start: ${e.message}\n${stderr}`);
  }

  const info = await (await fetch(`${base}/api/info`)).json();
  assert.equal(info.name, "opencode-mobile");
  assert.equal(info.version, PKG.version.replace(/\.0$/, ""));
  assert.equal(info.dir, ROOT);

  const pageRes = await fetch(`${base}/`);
  assert.equal(pageRes.status, 200);
  assert.match(pageRes.headers.get("content-type"), /text\/html/);
  const page = await pageRes.text();
  assert.match(page, /<title>OpenCode Mobile<\/title>/);

  const etag = pageRes.headers.get("etag");
  assert.ok(etag);
  const cached = await fetch(`${base}/`, { headers: { "if-none-match": etag } });
  assert.equal(cached.status, 304);

  const manifestRes = await fetch(`${base}/manifest.webmanifest`);
  assert.equal(manifestRes.status, 200);
  const manifest = await manifestRes.json();
  assert.equal(manifest.name, "OpenCode Mobile");

  const swRes = await fetch(`${base}/sw.js`);
  assert.equal(swRes.status, 200);
  assert.match(swRes.headers.get("content-type"), /javascript/);

  const iconRes = await fetch(`${base}/icon-192.png`);
  assert.equal(iconRes.status, 200);
  assert.equal(iconRes.headers.get("content-type"), "image/png");
  const icon = Buffer.from(await iconRes.arrayBuffer());
  assert.deepEqual([...icon.subarray(0, 8)], [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

  const status = await (await fetch(`${base}/api/status`)).json();
  assert.equal(status.running, false);
  assert.equal(status.cli.available, false);
  assert.match(status.cli.hint, /OpenCode CLI не найден/);

  const openRes = await fetch(`${base}/api/open`, { method: "POST" });
  assert.equal(openRes.status, 500);
  const openErr = await openRes.json();
  assert.match(openErr.error, /OpenCode CLI не найден/);

  const missing = await fetch(`${base}/nope`);
  assert.equal(missing.status, 404);
});

test("server reports OpenCode v1 as incompatible", async (t) => {
  if (process.platform === "win32") return t.skip("POSIX shell fixture");
  const dir = mkdtempSync(path.join(os.tmpdir(), "ocpad-v1-"));
  const fake = path.join(dir, "opencode");
  writeFileSync(
    fake,
    "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 1.17.9; exit 0; fi\necho 'Commands:'\necho '  opencode serve'\nexit 0\n",
    { mode: 0o755 },
  );
  const port = await freePort();
  const base = `http://127.0.0.1:${port}`;
  const child = spawn(process.execPath, [path.join(ROOT, "server.mjs")], {
    cwd: ROOT,
    env: {
      ...process.env,
      PAD_PORT: String(port),
      PAD_HOST: "127.0.0.1",
      PAD_DIR: ROOT,
      OPENCODE_BIN: fake,
      OPENCODE_STATE_FILE: path.join(os.tmpdir(), `opencode-pad-v1-${port}.json`),
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let stderr = "";
  child.stderr.on("data", (d) => (stderr += d));
  t.after(() => {
    if (!child.killed) child.kill("SIGTERM");
    rmSync(dir, { recursive: true, force: true });
  });

  try {
    await waitFor(`${base}/api/info`);
  } catch (e) {
    throw new Error(`server did not start: ${e.message}\n${stderr}`);
  }

  const status = await (await fetch(`${base}/api/status`)).json();
  assert.equal(status.cli.available, true);
  assert.equal(status.cli.compatible, false);
  assert.equal(status.cli.version, "1.17.9");
  assert.match(status.cli.hint, /без команды «service»/);

  const openRes = await fetch(`${base}/api/open`, { method: "POST" });
  assert.equal(openRes.status, 500);
  const openErr = await openRes.json();
  assert.match(openErr.error, /OpenCode 1\.17\.9/);
});
