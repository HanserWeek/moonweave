// A MoonWeave wire-format decoder, written from docs/WIRE.md alone.
//
// This file deliberately shares nothing with the MoonBit implementation: no
// generated code, no ported helpers, no copied type definitions. It exists to
// test the only claim that matters about a format document - that a person who
// has never seen the encoder can write a decoder that reads the same bytes and
// recovers the same operations.
//
//   node tools/wire_peek.mjs <frames.hex>     # one hex frame per line
//
// Output format is the canonical dump that `moon run cmd/main -- dump` prints,
// so CI can diff the two. See docs/WIRE.md sections 3-5.

const TAG_INSERT = 0x01;
const TAG_DELETE = 0x02;
const TAG_META = 0x03;
const TAG_RUN = 0x04;
const TAG_DELRUN = 0x05;
const TAG_MARK = 0x06;

class Reader {
  constructor(bytes) {
    this.bytes = bytes;
    this.at = 0;
  }
  byte() {
    if (this.at >= this.bytes.length) throw new Error("truncated frame");
    return this.bytes[this.at++];
  }
  // Unsigned LEB128: seven bits per byte, low group first, high bit continues.
  uvarint() {
    let result = 0;
    let shift = 0;
    for (;;) {
      const b = this.byte();
      result += (b & 0x7f) * Math.pow(2, shift);
      if ((b & 0x80) === 0) return result;
      shift += 7;
      if (shift > 35) throw new Error("varint too long");
    }
  }
  // Signed LEB128: zig-zag first, so small negative values stay one byte.
  svarint() {
    const raw = this.uvarint();
    return raw % 2 === 0 ? raw / 2 : -(raw + 1) / 2;
  }
  char() {
    const code = this.uvarint();
    if (code > 0x10ffff) throw new Error(`codepoint out of range: ${code}`);
    return code;
  }
  string() {
    const n = this.uvarint();
    let out = "";
    for (let i = 0; i < n; i++) out += String.fromCodePoint(this.char());
    return out;
  }
  // An optional anchor: a flag byte, then clientIndex + seq when present.
  anchor() {
    const flag = this.byte();
    if (flag === 0) return null;
    if (flag !== 1) throw new Error(`bad anchor flag ${flag}`);
    const clientIndex = this.uvarint();
    const seq = this.uvarint();
    return { clientIndex, seq };
  }
}

const hex4 = (code) => code.toString(16).toUpperCase().padStart(4, "0");

function decodeFrame(hex) {
  const bytes = Uint8Array.from(hex.trim().match(/.{1,2}/g).map((b) => parseInt(b, 16)));
  const r = new Reader(bytes);
  if (r.byte() !== 0x4d || r.byte() !== 0x57) throw new Error("bad magic");
  const version = r.byte();
  // Version 2 added TAG_MARK. A v1 frame can only contain the ops that existed
  // then, so both versions decode with the same loop below.
  if (version !== 1 && version !== 2) throw new Error(`unsupported version ${version}`);
  const kindByte = r.byte();
  if (kindByte > 1) throw new Error(`bad kind ${kindByte}`);
  const kind = kindByte === 1 ? "snapshot" : "delta";

  // The client table: ascending client ids, referenced by 1-byte index later.
  const clients = [];
  const clientCount = r.uvarint();
  for (let i = 0; i < clientCount; i++) clients.push(r.uvarint());
  const clientOf = (index) => {
    if (index >= clients.length) throw new Error(`client index ${index} out of table`);
    return clients[index];
  };

  const stateVector = [];
  if (kind === "snapshot") {
    const n = r.uvarint();
    for (let i = 0; i < n; i++) {
      const index = r.uvarint();
      stateVector.push([clientOf(index), r.uvarint()]);
    }
  }

  // seqDelta is relative to the last seq seen *in this frame* for that client.
  // Anchors arrive as client-table indices; resolve them to real ids for output.
  const resolve = (a) => (a === null ? null : { client: clientOf(a.clientIndex), seq: a.seq });
  const last = new Map();
  const nextSeq = (clientIndex) => {
    const base = last.has(clientIndex) ? last.get(clientIndex) : -1;
    const seq = base + 1 + r.svarint();
    last.set(clientIndex, seq);
    return seq;
  };

  const ops = [];
  const insert = (client, seq, left, right, code) => {
    ops.push({
      kind: "INS",
      client,
      seq,
      left,
      right,
      code,
    });
  };

  // opCount counts *operations*, not records: a run record covers several, so
  // the loop runs until that many operations have been produced.
  const opCount = r.uvarint();
  while (ops.length < opCount) {
    const tag = r.byte();
    switch (tag) {
      case TAG_INSERT: {
        const clientIndex = r.uvarint();
        const seq = nextSeq(clientIndex);
        const left = r.anchor();
        const right = r.anchor();
        insert(clientOf(clientIndex), seq, resolve(left), resolve(right), r.char());
        break;
      }
      case TAG_RUN: {
        const clientIndex = r.uvarint();
        const seq = nextSeq(clientIndex);
        const left = r.anchor();
        const right = r.anchor();
        const count = r.uvarint();
        const client = clientOf(clientIndex);
        // Only the first character carries anchors; the rest chain off it.
        let prev = left;
        for (let k = 0; k < count; k++) {
          insert(client, seq + k, resolve(prev), resolve(right), r.char());
          prev = { clientIndex, seq: seq + k };
        }
        last.set(clientIndex, seq + count - 1);
        break;
      }
      case TAG_DELETE: {
        const clientIndex = r.uvarint();
        const seq = nextSeq(clientIndex);
        const targetClientIndex = r.uvarint();
        ops.push({
          kind: "DEL",
          client: clientOf(clientIndex),
          seq,
          targetClient: clientOf(targetClientIndex),
          targetSeq: r.uvarint(),
        });
        break;
      }
      case TAG_DELRUN: {
        const clientIndex = r.uvarint();
        const seq = nextSeq(clientIndex);
        const targetClientIndex = r.uvarint();
        const targetSeq = r.uvarint();
        const count = r.uvarint();
        const client = clientOf(clientIndex);
        const targetClient = clientOf(targetClientIndex);
        for (let k = 0; k < count; k++) {
          ops.push({
            kind: "DEL",
            client,
            seq: seq + k,
            targetClient,
            targetSeq: targetSeq + k,
          });
        }
        last.set(clientIndex, seq + count - 1);
        break;
      }
      case TAG_META: {
        const ts = r.uvarint();
        const clientIndex = r.uvarint();
        ops.push({
          kind: "META",
          ts,
          client: clientOf(clientIndex),
          key: r.string(),
          value: r.string(),
        });
        break;
      }
      case TAG_MARK: {
        // A mark names the characters it applies to by identity, not by range,
        // so the targets are absolute (client, seq) pairs. An empty value means
        // "remove this key" - still a real operation, not an absence.
        const clientIndex = r.uvarint();
        const seq = nextSeq(clientIndex);
        const key = r.string();
        const value = r.string();
        const targetCount = r.uvarint();
        const targets = [];
        for (let k = 0; k < targetCount; k++) {
          targets.push({ client: clientOf(r.uvarint()), seq: r.uvarint() });
        }
        ops.push({
          kind: "MARK",
          client: clientOf(clientIndex),
          seq,
          key,
          value,
          targets,
        });
        break;
      }
      default:
        throw new Error(`unknown op tag 0x${tag.toString(16)}`);
    }
  }
  if (ops.length !== opCount) {
    throw new Error(`frame declared ${opCount} operations, decoded ${ops.length}`);
  }
  if (r.at !== bytes.length) throw new Error(`${bytes.length - r.at} trailing bytes`);
  return { kind, stateVector, ops };
}

const anchorText = (a) => (a === null ? "none" : `${a.client}:${a.seq}`);

function printFrame(frame) {
  console.log(`FRAME kind=${frame.kind} ops=${frame.ops.length}`);
  if (frame.kind === "snapshot") {
    console.log("SV " + frame.stateVector.map(([c, s]) => `${c}:${s}`).join(","));
  }
  for (const op of frame.ops) {
    if (op.kind === "INS") {
      console.log(
        `INS client=${op.client} seq=${op.seq} left=${anchorText(op.left)} right=${anchorText(op.right)} char=U+${hex4(op.code)}`,
      );
    } else if (op.kind === "DEL") {
      console.log(
        `DEL client=${op.client} seq=${op.seq} target=${op.targetClient}:${op.targetSeq}`,
      );
    } else if (op.kind === "MARK") {
      console.log(
        `MARK client=${op.client} seq=${op.seq} key=${op.key} value=${op.value} targets=${op.targets.length}`,
      );
    } else {
      console.log(`META ts=${op.ts} client=${op.client} key=${op.key} value=${op.value}`);
    }
  }
}

const path = process.argv[2];
if (!path) {
  console.error("usage: node tools/wire_peek.mjs <frames.hex>");
  process.exit(2);
}
const { readFileSync } = await import("node:fs");
// Windows PowerShell redirection writes UTF-16; accept that, a UTF-8 BOM, or
// plain ASCII hex, because all three are what a hurried reader will produce.
const rawBytes = readFileSync(path);
const text =
  rawBytes[0] === 0xff && rawBytes[1] === 0xfe
    ? rawBytes.subarray(2).toString("utf16le")
    : rawBytes.toString("utf8");
const lines = text
  .replace(/^\uFEFF/, "")
  .split(/\r?\n/)
  .map((l) => l.trim())
  .filter((l) => l !== "");
for (const line of lines) printFrame(decodeFrame(line));
