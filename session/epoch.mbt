///|
/// Epoch reconciliation.
///
/// A fold (`Doc::compact`) gives every visible character a new id, so a replica
/// that did not fold holds anchors that no longer exist anywhere. Deltas cannot
/// repair that: the laggard's operations queue forever, and pushing the folded
/// replica's *base* into the laggard would duplicate its text.
///
/// The only sound repair is replacement — rebuild the laggard from the folded
/// replica's snapshot. These functions make that explicit instead of letting a
/// delta silently corrupt the room, and `sync_all` calls them automatically so a
/// room that compacted while a tab was closed heals itself on the next sync.
///
/// What is lost: edits the laggard made *after* the fold, because they are
/// anchored on ids that no longer have a position. They were already unreachable,
/// so the repair makes the loss visible rather than pretending it did not happen.

///|
/// True when every replica has folded the same number of times.
pub fn Session::epochs_agree(self : Session) -> Bool {
  if self.peers.length() == 0 {
    return true
  }
  let first = self.peer(self.peers[0]).epoch()
  for peer in self.peers {
    if self.peer(peer).epoch() != first {
      return false
    }
  }
  true
}

///|
/// Rebuild one replica from another's snapshot, keeping its client id.
///
/// This is a replacement, not a merge: the replica's own history is dropped. The
/// return value is the number of bytes the snapshot cost; the log records how
/// many operations were discarded, because that number is the price of folding
/// while someone was away.
pub fn Session::rejoin(self : Session, name : String, from : String) -> Int32 {
  let old = self.peer(name)
  let client = old.replica()
  let discarded = old.ops().length()
  let blob = @codec.save(self.peer(from))
  let fresh = @crdt.Doc::new(client)
  let applied = @codec.load_into(fresh, blob) catch { _ => 0 }
  // The rebuilt replica advertises exactly the source's clocks: keeping the ones
  // from the history it just dropped would make two replicas with identical text
  // report different fingerprints.
  let source = self.peer(from)
  fresh.adopt_state_vector(source.state_vector())
  // No re-fold: the loaded items already carry the sender's ids, so remember that
  // they are the base instead of renumbering them. Renumbering would leave the two
  // replicas claiming different base ranges, and the next delta would duplicate
  // text instead of converging.
  fresh.adopt_base(source.base_vector())
  fresh.set_epoch(source.epoch())
  self.docs[name] = fresh
  self.log.push(
    "rejoin \{name} from \{from}: \{applied} ops, \{blob.length()} bytes, discarded \{discarded} local ops",
  )
  blob.length()
}

///|
/// Bring every replica up to the highest epoch in the room. Returns the number of
/// replicas rebuilt (0 when they already agree).
pub fn Session::heal_epochs(self : Session) -> Int32 {
  if self.epochs_agree() {
    return 0
  }
  let mut newest = self.peers[0]
  for peer in self.peers {
    if self.peer(peer).epoch() > self.peer(newest).epoch() {
      newest = peer
    }
  }
  let mut healed = 0
  for peer in self.peer_names() {
    if self.peer(peer).epoch() < self.peer(newest).epoch() {
      ignore(self.rejoin(peer, newest))
      healed = healed + 1
    }
  }
  healed
}

///|
/// The replica names, in join order. `peers()` is the public accessor; this one
/// exists so the reconciliation loop does not walk a copy it might mutate.
fn Session::peer_names(self : Session) -> Array[String] {
  let out : Array[String] = []
  for peer in self.peers {
    out.push(peer)
  }
  out
}
