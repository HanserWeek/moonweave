///|
/// Compaction is the one operation in this engine that rewrites the past, so it
/// gets its own tests: what must survive, what must be refused, and what has to
/// keep working afterwards.

///|
/// The point of the exercise: the text is identical, the graves are gone, and
/// the slab is exactly as long as the text.
test "compaction keeps the text and drops every tombstone" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "hello world"))
  ignore(doc.delete(5, 6))
  ignore(doc.insert(5, "!"))
  let before_text = doc.text()
  let before_tombs = doc.tombstones()
  assert_true(before_tombs > 0)
  assert_true(doc.compact())
  assert_eq(doc.text(), before_text)
  assert_eq(doc.text(), "hello!")
  assert_eq(doc.tombstones(), 0)
  assert_eq(doc.slab_size(), doc.len())
  assert_eq(doc.epoch(), 1)
  assert_true(doc.check_invariants())
}

///|
/// The base vector has to reject replays. A peer that never heard about the
/// compaction will happily resend its whole log; if that resurrected deleted
/// text, the compaction would be a data-loss bug rather than a cleanup.
test "the base vector rejects operations that were already folded" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let old = a.insert(0, "abc")
  ignore(b.apply_batch(old))
  ignore(a.delete(1, 1))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  assert_eq(a.text(), b.text())
  assert_true(a.compact())
  assert_true(b.compact())
  // Replay the pre-compaction log verbatim.
  let _ = a.apply_batch(old)
  let _ = b.apply_batch(old)
  assert_eq(a.text(), "ac")
  assert_eq(b.text(), "ac")
  assert_eq(a.pending(), 0)
  assert_eq(b.pending(), 0)
  assert_true(a.has_op(old[0]))
  assert_true(a.check_invariants())
}

///|
/// Compaction around a hole would drop the operations that are meant to fill it,
/// so a document with parked operations must refuse.
test "compaction refuses while an operation is parked" {
  let a = @crdt.Doc::new(1)
  let pair = a.insert(0, "xy")
  let b = @crdt.Doc::new(2)
  // Hand `b` only the second character: its anchor is still in flight.
  let _ = b.apply_op(pair[1])
  assert_eq(b.pending(), 1)
  assert_false(b.compact())
  assert_eq(b.epoch(), 0)
}

///|
/// The interesting case: compaction is a coordinated rewrite, so it must not
/// break convergence for edits that happen *after* it.
test "replicas converge on concurrent edits made after compaction" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  ignore(a.insert(0, "shared line"))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  ignore(a.delete(0, 7))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  assert_eq(a.text(), "line")
  assert_true(a.compact())
  assert_true(b.compact())
  // Both type at the same place, offline.
  let from_a = a.insert(0, "A")
  let from_b = b.insert(0, "B")
  ignore(a.apply_batch(from_b))
  ignore(b.apply_batch(from_a))
  assert_eq(a.text(), b.text())
  assert_eq(a.fingerprint(), b.fingerprint())
  assert_eq(a.pending(), 0)
  assert_eq(b.pending(), 0)
  assert_true(a.check_invariants())
  assert_true(b.check_invariants())
  // A replica that joins after the compaction can still be bootstrapped, because
  // `ops_since` ships the reconstructed base first and the live edits after it.
  let c = @crdt.Doc::new(3)
  let tail = a.ops_since(c.state_vector())
  assert_true(tail.length() > 2)
  ignore(c.apply_batch(tail))
  assert_eq(c.text(), a.text())
  assert_eq(c.pending(), 0)
  assert_eq(c.fingerprint(), a.fingerprint())
}

///|
/// Compaction finalises history: there is nothing left to undo into, and saying
/// so explicitly beats an undo stack that points at identifiers nobody has.
test "compaction clears the undo history instead of leaving it dangling" {
  let a = @crdt.Doc::new(1)
  ignore(a.type_text(0, "abc"))
  assert_eq(a.can_undo(), true)
  assert_true(a.compact())
  assert_eq(a.can_undo(), false)
  assert_eq(a.undo().length(), 0)
  assert_eq(a.text(), "abc")
}

///|
/// An empty document is a legitimate compaction target: it is what a document
/// looks like after someone selected all and pressed delete.
test "compacting a fully deleted document leaves an empty but valid base" {
  let a = @crdt.Doc::new(1)
  ignore(a.insert(0, "temporary"))
  ignore(a.delete(0, 9))
  assert_eq(a.text(), "")
  assert_true(a.compact())
  assert_eq(a.len(), 0)
  assert_eq(a.tombstones(), 0)
  assert_true(a.check_invariants())
  let after = a.insert(0, "fresh")
  assert_eq(a.text(), "fresh")
  assert_eq(after.length(), 5)
  assert_true(a.check_invariants())
}

///|
/// Why compaction is a coordinated operation.
///
/// The base gives every visible character a *new* id. A replica that did not fold
/// keeps the old ids in its slab, so the operations it types afterwards carry
/// anchors that no longer exist anywhere -- they queue in `pending` forever and
/// the text never arrives. This is the failure mode `Session::compact` prevents by
/// refusing to fold unless every replica is at the same state vector.
///
/// The way back is a snapshot, not a delta: the lagging replica bootstraps from
/// the folded replica's bytes.
test "folding one replica alone strands the other's later insert" {
  let a = @crdt.Doc::new(31)
  let b = @crdt.Doc::new(32)
  let ops = a.insert(0, "shared paragraph")
  ignore(b.apply_batch(ops))
  assert_true(a.compact())
  assert_eq(a.epoch(), 1)
  assert_eq(b.epoch(), 0)
  // b types at the start: its `right_origin` is a pre-fold id that a no longer has.
  let from_b = b.insert(0, "B: ")
  ignore(a.apply_batch(from_b))
  assert_eq(a.text(), "shared paragraph")
  assert_eq(a.pending(), from_b.length())
  assert_eq(b.text(), "B: shared paragraph")
  // The sanctioned recovery -- bootstrap the lagging side from the folded
  // snapshot -- is covered in `codec/compact_test.mbt`, because `crdt` cannot
  // depend on `codec`.
}
