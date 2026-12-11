///|
test "a snapshot round-trips through the wire and verifies" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.type_text(0, "the quick brown fox"))
  ignore(doc.set_meta("title", "notes"))
  let blob = @codec.save(doc)
  assert_true(blob.length() > 0)
  let (ok, fp) = @codec.verify_snapshot(doc, blob) catch { _ => (false, "") }
  assert_true(ok)
  assert_eq(fp, doc.fingerprint())
}

///|
/// The whole point of loading into an existing replica: a stale blob must not
/// take back what the replica did while the tab was closed.
test "loading a stale snapshot merges instead of overwriting" {
  let a = @crdt.Doc::new(1)
  ignore(a.type_text(0, "hello"))
  let stale = @codec.save(a)
  // the replica keeps working after the snapshot was taken, offline
  ignore(a.type_text(5, " world"))
  assert_eq(a.text(), "hello world")
  let applied = @codec.load_into(a, stale) catch { _ => -1 }
  assert_eq(applied, 0)
  assert_eq(a.text(), "hello world")
  assert_true(a.check_invariants())
}

///|
test "a fresh replica rebuilt from a blob converges with the original" {
  let a = @crdt.Doc::new(7)
  ignore(a.type_text(0, "merge me"))
  ignore(a.delete(5, 3))
  let b = @crdt.Doc::new(9)
  let applied = @codec.load_into(b, @codec.save(a)) catch { _ => -1 }
  assert_eq(applied, a.ops().length())
  assert_eq(b.text(), a.text())
  assert_eq(b.fingerprint(), a.fingerprint())
  assert_true(b.check_invariants())
}

///|
test "loading twice is idempotent" {
  let a = @crdt.Doc::new(2)
  ignore(a.type_text(0, "abc"))
  let blob = @codec.save(a)
  let b = @crdt.Doc::new(3)
  let first = @codec.load_into(b, blob) catch { _ => -1 }
  let second = @codec.load_into(b, blob) catch { _ => -1 }
  assert_eq(first, 3)
  assert_eq(second, 0)
  assert_eq(b.text(), "abc")
}

///|
test "a corrupt blob is refused, not half-applied" {
  let doc = @crdt.Doc::new(4)
  ignore(doc.type_text(0, "safe"))
  let bad : Array[Byte] = [0x4D, 0x57, 0x01]
  let refused = try {
    ignore(@codec.load_into(doc, bad))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
  assert_eq(doc.text(), "safe")
}

///|
/// A snapshot of a document with metadata and tombstones must carry both.
test "snapshots keep tombstones and metadata" {
  let a = @crdt.Doc::new(5)
  ignore(a.type_text(0, "abcdef"))
  ignore(a.delete(1, 3))
  ignore(a.set_meta("title", "draft"))
  let b = @crdt.Doc::new(6)
  ignore(@codec.load_into(b, @codec.save(a)) catch { _ => -1 })
  assert_eq(b.text(), "aef")
  assert_eq(b.tombstones(), 3)
  assert_eq(b.meta("title"), Some("draft"))
  assert_eq(b.fingerprint(), a.fingerprint())
}
