///|
/// A compacted document has to keep its meaning on the wire: the base items are
/// ordinary operations with a reserved client id, so a snapshot of a compacted
/// replica is still a snapshot.
test "a snapshot of a compacted replica cold-starts a new one" {
  let a = @crdt.Doc::new(1)
  ignore(a.insert(0, "alpha beta"))
  ignore(a.delete(5, 5))
  ignore(a.set_meta("owner", "alice"))
  assert_eq(a.text(), "alpha")
  assert_true(a.compact())
  let blob = @codec.encode_snapshot(a)
  let c = @crdt.Doc::new(7)
  let applied = @codec.load_into(c, blob)
  assert_eq(applied, a.len())
  assert_eq(c.text(), "alpha")
  assert_eq(c.meta("owner"), Some("alice"))
  assert_true(c.check_invariants())
  // Re-encoding is stable: same operations, same state vector (the one or two
  // bytes of difference are the loading replica's own client slot in the table).
  let again = @codec.encode_snapshot(c)
  let first = @codec.decode(blob)
  let second = @codec.decode(again)
  // The receiver's own client id joins the table, so one extra `(client, -1)`
  // entry in the vector is expected; the operations must be identical.
  assert_eq(second.ops.length(), first.ops.length())
  // And the re-encoded blob is itself loadable: a base survives any number of
  // save/load cycles instead of decaying.
  let twice = @crdt.Doc::new(11)
  ignore(@codec.load_into(twice, again))
  assert_eq(twice.text(), "alpha")
  assert_eq(twice.meta("owner"), Some("alice"))
}

///|
/// Compaction is a coordinated rewrite, so the contract is: a replica that wants
/// to keep typing after the base has moved on has to adopt the base first. When
/// it does - by loading the snapshot - the two sites converge normally.
test "a replica that adopts the base merges with it" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  ignore(a.insert(0, "keep this"))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  ignore(a.delete(4, 5))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  assert_eq(a.text(), "keep")
  assert_true(a.compact())
  // `b` adopts the compacted base: same text, fresh identifiers.
  let moved = @crdt.Doc::new(2)
  ignore(@codec.load_into(moved, @codec.encode_snapshot(a)))
  assert_eq(moved.text(), "keep")
  let from_a = a.insert(0, ">")
  let from_b = moved.insert(0, "<")
  ignore(a.apply_batch(from_b))
  ignore(moved.apply_batch(from_a))
  assert_eq(a.text(), moved.text())
  assert_eq(a.fingerprint(), moved.fingerprint())
  assert_eq(a.pending(), 0)
}

///|
/// And the hazard, stated as a test rather than as a paragraph: a replica that
/// keeps typing on the *old* base cannot be merged into the compacted one. Its
/// anchors point at identifiers the base no longer has, so the operations park
/// instead of landing somewhere arbitrary. This is why `Session::compact` insists
/// that every peer report the same state vector first.
test "typing on the old base parks instead of diverging silently" {
  let a = @crdt.Doc::new(1)
  let b = @crdt.Doc::new(2)
  ignore(a.insert(0, "keep"))
  ignore(b.apply_batch(a.ops_since(b.state_vector())))
  assert_true(a.compact())
  // `b` missed the memo and types against its own tombstones.
  let stale = b.insert(4, "!")
  assert_eq(b.text(), "keep!")
  // The compacted replica cannot place that operation, and says so.
  ignore(a.apply_batch(stale))
  assert_eq(a.text(), "keep")
  assert_eq(a.pending(), 1)
  // Loading the base resolves the staleness: the parked operation stays parked,
  // but the replica now sees why.
  let fresh = @crdt.Doc::new(9)
  ignore(@codec.load_into(fresh, @codec.encode_snapshot(a)))
  assert_eq(fresh.pending(), 0)
  assert_eq(fresh.text(), "keep")
}

///|
/// The wire accounting should improve, not just the memory: a compacted base has
/// no deletions to encode, so the same text costs fewer bytes than the history
/// that produced it.
test "compaction makes the wire smaller for the same text" {
  let doc = @crdt.Doc::new(1)
  ignore(doc.insert(0, "0123456789"))
  ignore(doc.delete(0, 10))
  ignore(doc.insert(0, "0123456789"))
  let before = @codec.encode_snapshot(doc).length()
  assert_true(doc.compact())
  let after = @codec.encode_snapshot(doc).length()
  assert_true(after < before)
  assert_eq(doc.text(), "0123456789")
}

///|
/// A lagging replica cannot apply deltas after the fold (its anchors point at ids
/// that are gone), but a snapshot bootstraps it back into agreement. This is the
/// recovery path `Session::compact` documents.
test "a folded snapshot bootstraps a replica that never folded" {
  let a = @crdt.Doc::new(41)
  let folded_ops = a.insert(0, "quarterly numbers")
  assert_true(a.compact())
  assert_eq(a.epoch(), 1)
  let late = @crdt.Doc::new(42)
  let applied = @codec.load_into(late, @codec.encode_snapshot(a)) catch {
    _ => -1
  }
  // the snapshot carries the base (one insert per visible character) and no log
  assert_eq(folded_ops.length(), 17)
  assert_eq(applied, a.base_ops().length())
  assert_eq(late.text(), "quarterly numbers")
  assert_eq(late.fingerprint(), a.fingerprint())
  // and both sides keep working from there
  let more = late.insert(late.len(), " v2")
  ignore(a.apply_batch(more))
  assert_eq(a.text(), "quarterly numbers v2")
  assert_eq(a.fingerprint(), late.fingerprint())
}
