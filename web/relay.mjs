// MoonWeave relay: the smallest possible transport for the binary frames.
//
// The browser demo needs no server at all (BroadcastChannel covers two tabs on
// one machine), but "local-first" should survive two machines. This file is the
// smallest thing that shows it does: it serves the static demo and fans hex
// frames out to every other connected client. It speaks no CRDT — no merge, no
// ordering, no state. That is the point: the protocol does the work, so a relay
// can be this dumb.
//
//   node web/relay.mjs            # http://127.0.0.1:8787
//   PORT=9000 node web/relay.mjs  # another port
//
// Zero dependencies: node:http + node:fs only.

import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const port = Number(process.env.PORT ?? 8787);

// Web build output; `moon build --target js --release` writes it here.
const BUNDLE = join(here, "..", "_build", "js", "release", "build", "web", "web.js");

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".jpg": "image/jpeg",
  ".png": "image/png",
  ".svg": "image/svg+xml",
};

/** Connected SSE clients. Frames go to everyone except the sender. */
const clients = new Set();
/** Cheap counters so the terminal shows the protocol working. */
const stats = { frames: 0, bytes: 0, posts: 0 };

function broadcast(hex, sender) {
  const payload = `data: ${hex}\n\n`;
  for (const res of clients) {
    if (res === sender) continue;
    res.write(payload);
  }
  stats.frames += 1;
  stats.bytes += hex.length >> 1;
  if (stats.frames % 20 === 0) {
    console.log(
      `frames ${stats.frames} · ${stats.bytes} bytes · clients ${clients.size}`,
    );
  }
}

async function staticFile(path) {
  // Windows normalizes "/" to "\", and join() with a rooted path escapes `here`,
  // so strip the leading slashes and reject traversal before touching the disk.
  const rel = path.replace(/^\/+/, "");
  if (rel.split("/").includes("..")) throw new Error("traversal");
  const url = rel === "" ? "index.html" : rel;
  if (url.endsWith("web.js")) return readFile(BUNDLE);
  return readFile(join(here, url));
}

const server = createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);

  // The stream: server-sent events, one long-lived response per client.
  if (url.pathname === "/stream") {
    res.writeHead(200, {
      "content-type": "text/event-stream",
      "cache-control": "no-cache",
      connection: "keep-alive",
      "access-control-allow-origin": "*",
    });
    res.write(": connected\n\n");
    const ping = setInterval(() => res.write(": ping\n\n"), 15000);
    clients.add(res);
    console.log(`client joined (${clients.size} total)`);
    req.on("close", () => {
      clearInterval(ping);
      clients.delete(res);
      console.log(`client left (${clients.size} remaining)`);
    });
    return;
  }

  // A frame in, the same frame out to everybody else. No parsing at all.
  if (url.pathname === "/frame" && req.method === "POST") {
    let body = "";
    for await (const chunk of req) {
      body += chunk;
      if (body.length > 4_000_000) {
        res.writeHead(413).end("frame too large");
        return;
      }
    }
    stats.posts += 1;
    broadcast(body.trim(), null);
    res.writeHead(204, { "access-control-allow-origin": "*" }).end();
    return;
  }

  // Static demo (also lets one server serve both, so no second process).
  try {
    const file = await staticFile(url.pathname);
    res.writeHead(200, { "content-type": MIME[extname(url.pathname)] ?? "application/octet-stream" });
    res.end(file);
  } catch {
    res.writeHead(404).end("not found");
  }
});

server.on("error", (err) => {
  if (err.code === "EADDRINUSE") {
    console.error(`port ${port} is taken. try: PORT=${port + 1} node web/relay.mjs`);
    process.exit(1);
  }
  throw err;
});

server.listen(port, () => {
  console.log(`MoonWeave relay on http://127.0.0.1:${port}`);
  console.log("open the page in two browsers, click 连接中继 in both, type in one");
});
