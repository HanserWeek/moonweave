///|
test "undo takes back the last batch and redo puts it back" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.type_text(0, "hello"))
  assert_eq(doc.text(), "hello")
  assert_true(doc.can_undo())
  ignore(doc.undo())
  assert_eq(doc.text(), "")
  assert_true(doc.can_redo())
  ignore(doc.redo())
  assert_eq(doc.text(), "hello")
  assert_true(doc.check_invariants())
}

///|
test "undo of a deletion restores the exact characters in place" {
  let doc = @crdt.Doc::new(2)
  ignore(doc.type_text(0, "abcdef"))
  ignore(doc.delete(2, 2))
  assert_eq(doc.text(), "abef")
  ignore(doc.undo())
  assert_eq(doc.text(), "abcdef")
  assert_true(doc.check_invariants())
}

///|
/// Undo is an edit like any other: a peer that receives the undo operations
/// converges on the same text without knowing undo exists.
test "an undo replicates to a peer as ordinary operations" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let typed = a.type_text(0, "merged text")
  ignore(b.apply_batch(typed))
  assert_eq(b.text(), "merged text")
  let undo = a.undo()
  ignore(b.apply_batch(undo))
  assert_eq(a.text(), "")
  assert_eq(b.text(), "")
  assert_eq(a.fingerprint(), b.fingerprint())
}

///|
/// A peer deleting the same characters first must not leave undo with work that
/// cannot be done: there is nothing to take back, and the stacks stay sane.
test "undo skips characters a peer already deleted" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  let typed = a.type_text(0, "abcd")
  ignore(b.apply_batch(typed))
  let theirs = b.delete(0, 2)
  ignore(a.apply_batch(theirs))
  assert_eq(a.text(), "cd")
  // the batch is undone as far as it can be: the two characters that are still
  // visible go away, the two the peer deleted were never ours to take back
  ignore(a.undo())
  assert_eq(a.text(), "")
  assert_true(a.check_invariants())
}

///|
test "redo after an undo of a delete deletes again" {
  let doc = @crdt.Doc::new(3)
  ignore(doc.type_text(0, "one two"))
  ignore(doc.delete(3, 4))
  assert_eq(doc.text(), "one")
  ignore(doc.undo())
  assert_eq(doc.text(), "one two")
  ignore(doc.redo())
  assert_eq(doc.text(), "one")
  assert_true(doc.check_invariants())
}

///|
/// History depth is per batch: typing "abc" then "de" is two undos, and each one
/// has to be independent of the other.
test "each local batch is one undo step" {
  let doc = @crdt.Doc::new(4)
  ignore(doc.type_text(0, "abc"))
  ignore(doc.type_text(3, "de"))
  assert_eq(doc.undo_depth(), 2)
  ignore(doc.undo())
  assert_eq(doc.text(), "abc")
  ignore(doc.undo())
  assert_eq(doc.text(), "")
  assert_eq(doc.undo_depth(), 0)
  ignore(doc.redo())
  ignore(doc.redo())
  assert_eq(doc.text(), "abcde")
  assert_true(doc.check_invariants())
}

///|
/// A remote batch must never enter the local history: undoing it would be
/// deleting somebody else's work behind their back.
test "remote operations stay out of the local history" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  ignore(b.apply_batch(a.type_text(0, "shared")))
  assert_eq(b.undo_depth(), 0)
  assert_false(b.can_undo())
  ignore(b.type_text(6, "!"))
  assert_eq(b.undo_depth(), 1)
}

///|
test "history is capped by what the user actually did, and can be cleared" {
  let doc = @crdt.Doc::new(5)
  ignore(doc.type_text(0, "a"))
  ignore(doc.type_text(1, "b"))
  assert_eq(doc.history(), "undo=2 redo=0")
  doc.clear_history()
  assert_eq(doc.history(), "undo=0 redo=0")
  assert_eq(doc.text(), "ab")
}

///|
/// Interleaving two replicas' edits and then undoing on both has to converge:
/// undo operations are ordinary insert/delete pairs, so the merge rule that
/// makes typing converge makes undo converge too.
test "concurrent undos on two replicas converge" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  ignore(b.apply_batch(a.type_text(0, "abc")))
  // both replicas type while offline
  let a_ops = a.type_text(3, "A")
  let b_ops = b.type_text(3, "B")
  ignore(a.apply_batch(b_ops))
  ignore(b.apply_batch(a_ops))
  assert_eq(a.fingerprint(), b.fingerprint())
  // both take their own last batch back, offline again
  let a_undo = a.undo()
  let b_undo = b.undo()
  ignore(a.apply_batch(b_undo))
  ignore(b.apply_batch(a_undo))
  assert_eq(a.text(), "abc")
  assert_eq(a.text(), b.text())
  assert_eq(a.fingerprint(), b.fingerprint())
  assert_true(a.check_invariants())
  assert_true(b.check_invariants())
}

///|
test "undo on an empty history is a no-op, not a crash" {
  let doc = @crdt.Doc::new(6)
  assert_false(doc.can_undo())
  assert_eq(doc.undo().length(), 0)
  assert_eq(doc.redo().length(), 0)
  ignore(doc.type_text(0, "x"))
  ignore(doc.undo())
  ignore(doc.redo())
  ignore(doc.redo())
  assert_eq(doc.text(), "x")
  assert_true(doc.check_invariants())
}
