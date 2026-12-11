///|
/// A quickstart you can run: three ways to use MoonWeave, each about ten lines.
///
///   moon run examples
///
/// The point of this package is to be the answer to "so how do I actually use
/// it?" — copy a block, change the names, ship.

///|
/// Two replicas editing offline and merging, which is the whole story in ten
/// lines: no server, no lock, no "last writer wins".
fn two_replicas() -> Unit {
  println("-- 1. 两个人断网各写一段，再合并")
  let alice : @crdt.Doc = @crdt.Doc::new(1)
  let bob : @crdt.Doc = @crdt.Doc::new(2)
  ignore(alice.insert(0, "今天开会讨论："))
  ignore(@moonweave.sync_pair(alice, bob)) // start from the same base
  // Both go offline here. Neither knows about the other's edit.
  ignore(alice.insert(alice.len(), "预算要砍一半。"))
  ignore(bob.insert(bob.len(), "下周三再定。"))
  let frames = @moonweave.sync_pair(alice, bob)
  println("  merged in \{frames} frames: \{alice.text()}")
  println("  both sides identical: \{alice.text() == bob.text()}")
  println("  fingerprint: \{alice.fingerprint()}")
}

///|
/// A snapshot is one hex string. It is self-checking, and importing it needs
/// nothing but the string itself — that is what "local-first" means for backup,
/// and for handing a document to someone over a chat window.
fn snapshot_roundtrip() -> Unit {
  println("")
  println("-- 2. 把整份文档变成一个可粘贴的字符串")
  let doc : @crdt.Doc = @crdt.Doc::new(7)
  ignore(doc.insert(0, "MoonWeave"))
  let hex = @moonweave.share(doc)
  println(
    "  snapshot: \{hex.length() / 2} bytes, \{hex.length()} hex characters",
  )
  match @moonweave.absorb(hex) {
    Some(restored) => println("  restored: \{restored.text()}")
    None => println("  a valid snapshot always restores")
  }
  println(
    "  garbage is refused: \{@moonweave.absorb("not a snapshot") is None}",
  )
}

///|
/// A room is the multi-peer case: everyone talks to everyone else, and the room
/// schedules the frames. This is what a socket loop would drive.
fn a_room_of_five() -> Unit {
  println("")
  println("-- 3. 五个副本共处一室")
  let session = @moonweave.room("docs", [
    "alice", "bob", "carol", "dave", "erin",
  ])
  ignore(session.type_text("alice", 0, "所有人都能同时写。"))
  ignore(session.type_text("dave", 0, "第 4 个副本也来一句。"))
  let rounds = session.sync_all()
  let peers = session.peers()
  let first = session.peer(peers[0]).text()
  let same = peers.iter().all(fn(name) { session.peer(name).text() == first })
  let (frames, bytes) = session.stats()
  println(
    "  converged after \{rounds} rounds, \{frames} frames, \{bytes} bytes",
  )
  println("  all five agree: \{same}")
  println("  text: \{first}")
  println("  converged(): \{session.converged()}")
}

///|
fn main {
  two_replicas()
  snapshot_roundtrip()
  a_room_of_five()
  println("")
  println("next: moon run cmd/main -- demo | chaos | bench")
}
