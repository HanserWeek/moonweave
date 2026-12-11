///|
/// Presence ("awareness") for one document.
///
/// Text operations are history; presence is weather. A cursor is worthless a
/// second later, so it must not enter the operation log, must never be replayed
/// after a reconnect, and must be dropped when the peer that owns it stops
/// talking. This package keeps that traffic in a separate, discardable channel
/// with its own frame kind: peers send their own entry, receivers merge per
/// client with last-writer-wins, and anything not refreshed is pruned.
///
/// Nothing here touches the CRDT. Losing every presence frame costs the session
/// a cursor, never a character.
///
/// Wire magic and version of the shared frame family; kind `2` marks a presence
/// frame, `0` a delta and `1` a snapshot. Two bytes of magic, one byte of
/// version and one byte of kind keep the family recognizable in a packet dump.
pub const MAGIC_0 : Int32 = 0x4D

///|
pub const MAGIC_1 : Int32 = 0x57

///|
pub const VERSION : Int32 = 1

///|
pub const KIND_AWARE : Int32 = 2

///|
/// What a replica publishes about itself. `cursor` is a visible-character
/// offset, `-1` when the replica has nothing to point at (a CLI peer, a peer
/// that closed the document). `clock` is that replica's heartbeat counter and
/// the only field used to order two versions of the same peer.
#derive(Debug, Eq)
pub(all) struct Peer {
  client : Int32
  name : String
  color : Int32
  cursor : Int32
  clock : Int32
}

///|
pub fn Peer::new(
  client : Int32,
  name : String,
  color : Int32,
  cursor : Int32,
  clock : Int32,
) -> Peer {
  { client, name, color, cursor, clock, }
}

///|
/// One replica's view of everybody in the document, itself included.
pub struct Presence {
  peers : Map[Int32, Peer]
}

///|
pub fn Presence::new() -> Presence {
  { peers: Map([]), }
}

///|
/// Number of peers currently known.
pub fn Presence::count(self : Presence) -> Int32 {
  self.peers.length()
}

///|
/// The entry for one client, `None` when unknown or already pruned.
pub fn Presence::get(self : Presence, client : Int32) -> Peer? {
  self.peers.get(client)
}

///|
/// Every peer, ordered by client id so that two replicas that merged the same
/// entries print the same list.
pub fn Presence::list(self : Presence) -> Array[Peer] {
  let out : Array[Peer] = []
  for _, peer in self.peers {
    out.push(peer)
  }
  out.sort_by(fn(a, b) { a.client - b.client })
  out
}

///|
/// A stable colour for a client id, as `0xRRGGBB`. Deterministic so that every
/// replica draws the same person in the same colour without shipping a palette
/// table around.
pub fn color_for(client : Int32) -> Int32 {
  let palette : Array[Int32] = [
    0x4F8CFF, 0x35C08A, 0xF2A93B, 0xE2564E, 0x9B6BF2, 0x27B7C4, 0xD96FA8, 0x8FA33C,
  ]
  let idx = if client < 0 { -client } else { client }
  palette[idx % palette.length()]
}

///|
/// Publish a new version of one peer.
///
/// Returns `true` when the entry was newer than what we held. The comparison is
/// `(clock, client)` — a peer's own counter first, then the client id, which is
/// unique — so the merge is commutative no matter in which order frames arrive.
pub fn Presence::apply(self : Presence, peer : Peer) -> Bool {
  match self.peers.get(peer.client) {
    Some(old) =>
      if peer.clock > old.clock ||
        (peer.clock == old.clock && peer.cursor != old.cursor) {
        self.peers[peer.client] = peer
        true
      } else {
        false
      }
    None => {
      self.peers[peer.client] = peer
      true
    }
  }
}

///|
/// Merge a whole remote view into this one, entry by entry.
pub fn Presence::merge(self : Presence, other : Presence) -> Int32 {
  let mut changed = 0
  for _, peer in other.peers {
    if self.apply(peer) {
      changed += 1
    }
  }
  changed
}

///|
/// Forget peers that are not in `alive`.
///
/// Presence has no wall clock: the transport decides who is still connected and
/// hands the list over. That keeps the merge deterministic — two replicas given
/// the same alive set end up with the same view.
pub fn Presence::prune(self : Presence, alive : Array[Int32]) -> Int32 {
  let keep : Map[Int32, Unit] = Map([])
  for client in alive {
    keep[client] = ()
  }
  let gone : Array[Int32] = []
  for client, _ in self.peers {
    if !keep.contains(client) {
      gone.push(client)
    }
  }
  for client in gone {
    self.peers.remove(client)
  }
  gone.length()
}

///|
/// Forget one peer.
pub fn Presence::drop(self : Presence, client : Int32) -> Bool {
  if self.peers.contains(client) {
    self.peers.remove(client)
    true
  } else {
    false
  }
}

///|
/// Ask for the next heartbeat number a replica may use for itself.
pub fn Presence::next_clock(self : Presence, client : Int32) -> Int32 {
  match self.peers.get(client) {
    Some(peer) => peer.clock + 1
    None => 0
  }
}

///|
/// One-line rendering used by the CLI and by the browser demo's status bar.
pub fn Presence::summary(self : Presence) -> String {
  let out = StringBuilder()
  let peers = self.list()
  out.write_string("peers=" + peers.length().to_string())
  for peer in peers {
    out.write_string(" | " + peer.name + "#" + peer.client.to_string())
    if peer.cursor >= 0 {
      out.write_string(" @" + peer.cursor.to_string())
    }
  }
  out.to_string()
}

///|
/// Encode the whole view as one presence frame.
///
/// Layout: `MW`, version, kind `2`, `uvarint` peer count, then per peer
/// `svarint` client, `uvarint` clock, `uvarint` color, `svarint` cursor
/// (`-1` for none), `string` name.
pub fn Presence::encode(self : Presence) -> Array[Byte] {
  let out : Array[Byte] = []
  out.push(MAGIC_0.to_byte())
  out.push(MAGIC_1.to_byte())
  out.push(VERSION.to_byte())
  out.push(KIND_AWARE.to_byte())
  let peers = self.list()
  @codec.push_uvarint(out, peers.length())
  for peer in peers {
    @codec.push_svarint(out, peer.client)
    @codec.push_uvarint(out, peer.clock)
    @codec.push_uvarint(out, peer.color)
    @codec.push_svarint(out, peer.cursor)
    @codec.push_string(out, peer.name)
  }
  out
}

///|
/// Why a presence frame was refused. Deliberately separate from the document
/// codec's error type: a corrupt cursor is not a corrupt document, and the two
/// channels stay decoupled in the type system as well as on the wire.
pub suberror AwareError {
  Truncated
  BadMagic
  BadVersion(Int32)
  BadKind(Int32)
}

///|
/// Decode a presence frame produced by `encode`.
///
/// A damaged frame raises instead of returning a half-filled view: the caller
/// (a socket loop, a test) decides whether that is worth a reconnect.
pub fn Presence::decode(data : Array[Byte]) -> Presence raise AwareError {
  if data.length() < 4 {
    raise AwareError::Truncated
  }
  let reader = @codec.Reader::new(data)
  let m0 = reader.read_u8() catch { _ => raise AwareError::Truncated }
  let m1 = reader.read_u8() catch { _ => raise AwareError::Truncated }
  if m0 != MAGIC_0 || m1 != MAGIC_1 {
    raise AwareError::BadMagic
  }
  let version = reader.read_u8() catch { _ => raise AwareError::Truncated }
  if version != VERSION {
    raise AwareError::BadVersion(version)
  }
  let kind = reader.read_u8() catch { _ => raise AwareError::Truncated }
  if kind != KIND_AWARE {
    raise AwareError::BadKind(kind)
  }
  let presence = Presence::new()
  let count = reader.read_uvarint() catch { _ => raise AwareError::Truncated }
  let mut i = 0
  while i < count {
    let client = reader.read_svarint() catch {
      _ => raise AwareError::Truncated
    }
    let clock = reader.read_uvarint() catch { _ => raise AwareError::Truncated }
    let color = reader.read_uvarint() catch { _ => raise AwareError::Truncated }
    let cursor = reader.read_svarint() catch {
      _ => raise AwareError::Truncated
    }
    let name = reader.read_string() catch { _ => raise AwareError::Truncated }
    let _ = presence.apply({ client, name, color, cursor, clock, })
    i += 1
  }
  presence
}

///|
/// True when `data` looks like a presence frame, without decoding it. Used by a
/// receiver that multiplexes presence and document frames on one socket.
pub fn is_aware_frame(data : Array[Byte]) -> Bool {
  data.length() >= 4 &&
  data[0].to_int() == MAGIC_0 &&
  data[1].to_int() == MAGIC_1 &&
  data[3].to_int() == KIND_AWARE
}
