///|
/// Coordinated compaction at the session level.
///
/// The document layer can fold its history away at any point where nothing is
/// parked, but doing so *unilaterally* would strand every peer: their anchors
/// point into a past that no longer exists. So the session is where the decision
/// belongs, and the rule is the strictest one that is still useful — compact only
/// when every replica reports the same state vector.
///
/// That condition is stronger than "converged": two replicas can hold the same
/// text while one of them is still missing operations that the other has folded
/// into its base (`"aaa"` typed in two chunks versus one). The state vector is the
/// thing that says "we know the same operations", so it is the thing that gates
/// the rewrite.
///
/// Returns the number of replicas compacted: `0` means the session declined and
/// nothing changed.
pub fn Session::compact(self : Session) -> Int32 {
  if self.peers.length() == 0 {
    return 0
  }
  let first = self.peer(self.peers[0])
  let mark = first.state_vector()
  for i in 1..<self.peers.length() {
    let other = self.peer(self.peers[i])
    if !same_vector(mark, other.state_vector()) {
      return 0
    }
  }
  let mut compacted = 0
  for name in self.peers {
    if self.peer(name).compact() {
      compacted += 1
    }
  }
  if compacted == self.peers.length() {
    self.log.push("compact: history folded at the common state vector")
    compacted
  } else {
    // A replica refused (something was parked). The others may already have
    // compacted, which is exactly the divergence this guard exists to prevent, so
    // report it loudly instead of pretending the session is fine.
    self.log.push("compact: a replica refused, session may need a full resync")
    compacted
  }
}

///|
/// Do two state vectors describe the same knowledge? Sorted `(client, seq)` pairs,
/// compared element by element.
fn same_vector(a : Array[(Int32, Int32)], b : Array[(Int32, Int32)]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a[i].0 != b[i].0 || a[i].1 != b[i].1 {
      return false
    }
  }
  true
}
