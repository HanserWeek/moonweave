///|
/// `collab` — the whole stack in one scene: two peers, presence cursors, an undo
/// that has to travel, and a third peer that leaves.
///
/// The point of this demo is that none of these features is special-cased: the
/// undo is two ordinary delete operations, the cursors ride a discardable frame,
/// and the departure is a prune of presence, not a document event.
fn hex_color(color : Int32) -> String {
  "#" +
  two_hex((color >> 16) & 0xFF) +
  two_hex((color >> 8) & 0xFF) +
  two_hex(color & 0xFF)
}

///|
fn two_hex(value : Int32) -> String {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  digits[(value >> 4) & 0xF].to_string() + digits[value & 0xF].to_string()
}

///|
fn print_presence(s : @session.Session) -> Unit {
  for peer in s.presence() {
    let cursor = if peer.cursor < 0 {
      "none"
    } else {
      "char " + peer.cursor.to_string()
    }
    println(
      "  " +
      peer.name +
      " (" +
      hex_color(peer.color) +
      ") clock=" +
      peer.clock.to_string() +
      " cursor=" +
      cursor,
    )
  }
}

///|
fn collab() -> Unit {
  let s = @session.Session::new("collab")
  s.join("alice", 11)
  s.join("bob", 12)
  s.join("carol", 13)
  s.type_text("alice", 0, "Design review: the merge must survive a plane.")
  ignore(s.sync_all())
  s.set_cursor("alice", 14)
  s.set_cursor("bob", 21)
  s.set_cursor("carol", 0)
  println("--- presence ---")
  print_presence(s)
  println("  wire: \{s.aware_frame().length()} bytes for the whole view")
  println("")
  println("--- the network drops ---")
  s.type_text("alice", 54, " (offline)")
  let bob_ops = s.peer("bob").delete(0, 14)
  let alice_undo = s.undo("alice")
  println("  alice appended a phrase, bob cut the first word")
  println(
    "  alice then took her own last batch back: \{alice_undo.length()} ordinary operations",
  )
  println("  text on alice: [\{s.peer("alice").text()}]")
  println("  text on bob:   [\{s.peer("bob").text()}]")
  println("")
  println("--- carol closes her tab ---")
  ignore(s.leave("carol"))
  let gone = s.prune_presence()
  println(
    "  carol left; presence now lists \{s.presence().length()} peer(s) (extra prunes: \{gone})",
  )
  println("")
  println("--- the network returns ---")
  ignore(s.peer("bob").apply_batch(bob_ops))
  s.set_cursor("bob", 0)
  let rounds = s.sync_all()
  let (_frames, bytes) = s.stats()
  println("  \{rounds} sync round(s)")
  println("  merged text: [\{s.peer("alice").text()}]")
  println(
    "  converged: \{s.converged()}  (fingerprints \{s.peer("alice").fingerprint()} / \{s.peer("bob").fingerprint()})",
  )
  println("  bytes on the wire so far: \{bytes}")
  println("")
  println("--- history stacks ---")
  for name in s.peers() {
    let doc = s.peer(name)
    println("  " + name + ": " + doc.history())
  }
  println("")
  println("--- redo on alice, shipped as a normal edit ---")
  let redo_ops = s.redo("alice")
  ignore(s.ship("bob", redo_ops))
  ignore(s.sync_all())
  println("  redo ops: \{redo_ops.length()}, alice=[\{s.peer("alice").text()}]")
  println(
    "  bob=[\{s.peer("bob").text()}] converged=\{s.converged()} (fingerprint \{s.peer("bob").fingerprint()})",
  )
}

///|
/// `persist` — what a browser tab does when it is closed and reopened: save a
/// snapshot, keep editing elsewhere, then load the stale blob and merge.
fn persist() -> Unit {
  let live = @session.Session::new("persist")
  live.join("alice", 21)
  live.join("bob", 22)
  live.type_text("alice", 0, "notes from the offline session")
  ignore(live.sync_all())
  let blob = live.save("alice")
  println("--- saved a snapshot ---")
  println(
    "  \{blob.length()} bytes, \{live.peer("alice").ops().length()} operations, fingerprint \{live.peer("alice").fingerprint()}",
  )
  let (ok, fp) = @codec.verify_snapshot(live.peer("alice"), blob) catch {
    _ => (false, "")
  }
  println("  reload verifies: \{ok} (\{fp})")
  println("")
  println("--- the tab was closed; the room kept moving ---")
  println("  bob kept typing on his device while alice was away")
  println("")
  println("--- alice's tab reopens and restores from storage ---")
  let reopened = @session.Session::new("persist")
  reopened.join("alice", 21)
  reopened.join("bob", 22)
  let restored = reopened.load("alice", blob)
  println("  restored \{restored} operation(s) into a fresh replica")
  println("  before merging anything else: [\{reopened.peer("alice").text()}]")
  reopened.type_text("bob", 32, " — and three more lines")
  ignore(reopened.sync_all())
  println(
    "  after bob's device sends what was missed: [\{reopened.peer("alice").text()}]",
  )
  println("  converged: \{reopened.converged()}")
  println("")
  println("--- the same stale blob loaded twice ---")
  let again = reopened.load("alice", blob)
  println("  second load merged \{again} operation(s): duplicates are no-ops")
  println("  text unchanged: [\{reopened.peer("alice").text()}]")
  let chars = reopened.peer("alice").len()
  println(
    "  snapshot size: \{(blob.length() * 100) / chars / 100}.\{((blob.length() * 100) / chars) % 100} bytes per character",
  )
}
