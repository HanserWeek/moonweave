///|
/// MoonWeave core types.
///
/// The engine is a *sequence CRDT*: every character typed by a replica becomes
/// one immutable insert operation with a globally unique identifier, and the
/// document is the total order those identifiers settle on. Because the order
/// never depends on the arrival order of operations, any two replicas that have
/// seen the same set of operations display the same text.
///
/// Identifier of one operation.
///
/// `client` identifies the replica that generated the operation, `seq` is that
/// replica's monotonically increasing counter. Two replicas never mint the same
/// identifier because clients are unique.
#derive(Debug, Eq, Hash)
pub(all) struct OpId {
  client : Int32
  seq : Int32
}

///|
pub fn OpId::new(client : Int32, seq : Int32) -> OpId {
  { client, seq, }
}

///|
/// `client:seq` - the form used in traces, frame dumps and diagnostics.
pub fn OpId::to_string(self : OpId) -> String {
  "\{self.client}:\{self.seq}"
}

///|
/// Insertion of a single character.
///
/// `origin` is the identifier of the character that was immediately to the left
/// when the operation was generated, `right_origin` the one immediately to the
/// right. Both can be `None`, which means "dangling at the start / end of the
/// document". The pair is what makes integration deterministic: two replicas
/// that inserted at the same spot see the same pair of anchors and therefore run
/// the same resolution.
#derive(Debug, Eq, Hash)
pub(all) struct InsertOp {
  id : OpId
  origin : OpId?
  right_origin : OpId?
  ch : Char
}

///|
/// Removal of one character. `target` names the character, `by` names the delete
/// operation itself (used for exactly-once application).
///
/// Deletes are tombstones: the character leaves the visible text but keeps its
/// place in the order, so operations anchored on it stay valid forever.
#derive(Debug, Eq, Hash)
pub(all) struct DeleteOp {
  target : OpId
  by : OpId
}

///|
/// Last-writer-wins metadata entry (cursors, user names, document title, ...).
/// `ts` is a Lamport timestamp, `client` breaks ties deterministically.
#derive(Debug, Eq, Hash)
pub(all) struct MetaOp {
  key : String
  value : String
  ts : Int32
  client : Int32
}

///|
/// Attribution of one formatting attribute to a set of characters.
///
/// Rich text in a sequence CRDT is a property of the characters, not of the
/// text as a string of markup: "these five characters are bold" has to survive
/// concurrent insertion and deletion, so the operation names its targets
/// explicitly. Applying it is last-writer-wins **per character and per key**,
/// ordered by the mark's own `id`, which makes it commutative: two replicas that
/// receive the same marks in different orders keep the same attributes.
///
/// `value` is `""` for "remove this attribute", so clearing a range is the same
/// operation as setting one.
#derive(Debug, Eq, Hash)
pub(all) struct MarkOp {
  id : OpId
  targets : Array[OpId]
  key : String
  value : String
}

///|
/// The operation kinds the wire format understands.
#derive(Debug)
pub enum Op {
  Ins(InsertOp)
  Del(DeleteOp)
  Meta(MetaOp)
  Mark(MarkOp)
}

///|
/// Identifier of an operation, for deduplication and diagnostics.
pub fn Op::id(self : Op) -> OpId? {
  match self {
    Ins(op) => Some(op.id)
    Del(op) => Some(op.by)
    Meta(_) => None
    Mark(op) => Some(op.id)
  }
}

///|
/// Human readable one-line rendering, used by the CLI and by failure reports.
pub fn Op::describe(self : Op) -> String {
  match self {
    Ins(op) =>
      "ins " +
      op.ch.to_string() +
      " @" +
      op.id.client.to_string() +
      ":" +
      op.id.seq.to_string()
    Del(op) =>
      "del " +
      op.target.client.to_string() +
      ":" +
      op.target.seq.to_string() +
      " by " +
      op.by.client.to_string() +
      ":" +
      op.by.seq.to_string()
    Meta(op) => "meta " + op.key + "=" + op.value + " ts=" + op.ts.to_string()
    Mark(op) =>
      "mark " +
      op.key +
      "=" +
      (if op.value == "" { "-" } else { op.value }) +
      " x" +
      op.targets.length().to_string() +
      " @" +
      op.id.client.to_string() +
      ":" +
      op.id.seq.to_string()
  }
}

///|
/// Constructor helpers so that other packages can build operations without
/// depending on enum construction syntax.
pub fn op_insert(
  id : OpId,
  origin : OpId?,
  right_origin : OpId?,
  ch : Char,
) -> Op {
  Ins({ id, origin, right_origin, ch, })
}

///|
pub fn op_delete(target : OpId, by : OpId) -> Op {
  Del({ target, by, })
}

///|
pub fn op_meta(key : String, value : String, ts : Int32, client : Int32) -> Op {
  Meta({ key, value, ts, client, })
}

///|
/// Accessor helpers so that other packages can inspect operations without
/// depending on enum pattern syntax.
pub fn Op::as_insert(self : Op) -> InsertOp? {
  match self {
    Ins(op) => Some(op)
    _ => None
  }
}

///|
pub fn Op::as_delete(self : Op) -> DeleteOp? {
  match self {
    Del(op) => Some(op)
    _ => None
  }
}

///|
pub fn Op::as_meta(self : Op) -> MetaOp? {
  match self {
    Meta(op) => Some(op)
    _ => None
  }
}

///|
/// Build a formatting mark: set `key = value` on every character in `targets`.
pub fn op_mark(
  id : OpId,
  targets : Array[OpId],
  key : String,
  value : String,
) -> Op {
  Mark({ id, targets, key, value, })
}

///|
pub fn Op::as_mark(self : Op) -> MarkOp? {
  match self {
    Mark(op) => Some(op)
    _ => None
  }
}

///|
/// `true` for text operations (insert / delete), `false` for metadata.
pub fn Op::is_text(self : Op) -> Bool {
  match self {
    Meta(_) => false
    _ => true
  }
}
