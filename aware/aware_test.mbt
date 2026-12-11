///|
/// Presence is a merge, not a history: the same frames delivered in any order
/// have to leave every replica with the same view.
test "presence merge is order independent" {
  let a = @aware.Presence::new()
  ignore(a.apply(@aware.Peer::new(1, "alice", 3, 4, 0)))
  ignore(a.apply(@aware.Peer::new(2, "bob", 5, 9, 1)))
  let b = @aware.Presence::new()
  ignore(b.apply(@aware.Peer::new(2, "bob", 5, 9, 1)))
  ignore(b.apply(@aware.Peer::new(1, "alice", 3, 4, 0)))
  assert_eq(a.encode(), b.encode())
  assert_eq(a.summary(), "peers=2 | alice#1 @4 | bob#2 @9")
}

///|
/// A stale frame must never undo a newer cursor: that is exactly what a delayed
/// packet does on a bad network.
test "lww keeps the newest cursor" {
  let p = @aware.Presence::new()
  assert_true(p.apply(@aware.Peer::new(7, "zoe", 1, 10, 3)))
  assert_false(p.apply(@aware.Peer::new(7, "zoe", 1, 4, 2)))
  assert_eq(p.get(7).unwrap().cursor, 10)
  assert_true(p.apply(@aware.Peer::new(7, "zoe", 1, 12, 4)))
  assert_eq(p.get(7).unwrap().cursor, 12)
}

///|
test "prune drops peers the transport no longer sees" {
  let p = @aware.Presence::new()
  ignore(p.apply(@aware.Peer::new(1, "alice", 3, 0, 0)))
  ignore(p.apply(@aware.Peer::new(2, "bob", 5, 0, 0)))
  ignore(p.apply(@aware.Peer::new(3, "carol", 8, 0, 0)))
  assert_eq(p.prune([1, 3]), 1)
  assert_true(p.get(2) is None)
  assert_eq(p.count(), 2)
}

///|
test "presence frame roundtrip keeps names, colors and cursors" {
  let p = @aware.Presence::new()
  ignore(p.apply(@aware.Peer::new(4, "丁一", 9, 17, 2)))
  ignore(p.apply(@aware.Peer::new(-9, "neg", 0, -1, 0)))
  let bytes = p.encode()
  assert_true(@aware.is_aware_frame(bytes))
  let back = @aware.Presence::decode(bytes) catch {
    _ => abort("presence frame rejected")
  }
  assert_eq(back.list().length(), 2)
  assert_eq(back.get(4).unwrap().name, "丁一")
  assert_eq(back.get(4).unwrap().cursor, 17)
  assert_eq(back.get(-9).unwrap().cursor, -1)
}

///|
test "a document frame is not mistaken for a presence frame" {
  let frame = @codec.encode_delta([])
  assert_false(@aware.is_aware_frame(frame))
  assert_eq(frame[3].to_int(), @codec.KIND_DELTA)
}

///|
test "bad magic and bad kind are reported rather than guessed" {
  let p = @aware.Presence::new()
  ignore(p.apply(@aware.Peer::new(1, "a", 0, 0, 0)))
  let bytes = p.encode()
  let broken = bytes.copy()
  broken[0] = 0x00
  let magic_rejected = try {
    ignore(@aware.Presence::decode(broken))
    false
  } catch {
    _ => true
  }
  assert_true(magic_rejected)
  let wrong_kind = bytes.copy()
  wrong_kind[3] = 0
  let kind_rejected = try {
    ignore(@aware.Presence::decode(wrong_kind))
    false
  } catch {
    _ => true
  }
  assert_true(kind_rejected)
}

///|
test "a truncated frame is refused, not partially applied" {
  let p = @aware.Presence::new()
  ignore(p.apply(@aware.Peer::new(1, "averylongname", 0, 5, 0)))
  let bytes = p.encode()
  let cut : Array[Byte] = []
  for i in 0..<(bytes.length() - 3) {
    cut.push(bytes[i])
  }
  let refused = try {
    ignore(@aware.Presence::decode(cut))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "next_clock continues from the last published heartbeat" {
  let p = @aware.Presence::new()
  assert_eq(p.next_clock(5), 0)
  ignore(p.apply(@aware.Peer::new(5, "me", 0, 0, 41)))
  assert_eq(p.next_clock(5), 42)
}

///|
/// Two replicas that merged the same entries in opposite orders agree on
/// everything a user can see, including who is where.
test "converged views render identical summaries" {
  let a = @aware.Presence::new()
  ignore(a.apply(@aware.Peer::new(3, "carol", 7, 1, 0)))
  ignore(a.apply(@aware.Peer::new(1, "alice", 2, 0, 0)))
  let b = @aware.Presence::new()
  ignore(b.merge(a))
  ignore(a.merge(b))
  assert_eq(a.summary(), b.summary())
  ignore(a.prune([1]))
  ignore(b.prune([1]))
  assert_eq(a.summary(), b.summary())
}
