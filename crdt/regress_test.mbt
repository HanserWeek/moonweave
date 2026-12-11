///|
/// Regression tests for two order-dependent defects the property fuzzer found.
///
/// Both stories used to produce two different documents depending on the order
/// operations arrived in, which nobody wants from a CRDT.  They are kept here,
/// shrunk to a handful of characters, because a fuzzer seed is a terrible bug
/// report and a five-line story is a good one.

///|
/// A replica that types, deletes what it typed, and types again at the same
/// spot leaves two items with the *same* origin.  The integration scan used to
/// compare client ids only, so those two siblings had no defined order and the
/// resulting text depended on delivery order.
test "same replica, same origin: siblings keep creation order in any delivery order" {
  let a = @crdt.Doc::new(21)
  let b = @crdt.Doc::new(22)
  let typed : Array[@crdt.Op] = a.insert(0, "n")
  typed.append(a.delete(0, 1))
  typed.append(a.insert(0, "d"))
  // The second insert shares its origin with the first one: both were typed at
  // the very start, with the first one's tombstone in between.
  let concurrent = b.insert(0, "c")
  let forward = @crdt.Doc::new(90)
  ignore(forward.apply_batch(typed))
  ignore(forward.apply_batch(concurrent))
  let backward = @crdt.Doc::new(91)
  ignore(backward.apply_batch(concurrent))
  ignore(backward.apply_batch(reversed(typed)))
  assert_eq(forward.text(), backward.text())
  // Concurrent siblings at one origin resolve by (client, seq): the two items
  // typed by replica 21 come before the item typed by replica 22.
  assert_eq(forward.text(), "dc")
  assert_eq(forward.fingerprint(), backward.fingerprint())
}

///|
/// Undo of a deletion used to re-insert the characters with the anchors they
/// had when they were deleted.  When another replica had meanwhile inserted at
/// the same anchors, the revived run could end up on the wrong side of the new
/// text — or the two replicas could disagree about which side that is.
test "undo revival lands beside its tombstone under reordering" {
  let a = @crdt.Doc::new(31)
  let b = @crdt.Doc::new(32)
  let base = a.insert(0, "abcdef")
  ignore(b.apply_batch(base))
  let cut = a.delete(2, 2)
  ignore(b.apply_batch(cut))
  let elsewhere = b.insert(2, "XY")
  ignore(a.apply_batch(elsewhere))
  let revival = a.undo()
  let late = @crdt.Doc::new(92)
  ignore(late.apply_batch(base))
  ignore(late.apply_batch(cut))
  ignore(late.apply_batch(elsewhere))
  ignore(late.apply_batch(revival))
  let early = @crdt.Doc::new(93)
  ignore(early.apply_batch(base))
  ignore(early.apply_batch(revival))
  ignore(early.apply_batch(elsewhere))
  ignore(early.apply_batch(cut))
  assert_eq(late.text(), early.text())
  // The revived characters sit where they were cut out, after the concurrent
  // run, never reversed and never duplicated.
  assert_eq(late.text(), "abXYcdef")
  assert_eq(late.fingerprint(), early.fingerprint())
  assert_eq(late.pending(), 0)
}
