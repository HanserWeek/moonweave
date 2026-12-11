///|
/// The session layer is what a real editor embeds: named replicas, offline
/// edits, explicit syncs, and a report that proves convergence.

///|
test "two peers converge after editing offline" {
  let s = @session.Session::new("pair")
  s.join("alice", 1)
  s.join("bob", 2)
  s.type_text("alice", 0, "hello")
  s.type_text("bob", 0, "world")
  assert_true(!s.converged())
  let bytes = s.sync("alice", "bob")
  assert_true(bytes > 0)
  ignore(s.sync("bob", "alice"))
  assert_true(s.converged())
  assert_eq(s.peer("alice").text(), s.peer("bob").text())
  assert_eq(s.peer("alice").len(), 10)
  assert_eq(s.peer("alice").pending(), 0)
}

///|
test "sync is a no-op when the peer is already up to date" {
  let s = @session.Session::new("idle")
  s.join("a", 7)
  s.join("b", 8)
  s.type_text("a", 0, "abc")
  ignore(s.sync("a", "b"))
  let (frames_before, bytes_before) = s.stats()
  let again = s.sync("a", "b")
  let (frames_after, bytes_after) = s.stats()
  assert_eq(again, 0)
  assert_eq(frames_before, frames_after)
  assert_eq(bytes_before, bytes_after)
}

///|
test "deletions replicate and tombstones stay behind" {
  let s = @session.Session::new("del")
  s.join("a", 1)
  s.join("b", 2)
  s.type_text("a", 0, "moonweave")
  ignore(s.sync_all())
  s.delete("b", 4, 4)
  ignore(s.sync_all())
  assert_true(s.converged())
  assert_eq(s.peer("a").text(), "moone")
  assert_eq(s.peer("a").tombstones(), 4)
  assert_eq(s.peer("b").tombstones(), 4)
}

///|
test "metadata converges with last writer wins" {
  let s = @session.Session::new("meta")
  s.join("a", 1)
  s.join("b", 2)
  s.type_text("a", 0, "shared")
  ignore(s.sync_all())
  s.set_meta("a", "cursor", "0")
  s.set_meta("b", "cursor", "3")
  ignore(s.sync_all())
  assert_true(s.converged())
  assert_eq(s.peer("a").meta("cursor"), s.peer("b").meta("cursor"))
}

///|
test "three peers converge and the report proves it" {
  let s = @session.Session::new("trio")
  s.join("alice", 11)
  s.join("bob", 22)
  s.join("carol", 33)
  s.type_text("alice", 0, "The quick brown fox")
  ignore(s.sync_all())
  s.type_text("bob", 4, "very ")
  s.delete("carol", 0, 4)
  s.type_text("alice", 0, "> ")
  let rounds = s.sync_all()
  assert_true(rounds >= 1)
  assert_true(s.converged())
  let report = s.report()
  assert_true(report.contains("alice"))
  assert_true(report.contains("carol"))
  assert_true(report.contains("converged=true"))
  for name in s.peers() {
    assert_true(s.peer(name).check_invariants())
  }
}

///|
test "history records every step" {
  let s = @session.Session::new("log")
  s.join("a", 1)
  s.join("b", 2)
  s.type_text("a", 0, "hi")
  ignore(s.sync("a", "b"))
  let history = s.history()
  assert_eq(history.length(), 4)
  assert_true(history[0].contains("join a"))
  assert_true(history[3].contains("sync a -> b"))
}
