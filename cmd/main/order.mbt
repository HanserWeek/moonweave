///|
/// Order-independence harness.
///
/// The one property that makes a sequence CRDT trustworthy is that the final
/// order depends on the *set* of operations, never on the order they arrived in.
/// This module makes that testable directly: take a document's log, replay it
/// into a fresh replica in several deliberately hostile orders (shuffled, reversed,
/// newest-first), and require the same text, the same formatting and the same
/// fingerprint.
///
/// A failure here is always an integration bug, and it is reported with the
/// permutation's seed so it can be replayed.
///
/// Replaying is where formatting is the harder half: a mark names the exact
/// characters it applies to, so a shuffle can deliver it before its targets ever
/// arrive. That must not lose the formatting - the replica parks the mark in the
/// pending queue and resolves it once the characters show up.

///|
/// Replay `ops` into a fresh replica in one shuffled order.
fn replay_doc(ops : Array[@crdt.Op], seed : Int32) -> @crdt.Doc {
  let fresh = @crdt.Doc::new(4242)
  let rng = @crdt.SplitMix::new(seed)
  let work : Array[@crdt.Op] = []
  for op in ops {
    work.push(op)
  }
  // Fisher-Yates with the project's own PRNG: reproducible, no dependency.
  let mut i = work.length() - 1
  while i > 0 {
    let j = rng.below(i + 1)
    let tmp = work[i]
    work[i] = work[j]
    work[j] = tmp
    i = i - 1
  }
  for op in work {
    ignore(fresh.apply_op(op))
  }
  let _ = fresh.flush_pending()
  fresh
}

///|
fn replay_in_order(ops : Array[@crdt.Op], seed : Int32) -> String {
  let fresh = replay_doc(ops, seed)
  if fresh.pending() != 0 {
    "permutation \{seed}: \{fresh.pending()} operations never resolved"
  } else {
    fresh.text()
  }
}

///|
fn replay_html_in_order(ops : Array[@crdt.Op], seed : Int32) -> String {
  let fresh = replay_doc(ops, seed)
  if fresh.pending() != 0 {
    "permutation \{seed}: \{fresh.pending()} operations never resolved"
  } else {
    fresh.to_html()
  }
}
