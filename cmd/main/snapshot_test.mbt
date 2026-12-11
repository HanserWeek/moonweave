// Reopening a snapshot and carrying on typing.
//
// A snapshot carries the identifiers it was written with, including the ids of the
// replica that wrote it. A device that reopens *its own* snapshot must move its
// local counter past them, or the next character gets an id that already exists
// and is dropped as a duplicate -- the text silently stops growing. These tests
// keep that path honest, because it is the first thing every real app does.

///|
test "reopening your own snapshot can still be typed into" {
  let original = @crdt.Doc::new(101)
  ignore(original.insert(0, "abc"))
  let bytes = @codec.save(original)
  let reopened = @crdt.Doc::new(101)
  let loaded = @codec.load_into(reopened, bytes)
  assert_eq(loaded, 3)
  assert_eq(reopened.text(), "abc")
  ignore(reopened.insert(reopened.len(), "X"))
  assert_eq(reopened.text(), "abcX")
  assert_eq(reopened.len(), 4)
  assert_eq(reopened.pending(), 0)
}

///|
test "reopening someone else's snapshot can be typed into" {
  let theirs = @crdt.Doc::new(202)
  ignore(theirs.insert(0, "abc"))
  let mine = @crdt.Doc::new(101)
  ignore(@codec.load_into(mine, @codec.save(theirs)))
  ignore(mine.type_text(mine.len(), "Y"))
  assert_eq(mine.text(), "abcY")
}

///|
test "a snapshot reloaded twice keeps the same fingerprint" {
  let doc = @crdt.Doc::new(101)
  ignore(doc.insert(0, "hello"))
  ignore(doc.delete(1, 2))
  ignore(doc.insert(doc.len(), "!"))
  let first = @codec.save(doc)
  let again = @crdt.Doc::new(101)
  ignore(@codec.load_into(again, first))
  assert_eq(again.text(), doc.text())
  assert_eq(again.fingerprint(), doc.fingerprint())
  // And typing again produces a snapshot that loads the same way.
  ignore(again.insert(again.len(), "?"))
  let round = @crdt.Doc::new(101)
  ignore(@codec.load_into(round, @codec.save(again)))
  assert_eq(round.text(), again.text())
  assert_eq(round.fingerprint(), again.fingerprint())
}
