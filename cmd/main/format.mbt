///|
/// `format` - what concurrent formatting does when the peers are offline.
///
/// The interesting case is not "two people bold different words" (that is easy),
/// it is **two people formatting the same characters differently** and then
/// meeting again. There is no server to arbitrate, so the document has to have a
/// rule that does not depend on who reconnects first. The rule here is per
/// character per key: the larger `(client, seq)` wins, because that is a total
/// order every replica computes identically.
fn format_demo() -> Unit {
  let s = @session.Session::new("format-demo")
  s.join("alice", 101)
  s.join("bob", 102)
  s.type_text("alice", 0, "collaborative editing")
  ignore(s.sync_all())
  println("--- shared text ---")
  println("  \{s.peer("alice").text()}")
  println("  html: \{s.peer("alice").to_html()}")
  println("")
  println("--- both go offline and format the same span differently ---")
  let a_ops = s.format("alice", 0, 13, "b", "1")
  let b_ops = s.format("bob", 9, 7, "i", "1")
  let b_off = s.format("bob", 0, 13, "b", "")
  println("  alice: bold over [0,13)        (\{a_ops.length()} op)")
  println("  bob  : italic over [9,16)      (\{b_ops.length()} op)")
  println("  bob  : clear bold over [0,13)  (\{b_off.length()} op)")
  println("  alice locally: \{s.peer("alice").to_html()}")
  println("  bob   locally: \{s.peer("bob").to_html()}")
  println("")
  println("--- reconnect ---")
  println("  sync rounds: \{s.sync_all()}")
  let merged_a = s.peer("alice").to_html()
  let merged_b = s.peer("bob").to_html()
  println("  alice: \{merged_a}")
  println("  bob  : \{merged_b}")
  println("")
  if merged_a == merged_b {
    println("both replicas agree, without asking anyone who was first.")
  } else {
    println("DIVERGED - this is a bug, please report the two strings above.")
  }
  println("")
  println("why the shared span kept bob's clear: his mark carries a larger")
  println("(client, seq), and every replica compares that pair the same way.")
  println("")
  // The same document, folded into a base and rebuilt from bytes: formatting has
  // to survive compaction and the wire, not just the in-memory merge.
  ignore(s.compact())
  let bytes = s.save("alice")
  let rebuilt = @crdt.Doc::new(400)
  let applied = @codec.load_into(rebuilt, bytes) catch { _ => -1 }
  println("--- snapshot round trip ---")
  println("  \{applied} operations, \{bytes.length()} bytes")
  println("  html after reload: \{rebuilt.to_html()}")
  println("  same as live: \{rebuilt.to_html() == s.peer("alice").to_html()}")
  println("")
  println("--- wire cost of one mark ---")
  let probe = @crdt.Doc::new(1)
  let ins = probe.insert(0, "abcdefgh")
  let mark = probe.mark(2, 4, "b", "1")
  let frame = @codec.encode_delta(ins)
  let framed = @codec.encode_delta(mark)
  println("  8 characters          : \{frame.length()} bytes")
  println("  a mark over 4 of them : \{framed.length()} bytes")
  println("  (≈5 + key + value + 3 per target: ids, not ranges)")
}
