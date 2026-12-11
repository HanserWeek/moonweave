///|
/// MoonWeave binary wire format - encoder half.
///
/// Frame layout (all integers are LEB128 varints unless noted):
///
/// ```text
/// "MW"                 2 bytes magic
/// version              1 byte  (currently 1)
/// kind                 1 byte  (0 delta, 1 snapshot)
/// client table         count, then count client ids
/// state vector         snapshot only: count, then count pairs (client index, seq)
/// operation count      count
/// operations           see below
/// ```
///
/// Operation layout:
///
/// ```text
/// insert  tag 1, client index, signed seq delta, left anchor, right anchor, char
/// delete  tag 2, client index, signed seq delta, target client index, target seq
/// meta    tag 3, lamport ts, client index, key, value
/// anchor  flag 0 = none, flag 1 + client index + absolute seq
/// ```
///
/// The sequence of a replica is stored as a *delta* against the previous
/// operation of that replica. Normal typing produces `+1` every time, which
/// zig-zags to the single byte `0x02`; a client that is out of order still
/// encodes correctly because the delta is signed.
pub const MAGIC_0 : Int32 = 0x4D

///|
pub const MAGIC_1 : Int32 = 0x57

///|
pub const VERSION : Int32 = 2

///|
pub const KIND_DELTA : Int32 = 0

///|
pub const KIND_SNAPSHOT : Int32 = 1

///|
pub const TAG_INSERT : Int32 = 1

///|
pub const TAG_DELETE : Int32 = 2

///|
pub const TAG_META : Int32 = 3

///|
/// A typing run: `n` characters typed one after another at the same spot.
pub const TAG_RUN : Int32 = 4

///|
/// A deletion sweep: `n` consecutive characters removed.
pub const TAG_DELRUN : Int32 = 5

///|
/// A formatting mark: client index, signed seq delta, key, value, then `n`
/// targets as (client index, absolute seq). Version 2 of the format; version 1
/// frames simply never contain it.
pub const TAG_MARK : Int32 = 6

///|
pub const FLAG_NONE : Int32 = 0

///|
pub const FLAG_SOME : Int32 = 1

///|
/// Which kind of frame was decoded.
#derive(Debug, Eq)
pub(all) enum FrameKind {
  Delta
  Snapshot
}

///|
/// A decoded frame.
pub(all) struct Frame {
  kind : FrameKind
  ops : Array[@crdt.Op]
  state_vector : Array[(Int32, Int32)]
}

///|
/// Index of `client` in the frame's client table, or `-1`.
fn client_index(clients : Array[Int32], client : Int32) -> Int32 {
  for i in 0..<clients.length() {
    if clients[i] == client {
      return i
    }
  }
  -1
}

///|
/// Every replica id referenced by `ops`, ascending - the frame client table,
/// so that each occurrence on the wire costs a small index instead of a number.
pub fn collect_clients(ops : Array[@crdt.Op]) -> Array[Int32] {
  collect_clients_with(ops, [])
}

///|
/// Every replica id referenced by `ops` *or* named in `extra` (the frame's state
/// vector), ascending. The state vector is written as indices into this table,
/// so a client that only appears in the vector still needs a slot.
pub fn collect_clients_with(
  ops : Array[@crdt.Op],
  extra : Array[(Int32, Int32)],
) -> Array[Int32] {
  let seen : Map[Int32, Unit] = Map([])
  let out : Array[Int32] = []
  let note = fn(id : @crdt.OpId) {
    if !seen.contains(id.client) {
      seen[id.client] = ()
      out.push(id.client)
    }
  }
  for op in ops {
    match op.as_insert() {
      Some(ins) => {
        match ins.origin {
          Some(id) => note(id)
          None => ()
        }
        match ins.right_origin {
          Some(id) => note(id)
          None => ()
        }
      }
      None => ()
    }
    match op.as_insert() {
      Some(ins) =>
        if !seen.contains(ins.id.client) {
          seen[ins.id.client] = ()
          out.push(ins.id.client)
        }
      None => ()
    }
    match op.as_delete() {
      Some(del) => {
        if !seen.contains(del.by.client) {
          seen[del.by.client] = ()
          out.push(del.by.client)
        }
        if !seen.contains(del.target.client) {
          seen[del.target.client] = ()
          out.push(del.target.client)
        }
      }
      None => ()
    }
    match op.as_meta() {
      Some(entry) =>
        if !seen.contains(entry.client) {
          seen[entry.client] = ()
          out.push(entry.client)
        }
      None => ()
    }
    match op.as_mark() {
      Some(mark) => {
        if !seen.contains(mark.id.client) {
          seen[mark.id.client] = ()
          out.push(mark.id.client)
        }
        for target in mark.targets {
          if !seen.contains(target.client) {
            seen[target.client] = ()
            out.push(target.client)
          }
        }
      }
      None => ()
    }
  }
  for pair in extra {
    if !seen.contains(pair.0) {
      seen[pair.0] = ()
      out.push(pair.0)
    }
  }
  out.sort_by(fn(a, b) { a - b })
  out
}

///|
fn write_anchor(
  out : Array[Byte],
  clients : Array[Int32],
  anchor : @crdt.OpId?,
) -> Unit {
  match anchor {
    None => push_uvarint(out, FLAG_NONE)
    Some(id) => {
      push_uvarint(out, FLAG_SOME)
      push_uvarint(out, client_index(clients, id.client))
      push_uvarint(out, id.seq)
    }
  }
}

///|
fn write_op(
  out : Array[Byte],
  clients : Array[Int32],
  last : Array[Int32],
  op : @crdt.Op,
) -> Unit {
  match op.as_insert() {
    Some(ins) => {
      out.push(TAG_INSERT.to_byte())
      let ci = client_index(clients, ins.id.client)
      push_uvarint(out, ci)
      push_svarint(out, ins.id.seq - last[ci] - 1)
      last[ci] = ins.id.seq
      write_anchor(out, clients, ins.origin)
      write_anchor(out, clients, ins.right_origin)
      push_char(out, ins.ch)
    }
    None => ()
  }
  match op.as_delete() {
    Some(del) => {
      out.push(TAG_DELETE.to_byte())
      let ci = client_index(clients, del.by.client)
      push_uvarint(out, ci)
      push_svarint(out, del.by.seq - last[ci] - 1)
      last[ci] = del.by.seq
      push_uvarint(out, client_index(clients, del.target.client))
      push_uvarint(out, del.target.seq)
    }
    None => ()
  }
  match op.as_meta() {
    Some(entry) => {
      out.push(TAG_META.to_byte())
      push_uvarint(out, entry.ts)
      push_uvarint(out, client_index(clients, entry.client))
      push_string(out, entry.key)
      push_string(out, entry.value)
    }
    None => ()
  }
  match op.as_mark() {
    Some(mark) => {
      out.push(TAG_MARK.to_byte())
      let ci = client_index(clients, mark.id.client)
      push_uvarint(out, ci)
      push_svarint(out, mark.id.seq - last[ci] - 1)
      last[ci] = mark.id.seq
      push_string(out, mark.key)
      push_string(out, mark.value)
      push_uvarint(out, mark.targets.length())
      for target in mark.targets {
        push_uvarint(out, client_index(clients, target.client))
        push_uvarint(out, target.seq)
      }
    }
    None => ()
  }
}

///|
/// Encode a frame.
pub fn encode_frame(
  ops : Array[@crdt.Op],
  kind : FrameKind,
  sv : Array[(Int32, Int32)],
) -> Array[Byte] {
  let out : Array[Byte] = []
  out.push(MAGIC_0.to_byte())
  out.push(MAGIC_1.to_byte())
  out.push(VERSION.to_byte())
  out.push(
    (match kind {
      Delta => KIND_DELTA
      Snapshot => KIND_SNAPSHOT
    }).to_byte(),
  )
  // The state vector is written as client *indices*, so every client it names
  // has to be in the table even if no operation in this frame mentions it. A
  // compiled document is exactly that case: its base folded away the operations
  // of clients that the state vector still has to report.
  let clients = collect_clients_with(ops, sv)
  push_uvarint(out, clients.length())
  for client in clients {
    push_uvarint(out, client)
  }
  match kind {
    Delta => ()
    Snapshot => {
      push_uvarint(out, sv.length())
      for pair in sv {
        push_uvarint(out, client_index(clients, pair.0))
        push_uvarint(out, pair.1)
      }
    }
  }
  push_uvarint(out, ops.length())
  let last : Array[Int32] = []
  for _ in clients {
    last.push(-1)
  }
  let mut i = 0
  while i < ops.length() {
    let mut run = 1
    match ops[i].as_insert() {
      Some(_) => run = insert_run_length(ops, i)
      None => ()
    }
    if run >= 2 {
      write_insert_run(out, clients, last, ops, i, run)
      i = i + run
    } else {
      let mut del_run = 1
      match ops[i].as_delete() {
        Some(_) => del_run = delete_run_length(ops, i)
        None => ()
      }
      if del_run >= 2 {
        write_delete_run(out, clients, last, ops, i, del_run)
        i = i + del_run
      } else {
        write_op(out, clients, last, ops[i])
        i = i + 1
      }
    }
  }
  out
}

///|
fn same_anchor(a : @crdt.OpId?, b : @crdt.OpId?) -> Bool {
  match (a, b) {
    (None, None) => true
    (Some(x), Some(y)) => x.client == y.client && x.seq == y.seq
    _ => false
  }
}

///|
/// How many consecutive insert operations form a single typing run: same replica,
/// consecutive sequence numbers, each character anchored on the one before it and
/// sharing the same right origin. Typing produces this shape for every keystroke,
/// which is what makes run encoding effective.
fn insert_run_length(ops : Array[@crdt.Op], start : Int32) -> Int32 {
  let mut n = 1
  let mut growing = true
  while growing && start + n < ops.length() {
    let prev = ops[start + n - 1].as_insert()
    let cur = ops[start + n].as_insert()
    let ok = match (prev, cur) {
      (Some(p), Some(c)) =>
        c.id.client == p.id.client &&
        c.id.seq == p.id.seq + 1 &&
        same_anchor(c.origin, Some(p.id)) &&
        same_anchor(c.right_origin, p.right_origin)
      _ => false
    }
    if ok {
      n = n + 1
    } else {
      growing = false
    }
  }
  n
}

///|
/// How many consecutive delete operations form one deletion sweep: same author,
/// consecutive sequence numbers, consecutive targets.
fn delete_run_length(ops : Array[@crdt.Op], start : Int32) -> Int32 {
  let mut n = 1
  let mut growing = true
  while growing && start + n < ops.length() {
    let prev = ops[start + n - 1].as_delete()
    let cur = ops[start + n].as_delete()
    let ok = match (prev, cur) {
      (Some(p), Some(c)) =>
        c.by.client == p.by.client &&
        c.by.seq == p.by.seq + 1 &&
        c.target.client == p.target.client &&
        c.target.seq == p.target.seq + 1
      _ => false
    }
    if ok {
      n = n + 1
    } else {
      growing = false
    }
  }
  n
}

///|
fn write_insert_run(
  out : Array[Byte],
  clients : Array[Int32],
  last : Array[Int32],
  ops : Array[@crdt.Op],
  start : Int32,
  count : Int32,
) -> Unit {
  let first = ops[start].as_insert().unwrap()
  out.push(TAG_RUN.to_byte())
  let ci = client_index(clients, first.id.client)
  push_uvarint(out, ci)
  push_svarint(out, first.id.seq - last[ci] - 1)
  last[ci] = first.id.seq + count - 1
  write_anchor(out, clients, first.origin)
  write_anchor(out, clients, first.right_origin)
  push_uvarint(out, count)
  for k in 0..<count {
    let op = ops[start + k].as_insert().unwrap()
    push_char(out, op.ch)
  }
}

///|
fn write_delete_run(
  out : Array[Byte],
  clients : Array[Int32],
  last : Array[Int32],
  ops : Array[@crdt.Op],
  start : Int32,
  count : Int32,
) -> Unit {
  let first = ops[start].as_delete().unwrap()
  out.push(TAG_DELRUN.to_byte())
  let ci = client_index(clients, first.by.client)
  push_uvarint(out, ci)
  push_svarint(out, first.by.seq - last[ci] - 1)
  last[ci] = first.by.seq + count - 1
  push_uvarint(out, client_index(clients, first.target.client))
  push_uvarint(out, first.target.seq)
  push_uvarint(out, count)
}

///|
/// Encode a delta: only the operations a peer is missing.
pub fn encode_delta(ops : Array[@crdt.Op]) -> Array[Byte] {
  encode_frame(ops, Delta, [])
}

///|
/// Encode a full snapshot of a document: its state vector plus every operation
/// it has integrated. Because the operation log *is* the document, a snapshot is
/// self-contained and needs no schema versioning beyond the frame version.
pub fn encode_snapshot(doc : @crdt.Doc) -> Array[Byte] {
  // Metadata lives in its own map, not in the operation log, so it has to be
  // appended explicitly - a snapshot that forgot it would reopen a document with
  // the right text and the wrong cursors.
  let with_meta = doc.ops()
  let logged : Map[String, Unit] = Map([])
  for op in with_meta {
    match op.as_meta() {
      Some(entry) => logged[entry.key] = ()
      None => ()
    }
  }
  for op in doc.meta_ops() {
    match op.as_meta() {
      Some(meta) => if !logged.contains(meta.key) { with_meta.push(op) }
      None => ()
    }
  }
  encode_frame(with_meta, Snapshot, doc.state_vector())
}

///|
/// Lowercase hexadecimal dump, used by the CLI and by protocol tests.
pub fn to_hex(data : Array[Byte]) -> String {
  let chars : Array[Char] = []
  for byte in data {
    let v = byte.to_int()
    let hi = v / 16
    let lo = v % 16
    chars.push(hex_digit(hi))
    chars.push(hex_digit(lo))
  }
  String::from_array(chars)
}

///|
fn hex_digit(v : Int32) -> Char {
  if v < 10 {
    (48 + v).unsafe_to_char()
  } else {
    (87 + v).unsafe_to_char()
  }
}
