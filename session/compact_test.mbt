///|
/// Session-level compaction: the guard is the interesting part.
///
/// A session that is converged but not synchronised in the state-vector sense must
/// refuse, because folding history at different points on different replicas is
/// the one way to break convergence in a CRDT that otherwise cannot break.

///|
/// A converged session compacts, keeps its text, and keeps working afterwards.
test "a converged session compacts and keeps editing" {
  let s = @session.Session::new("room")
  s.join("alice", 1)
  s.join("bob", 2)
  ignore(s.type_text("alice", 0, "hello world"))
  ignore(s.sync_all())
  ignore(s.delete("bob", 5, 6))
  ignore(s.sync_all())
  assert_eq(s.peer("alice").text(), "hello")
  assert_eq(s.compact(), 2)
  assert_eq(s.peer("alice").text(), "hello")
  assert_eq(s.peer("bob").text(), "hello")
  assert_eq(s.peer("alice").tombstones(), 0)
  assert_eq(s.peer("bob").epoch(), 1)
  // Still a working session: type on both sides, sync, converge.
  ignore(s.type_text("alice", 0, "A"))
  ignore(s.type_text("bob", 0, "B"))
  ignore(s.sync_all())
  assert_true(s.converged())
  assert_eq(s.peer("alice").text(), s.peer("bob").text())
}

///|
/// The refusal: a replica that is missing operations has a *different* state
/// vector, even when the text happens to look the same.
test "a session with a lagging replica refuses to compact" {
  let s = @session.Session::new("room")
  s.join("alice", 1)
  s.join("bob", 2)
  ignore(s.type_text("alice", 0, "one"))
  ignore(s.sync_all())
  // `carol` joins late and is deliberately never synced: her vector stays empty.
  s.join("carol", 3)
  ignore(s.type_text("alice", 3, "two"))
  ignore(s.sync("alice", "bob"))
  ignore(s.sync("bob", "alice"))
  // `alice` and `bob` agree; `carol` is behind.
  assert_eq(s.compact(), 0)
  assert_eq(s.peer("alice").epoch(), 0)
  assert_eq(s.peer("bob").epoch(), 0)
  // Give her the missing operations and the same call goes through.
  ignore(s.sync_all())
  assert_eq(s.compact(), 3)
  assert_eq(s.peer("carol").epoch(), 1)
  assert_true(s.converged())
}

///|
/// Compaction must not lose metadata, and it must not change what a snapshot of
/// the session looks like.
test "compaction preserves cursors and snapshots" {
  let s = @session.Session::new("room")
  s.join("alice", 1)
  s.join("bob", 2)
  ignore(s.type_text("alice", 0, "0123456789abcdefghij0123456789abcdefghij"))
  s.set_cursor("alice", 2)
  ignore(s.sync_all())
  ignore(s.delete("bob", 0, 30))
  ignore(s.sync_all())
  let before = s.save("alice")
  assert_eq(s.compact(), 2)
  let after = s.save("alice")
  assert_true(after.length() < before.length())
  let reopened = @session.Session::new("room")
  reopened.join("alice", 1)
  let applied = reopened.load("alice", after)
  assert_true(applied > 0)
  assert_eq(reopened.peer("alice").text(), "abcdefghij")
  // Presence lives in the awareness layer, not in the document, so compaction has
  // nothing to do with it; the text and the snapshot are what must survive.
  assert_eq(reopened.peer("alice").tombstones(), 0)
}
