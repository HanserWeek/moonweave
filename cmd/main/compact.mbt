///|
/// `compact`: the before/after of folding edit history away.
///
/// The command exists so the claim can be checked instead of believed: it prints
/// the tombstone count before and after, the snapshot size before and after, and
/// then proves that the two replicas still merge by typing on both sides after the
/// rewrite and comparing fingerprints.

///|
/// Run: `moon run cmd/main -- compact`
pub fn compact() -> Unit {
  let s = @session.Session::new("long-lived")
  s.join("alice", 1)
  s.join("bob", 2)
  s.type_text("alice", 0, "meeting notes: the plan is to ship on friday")
  ignore(s.sync_all())
  // A realistic editing session: a lot of text typed, a lot of it removed again.
  for round in 0..<3 {
    let line = "\n- item \{round}: draft that will be rewritten"
    ignore(s.type_text("bob", s.peer("bob").len(), line))
    ignore(s.sync_all())
  }
  ignore(s.delete("alice", 0, 34))
  ignore(s.sync_all())
  let doc = s.peer("alice")
  let text_before = doc.text()
  let slab_before = doc.slab_size()
  let tombs_before = doc.tombstones()
  let snap_before = @codec.encode_snapshot(doc).length()
  let ops_before = doc.ops().length()
  println("--- before compaction ---")
  println(
    "visible \{doc.len()}  tombstones \{tombs_before}  slab \{slab_before}  ops \{ops_before}  snapshot \{snap_before} B",
  )
  let compacted = s.compact()
  println("")
  println("--- after compaction (compacted replicas: \{compacted}) ---")
  for name in s.peers() {
    let d = s.peer(name)
    println(
      "  \{name}: visible \{d.len()}  tombstones \{d.tombstones()}  slab \{d.slab_size()}  ops \{d.ops().length()}  epoch \{d.epoch()}  fingerprint \{d.fingerprint()}",
    )
  }
  let after = s.peer("alice")
  let snap_after = @codec.encode_snapshot(after).length()
  println(
    "snapshot \{snap_before} B -> \{snap_after} B  (base \{after.base_vector().length()} clients)",
  )
  println("text preserved: \{after.text() == text_before}")
  println("")
  println("--- the document keeps working ---")
  ignore(s.type_text("alice", 0, "A: "))
  ignore(s.type_text("bob", s.peer("bob").len(), "  [bob]"))
  ignore(s.sync_all())
  println("alice: \"" + s.peer("alice").text() + "\"")
  println("bob  : \"" + s.peer("bob").text() + "\"")
  println(
    "converged after editing: \{s.converged()}  pending \{s.peer("alice").pending()}/\{s.peer("bob").pending()}",
  )
}
