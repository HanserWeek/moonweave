///|
/// A character slot inside the document order.
///
/// Items live in a flat `slab` and are threaded into a doubly linked list by
/// index. Nothing is ever moved or removed, so an `OpId` keeps pointing at the
/// same slot for the whole life of the document 鈥?that is what lets a replica
/// integrate an operation that was generated minutes ago while offline.
///
/// `deleted` items stay in the order as tombstones; `left`/`right` are the
/// neighbours in document order, `-1` meaning "no neighbour".
pub struct Item {
  id : OpId
  origin : OpId?
  right_origin : OpId?
  ch : Char
  mut deleted : Bool
  mut left : Int32
  mut right : Int32
  /// Formatting attributes of this character: key -> (value, the mark that set it).
  /// The mark identifier is what makes concurrent formatting converge: the larger
  /// identifier wins per character and per key, whatever the arrival order.
  attrs : Map[String, (String, OpId)]
}

///|
/// A replicated text document.
///
/// Create one per replica with a unique `client` id. Local edits return the
/// generated operations so they can be shipped to peers; remote operations are
/// handed to `apply_op`, which never blocks: operations whose anchors have not
/// arrived yet are parked and integrated the moment the gap closes.
pub struct Doc {
  client : Int32
  mut clock : Int32
  mut lamport : Int32
  slab : Array[Item]
  mut head : Int32
  mut tail : Int32
  index : Map[OpId, Int32]
  seen : Map[OpId, Unit]
  log : Array[Op]
  clocks : Map[Int32, Int32]
  meta : Map[String, MetaOp]
  pending : Array[Op]
  /// Visible character count, kept in step with `integrate_ins` /
  /// `integrate_del` so typing does not walk the whole order per keystroke.
  mut visible : Int32
  /// Local edit history for undo/redo, see `undo.mbt`. Only operations this
  /// replica produced are recorded: undoing somebody else's typing is not an
  /// edit, it is a delete, and the user has to ask for it explicitly.
  undo_stack : Array[Action]
  redo_stack : Array[Action]
  /// `false` while the undo machinery itself is generating operations, so an
  /// undo does not record the inverse of its own inverse.
  mut recording : Bool
  /// High-water mark of the last compaction, per client. Operations at or below
  /// it are already folded into the slab, so a duplicate copy is rejected from
  /// this map instead of from the (now empty) `seen` set. See `compact.mbt`.
  base : Map[Int32, Int32]
  /// How many times this replica has folded its history away. Zero for a
  /// document that still carries its full edit log.
  mut epoch : Int32
}

///|
/// Create an empty document owned by replica `client`.
pub fn Doc::new(client : Int32) -> Doc {
  {
    client,
    clock: 0,
    lamport: 0,
    slab: [],
    head: -1,
    tail: -1,
    index: Map([]),
    seen: Map([]),
    log: [],
    clocks: Map([]),
    meta: Map([]),
    pending: [],
    visible: 0,
    undo_stack: [],
    redo_stack: [],
    recording: true,
    base: Map([]),
    epoch: 0,
  }
}

///|
/// Identifier of the replica that generates local edits for this document.
pub fn Doc::replica(self : Doc) -> Int32 {
  self.client
}

///|
/// Lamport clock, used to order metadata (cursors, titles, user names).
pub fn Doc::lamport(self : Doc) -> Int32 {
  self.lamport
}

///|
/// Number of characters currently visible in the document.
pub fn Doc::len(self : Doc) -> Int32 {
  self.visible
}

///|
/// Number of tombstones kept for ordering. Useful to decide when a snapshot
/// rewrite is worth it.
pub fn Doc::tombstones(self : Doc) -> Int32 {
  self.slab.length() - self.visible
}

///|
/// The full item order, tombstones included, one entry per slot: `client:seq=c`
/// for live text and `client:seq=-` for a tombstone.
///
/// Handy when a merge looks wrong: two replicas that hold the same operations
/// must print the same array.
pub fn Doc::order(self : Doc) -> Array[String] {
  let out : Array[String] = []
  let mut cur = self.head
  while cur != -1 {
    let item = self.slab[cur]
    let slot = item.id.client.to_string() + ":" + item.id.seq.to_string()
    if item.deleted {
      out.push(slot + "=-")
    } else {
      out.push(slot + "=" + item.ch.to_string())
    }
    cur = item.right
  }
  out
}

///|
/// The visible text.
pub fn Doc::text(self : Doc) -> String {
  let out = StringBuilder()
  let mut cur = self.head
  while cur != -1 {
    let item = self.slab[cur]
    if !item.deleted {
      out.write_char(item.ch)
    }
    cur = item.right
  }
  out.to_string()
}

///|
/// Visible character at `pos`, `None` when out of range.
pub fn Doc::char_at(self : Doc, pos : Int32) -> Char? {
  match self.visible_index(pos) {
    -1 => None
    i => Some(self.slab[i].ch)
  }
}

///|
/// Internal: list index of the `pos`-th visible character, `-1` when absent.
fn Doc::visible_index(self : Doc, pos : Int32) -> Int32 {
  let mut cur = self.head
  let mut seen = 0
  while cur != -1 {
    if !self.slab[cur].deleted {
      if seen == pos {
        return cur
      }
      seen += 1
    }
    cur = self.slab[cur].right
  }
  -1
}

///|
/// Internal: the neighbours of insertion point `pos`, as list indices, `-1` for
/// "no neighbour".
///
/// Neighbours are *items*, tombstones included: the right neighbour is the
/// immediate successor in the item order, exactly like the left one. Anchoring
/// on the immediate successor keeps two insertions at the same visible position
/// distinguishable, which is what makes the merge order independent.
fn Doc::locate(self : Doc, pos : Int32) -> (Int32, Int32) {
  if pos <= 0 {
    return (-1, self.head)
  }
  let mut cur = self.head
  let mut seen = 0
  while cur != -1 {
    if !self.slab[cur].deleted {
      if seen == pos - 1 {
        return (cur, self.slab[cur].right)
      }
      seen += 1
    }
    cur = self.slab[cur].right
  }
  (-1, self.head)
}

///|
/// Internal: mint the next identifier for this replica.
fn Doc::next_id(self : Doc) -> OpId {
  let id = OpId::new(self.client, self.clock)
  self.clock = self.clock + 1
  id
}

///|
/// Internal: remember the highest sequence seen for a replica.
fn Doc::bump(self : Doc, client : Int32, seq : Int32) -> Unit {
  match self.clocks.get(client) {
    Some(v) => if seq > v { self.clocks[client] = seq }
    None => self.clocks[client] = seq
  }
}

///|
/// Insert `text` at visible position `pos`, clamped to the current length.
///
/// Returns the generated operations in document order; ship them to peers as a
/// single batch, or merge them into an existing batch.
pub fn Doc::insert(self : Doc, pos : Int32, text : String) -> Array[Op] {
  let p = if pos < 0 { 0 } else if pos > self.len() { self.len() } else { pos }
  // Appending at the end is the common case while typing: the last item in
  // the order is the anchor, so no walk over the document is needed.
  let (left_idx, right_idx) = if p == self.visible {
    (self.tail, -1)
  } else {
    self.locate(p)
  }
  let right_origin = if right_idx == -1 {
    None
  } else {
    Some(self.slab[right_idx].id)
  }
  let mut origin = if left_idx == -1 {
    None
  } else {
    Some(self.slab[left_idx].id)
  }
  let ops : Array[Op] = []
  for ch in text {
    let ins : InsertOp = { id: self.next_id(), origin, right_origin, ch, }
    let _ = self.integrate_ins(ins)
    ops.push(Op::Ins(ins))
    origin = Some(ins.id)
  }
  self.record_add(ops)
  ops
}

///|
/// Delete `count` characters starting at visible position `pos`. Out of range
/// positions are clamped; deleting nothing is a no-op.
pub fn Doc::delete(self : Doc, pos : Int32, count : Int32) -> Array[Op] {
  let ops : Array[Op] = []
  if count <= 0 {
    return ops
  }
  let p = if pos < 0 { 0 } else { pos }
  let mut n = 0
  let removed : Array[RmSlot] = []
  while n < count {
    let idx = self.visible_index(p)
    if idx == -1 {
      break
    }
    let target = self.slab[idx].id
    // Anchors are captured before the tombstone is installed: they are the
    // neighbour identifiers a later undo has to re-anchor on, and they stay
    // valid forever because nothing is ever removed from the order.
    let left_of = if self.slab[idx].left == -1 {
      None
    } else {
      Some(self.slab[self.slab[idx].left].id)
    }
    let right_of = if self.slab[idx].right == -1 {
      None
    } else {
      Some(self.slab[self.slab[idx].right].id)
    }
    let del : DeleteOp = { target, by: self.next_id(), }
    let _ = self.integrate_del(del)
    ops.push(Op::Del(del))
    removed.push({ id: target, left: left_of, right: right_of, })
    n += 1
  }
  self.record_remove(removed)
  ops
}

///|
/// Set a last-writer-wins metadata slot (cursor, title, user name, ...).
pub fn Doc::set_meta(self : Doc, key : String, value : String) -> Op {
  let entry : MetaOp = { key, value, ts: self.lamport, client: self.client, }
  self.lamport = self.lamport + 1
  let _ = self.integrate_meta(entry)
  Op::Meta(entry)
}

///|
/// Install a metadata value taken from a snapshot, without minting a new
/// operation or touching the Lamport clock. Used when a document is rebuilt
/// from bytes that already carry the winning entry.
pub fn Doc::meta_restore(self : Doc, key : String, value : String) -> Unit {
  self.meta[key] = { key, value, ts: self.lamport, client: self.client, }
}

///|
/// Current value of a metadata slot.
pub fn Doc::meta(self : Doc, key : String) -> String? {
  match self.meta.get(key) {
    None => None
    Some(entry) => Some(entry.value)
  }
}

///|
/// Every metadata key present in the document, sorted for deterministic output.
pub fn Doc::meta_keys(self : Doc) -> Array[String] {
  let keys : Array[String] = []
  for key, _ in self.meta {
    keys.push(key)
  }
  keys.sort_by(fn(a, b) { compare_string(a, b) })
  keys
}

///|
/// Deterministic string comparison used to keep iteration order stable.
fn compare_string(a : String, b : String) -> Int32 {
  let x = a.to_array()
  let y = b.to_array()
  let mut i = 0
  while i < x.length() && i < y.length() {
    let d = x[i].to_int() - y[i].to_int()
    if d != 0 {
      return d
    }
    i += 1
  }
  x.length() - y.length()
}

///|
/// Apply one remote operation. Returns `true` when the operation's effect is
/// reflected by the document (applied now, or already present, which makes
/// replication idempotent), `false` when it is parked waiting for its anchors.
pub fn Doc::apply_op(self : Doc, op : Op) -> Bool {
  if self.integrate_op(op) {
    let _ = self.flush_pending()
    true
  } else {
    self.pending.push(op)
    false
  }
}

///|
/// Apply a batch, returning how many operations were integrated immediately.
/// Parked operations are retried automatically; `pending` reports what is left.
pub fn Doc::apply_batch(self : Doc, ops : Array[Op]) -> Int32 {
  let mut applied = 0
  for op in ops {
    if self.integrate_op(op) {
      applied += 1
    } else {
      self.pending.push(op)
    }
  }
  let _ = self.flush_pending()
  applied
}

///|
/// `true` when this replica already holds the operation, so shipping it again
/// would be wasted bytes.
///
/// This is the correctness-critical companion to `state_vector`: a state vector
/// is a per-replica high-water mark, and a high-water mark cannot express a hole.
/// A replica that received `b:42` before `b:10..41` (a dropped frame, a peer that
/// shipped a single operation, a snapshot taken mid-stream) advertises "I know b
/// up to 42" and every later `ops_since` silently skips the 32 operations it is
/// still missing. Asking "do you have *this* operation" cannot be fooled that
/// way.
pub fn Doc::has_op(self : Doc, op : Op) -> Bool {
  match op {
    Ins(ins) =>
      if self.folded(ins.id) {
        true
      } else {
        self.seen.contains(ins.id)
      }
    Del(del) =>
      if self.folded(del.by) {
        true
      } else {
        self.seen.contains(del.by)
      }
    Meta(entry) =>
      match self.meta.get(entry.key) {
        Some(have) =>
          have.ts > entry.ts ||
          (have.ts == entry.ts && have.client >= entry.client)
        None => false
      }
    Mark(mark) =>
      if self.folded(mark.id) {
        true
      } else {
        self.seen.contains(mark.id)
      }
  }
}

///|
/// Operations of this replica that `target` does not hold yet.
///
/// O(log) per operation, no bandwidth assumptions: this is what `Session::sync`
/// uses, so a hole in the peer's state vector is repaired on the next exchange
/// instead of becoming permanent divergence.
pub fn Doc::missing_ops(self : Doc, target : Doc) -> Array[Op] {
  let out : Array[Op] = []
  for op in self.ops() {
    if !target.has_op(op) {
      out.push(op)
    }
  }
  out
}

///|
/// How many operations are waiting for missing anchors.
pub fn Doc::pending(self : Doc) -> Int32 {
  self.pending.length()
}

///|
/// Retry parked operations until no progress is made. Returns the number that
/// became integrable.
pub fn Doc::flush_pending(self : Doc) -> Int32 {
  let mut applied = 0
  let mut progress = true
  while progress {
    progress = false
    let keep : Array[Op] = []
    for op in self.pending {
      if self.integrate_op(op) {
        applied += 1
        progress = true
      } else {
        keep.push(op)
      }
    }
    self.pending.clear()
    for op in keep {
      self.pending.push(op)
    }
  }
  applied
}

///|
/// Internal: integrate without parking. `true` means the effect is present.
fn Doc::integrate_op(self : Doc, op : Op) -> Bool {
  match op {
    Ins(ins) => self.integrate_ins(ins)
    Del(del) => self.integrate_del(del)
    Meta(entry) => {
      let _ = self.integrate_meta(entry)
      true
    }
    Mark(mark) => self.integrate_mark(mark)
  }
}

///|
/// Internal: are both anchors of `ins` already in the document?
fn Doc::anchors_ready(self : Doc, ins : InsertOp) -> Bool {
  let left_ok = match ins.origin {
    None => true
    Some(id) => self.index.contains(id)
  }
  let right_ok = match ins.right_origin {
    None => true
    Some(id) => self.index.contains(id)
  }
  left_ok && right_ok
}

///|
/// Internal: the YATA integration step 鈥?the heart of the engine.
///
/// The insertion point always starts right after `origin`. Then the candidate
/// window is scanned: while the next item was also inserted against the same
/// origin (or against an item we just walked over, i.e. it is a sibling of our
/// position), the two inserts are concurrent and have to be ordered. The
/// ordering rule is *higher client id goes first*, and because it only looks at
/// identifiers it is total, antisymmetric and transitive 鈥?so every replica
/// derives the same order without a coordinator.
fn Doc::integrate_ins(self : Doc, ins : InsertOp) -> Bool {
  if self.folded(ins.id) {
    return true
  }
  if self.seen.contains(ins.id) {
    return true
  }
  if !self.anchors_ready(ins) {
    return false
  }
  let origin_idx = match ins.origin {
    None => -1
    Some(id) => self.index.get(id).unwrap()
  }
  let right_idx = match ins.right_origin {
    None => -1
    Some(id) => self.index.get(id).unwrap()
  }
  let mut left = origin_idx
  let mut cur = if origin_idx == -1 {
    self.head
  } else {
    self.slab[origin_idx].right
  }
  let conflicting : Map[Int32, Unit] = Map([])
  let before_origin : Map[Int32, Unit] = Map([])
  while cur != -1 && cur != right_idx {
    before_origin[cur] = ()
    conflicting[cur] = ()
    let other = self.slab[cur]
    if opt_eq(other.origin, ins.origin) {
      if opid_lt(other.id, ins.id) {
        left = cur
        conflicting.clear()
      } else if opt_eq(ins.right_origin, other.right_origin) {
        break
      }
    } else if self.origin_before(other, before_origin) {
      let anchor = match other.origin {
        None => -1
        Some(id) => self.index.get(id).unwrap()
      }
      if !conflicting.contains(anchor) {
        left = cur
        conflicting.clear()
      }
    } else {
      break
    }
    cur = other.right
  }
  let idx = self.slab.length()
  let item : Item = {
    id: ins.id,
    origin: ins.origin,
    right_origin: ins.right_origin,
    ch: ins.ch,
    deleted: false,
    left,
    right: -1,
    attrs: Map([]),
  }
  self.slab.push(item)
  if left == -1 {
    let next = self.head
    self.slab[idx].right = next
    if next != -1 {
      self.slab[next].left = idx
    } else {
      self.tail = idx
    }
    self.head = idx
  } else {
    let next = self.slab[left].right
    self.slab[idx].right = next
    self.slab[idx].left = left
    self.slab[left].right = idx
    if next != -1 {
      self.slab[next].left = idx
    } else {
      self.tail = idx
    }
  }
  self.index[ins.id] = idx
  self.seen[ins.id] = ()
  self.bump(ins.id.client, ins.id.seq)
  // A snapshot carries the identifiers it was written with, including this
  // replica's own. Reopening your own snapshot must move the local counter past
  // them: otherwise the next character is handed an id that already exists and is
  // dropped as a duplicate -- the text silently stops growing.
  if ins.id.client == self.client && ins.id.seq >= self.clock {
    self.clock = ins.id.seq + 1
  }
  // Client `0` is the reserved id of a compacted base: those items are rebuilt
  // from the slab, so logging them again would duplicate the document in every
  // snapshot a replica writes.
  if ins.id.client != base_client {
    self.log.push(Op::Ins(ins))
  }
  self.visible = self.visible + 1
  true
}

///|
/// Internal: did `other` anchor on an item we already walked past? Such an item
/// is a "sibling" of our insertion point and has to be honoured.
fn Doc::origin_before(
  self : Doc,
  other : Item,
  before_origin : Map[Int32, Unit],
) -> Bool {
  match other.origin {
    None => false
    Some(id) =>
      match self.index.get(id) {
        None => false
        Some(idx) => before_origin.contains(idx)
      }
  }
}

///|
/// Internal: apply a deletion. Returns `true` if the tombstone is in place.
fn Doc::integrate_del(self : Doc, del : DeleteOp) -> Bool {
  if self.folded(del.by) {
    return true
  }
  if self.seen.contains(del.by) {
    return true
  }
  match self.index.get(del.target) {
    None => false
    Some(idx) => {
      if !self.slab[idx].deleted {
        self.slab[idx].deleted = true
        self.visible = self.visible - 1
      }
      self.seen[del.by] = ()
      self.bump(del.by.client, del.by.seq)
      self.log.push(Op::Del(del))
      true
    }
  }
}

///|
/// Internal: last-writer-wins merge of a metadata slot.
fn Doc::integrate_meta(self : Doc, entry : MetaOp) -> Bool {
  if entry.ts >= self.lamport {
    self.lamport = entry.ts + 1
  }
  let mut take = true
  match self.meta.get(entry.key) {
    None => ()
    Some(cur) =>
      take = entry.ts > cur.ts ||
        (entry.ts == cur.ts && entry.client > cur.client)
  }
  if take {
    self.meta[entry.key] = entry
    self.log.push(Op::Meta(entry))
  }
  take
}

///|
/// Internal: structural equality for optional identifiers.
fn opt_eq(a : OpId?, b : OpId?) -> Bool {
  match (a, b) {
    (None, None) => true
    (Some(x), Some(y)) => x == y
    _ => false
  }
}

///|
/// Internal: total order over identifiers, `(client, seq)` ascending.
///
/// Two inserts made by the same replica can share one origin 鈥?the replica
/// types, deletes what it typed, then types at the same spot again.  Comparing
/// only the client id cannot separate those siblings, so the sequence number
/// breaks the tie and makes integration order independent.
fn opid_lt(a : OpId, b : OpId) -> Bool {
  if a.client != b.client {
    a.client < b.client
  } else {
    a.seq < b.seq
  }
}

///|
/// Number of characters in a string, independent of the platform encoding.
fn count_chars(s : String) -> Int32 {
  let mut n = 0
  for _ in s {
    n += 1
  }
  n
}

///|
/// Replica clocks: for every replica, the highest sequence number this document
/// has integrated. This is the "what do I already have" summary peers exchange
/// before sending a delta 鈥?`state_vector` 鈫?`ops_since` is a full anti-entropy
/// round in two small messages.
pub fn Doc::state_vector(self : Doc) -> Array[(Int32, Int32)] {
  // The base counts as known: a folded operation is, by definition, already in
  // the slab. Reporting only the live clocks here would make a compacted replica
  // and one that adopted its base look different to ingerprint and to
  // ops_since, while their text was identical.
  let merged : Map[Int32, Int32] = Map([])
  for client, seq in self.clocks {
    merged[client] = seq
  }
  for client, seq in self.base {
    let known = match merged.get(client) {
      Some(have) => have
      None => -1
    }
    if seq > known {
      merged[client] = seq
    }
  }
  let out : Array[(Int32, Int32)] = []
  for client, seq in merged {
    out.push((client, seq))
  }
  out.sort_by(fn(a, b) { a.0 - b.0 })
  out
}

///|
/// Every operation this document has integrated, in integration order. This is
/// also the canonical serialisation form: replaying it rebuilds the document.
pub fn Doc::ops(self : Doc) -> Array[Op] {
  let out : Array[Op] = []
  for op in self.base_ops() {
    out.push(op)
  }
  for op in self.log {
    out.push(op)
  }
  out
}

///|
/// Operations the peer described by `sv` is missing. Metadata is always
/// re-sent (it is tiny and convergence is idempotent), text operations are
/// filtered by sequence number.
pub fn Doc::ops_since(self : Doc, sv : Array[(Int32, Int32)]) -> Array[Op] {
  let out : Array[Op] = []
  for op in self.ops() {
    let keep = match op {
      Ins(ins) => ins.id.seq > sv_floor(sv, ins.id.client)
      Del(del) => del.by.seq > sv_floor(sv, del.by.client)
      Mark(mark) => mark.id.seq > sv_floor(sv, mark.id.client)
      Meta(_) => false
    }
    if keep {
      out.push(op)
    }
  }
  out
}

///|
/// Internal: highest sequence known for `client` in a state vector, `-1` when
/// the replica is unknown (so every operation looks new).
fn sv_floor(sv : Array[(Int32, Int32)], client : Int32) -> Int32 {
  let mut best = -1
  for pair in sv {
    if pair.0 == client && pair.1 > best {
      best = pair.1
    }
  }
  best
}

///|
/// Compact fingerprint of the converged state (text + replica clocks).
///
/// Two replicas that applied the same set of operations in any order must print
/// the same fingerprint; this is the cheapest possible convergence assertion and
/// is what the randomised test-suite and the CLI demo compare.
pub fn Doc::fingerprint(self : Doc) -> String {
  let mut h : Int64 = 2166136261L
  for ch in self.text() {
    h = ((h ^ ch.to_int().to_int64()) * 16777619L) & 0xFFFF_FFFFL
  }
  h = ((h ^ self.len().to_int64()) * 16777619L) & 0xFFFF_FFFFL
  for pair in self.state_vector() {
    h = ((h ^ pair.0.to_int64()) * 16777619L) & 0xFFFF_FFFFL
    h = ((h ^ pair.1.to_int64()) * 16777619L) & 0xFFFF_FFFFL
  }
  hex32(h)
}

///|
/// Lowercase zero-padded hexadecimal rendering of a 32-bit fingerprint.
fn hex32(h : Int64) -> String {
  let chars : Array[Char] = []
  let mut v = h
  for _ in 0..<8 {
    let lo = (v % 16L).to_int()
    chars.push(
      if lo < 10 {
        (48 + lo).unsafe_to_char()
      } else {
        (87 + lo).unsafe_to_char()
      },
    )
    v = v / 16L
  }
  let out : Array[Char] = []
  for i in 0..<8 {
    out.push(chars[7 - i])
  }
  String::from_array(out)
}

///|
/// Self-check of the structural invariants the engine relies on:
///
/// 1. the linked list is acyclic, reachable from `head`, and covers every slot;
/// 2. `left`/`right` links agree with each other and with `head`/`tail`;
/// 3. the identifier index maps back to the slot that owns the identifier;
/// 4. the visible text length matches `Doc::len`.
///
/// The randomised round-trip tests call this after every integration, so a
/// divergence shows up as an assertion rather than as a silently wrong document.
pub fn Doc::check_invariants(self : Doc) -> Bool {
  let n = self.slab.length()
  if n == 0 {
    return self.head == -1 && self.tail == -1
  }
  if self.head == -1 || self.tail == -1 {
    return false
  }
  if self.slab[self.head].left != -1 {
    return false
  }
  if self.slab[self.tail].right != -1 {
    return false
  }
  let mut cur = self.head
  let mut visited = 0
  let mut prev = -1
  while cur != -1 {
    if cur < 0 || cur >= n {
      return false
    }
    if self.slab[cur].left != prev {
      return false
    }
    prev = cur
    visited += 1
    if visited > n {
      return false
    }
    cur = self.slab[cur].right
  }
  if visited != n {
    return false
  }
  if prev != self.tail {
    return false
  }
  if self.index.length() != n {
    return false
  }
  for i in 0..<n {
    match self.index.get(self.slab[i].id) {
      None => return false
      Some(j) => if j != i { return false }
    }
  }
  self.len() == count_chars(self.text())
}

///|
/// Insert a single character at `pos`. This is the primitive the editor front
/// end uses, and the one the benchmarks measure.
pub fn Doc::insert_char(self : Doc, pos : Int32, ch : Char) -> Array[Op] {
  self.insert(pos, String::from_array([ch]))
}

///|
/// Insert `text` at `pos` and return the operations that were produced.
pub fn Doc::type_text(self : Doc, pos : Int32, text : String) -> Array[Op] {
  self.insert(pos, text)
}

///|
/// The winning metadata entries, one operation per key. Metadata is not part of
/// the content state vector: a peer only needs the current winner, never the
/// history, so this is what a sync sends.
pub fn Doc::meta_ops(self : Doc) -> Array[Op] {
  let out : Array[Op] = []
  for _, entry in self.meta {
    out.push(Op::Meta(entry))
  }
  out
}

///|
/// True when both replicas agree on every metadata key, value and timestamp.
pub fn Doc::meta_same_as(self : Doc, other : Doc) -> Bool {
  if self.meta.length() != other.meta.length() {
    return false
  }
  for key, mine in self.meta {
    match other.meta.get(key) {
      None => return false
      Some(theirs) =>
        if mine.value != theirs.value ||
          mine.ts != theirs.ts ||
          mine.client != theirs.client {
          return false
        }
    }
  }
  true
}
