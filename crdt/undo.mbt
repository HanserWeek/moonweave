///|
/// Undo that survives a merge.
///
/// There is no "revert the document to byte N" here: a replica cannot rewind
/// text a peer already saw, and doing so would fight the merge. Instead an undo
/// is *another edit* — a normal operation batch that says "these characters go
/// away" or "these characters come back". Undo therefore replicates, converges,
/// and shows up on peers the same way typing does; a peer that was offline
/// during the undo simply receives it later and merges it like any other change.
///
/// The catch is that only the replica's own edits are in its history. Undoing a
/// peer's insertion is not an undo, it is a deletion of their work, and the user
/// asks for it by selecting the text.
///
/// Every entry is expressed in terms of *identifiers*, never positions, so the
/// history survives remote edits that shift the text around it.
///
/// One group of slots inserted together: the identifiers and the anchors they
/// were generated against. Kept so that a later redo can put the same text back
/// at the same place, even though it must mint fresh identifiers to do it.
pub struct AddSlot {
  id : OpId
  origin : OpId?
  right_origin : OpId?
}

///|
/// One character removed by a delete, with the neighbours it had at that
/// moment. Those identifiers are the anchors an undo re-inserts against — they
/// stay valid forever because a removed character keeps its slot in the order.
pub struct RmSlot {
  id : OpId
  left : OpId?
  right : OpId?
}

///|
/// One attribute change on one character: `undo` puts `old` back, `redo` puts
/// `new` in its place. Both directions are the same operation, which is why one
/// struct is enough.
pub struct MkSlot {
  target : OpId
  old : String
  new : String
}

///|
/// One batch of local edits, in the form undo needs to invert it.
pub enum Action {
  /// Characters this replica inserted; undoing means deleting them.
  Add(Array[AddSlot])
  /// Characters this replica deleted; undoing means putting them back.
  Remove(Array[RmSlot])
  /// Formatting this replica applied; undoing means restoring the old values.
  Format(String, Array[MkSlot])
}

///|
/// Internal: remember a local insertion batch, unless the undo machinery is the
/// one producing it.
fn Doc::record_add(self : Doc, ops : Array[Op]) -> Unit {
  if !self.recording {
    return
  }
  let slots : Array[AddSlot] = []
  for op in ops {
    match op {
      Ins(ins) =>
        slots.push({
          id: ins.id,
          origin: ins.origin,
          right_origin: ins.right_origin,
        })
      _ => ()
    }
  }
  if slots.length() > 0 {
    self.undo_stack.push(Add(slots))
    self.redo_stack.clear()
  }
}

///|
/// Internal: remember a local formatting batch, with the values it overwrote.
fn Doc::record_mark(
  self : Doc,
  mark : MarkOp,
  previous : Array[(OpId, String)],
) -> Unit {
  if !self.recording {
    return
  }
  let slots : Array[MkSlot] = []
  for pair in previous {
    let (target, old) = pair
    slots.push({ target, old, new: mark.value, })
  }
  if slots.length() > 0 {
    self.undo_stack.push(Format(mark.key, slots))
    self.redo_stack.clear()
  }
}

///|
/// Internal: set attributes on specific characters. `wanted` is target -> value,
/// where `""` removes the attribute. Groups targets by value so one user action
/// costs one mark per distinct value rather than one per character.
fn Doc::exec_format(
  self : Doc,
  key : String,
  wanted : Array[(OpId, String)],
) -> Array[Op] {
  let ops : Array[Op] = []
  let groups : Map[String, Array[OpId]] = Map([])
  let order : Array[String] = []
  for pair in wanted {
    let (target, value) = pair
    if !self.index.contains(target) {
      continue
    }
    if !groups.contains(value) {
      groups[value] = []
      order.push(value)
    }
    groups[value].push(target)
  }
  for value in order {
    let targets = groups.get(value).unwrap()
    let mark : MarkOp = { id: self.next_id(), targets, key, value, }
    if self.integrate_mark(mark) {
      ops.push(Op::Mark(mark))
    }
  }
  ops
}

///|
/// Internal: remember a local deletion batch.
fn Doc::record_remove(self : Doc, slots : Array[RmSlot]) -> Unit {
  if !self.recording {
    return
  }
  if slots.length() > 0 {
    self.undo_stack.push(Remove(slots))
    self.redo_stack.clear()
  }
}

///|
/// Internal: the anchors of a live slot, as an undo record. Reads the linked
/// list, so it always describes the neighbourhood *right now*, which is what a
/// later restore has to anchor on.
fn Doc::slot_anchors(self : Doc, id : OpId) -> RmSlot {
  match self.index.get(id) {
    None => { id, left: None, right: None, }
    Some(idx) =>
      {
        id,
        left: if self.slab[idx].left == -1 {
          None
        } else {
          Some(self.slab[self.slab[idx].left].id)
        },
        right: if self.slab[idx].right == -1 {
          None
        } else {
          Some(self.slab[self.slab[idx].right].id)
        },
      }
  }
}

///|
/// Internal: an `Add` record described as the deletions that take it back.
fn Doc::add_to_remove(self : Doc, slots : Array[AddSlot]) -> Array[RmSlot] {
  let out : Array[RmSlot] = []
  for slot in slots {
    out.push(self.slot_anchors(slot.id))
  }
  out
}

///|
/// Internal: a `Remove` record described as the insertions that take it back.
fn Doc::remove_to_add(slots : Array[RmSlot]) -> Array[AddSlot] {
  let out : Array[AddSlot] = []
  for slot in slots {
    out.push({ id: slot.id, origin: slot.left, right_origin: slot.right, })
  }
  out
}

///|
/// Internal: execute insertions. Only slots whose character is currently a
/// tombstone are revived; a character that is already visible is not duplicated.
/// Returns the operations and the same insertions expressed with the identifiers
/// that were actually minted.
fn Doc::exec_add(
  self : Doc,
  slots : Array[AddSlot],
) -> (Array[Op], Array[AddSlot]) {
  let ops : Array[Op] = []
  let done : Array[AddSlot] = []
  for slot in slots {
    match self.index.get(slot.id) {
      None => ()
      Some(idx) =>
        if self.slab[idx].deleted {
          // Revive the character immediately *before its own tombstone*: the
          // tombstone is the one anchor that nobody else can race for, so the
          // restart lands exactly where the character used to be even when the
          // batch is replayed in a different order on another replica.
          let before : OpId? = if self.slab[idx].left == -1 {
            None
          } else {
            Some(self.slab[self.slab[idx].left].id)
          }
          let ins : InsertOp = {
            id: self.next_id(),
            origin: before,
            right_origin: Some(slot.id),
            ch: self.slab[idx].ch,
          }
          if self.integrate_ins(ins) {
            ops.push(Op::Ins(ins))
            done.push({
              id: ins.id,
              origin: ins.origin,
              right_origin: ins.right_origin,
            })
          }
        }
    }
  }
  (ops, done)
}

///|
/// Internal: execute deletions. Characters a peer already deleted are skipped:
/// there is nothing to take back, and re-deleting them would only rewrite
/// tombstones. Returns the operations and the record a redo would need.
fn Doc::exec_remove(
  self : Doc,
  slots : Array[RmSlot],
) -> (Array[Op], Array[RmSlot]) {
  let ops : Array[Op] = []
  let done : Array[RmSlot] = []
  for slot in slots {
    match self.index.get(slot.id) {
      None => ()
      Some(idx) =>
        if !self.slab[idx].deleted {
          let del : DeleteOp = { target: slot.id, by: self.next_id(), }
          let _ = self.integrate_del(del)
          ops.push(Op::Del(del))
          done.push(self.slot_anchors(slot.id))
        }
    }
  }
  (ops, done)
}

///|
/// Undo the most recent local batch. Returns the operations to ship to peers;
/// an empty array means there was nothing left to undo (or a peer had already
/// deleted the affected characters).
///
/// The batch is re-recorded in terms of the identifiers the undo actually
/// produced, so a following redo deletes the characters that are on screen
/// instead of the tombstones the original edit left behind.
pub fn Doc::undo(self : Doc) -> Array[Op] {
  if self.undo_stack.length() == 0 {
    return []
  }
  let last = self.undo_stack.length() - 1
  let action = self.undo_stack[last]
  ignore(self.undo_stack.pop())
  self.recording = false
  let (ops, next) = match action {
    Add(slots) => {
      // take the characters away; what the redo has to put back is exactly the
      // subset that was still visible, addressed by the identifiers we deleted
      let (o, done) = self.exec_remove(self.add_to_remove(slots))
      (o, Add(Doc::remove_to_add(done)))
    }
    Remove(slots) => {
      // put the characters back under fresh identifiers; the redo deletes those
      let (o, done) = self.exec_add(Doc::remove_to_add(slots))
      (o, Remove(Doc::add_to_remove(self, done)))
    }
    Format(key, slots) => {
      // set every character back to the value it had before the mark
      let wanted : Array[(OpId, String)] = []
      let flipped : Array[MkSlot] = []
      for slot in slots {
        wanted.push((slot.target, slot.old))
        flipped.push({ target: slot.target, old: slot.old, new: slot.new, })
      }
      (self.exec_format(key, wanted), Format(key, flipped))
    }
  }
  if ops.length() > 0 {
    self.redo_stack.push(next)
  }
  self.recording = true
  let _ = self.flush_pending()
  ops
}

///|
/// Redo the batch that the last `undo` took back.
pub fn Doc::redo(self : Doc) -> Array[Op] {
  if self.redo_stack.length() == 0 {
    return []
  }
  let last = self.redo_stack.length() - 1
  let action = self.redo_stack[last]
  ignore(self.redo_stack.pop())
  self.recording = false
  let (ops, next) = match action {
    Add(slots) => {
      let (o, done) = self.exec_add(slots)
      (o, Add(done))
    }
    Remove(slots) => {
      let (o, done) = self.exec_remove(slots)
      (o, Remove(done))
    }
    Format(key, slots) => {
      let wanted : Array[(OpId, String)] = []
      let flipped : Array[MkSlot] = []
      for slot in slots {
        wanted.push((slot.target, slot.new))
        flipped.push({ target: slot.target, old: slot.old, new: slot.new, })
      }
      (self.exec_format(key, wanted), Format(key, flipped))
    }
  }
  if ops.length() > 0 {
    self.undo_stack.push(next)
  }
  self.recording = true
  let _ = self.flush_pending()
  ops
}

///|
/// Is there a local batch to take back?
pub fn Doc::can_undo(self : Doc) -> Bool {
  self.undo_stack.length() > 0
}

///|
/// Is there a batch that a redo would re-apply?
pub fn Doc::can_redo(self : Doc) -> Bool {
  self.redo_stack.length() > 0
}

///|
/// How many batches can be undone.
pub fn Doc::undo_depth(self : Doc) -> Int32 {
  self.undo_stack.length()
}

///|
/// How many batches can be redone.
pub fn Doc::redo_depth(self : Doc) -> Int32 {
  self.redo_stack.length()
}

///|
/// Drop the local history, e.g. when the user switches document. The CRDT state
/// is untouched; only the ability to take back earlier edits goes away.
pub fn Doc::clear_history(self : Doc) -> Unit {
  self.undo_stack.clear()
  self.redo_stack.clear()
}

///|
/// One-line rendering of the history stacks, for the CLI and the demo status
/// bar: `undo=3 redo=0`.
pub fn Doc::history(self : Doc) -> String {
  "undo=" +
  self.undo_depth().to_string() +
  " redo=" +
  self.redo_depth().to_string()
}
