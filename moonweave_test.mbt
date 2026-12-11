///|
test "sync_pair converges two single replicas" {
  let left = @crdt.Doc::new(1)
  let right = @crdt.Doc::new(2)
  ignore(left.type_text(0, "local first"))
  ignore(right.type_text(0, "collaboration"))
  let applied = @moonweave.sync_pair(left, right)
  assert_true(applied > 0)
  assert_eq(left.text(), right.text())
  assert_eq(left.fingerprint(), right.fingerprint())
}

///|
test "pull ships nothing when the peer is up to date" {
  let source = @crdt.Doc::new(1)
  let target = @crdt.Doc::new(2)
  ignore(source.type_text(0, "hello"))
  assert_true(@moonweave.pull(source, target) > 0)
  assert_eq(@moonweave.pull(source, target), 0)
}

///|
test "sync_all brings a full mesh together" {
  let docs : Array[@crdt.Doc] = []
  for i in 0..<4 {
    let doc = @crdt.Doc::new(i + 1)
    ignore(doc.type_text(0, "replica \{i + 1} "))
    docs.push(doc)
  }
  let applied = @moonweave.sync_all(docs)
  assert_true(applied > 0)
  let first = docs[0].fingerprint()
  for doc in docs {
    assert_eq(doc.fingerprint(), first)
  }
}

///|
test "share and absorb round trip a document through text" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.type_text(0, "copy me through a chat message"))
  ignore(doc.set_meta("title", "shared"))
  ignore(doc.delete(0, 5))
  let restored = @moonweave.absorb(@moonweave.share(doc)).unwrap()
  assert_eq(restored.text(), doc.text())
  assert_eq(restored.fingerprint(), doc.fingerprint())
  assert_eq(restored.meta("title"), Some("shared"))
}

///|
test "absorb rejects text that is not a snapshot" {
  assert_true(@moonweave.absorb("hello world") is None)
  assert_true(@moonweave.absorb("") is None)
}

///|
test "room wires peers and converges through sync_all" {
  let session = @moonweave.room("pair-programming", ["alice", "bob", "carol"])
  session.type_text("alice", 0, "typed by alice")
  session.type_text("bob", 0, "bob was here ")
  session.delete("carol", 0, 1)
  let moved = session.sync_all()
  assert_true(moved > 0)
  assert_true(session.converged())
  assert_eq(session.peers().length(), 3)
}
