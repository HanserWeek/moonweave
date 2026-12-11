///|
/// Deleting at a position has to delete *at that position*, not at position 0.
///
/// This looks like a triviality, but it caught a real defect: on one backend the
/// clamping expression `if pos < 0 { 0 } else { pos }` collapsed to `0` for every
/// caller, so every delete silently ate the head of the document while the merge
/// math still looked healthy. The cases below pin one position per shape so that
/// a regression names the exact call that broke.
test "delete at the head" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcd"))
  ignore(doc.delete(0, 1))
  assert_eq(doc.text(), "bcd")
}

///|
test "delete in the middle" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcd"))
  ignore(doc.delete(2, 1))
  assert_eq(doc.text(), "abd")
}

///|
test "delete in the middle with count two" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcd"))
  ignore(doc.delete(1, 2))
  assert_eq(doc.text(), "ad")
}

///|
test "delete at the tail" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcd"))
  ignore(doc.delete(3, 1))
  assert_eq(doc.text(), "abc")
}

///|
test "delete with position equal to count" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "alpha beta"))
  ignore(doc.delete(5, 5))
  assert_eq(doc.text(), "alpha")
}

///|
test "delete with position one, count one" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, ['h', 'i', '!']))
  ignore(doc.delete(1, 1))
  assert_eq(doc.text(), "h!")
}

///|
test "delete returns the operation that names the right item" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcd"))
  let ops = doc.delete(2, 1)
  assert_eq(ops.length(), 1)
  match ops[0].as_delete() {
    Some(del) => {
      // `c` is the third character the replica inserted, so the target has to be
      // the item with local sequence number 2 (the first one is 0).
      assert_eq(del.target.client, 1)
      assert_eq(del.target.seq, 2)
    }
    None => fail("expected a delete operation")
  }
  assert_eq(doc.text(), "abd")
}

///|
test "delete past the end is clamped, not folded back" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abc"))
  ignore(doc.delete(2, 10))
  assert_eq(doc.text(), "ab")
  let empty = @crdt.Doc::new(2)
  ignore(empty.insert(0, "abc"))
  ignore(empty.delete(9, 4))
  assert_eq(empty.text(), "abc")
}
