///|
/// MoonWeave — a local-first collaborative text engine built on a sequence CRDT.
///
/// This top level package is the one-import facade. Everything below it is also
/// usable directly:
///
/// - `HanserWeek/moonweave/crdt` — the replicated document (operations, merge
///   rules, pending queue, metadata slots).
/// - `HanserWeek/moonweave/codec` — the binary wire format (varint, run length
///   compression, framing, hex helpers).
/// - `HanserWeek/moonweave/session` — a ready made multi replica room that
///   keeps the byte counters for you.

///|
/// Copy every operation `target` is missing from `source` into `target`, and
/// return how many operations were integrated.
///
/// `source` is not modified; call `sync_pair` for a two way exchange.
pub fn pull(source : @crdt.Doc, target : @crdt.Doc) -> Int32 {
  target.apply_batch(source.ops_since(target.state_vector()))
}

///|
/// Exchange the missing operations in both directions. Returns the total number
/// of integrated operations. After this call both documents hold the same text.
pub fn sync_pair(left : @crdt.Doc, right : @crdt.Doc) -> Int32 {
  let to_right = left.ops_since(right.state_vector())
  let to_left = right.ops_since(left.state_vector())
  let mut applied = right.apply_batch(to_right)
  applied += left.apply_batch(to_left)
  applied
}

///|
/// Bring a whole group of replicas to the same state (full mesh, one pass).
pub fn sync_all(docs : Array[@crdt.Doc]) -> Int32 {
  let mut applied = 0
  for i in 0..<docs.length() {
    for j in 0..<docs.length() {
      if i != j {
        applied += pull(docs[i], docs[j])
      }
    }
  }
  applied
}

///|
/// Encode a document as a hex snapshot that survives copy and paste. Pair it
/// with `absorb` to move a document through any text channel.
pub fn share(doc : @crdt.Doc) -> String {
  @codec.to_hex(@codec.encode_snapshot(doc))
}

///|
/// Rebuild a document from a snapshot produced by `share`. Returns `None` when
/// the text is not a MoonWeave snapshot.
pub fn absorb(text : String) -> @crdt.Doc? {
  let bytes = @codec.from_hex(text)
  let frame = @codec.decode(bytes) catch { _ => return None }
  let mut client = 0
  for id, _ in frame.state_vector {
    if id >= client {
      client = id + 1
    }
  }
  let doc = @crdt.Doc::new(client)
  ignore(doc.apply_batch(frame.ops))
  for op in frame.ops {
    match op {
      @crdt.Meta(entry) => doc.meta_restore(entry.key, entry.value)
      _ => ()
    }
  }
  Some(doc)
}

///|
/// Open a collaboration room with the given peers, each one getting its own
/// document replica. Peers are named so logs stay readable.
pub fn room(name : String, peers : Array[String]) -> @session.Session {
  let session = @session.Session::new(name)
  let mut client = 1
  for peer in peers {
    session.join(peer, client)
    client = client + 1
  }
  session
}
