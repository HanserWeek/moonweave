///|
/// MoonWeave binary wire format — decoder half.
///
/// The decoder is defensive on purpose: a truncated frame, an unknown version, a
/// dangling client index or an unknown operation tag all raise `CodecError`
/// instead of silently producing a document that differs from the sender's.
pub fn decode(data : Array[Byte]) -> Frame raise CodecError {
  let r = Reader::new(data)
  if r.read_u8() != MAGIC_0 {
    raise BadMagic
  }
  if r.read_u8() != MAGIC_1 {
    raise BadMagic
  }
  let version = r.read_u8()
  // Version 1 frames predate formatting marks and are still accepted: a v1 frame
  // simply contains no `TAG_MARK`, so decoding it with this reader is exact.
  if version != VERSION && version != 1 {
    raise BadVersion(version)
  }
  let kind_byte = r.read_u8()
  let kind = if kind_byte == KIND_DELTA {
    Delta
  } else if kind_byte == KIND_SNAPSHOT {
    Snapshot
  } else {
    raise BadKind(kind_byte)
  }
  let client_count = r.read_uvarint()
  let clients : Array[Int32] = []
  for _ in 0..<client_count {
    clients.push(r.read_uvarint())
  }
  let sv : Array[(Int32, Int32)] = []
  if kind == Snapshot {
    let sv_count = r.read_uvarint()
    for _ in 0..<sv_count {
      let ci = r.read_uvarint()
      if ci < 0 || ci >= clients.length() {
        raise BadClient(ci)
      }
      sv.push((clients[ci], r.read_uvarint()))
    }
  }
  let op_count = r.read_uvarint()
  let last : Array[Int32] = []
  for _ in 0..<client_count {
    last.push(-1)
  }
  let ops : Array[@crdt.Op] = []
  while ops.length() < op_count {
    read_op(r, clients, last, ops)
  }
  if ops.length() != op_count {
    raise BadTag(ops.length())
  }
  { kind, ops, state_vector: sv, }
}

///|
fn read_anchor(
  r : Reader,
  clients : Array[Int32],
) -> @crdt.OpId? raise CodecError {
  let flag = r.read_uvarint()
  if flag == FLAG_NONE {
    None
  } else if flag == FLAG_SOME {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    Some(@crdt.OpId::new(clients[ci], r.read_uvarint()))
  } else {
    raise BadFlag(flag)
  }
}

///|
/// Read one wire entry and push the one or more operations it expands to.
fn read_op(
  r : Reader,
  clients : Array[Int32],
  last : Array[Int32],
  out : Array[@crdt.Op],
) -> Unit raise CodecError {
  let tag = r.read_u8()
  if tag == TAG_INSERT {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let seq = last[ci] + 1 + r.read_svarint()
    last[ci] = seq
    let origin = read_anchor(r, clients)
    let right_origin = read_anchor(r, clients)
    let ch = r.read_char()
    out.push(
      @crdt.op_insert(
        @crdt.OpId::new(clients[ci], seq),
        origin,
        right_origin,
        ch,
      ),
    )
  } else if tag == TAG_RUN {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let first_seq = last[ci] + 1 + r.read_svarint()
    let origin = read_anchor(r, clients)
    let right_origin = read_anchor(r, clients)
    let count = r.read_uvarint()
    if count < 1 {
      raise BadTag(count)
    }
    let client = clients[ci]
    let mut anchor = origin
    let mut seq = first_seq
    for _ in 0..<count {
      let ch = r.read_char()
      out.push(
        @crdt.op_insert(@crdt.OpId::new(client, seq), anchor, right_origin, ch),
      )
      anchor = Some(@crdt.OpId::new(client, seq))
      seq = seq + 1
    }
    last[ci] = first_seq + count - 1
  } else if tag == TAG_DELETE {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let seq = last[ci] + 1 + r.read_svarint()
    last[ci] = seq
    let target_ci = r.read_uvarint()
    if target_ci < 0 || target_ci >= clients.length() {
      raise BadClient(target_ci)
    }
    let target = @crdt.OpId::new(clients[target_ci], r.read_uvarint())
    out.push(@crdt.op_delete(target, @crdt.OpId::new(clients[ci], seq)))
  } else if tag == TAG_DELRUN {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let first_seq = last[ci] + 1 + r.read_svarint()
    let target_ci = r.read_uvarint()
    if target_ci < 0 || target_ci >= clients.length() {
      raise BadClient(target_ci)
    }
    let target_seq = r.read_uvarint()
    let count = r.read_uvarint()
    if count < 1 {
      raise BadTag(count)
    }
    let client = clients[ci]
    for k in 0..<count {
      out.push(
        @crdt.op_delete(
          @crdt.OpId::new(clients[target_ci], target_seq + k),
          @crdt.OpId::new(client, first_seq + k),
        ),
      )
    }
    last[ci] = first_seq + count - 1
  } else if tag == TAG_META {
    let ts = r.read_uvarint()
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let key = r.read_string()
    let value = r.read_string()
    out.push(@crdt.op_meta(key, value, ts, clients[ci]))
  } else if tag == TAG_MARK {
    let ci = r.read_uvarint()
    if ci < 0 || ci >= clients.length() {
      raise BadClient(ci)
    }
    let seq = last[ci] + 1 + r.read_svarint()
    last[ci] = seq
    let key = r.read_string()
    let value = r.read_string()
    let count = r.read_uvarint()
    let targets : Array[@crdt.OpId] = []
    for _ in 0..<count {
      let tci = r.read_uvarint()
      if tci < 0 || tci >= clients.length() {
        raise BadClient(tci)
      }
      targets.push(@crdt.OpId::new(clients[tci], r.read_uvarint()))
    }
    out.push(
      @crdt.op_mark(@crdt.OpId::new(clients[ci], seq), targets, key, value),
    )
  } else {
    raise BadTag(tag)
  }
}

///|
/// Decode a frame, falling back to an empty delta instead of raising.
///
/// Upper layers (a session, a socket loop) use this for frames they produced
/// themselves, where a decode failure means a corrupted buffer rather than a
/// programming error, and an empty delta is the safe response.
pub fn decode_lenient(data : Array[Byte]) -> Frame {
  let empty : Frame = { kind: Delta, ops: [], state_vector: [], }
  decode(data) catch {
    _ => empty
  }
}
