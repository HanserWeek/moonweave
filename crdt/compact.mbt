///|
/// Compaction: what to do about a document that is mostly graves.
///
/// Every delete leaves a tombstone behind, because a concurrent insert may have
/// used the deleted character as an anchor. On a document that has been edited
/// for a while the tombstones outnumber the text — the item slab only ever
/// grows, and so does the write-ahead log and the duplicate set.
///
/// The tombstone can be dropped the moment nothing can still point at it. That
/// is not a matter of age or of a timer: it is a *quiescence* question. If every
/// replica has applied exactly the same operations and no operation is in
/// flight, then no future operation can carry an anchor into the past, and the
/// order can be rewritten as a fresh base with identifiers nobody will ever
/// reference again.
///
/// That is what `compact` does, and why it refuses to run while a gap is open.
/// It is a coordinated rewrite, not a local optimisation:
///
/// - The visible sequence is rebuilt with identifiers `(0, i)` — client `0` is
///   reserved for the compacted base, so a base item can never collide with a
///   real client.
/// - The state vector at the moment of compaction becomes `base`: every
///   operation at or below it is already folded into the slab, so replaying one
///   is rejected from that map. This replaces the `seen` set, which is dropped.
/// - The write-ahead log, the undo and redo stacks and the tombstone field are
///   dropped. What survives is the text, its metadata and the per-client clocks.
///
/// A replica that compacts while a peer still holds pre-compaction operations
/// will park that peer's operations forever (their anchors are gone). That is
/// why the session layer only calls `compact` when every peer reports the same
/// state vector, and why `pending` becoming non-zero is the visible symptom of
/// getting it wrong.

///|
/// Fold this replica's edit history into a fresh base.
///
/// Returns `false` — and changes nothing — when the document is not quiescent
/// (something is still parked waiting for anchors), because compacting around a
/// hole would drop the operations that are supposed to fill it.

///|
/// Internal: a fresh copy of an attribute map. Compaction must not hand the same
/// map to two items, or formatting one character would format its neighbour.
fn copy_attrs(src : Map[String, (String, OpId)]) -> Map[String, (String, OpId)] {
  let out : Map[String, (String, OpId)] = Map([])
  for key, entry in src {
    out[key] = entry
  }
  out
}

///|
/// The replica id reserved for a compacted base. It has to be an id no real
/// client would pick: the operations of a base are ordinary inserts as far as the
/// wire format is concerned, so the only thing separating them from live edits is
/// this number.
let base_client : Int32 = 2147483647

///|
pub fn Doc::compact(self : Doc) -> Bool {
  if !self.pending.is_empty() {
    return false
  }
  let order : Array[Char] = []
  let formats : Array[Map[String, (String, OpId)]] = []
  let mut cur = self.head
  let mut steps = 0
  while cur != -1 {
    steps += 1
    if steps > self.slab.length() {
      break
    }
    let item = self.slab[cur]
    if !item.deleted {
      order.push(item.ch)
      formats.push(copy_attrs(item.attrs))
    }
    cur = item.right
  }
  let mark = self.state_vector()
  let n = order.length()
  let slab : Array[Item] = []
  let index : Map[OpId, Int32] = Map([])
  for i in 0..<n {
    let id : OpId = { client: base_client, seq: i, }
    let item : Item = {
      id,
      origin: if i == 0 {
        None
      } else {
        Some({ client: base_client, seq: i - 1, })
      },
      right_origin: None,
      ch: order[i],
      deleted: false,
      left: i - 1,
      right: if i + 1 == n {
        -1
      } else {
        i + 1
      },
      attrs: formats[i],
    }
    slab.push(item)
    index.set(id, i)
  }
  // Rebuild in place: the fields are plain data, so assignment keeps `self`
  // usable by every caller that already holds a reference to it.
  self.slab.clear()
  for item in slab {
    self.slab.push(item)
  }
  self.index.clear()
  for i in 0..<n {
    self.index.set(self.slab[i].id, i)
  }
  self.head = if n == 0 { -1 } else { 0 }
  self.tail = if n == 0 { -1 } else { n - 1 }
  self.visible = n
  self.seen.clear()
  self.log.clear()
  self.undo_stack.clear()
  self.redo_stack.clear()
  self.pending.clear()
  self.base.clear()
  for entry in mark {
    self.base.set(entry.0, entry.1)
  }
  // The base's own client counts too, otherwise a replica that compacted and one
  // that adopted its base would report different state vectors for the same text.
  self.base.set(base_client, if n == 0 { -1 } else { n - 1 })
  // Keep the state vector in step with the base: the clocks map is what the
  // fingerprint and the wire format read, so a folded replica must advertise the
  // base it now carries.
  if n > 0 {
    self.bump(base_client, n - 1)
  }
  self.epoch += 1
  true
}

///|
/// High-water mark of the last compaction: operations at or below it are folded
/// into the base and cannot be applied again.
pub fn Doc::base_vector(self : Doc) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  for client, seq in self.base {
    out.push((client, seq))
  }
  out
}

///|
/// Adopt another replica's base table. Rebuild paths only: a replica that was
/// reconstructed from a snapshot already carries the sender's base items, so it
/// has to remember that those items *are* the base instead of logging them again.
pub fn Doc::adopt_base(self : Doc, sv : Array[(Int32, Int32)]) -> Unit {
  self.base.clear()
  for pair in sv {
    self.base.set(pair.0, pair.1)
  }
}

///|
/// How many compactions this replica has been through. Zero means "the history
/// is still all here".
pub fn Doc::epoch(self : Doc) -> Int32 {
  self.epoch
}

///|
/// Internal: was this identifier folded into the base by an earlier compaction?
fn Doc::folded(self : Doc, id : OpId) -> Bool {
  match self.base.get(id.client) {
    Some(seq) => id.seq <= seq
    None => false
  }
}

///|
/// The operations that *are* the compacted base, reconstructed from the slab.
///
/// Compaction drops the log, so a replica that compacted has nothing to ship to
/// a peer that joined afterwards - unless the base can be rebuilt from the order
/// itself, which it can: every item knows its identifier and its anchors, and the
/// list is already in document order, so emitting them front to back reproduces a
/// sequence the receiver can integrate one item at a time.
///
/// Empty for a document that never compacted (its log is still there).
pub fn Doc::base_ops(self : Doc) -> Array[Op] {
  let out : Array[Op] = []
  let mut cur = self.head
  let mut steps = 0
  while cur != -1 {
    steps += 1
    if steps > self.slab.length() {
      break
    }
    let item = self.slab[cur]
    if !item.deleted && item.id.client == base_client {
      out.push(
        Op::Ins({
          id: item.id,
          origin: item.origin,
          right_origin: item.right_origin,
          ch: item.ch,
        }),
      )
    }
    cur = item.right
  }
  // Formatting has to travel with the base too: the mark operations that produced
  // it were folded away, so it is re-emitted as one run-length mark per attribute
  // run over the base identifiers. The reserved base client is the largest id in
  // the system, so these synthesized marks win against any stale mark a peer may
  // still hold for the same characters - a compacted base is authoritative about
  // how its own text is formatted.
  // Mark identifiers have to sit *above* the whole base, not above the characters
  // walked so far: a receiver treats everything at or below its base high-water as
  // already folded, so a mark numbered 7 in a ten-character base would be rejected
  // as duplicate. Count first, then emit.
  let mut total = 0
  let mut count = self.head
  while count != -1 {
    let item = self.slab[count]
    if !item.deleted && item.id.client == base_client {
      total += 1
    }
    count = item.right
  }
  let runs : Array[Op] = []
  let mut run_targets : Array[OpId] = []
  let mut run_attrs : Map[String, String] = Map([])
  let mut started = false
  let mut run_index = 0
  let mut walk = self.head
  while walk != -1 {
    let item = self.slab[walk]
    walk = item.right
    if item.deleted || item.id.client != base_client {
      continue
    }
    let attrs = effective_attrs(item.attrs)
    let same = started && same_attrs(run_attrs, attrs)
    if !same {
      run_index = emit_runs(runs, run_targets, run_attrs, total, run_index)
      run_targets = []
      run_attrs = attrs
      started = true
    }
    run_targets.push(item.id)
  }
  run_index = emit_runs(runs, run_targets, run_attrs, total, run_index)
  let _ = run_index
  for op in runs {
    out.push(op)
  }
  out
}

///|
/// Internal: append one mark per attribute of a finished run. Identifiers continue
/// after the base characters so a mark never collides with one of them.
fn emit_runs(
  out : Array[Op],
  targets : Array[OpId],
  attrs : Map[String, String],
  base_count : Int32,
  start : Int32,
) -> Int32 {
  let mut seq = start
  if targets.length() == 0 {
    return seq
  }
  for key, value in attrs {
    out.push(
      Op::Mark({
        id: { client: base_client, seq: base_count + seq, },
        targets,
        key,
        value,
      }),
    )
    seq += 1
  }
  seq
}

///|
/// Merge somebody else's state vector into this replica's clocks.
///
/// Used when adopting a compacted base: the operations in the frame describe the
/// text, the state vector describes what the sender considers known, and a
/// replica that only replays the first will report a *different* vector than the
/// sender for the same document. Clocks only ever move forward, so a stale or
/// hostile vector can hide operations from accounting but never delete text.
pub fn Doc::note_vector(self : Doc, sv : Array[(Int32, Int32)]) -> Unit {
  for pair in sv {
    let known = match self.clocks.get(pair.0) {
      Some(have) => have
      None => -1
    }
    if pair.1 > known {
      self.clocks[pair.0] = pair.1
    }
  }
  let mine = match self.clocks.get(self.client) {
    Some(v) => v
    None => -1
  }
  if mine >= self.clock {
    self.clock = mine + 1
  }
}

///|
/// How many items in the slab are tombstones. `tombstones()` reports the ones
/// still in the order; after a compaction there are none, and this is the number
/// that disappeared.
pub fn Doc::slab_size(self : Doc) -> Int32 {
  self.slab.length()
}

///|
/// Replace the clock table with `sv` exactly. Only for rebuild paths: a replica
/// reconstructed from another replica's snapshot must advertise *that* vector,
/// not a union with the history it just threw away — otherwise two replicas with
/// the same text report different fingerprints and look divergent forever.
pub fn Doc::adopt_state_vector(self : Doc, sv : Array[(Int32, Int32)]) -> Unit {
  self.clocks.clear()
  for pair in sv {
    self.clocks.set(pair.0, pair.1)
  }
  let mine = match self.clocks.get(self.client) {
    Some(v) => v
    None => -1
  }
  if mine >= self.clock {
    self.clock = mine + 1
  }
}

///|
/// Force the fold counter. Only for rebuild paths (a replica reconstructed from
/// another replica's snapshot must agree with it on the epoch, otherwise the two
/// will refuse to exchange deltas forever). Ordinary code should let
/// `Doc::compact` bump it.
pub fn Doc::set_epoch(self : Doc, n : Int32) -> Unit {
  self.epoch = n
}
