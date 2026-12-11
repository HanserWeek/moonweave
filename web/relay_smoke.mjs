// Smoke test for web/relay.mjs: start it, connect one SSE client, post a frame
// through the HTTP side, and require the frame to come back out. This is the
// only thing the relay promises, so it is the only thing worth asserting.
//
//   node web/relay_smoke.mjs
//
// CI runs it after `moon build --target js --release` (the relay serves web.js).

import { spawn } from "node:child_process";
import http from "node:http";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const port = 8791 + Math.floor(Math.random() * 100);
const base = `http://127.0.0.1:${port}`;

const FRAME =
  "4d5701000102090400000000096d6f6f6e7765617665"; // golden delta in docs/WIRE.md

function fail(message) {
  console.error(`relay smoke: ${message}`);
  child?.kill("SIGKILL");
  process.exit(1);
}

const child = spawn(process.execPath, [fileURLToPath(new URL("relay.mjs", import.meta.url))], {
  cwd: here,
  env: { ...process.env, PORT: String(port) },
  stdio: ["ignore", "pipe", "pipe"],
});

let childLog = "";
child.stdout.on("data", (d) => (childLog += d));
child.stderr.on("data", (d) => (childLog += d));

/** Wait until the relay answers on /stream. */
function stream() {
  return new Promise((resolve, reject) => {
    const req = http.get(`${base}/stream`, (res) => {
      if (res.statusCode !== 200) return reject(new Error(`stream ${res.statusCode}`));
      let buffer = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => {
        buffer += chunk;
        let cut;
        while ((cut = buffer.indexOf("\n\n")) !== -1) {
          const block = buffer.slice(0, cut);
          buffer = buffer.slice(cut + 2);
          const line = block.split("\n").find((l) => l.startsWith("data: "));
          if (line) resolve(line.slice(6));
        }
      });
      res.on("error", reject);
      resolve.writer = res;
    });
    req.on("error", reject);
    resolve.req = req;
  });
}

try {
  // Give the child a moment to bind; the retry loop keeps it flaky-free.
  let ready = false;
  for (let i = 0; i < 40 && !ready; i += 1) {
    await new Promise((r) => setTimeout(r, 100));
    // Probe the static side: /stream holds the connection open by design.
    ready = await fetch(`${base}/`)
      .then((r) => r.ok)
      .catch(() => false);
  }
  if (!ready) fail(`relay did not come up\n${childLog}`);

  const got = stream();
  await new Promise((r) => setTimeout(r, 300)); // let the client register

  const posted = await fetch(`${base}/frame`, { method: "POST", body: FRAME });
  if (posted.status !== 204) fail(`post returned ${posted.status}`);

  const echoed = await Promise.race([
    got,
    new Promise((r) => setTimeout(() => r(null), 4000)),
  ]);
  if (echoed !== FRAME) fail(`expected the posted frame back, got ${echoed}`);

  const page = await fetch(`${base}/`);
  const html = await page.text();
  if (!html.includes("MoonWeave")) fail("static index.html not served");

  console.log(`relay smoke: ok (frame echoed, ${html.length} byte page served)`);
  child.kill("SIGKILL");
  process.exit(0);
} catch (err) {
  fail(`${err?.stack ?? err}\n${childLog}`);
}
