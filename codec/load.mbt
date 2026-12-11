///|
/// Persistence: the part of the protocol that decides what a *reopened* replica
/// looks like.
///
/// A snapshot is the whole operation log, so loading one is not "replace the
/// document" — it is merging a very large delta into whatever the replica
/// already has. That distinction is what makes local storage safe in a
/// collaborative editor: a tab that was closed for two hours and one that stayed
/// open both end up with the same document when the closed one reloads, because
/// the reload is a merge, not an overwrite. Applying operations the replica
/// already integrated is a no-op, so a stale snapshot costs time, never
/// correctness.
pub fn load_into(doc : @crdt.Doc, data : Array[Byte]) -> Int32 raise CodecError {
  let frame = decode(data)
  let before = doc.state_vector()
  for op in frame.ops {
    ignore(doc.apply_op(op))
  }
  let _ = doc.flush_pending()
  let after = doc.state_vector()
  // Adopt the sender's vector as well: the operations say what the text is, the
  // vector says how far the sender considers itself caught up. A folded snapshot
  // carries no operations for the folded clients at all, so without this the
  // reopened replica would disagree with its sender on the state vector -- and
  // therefore on the fingerprint -- while showing identical text.
  doc.note_vector(frame.state_vector)
  novel_ops(before, after)
}

///|
/// How many operations the state vector gained: duplicates in a stale blob are
/// merged but change nothing, and the count says so.
fn novel_ops(
  before : Array[(Int32, Int32)],
  after : Array[(Int32, Int32)],
) -> Int32 {
  let known : Map[Int32, Int32] = Map([])
  for pair in before {
    let (client, seq) = pair
    known[client] = seq
  }
  let mut fresh = 0
  for pair in after {
    let (client, seq) = pair
    // sequence numbers are zero based: a client that has sent nothing is at -1
    let prev = match known.get(client) {
      Some(seq) => seq
      None => -1
    }
    if seq > prev {
      fresh = fresh + (seq - prev)
    }
  }
  fresh
}

///|
/// Encode the document so that a later `load_into` (or a peer) can restore it.
pub fn save(doc : @crdt.Doc) -> Array[Byte] {
  encode_snapshot(doc)
}

///|
/// Load a snapshot into a fresh replica and report whether it reproduces the
/// document byte for byte. Used by the CLI and the demo before they trust a
/// stored blob.
pub fn verify_snapshot(
  doc : @crdt.Doc,
  data : Array[Byte],
) -> (Bool, String) raise CodecError {
  let fresh = @crdt.Doc::new(doc.replica())
  let _ = load_into(fresh, data)
  (fresh.fingerprint() == doc.fingerprint(), fresh.fingerprint())
}

///|
/// How much of the wire is saved by storing a snapshot instead of the plain
/// binary serialisation of the same operations, as measured by `bench`.
pub fn packed_bytes(doc : @crdt.Doc) -> Int32 {
  encode_snapshot(doc).length()
}
