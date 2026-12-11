///|
/// Formatting tests: attributes belong to characters, so everything that is true
/// of characters must stay true of their formatting — it converges under any
/// arrival order, it survives concurrency, snapshots and compaction, and it can be
/// undone.
test "mark: a range carries its attribute and its neighbours do not" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "hello"))
  ignore(doc.mark(1, 3, "b", "1"))
  assert_eq(doc.to_html(), "h<b>ell</b>o")
  assert_eq(doc.attrs_at(0).get("b"), None)
  assert_eq(doc.attrs_at(1).get("b"), Some("1"))
  assert_eq(doc.attrs_at(3).get("b"), Some("1"))
  assert_eq(doc.attrs_at(4).get("b"), None)
}

///|
test "mark: an empty value removes the attribute" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "hello"))
  ignore(doc.mark(0, 5, "b", "1"))
  ignore(doc.mark(1, 2, "b", ""))
  assert_eq(doc.to_html(), "<b>h</b>el<b>lo</b>")
  assert_eq(doc.attrs_at(1).get("b"), None)
}

///|
test "mark: two concurrent marks on the same characters converge" {
  // Both replicas format "abc" differently while offline. The larger mark id wins
  // per character, so the outcome is decided by identity, not by arrival order.
  let a = @crdt.Doc::new(1)
  ignore(a.insert(0, "abc"))
  let b = @crdt.Doc::new(2)
  ignore(b.apply_batch(a.missing_ops(b)))
  ignore(a.mark(0, 3, "color", "red"))
  ignore(b.mark(0, 3, "color", "blue"))
  ignore(b.apply_batch(a.missing_ops(b)))
  ignore(a.apply_batch(b.missing_ops(a)))
  assert_eq(a.to_html(), b.to_html())
  assert_eq(a.attrs_at(0).get("color"), b.attrs_at(0).get("color"))
  // client 2 marks later in the identity order, so its value is the one kept
  assert_eq(a.attrs_at(0).get("color"), Some("blue"))
}

///|
test "mark: a mark that arrives before its text is parked, then applied" {
  let source = @crdt.Doc::new(1)
  let ops = source.insert(0, "xyz")
  let marks = source.mark(0, 3, "i", "1")
  let target = @crdt.Doc::new(2)
  // deliver the marks first: their targets do not exist yet
  ignore(target.apply_batch(marks))
  assert_eq(target.pending(), 1)
  ignore(target.apply_batch(ops))
  assert_eq(target.pending(), 0)
  assert_eq(target.to_html(), "<i>xyz</i>")
}

///|
test "mark: typing inside a formatted range does not inherit the attribute" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "ab"))
  ignore(doc.mark(0, 2, "b", "1"))
  ignore(doc.insert(1, "X"))
  assert_eq(doc.to_html(), "<b>a</b>X<b>b</b>")
}

///|
test "mark: deleting part of a formatted range keeps the rest formatted" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abcdef"))
  ignore(doc.mark(1, 4, "u", "1"))
  ignore(doc.delete(2, 2))
  assert_eq(doc.to_html(), "a<u>be</u>f")
}

///|
test "mark: undo restores the attributes that were there before" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "abc"))
  ignore(doc.mark(0, 3, "b", "1"))
  ignore(doc.mark(1, 1, "b", ""))
  assert_eq(doc.to_html(), "<b>a</b>b<b>c</b>")
  ignore(doc.undo())
  assert_eq(doc.to_html(), "<b>abc</b>")
  ignore(doc.undo())
  assert_eq(doc.to_html(), "abc")
  ignore(doc.redo())
  assert_eq(doc.to_html(), "<b>abc</b>")
}

///|
test "mark: unknown keys render as data attributes and html is escaped" {
  let doc = @crdt.Doc::new(8)
  ignore(doc.insert(0, "a<b"))
  ignore(doc.mark(1, 1, "highlight", "yellow"))
  assert_eq(doc.to_html(), "a<span data-highlight=\"yellow\">&lt;</span>b")
}

///|
test "mark: ordering of independent marks does not matter" {
  let left = @crdt.Doc::new(1)
  ignore(left.insert(0, "order"))
  let b = left.mark(0, 2, "b", "1")
  let i = left.mark(3, 2, "i", "1")
  let peer = @crdt.Doc::new(2)
  ignore(peer.apply_batch(left.missing_ops(peer)))
  // reverse order on purpose
  ignore(peer.apply_batch(i))
  ignore(peer.apply_batch(b))
  assert_eq(peer.to_html(), left.to_html())
  assert_eq(peer.to_html(), "<b>or</b>d<i>er</i>")
}

///|
/// The regression the fuzzer found: a removal has to keep its timestamp.
///
/// Clearing an attribute used to delete the entry, which also deleted the winner
/// id. A mark that arrived later and carried a *lower* id then found nothing to
/// lose against and turned the formatting back on - so the result depended on
/// arrival order. The cleared entry is a tombstone: it renders as nothing, but it
/// still remembers who cleared it.
test "mark: removal is a tombstone, not a deletion" {
  let a = @crdt.Doc::new(1)
  let ins = a.insert(0, "ab")
  let on = a.mark(0, 2, "b", "1")
  let off = a.mark(0, 2, "b", "")
  // a third replica, offline, formats the same characters from an older view
  let c = @crdt.Doc::new(3)
  ignore(c.insert(0, "x"))
  let stale = c.mark(0, 1, "b", "1")
  // deliver: on, off, then the stale lower-id mark last
  let late = @crdt.Doc::new(9)
  for op in ins {
    ignore(late.apply_op(op))
  }
  for op in on {
    ignore(late.apply_op(op))
  }
  for op in off {
    ignore(late.apply_op(op))
  }
  assert_eq(late.to_html(), "ab")
  for op in stale {
    ignore(late.apply_op(op))
  }
  assert_eq(late.to_html(), "ab")
  assert_eq(late.attrs_at(0).get("b"), None)
}

///|
/// The same property stated as an identity: clearing then re-applying from a
/// lower id is stable, and a *higher* id still wins over the tombstone.
test "mark: a newer mark still beats a tombstone" {
  let doc = @crdt.Doc::new(1)
  let ins = doc.insert(0, "ab")
  let off = doc.mark(0, 2, "i", "")
  let on = doc.mark(0, 2, "i", "1")
  assert_eq(doc.to_html(), "<i>ab</i>")
  let fresh = @crdt.Doc::new(0)
  for op in ins {
    ignore(fresh.apply_op(op))
  }
  for op in off {
    ignore(fresh.apply_op(op))
  }
  assert_eq(fresh.to_html(), "ab")
  for op in on {
    ignore(fresh.apply_op(op))
  }
  assert_eq(fresh.to_html(), "<i>ab</i>")
}
