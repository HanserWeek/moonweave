///|
/// Epoch reconciliation: a room that folds while one replica is away must heal
/// itself instead of corrupting the laggard.
test "epochs agree until one replica folds" {
  let s = @session.Session::new("room")
  s.join("a", 1)
  s.join("b", 2)
  ignore(s.type_text("a", 0, "hello"))
  ignore(s.sync_all())
  assert_true(s.epochs_agree())
  assert_true(s.peer("a").compact())
  assert_eq(s.peer("a").epoch(), 1)
  assert_true(!s.epochs_agree())
}

///|
test "a delta across epochs is refused instead of pasting the base twice" {
  let s = @session.Session::new("room")
  s.join("a", 1)
  s.join("b", 2)
  ignore(s.type_text("a", 0, "hello"))
  ignore(s.sync_all())
  assert_true(s.peer("a").compact())
  let text_before = s.peer("b").text()
  // b is a laggard; a's base must not be shipped as a delta into b.
  let bytes = s.sync("a", "b")
  assert_eq(bytes, 0)
  assert_eq(s.peer("b").text(), text_before)
  assert_eq(s.peer("b").epoch(), 0)
}

///|
test "a reconnect rebuilds the laggard onto the folded snapshot" {
  let s = @session.Session::new("room")
  s.join("a", 1)
  s.join("b", 2)
  ignore(s.type_text("a", 0, "quarterly numbers"))
  ignore(s.sync_all())
  assert_true(s.peer("a").compact())
  // b edits after the fold: those operations anchor on ids that are about to
  // disappear, which is exactly the loss reconciliation has to make visible.
  ignore(s.type_text("b", 0, "B: "))
  assert_eq(s.peer("b").text(), "B: quarterly numbers")
  // Syncing alone must not pretend to repair a cross-epoch room.
  ignore(s.sync_all())
  assert_true(!s.epochs_agree())
  assert_eq(s.peer("b").text(), "B: quarterly numbers")
  // The reconnect is the repair: b is rebuilt from a's snapshot.
  let bytes = s.rejoin("b", "a")
  assert_true(bytes > 0)
  ignore(s.sync_all())
  assert_true(s.epochs_agree())
  assert_eq(s.peer("b").epoch(), 1)
  assert_eq(s.peer("b").text(), "quarterly numbers")
  assert_true(s.converged())
  // The rebuild is visible in the log rather than silent.
  let mut mentions = 0
  for line in s.history() {
    if line.contains("rejoin") {
      mentions = mentions + 1
    }
  }
  assert_true(mentions >= 1)
}

///|
test "rejoin keeps the replica id so presence still matches" {
  let s = @session.Session::new("room")
  s.join("a", 41)
  s.join("b", 42)
  ignore(s.type_text("a", 0, "text"))
  ignore(s.sync_all())
  assert_true(s.peer("a").compact())
  let bytes = s.rejoin("b", "a")
  assert_true(bytes > 0)
  assert_eq(s.peer("b").replica(), 42)
  assert_eq(s.peer("b").text(), "text")
  assert_eq(s.peer("b").fingerprint(), s.peer("a").fingerprint())
}

///|
test "healing an already-consistent room is a no-op" {
  let s = @session.Session::new("room")
  s.join("a", 1)
  s.join("b", 2)
  ignore(s.type_text("a", 0, "x"))
  ignore(s.sync_all())
  assert_eq(s.heal_epochs(), 0)
  assert_eq(s.heal_epochs(), 0)
}

///|
/// The shape the fuzz loop uses: fold the whole room, keep editing, sync.
test "editing after a coordinated fold still converges" {
  let s = @session.Session::new("room")
  s.join("a", 1)
  s.join("b", 2)
  ignore(s.type_text("a", 0, "abcdefghij"))
  ignore(s.sync_all())
  assert_eq(s.compact(), 2)
  ignore(s.type_text("b", 0, "Z"))
  ignore(s.sync_all())
  assert_eq(s.peer("a").text(), s.peer("b").text())
}
