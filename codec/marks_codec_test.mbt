///|
test "mark: formatting survives a snapshot round trip" {
  let doc = @crdt.Doc::new(7)
  ignore(doc.insert(0, "rich text"))
  ignore(doc.mark(0, 4, "b", "1"))
  ignore(doc.mark(5, 4, "code", "1"))
  let restored = @crdt.Doc::new(0)
  ignore(@codec.load_into(restored, @codec.save(doc)))
  assert_eq(restored.to_html(), doc.to_html())
  assert_eq(restored.attrs_at(0).get("b"), Some("1"))
  assert_eq(restored.len(), doc.len())
}

///|
test "mark: a mark travelling through a frame keeps its targets" {
  let doc = @crdt.Doc::new(3)
  ignore(doc.insert(0, "beam"))
  let marks = doc.mark(1, 2, "a", "https://example.com")
  let frame = @codec.decode(@codec.encode_delta(marks))
  assert_eq(frame.ops.length(), 1)
  let peer = @crdt.Doc::new(4)
  ignore(peer.apply_batch(doc.missing_ops(peer)))
  assert_eq(peer.to_html(), "b<a href=\"https://example.com\">ea</a>m")
}

///|
test "mark: compaction preserves formatting" {
  let doc = @crdt.Doc::new(5)
  ignore(doc.insert(0, "compact me"))
  ignore(doc.mark(0, 7, "b", "1"))
  ignore(doc.mark(8, 2, "i", "1"))
  let before = doc.to_html()
  assert_true(doc.compact())
  assert_eq(doc.to_html(), before)
  // a fresh replica that loads the compacted snapshot sees the same formatting
  let peer = @crdt.Doc::new(6)
  ignore(@codec.load_into(peer, @codec.save(doc)))
  assert_eq(peer.to_html(), before)
}

///|
