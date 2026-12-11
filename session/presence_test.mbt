///|
/// Presence is a separate channel from the document, and the session shows why:
/// cursors never enter the operation log, never survive a snapshot, and a peer
/// that goes quiet can be pruned without touching a single character.
test "presence travels on its own frame and round-trips" {
  let view = @aware.Presence::new()
  ignore(view.apply(@aware.Peer::new(1, "alice", @aware.color_for(1), 3, 1)))
  ignore(view.apply(@aware.Peer::new(2, "bob", @aware.color_for(2), 9, 1)))
  let wire = view.encode()
  assert_true(@aware.is_aware_frame(wire))
  let back = @aware.Presence::decode(wire) catch { _ => abort("decode failed") }
  assert_eq(back.count(), 2)
  assert_eq(back.get(1).unwrap().cursor, 3)
  assert_eq(back.get(2).unwrap().name, "bob")
}

///|
test "cursor updates merge last-writer-wins per peer" {
  let view = @aware.Presence::new()
  ignore(view.apply(@aware.Peer::new(1, "alice", 0, 4, 5)))
  let stale = view.apply(@aware.Peer::new(1, "alice", 0, 1, 4))
  assert_false(stale)
  assert_eq(view.get(1).unwrap().cursor, 4)
  let fresh = view.apply(@aware.Peer::new(1, "alice", 0, 12, 6))
  assert_true(fresh)
  assert_eq(view.get(1).unwrap().cursor, 12)
}

///|
test "a session publishes presence on join and moves cursors" {
  let session = @session.Session::new("presence")
  session.join("alice", 1)
  session.join("bob", 2)
  assert_eq(session.presence().length(), 2)
  session.set_cursor("alice", 5)
  session.set_cursor("alice", 7)
  let peers = session.presence()
  assert_eq(peers[0].cursor, 7)
  assert_eq(peers[1].cursor, 0)
  let wire = session.aware_frame()
  let other = @session.Session::new("other")
  assert_eq(other.merge_aware(wire), 2)
  assert_eq(other.presence().length(), 2)
}

///|
test "a peer that leaves is pruned, and pruning is idempotent" {
  let session = @session.Session::new("prune")
  session.join("alice", 1)
  session.join("bob", 2)
  let wire = session.aware_frame()
  let shrunk = @session.Session::new("shrunk")
  shrunk.join("alice", 1)
  ignore(shrunk.merge_aware(wire))
  // bob's replica is gone from the live peer set
  let gone = shrunk.prune_presence()
  assert_eq(gone, 1)
  assert_eq(shrunk.presence().length(), 1)
  assert_eq(shrunk.prune_presence(), 0)
}

///|
test "a corrupt presence frame changes nothing" {
  let session = @session.Session::new("bad")
  session.join("alice", 1)
  let junk : Array[Byte] = [0x4D, 0x57, 0x01, 0x02, 0xFF]
  assert_eq(session.merge_aware(junk), 0)
  assert_eq(session.presence().length(), 1)
}

///|
/// The end-to-end property the demo relies on: two replicas offline-edit, one
/// takes its own edit back, and the connection carries both the text change and
/// the cursor without either corrupting the other.
test "undo and cursors coexist on two connected replicas" {
  let session = @session.Session::new("mixed")
  session.join("alice", 1)
  session.join("bob", 2)
  session.type_text("alice", 0, "shared")
  assert_eq(session.sync("alice", "bob") > 0, true)
  // bob edits offline, then alice takes her own typing back
  let bob_ops = session.peer("bob").type_text(6, "!")
  let undo_ops = session.undo("alice")
  session.set_cursor("alice", 0)
  session.set_cursor("bob", 7)
  ignore(session.ship("alice", undo_ops))
  ignore(session.peer("bob").apply_batch(bob_ops))
  assert_eq(session.peer("alice").text(), "")
  assert_eq(session.peer("bob").text(), "shared!")
  assert_eq(session.presence().length(), 2)
  // the two replicas disagree by design here: alice undid, bob typed
  assert_false(session.converged())
  // once the text flows both ways they agree again
  assert_true(session.sync_all() >= 1)
  assert_true(session.converged())
  assert_eq(session.peer("alice").text(), "!")
}

///|
/// A saved session survives a restart: the new process loads the blob and can
/// still merge edits that happened in between.
test "a session saved and reloaded keeps converging" {
  let first = @session.Session::new("persist")
  first.join("alice", 1)
  first.join("bob", 2)
  first.type_text("alice", 0, "draft one")
  ignore(first.sync("alice", "bob"))
  let blob = first.save("alice")
  // the second run has alice's replica rebuilt from storage
  let second = @session.Session::new("persist")
  second.join("alice", 1)
  second.join("bob", 2)
  let applied = second.load("alice", blob)
  assert_eq(applied, 9)
  assert_eq(second.peer("alice").text(), "draft one")
  second.type_text("bob", 9, " two")
  assert_true(second.sync_all() >= 1)
  assert_true(second.converged())
  assert_eq(second.peer("alice").text(), "draft one two")
}

///|
test "leaving drops the cursor but keeps the replica's history" {
  let session = @session.Session::new("leave")
  session.join("alice", 1)
  session.join("bob", 2)
  session.type_text("bob", 0, "bob was here")
  ignore(session.sync_all())
  assert_eq(session.presence().length(), 2)
  assert_true(session.leave("bob"))
  assert_eq(session.presence().length(), 1)
  assert_eq(session.peers().length(), 1)
  // the text bob wrote is still part of the document
  assert_eq(session.peer("alice").text(), "bob was here")
  assert_false(session.leave("nobody"))
}

///|
test "undo shipped to a peer converges through the same code path as typing" {
  let session = @session.Session::new("ship")
  session.join("alice", 1)
  session.join("bob", 2)
  session.type_text("alice", 0, "hello")
  ignore(session.sync("alice", "bob"))
  let ops = session.undo("alice")
  assert_eq(ops.length(), 5)
  let bytes = session.ship("bob", ops)
  assert_eq(bytes > 0, true)
  assert_eq(session.peer("bob").text(), "")
  assert_true(session.converged())
}
