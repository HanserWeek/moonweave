///|
/// A collaborative session: a named group of replicas that edit the same
/// document and synchronise over the MoonWeave wire format.
///
/// The session is the "product" layer of MoonWeave. It owns the replicas, counts
/// the bytes that actually cross the network, and can answer the one question a
/// collaborative editor must always answer: *have all replicas converged?*
pub struct Session {
  name : String
  peers : Array[String]
  docs : Map[String, @crdt.Doc]
  presence : @aware.Presence
  mut frames : Int32
  mut bytes : Int32
  mut aware_bytes : Int32
  log : Array[String]
}

///|
pub fn Session::new(name : String) -> Session {
  {
    name,
    peers: [],
    docs: Map([]),
    presence: @aware.Presence::new(),
    frames: 0,
    bytes: 0,
    aware_bytes: 0,
    log: [],
  }
}

///|
pub fn Session::name(self : Session) -> String {
  self.name
}

///|
pub fn Session::peers(self : Session) -> Array[String] {
  let out : Array[String] = []
  for peer in self.peers {
    out.push(peer)
  }
  out
}

///|
/// Add a replica under `name`, identified on the wire by `client`. Joining also
/// publishes a presence record, so the other replicas learn the name and colour
/// before the user has typed anything.
pub fn Session::join(self : Session, name : String, client : Int32) -> Unit {
  self.docs[name] = @crdt.Doc::new(client)
  self.peers.push(name)
  let peer : @aware.Peer = {
    client,
    name,
    color: @aware.color_for(client),
    cursor: 0,
    clock: 1,
  }
  ignore(self.presence.apply(peer))
  self.log.push("join \{name} as replica \{client}")
}

///|
/// The document of one replica.
pub fn Session::peer(self : Session, name : String) -> @crdt.Doc {
  match self.docs.get(name) {
    Some(doc) => doc
    None => @crdt.Doc::new(0)
  }
}

///|
/// Type `text` at `pos` on behalf of one replica.
pub fn Session::type_text(
  self : Session,
  peer : String,
  pos : Int32,
  text : String,
) -> Unit {
  let doc = self.peer(peer)
  let ops = doc.insert(pos, text)
  self.log.push("type \{peer} @\{pos} \"\{text}\" (\{ops.length()} ops)")
}

///|
/// Delete `count` characters at `pos` on behalf of one replica.
pub fn Session::delete(
  self : Session,
  peer : String,
  pos : Int32,
  count : Int32,
) -> Unit {
  let doc = self.peer(peer)
  let ops = doc.delete(pos, count)
  self.log.push("delete \{peer} @\{pos} x\{count} (\{ops.length()} ops)")
}

///|
/// Set a last-writer-wins metadata slot (a cursor, a title, a user name).
pub fn Session::set_meta(
  self : Session,
  peer : String,
  key : String,
  value : String,
) -> Unit {
  let doc = self.peer(peer)
  ignore(doc.set_meta(key, value))
  self.log.push("meta \{peer} \{key}=\{value}")
}

///|
/// Move one replica's cursor. This travels on the presence channel: it is
/// weather, not history, so it never enters the document or its snapshot.
pub fn Session::set_cursor(self : Session, peer : String, pos : Int32) -> Unit {
  let doc = self.peer(peer)
  let clock = self.presence.next_clock(doc.replica()) + 1
  let entry : @aware.Peer = {
    client: doc.replica(),
    name: peer,
    color: @aware.color_for(doc.replica()),
    cursor: pos,
    clock,
  }
  ignore(self.presence.apply(entry))
}

///|
/// Format `count` characters at `pos` on behalf of one replica.
///
/// The operations are ordinary history (unlike presence): they travel through
/// the document log, they are undoable, and they converge like any other edit.
pub fn Session::format(
  self : Session,
  peer : String,
  pos : Int32,
  count : Int32,
  key : String,
  value : String,
) -> Array[@crdt.Op] {
  let doc = self.peer(peer)
  let ops = doc.mark(pos, count, key, value)
  self.log.push(
    "format \{peer} @\{pos} x\{count} \{key}=\{value} (\{ops.length()} ops)",
  )
  ops
}

///|
/// Everybody this session believes is present, ordered by client id.
pub fn Session::presence(self : Session) -> Array[@aware.Peer] {
  self.presence.list()
}

///|
/// Drop presence entries for replicas that are no longer connected.
pub fn Session::prune_presence(self : Session) -> Int32 {
  let alive : Array[Int32] = []
  for name in self.peers {
    alive.push(self.peer(name).replica())
  }
  let gone = self.presence.prune(alive)
  if gone > 0 {
    self.log.push("pruned \{gone} presence entr(ies)")
  }
  gone
}

///|
/// Encode the presence view as one frame, for the transport to ship.
pub fn Session::aware_frame(self : Session) -> Array[Byte] {
  let wire = self.presence.encode()
  self.aware_bytes = self.aware_bytes + wire.length()
  wire
}

///|
/// Merge a presence frame from a transport. Returns the number of entries that
/// changed; an unreadable frame costs nothing but the cursor.
pub fn Session::merge_aware(self : Session, data : Array[Byte]) -> Int32 {
  let remote = @aware.Presence::decode(data) catch { _ => return 0 }
  let changed = self.presence.merge(remote)
  self.aware_bytes = self.aware_bytes + data.length()
  changed
}

///|
/// Undo the last batch of one replica. The operations are ordinary text edits, so
/// they have to be shipped to the other replicas like any other change.
pub fn Session::undo(self : Session, peer : String) -> Array[@crdt.Op] {
  let ops = self.peer(peer).undo()
  self.log.push("undo \{peer}: \{ops.length()} ops")
  ops
}

///|
/// Redo the last undone batch of one replica.
pub fn Session::redo(self : Session, peer : String) -> Array[@crdt.Op] {
  let ops = self.peer(peer).redo()
  self.log.push("redo \{peer}: \{ops.length()} ops")
  ops
}

///|
/// A replica leaves the room (closed tab, dropped connection). Its document is
/// kept — the room still knows what it wrote — but it stops being a live peer and
/// its cursor disappears from presence.
pub fn Session::leave(self : Session, name : String) -> Bool {
  let mut found = false
  let mut client = 0
  let kept : Array[String] = []
  for peer in self.peers {
    if peer == name {
      found = true
      client = self.peer(peer).replica()
    } else {
      kept.push(peer)
    }
  }
  if !found {
    return false
  }
  self.peers.clear()
  for peer in kept {
    self.peers.push(peer)
  }
  ignore(self.presence.drop(client))
  self.log.push("leave \{name} (replica \{client})")
  true
}

///|
/// Ship one replica's undo/redo operations to another replica.
pub fn Session::ship(
  self : Session,
  to : String,
  ops : Array[@crdt.Op],
) -> Int32 {
  if ops.length() == 0 {
    return 0
  }
  let wire = @codec.encode_delta(ops)
  let target = self.peer(to)
  let frame = @codec.decode_lenient(wire)
  ignore(target.apply_batch(frame.ops))
  self.frames = self.frames + 1
  self.bytes = self.bytes + wire.length()
  wire.length()
}

///|
/// Save one replica to a snapshot blob a browser tab could put in local storage.
pub fn Session::save(self : Session, peer : String) -> Array[Byte] {
  let blob = @codec.save(self.peer(peer))
  self.log.push("save \{peer}: \{blob.length()} bytes")
  blob
}

///|
/// Load a stored snapshot into an existing replica. This is a merge, not an
/// overwrite: whatever the replica did while the tab was closed survives.
pub fn Session::load(
  self : Session,
  peer : String,
  blob : Array[Byte],
) -> Int32 {
  let applied = @codec.load_into(self.peer(peer), blob) catch { _ => 0 }
  self.log.push("load \{peer}: \{applied} ops from \{blob.length()} bytes")
  applied
}

///|
/// Deliver everything `from` knows and `to` does not. Returns the number of
/// bytes that crossed the wire.
pub fn Session::sync(self : Session, from : String, to : String) -> Int32 {
  let source = self.peer(from)
  let target = self.peer(to)
  // Different fold counts mean different id spaces. Shipping a delta across that
  // boundary would either strand the laggard's operations in `pending` or paste the
  // folded base on top of text it already has. Refuse, and let `Session::rejoin`
  // rebuild the laggard from a snapshot.
  if source.epoch() != target.epoch() {
    self.log.push(
      "sync \{from} -> \{to}: refused, epochs \{source.epoch()}/\{target.epoch()} differ",
    )
    return 0
  }
  // Known-set diff, not a state vector: a peer that missed a frame in the middle
  // of another replica's stream advertises a high-water mark past the hole, and a
  // state vector would skip those operations forever. See Doc::has_op.
  let ops = source.missing_ops(target)
  if ops.length() == 0 && source.meta_same_as(target) {
    return 0
  }
  let payload : Array[@crdt.Op] = []
  for op in ops {
    payload.push(op)
  }
  if !source.meta_same_as(target) {
    for op in source.meta_ops() {
      payload.push(op)
    }
  }
  let wire = @codec.encode_delta(payload)
  let frame = @codec.decode_lenient(wire)
  ignore(target.apply_batch(frame.ops))
  self.frames = self.frames + 1
  self.bytes = self.bytes + wire.length()
  self.log.push(
    "sync \{from} -> \{to}: \{payload.length()} ops, \{wire.length()} bytes",
  )
  wire.length()
}

///|
/// Sync every pair in both directions until no replica is missing anything.
pub fn Session::sync_all(self : Session) -> Int32 {
  // Deliberately no automatic healing here. Rebuilding a laggard while other
  // replicas keep typing can re-inject base operations as fresh inserts, so
  // crossing an epoch boundary is an explicit reconnect (`Session::rejoin`), not
  // something a sync pass does behind the user's back.
  let mut rounds = 0
  let mut moving = true
  while moving && rounds < 8 {
    let mut delivered = 0
    for i in 0..<self.peers.length() {
      for j in 0..<self.peers.length() {
        if i != j {
          delivered = delivered + self.sync(self.peers[i], self.peers[j])
        }
      }
    }
    moving = delivered > 0
    rounds = rounds + 1
  }
  rounds
}

///|
/// True when every replica holds exactly the same text and the same metadata.
pub fn Session::converged(self : Session) -> Bool {
  if self.peers.length() < 2 {
    return true
  }
  let first = self.peer(self.peers[0])
  for i in 1..<self.peers.length() {
    let other = self.peer(self.peers[i])
    if other.fingerprint() != first.fingerprint() {
      return false
    }
  }
  true
}

///|
/// Total frames and bytes exchanged so far.
pub fn Session::stats(self : Session) -> (Int32, Int32) {
  (self.frames, self.bytes)
}

///|
/// The step-by-step log of what the session did.
pub fn Session::history(self : Session) -> Array[String] {
  let out : Array[String] = []
  for line in self.log {
    out.push(line)
  }
  out
}

///|
/// Pad `s` on the right to `width` columns.
fn pad_end(s : String, width : Int32) -> String {
  let chars = s.to_array()
  let mut out = s
  let mut i = chars.length()
  while i < width {
    out = out + " "
    i = i + 1
  }
  out
}

///|
/// Pad `n` on the left to `width` columns.
fn pad_start(n : Int32, width : Int32) -> String {
  let s = n.to_string()
  let len = s.to_array().length()
  let mut out = ""
  let mut i = len
  while i < width {
    out = out + " "
    i = i + 1
  }
  out + s
}

///|
/// A human readable table of every replica in the session.
pub fn Session::report(self : Session) -> String {
  let mut out = "session \{self.name}\n"
  out = out +
    pad_end("replica", 12) +
    pad_end("chars", 8) +
    pad_end("tombstones", 12) +
    pad_end("pending", 10) +
    "  fingerprint\n"
  for peer in self.peers {
    let doc = self.peer(peer)
    out = out +
      pad_end(peer, 12) +
      pad_start(doc.len(), 8) +
      pad_start(doc.tombstones(), 10) +
      pad_start(doc.pending(), 10) +
      "  " +
      doc.fingerprint() +
      "\n"
  }
  let (frames, bytes) = self.stats()
  let conv = self.converged()
  let total = "\{frames} frames, \{bytes} bytes on the wire, converged=\{conv}"
  out + total
}
