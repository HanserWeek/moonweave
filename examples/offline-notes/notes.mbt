// Offline notes: a note that fits in a text file, edited on two machines at once.
//
// A note is a MoonWeave snapshot, kept as hex. No server, no account: you copy the
// file to another machine (USB stick, chat app, 网盘), edit it there, and merge the
// two copies with one command. Both edits survive, and the result is the same
// whichever copy you merge into which.
//
//   moon run examples/offline-notes -- new 101 > note.txt
//   moon run examples/offline-notes -- type "$(cat note.txt)" "购物清单" > note.txt
//   moon run examples/offline-notes -- fork "$(cat note.txt)" 102 > phone.txt   # 给另一台机器
//   # ... 两台机器各写各的 ...
//   moon run examples/offline-notes -- merge "$(cat note.txt)" "$(cat phone.txt)"
//
// Each device needs its own replica id, otherwise two machines editing the same
// base would hand out the same character ids and "merge" would silently keep just
// one side. `fork` is what gives a copy its own identity: the text is identical,
// the id is not.
//
// The merge is the same code path the browser demo runs; nothing here is a mock.

///|
pub fn usage() -> Unit {
  println(
    "offline-notes — a note you can edit on two machines at once\n\n  new  [ID]                empty note for replica ID (default 101), printed as hex\n  fork <HEX> <ID>          copy the note as a new replica, with its own id\n  show  <HEX>              print the text and a short summary\n  type  <HEX> <TEXT>       append TEXT at the end, print the new hex\n  merge <HEX> <HEX>        merge two copies, print both sides and the result\n\nThe hex is the whole note: the text, the ids of every character, and the clocks\nneeded to merge. Two copies edited apart merge into one text without deciding\nwho wins.",
  )
}

///|
pub fn replica_key() -> String {
  "replica"
}

///|
pub fn parse_id(text : String) -> Int32 {
  let mut out = 0
  let mut any = false
  for ch in text {
    let code = ch.to_int()
    if code >= 48 && code <= 57 {
      out = out * 10 + (code - 48)
      any = true
    }
  }
  if any {
    out
  } else {
    101
  }
}

///|
pub fn stamp(doc : @crdt.Doc, id : Int32) -> Unit {
  ignore(doc.set_meta(replica_key(), "\{id}"))
}

///|
pub fn open_note(hex : String) -> @crdt.Doc raise @codec.CodecError {
  // Two passes: read the stored replica id first, then rebuild with that id, so the
  // reopened note keeps writing under the same identity it was given.
  let probe = @crdt.Doc::new(0)
  ignore(@codec.load_into(probe, @codec.from_hex(hex)))
  let id = match probe.meta(replica_key()) {
    Some(text) => parse_id(text)
    None => 101
  }
  let doc = @crdt.Doc::new(id)
  ignore(@codec.load_into(doc, @codec.from_hex(hex)))
  doc
}

///|
pub fn exchange(a : @crdt.Doc, b : @crdt.Doc) -> Unit {
  // Known-set diff, not a state vector: a copy that was edited while the other was
  // away can have a hole in the middle of a replica's stream, and a high-water mark
  // would skip those operations forever.
  for _ in 0..<2 {
    ignore(b.apply_batch(a.missing_ops(b)))
    ignore(a.apply_batch(b.missing_ops(a)))
    ignore(a.flush_pending())
    ignore(b.flush_pending())
  }
}

///|
pub fn summary(doc : @crdt.Doc) -> String {
  "[\{doc.len()} chars · replica \{doc.replica()} · \{doc.tombstones()} tombstones · epoch \{doc.epoch()} · \{doc.fingerprint()}]"
}
