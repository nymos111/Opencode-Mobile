#!/usr/bin/env node
// Генерирует PNG-иконки для старых Android (API 24-25) без зависимостей.
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const RES = path.join(HERE, "..", "app", "src", "main", "res");

const crcTable = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();
const crc32 = (b) => {
  let c = 0xffffffff;
  for (let i = 0; i < b.length; i++) c = crcTable[(c ^ b[i]) & 255] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};
const chunk = (type, data) => {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, "ascii"), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
};
const distSeg = (px, py, x1, y1, x2, y2) => {
  const dx = x2 - x1, dy = y2 - y1;
  const l2 = dx * dx + dy * dy || 1;
  let t = ((px - x1) * dx + (py - y1) * dy) / l2;
  t = Math.max(0, Math.min(1, t));
  return Math.hypot(px - (x1 + t * dx), py - (y1 + t * dy));
};
const rounded = (px, py, x, y, w, h, r) => {
  const cx = Math.max(x + r, Math.min(px, x + w - r));
  const cy = Math.max(y + r, Math.min(py, y + h - r));
  return Math.hypot(px - cx, py - cy) <= r || (px >= x && px <= x + w && py >= y && py <= y + h);
};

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
      if (rounded(x, y, P.x, P.y, P.w, P.h, P.r)) {
        r = 18; g = 28; b = 52;
      }
      let d = Infinity;
      for (const [x1, y1, x2, y2] of chev) d = Math.min(d, distSeg(x, y, x1, y1, x2, y2));
      if (d <= stroke * 0.62) { r = 74; g = 222; b = 162; }
      if (distSeg(x, y, under[0], under[1], under[2], under[3]) <= stroke * 0.62) {
        r = 96; g = 165; b = 250;
      }
      raw[o++] = r; raw[o++] = g; raw[o++] = b; raw[o++] = 255;
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0);
  ihdr.writeUInt32BE(size, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr),
    chunk("IDAT", zlib.deflateSync(raw, { level: 9 })),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

const dens = { mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 };
for (const [name, px] of Object.entries(dens)) {
  const dir = path.join(RES, `mipmap-${name}`);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "ic_launcher.png"), makeIcon(px));
  console.log(`mipmap-${name}/ic_launcher.png (${px}px)`);
}
const preview = path.join(HERE, "..", "icon-512.png");
fs.writeFileSync(preview, makeIcon(512));
console.log("icon-512.png");
