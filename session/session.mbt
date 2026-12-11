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
  mut frames : Int32
  mut bytes : Int32
  log : Array[String]
}

///|
pub fn Session::new(name : String) -> Session {
  { name, peers: [], docs: Map([]), frames: 0, bytes: 0, log: [], }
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
/// Add a replica under `name`, identified on the wire by `client`.
pub fn Session::join(self : Session, name : String, client : Int32) -> Unit {
  self.docs[name] = @crdt.Doc::new(client)
  self.peers.push(name)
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
/// Deliver everything `from` knows and `to` does not. Returns the number of
/// bytes that crossed the wire.
pub fn Session::sync(self : Session, from : String, to : String) -> Int32 {
  let source = self.peer(from)
  let target = self.peer(to)
  let ops = source.ops_since(target.state_vector())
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
