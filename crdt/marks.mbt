// Rich text: formatting attributes on characters.
//
// The design choice, stated once: an attribute belongs to the *characters*, not to
// the markup between them. A mark operation therefore names the identifiers it
// applies to, and applying it is last-writer-wins per character and per key. That
// keeps it commutative (same marks in any order give the same attributes), it
// survives concurrent insertion and deletion for free (new characters simply do
// not carry the attribute), and it needs no anchor table like Yjs' format runs.
//
// The cost is honest: a mark carries the list of identifiers it touches, so marking
// ten thousand characters is a bigger frame than a range marker would be. Marking
// what a user selected is small; the trade is documented in docs/DESIGN.md.

///|
/// Apply one mark operation. Returns `false` when its targets are not integrated
/// yet, so the caller can park it and retry.
fn Doc::integrate_mark(self : Doc, mark : MarkOp) -> Bool {
  if self.seen.contains(mark.id) || self.folded(mark.id) {
    return true
  }
  // Every target has to exist: applying the mark to the subset that happens to be
  // here would silently drop formatting for the rest of the range.
  let mut ready = true
  for target in mark.targets {
    if !self.index.contains(target) {
      ready = false
      break
    }
  }
  if !ready {
    return false
  }
  for target in mark.targets {
    let idx = self.index.get(target).unwrap()
    let item = self.slab[idx]
    let wins = match item.attrs.get(mark.key) {
      None => true
      Some(entry) => {
        let (_, winner) = entry
        opid_lt(winner, mark.id)
      }
    }
    if wins {
      // Never delete the entry: the winner id has to survive a removal, otherwise
      // an older mark arriving late would find no timestamp to lose against and
      // resurrect the attribute. This is the bug the fuzzer found - the tombstone
      // *is* the ordering information.
      item.attrs.set(mark.key, (mark.value, mark.id))
    }
  }
  self.seen[mark.id] = ()
  self.bump(mark.id.client, mark.id.seq)
  if mark.id.client == self.client && mark.id.seq >= self.clock {
    self.clock = mark.id.seq + 1
  }
  if mark.id.client != base_client {
    self.log.push(Op::Mark(mark))
  }
  true
}

///|
/// Format the characters in `[pos, pos + count)` with `key = value`.
///
/// `value = ""` removes the attribute. Out of range positions are clamped, and an
/// empty range produces no operation.
pub fn Doc::mark(
  self : Doc,
  pos : Int32,
  count : Int32,
  key : String,
  value : String,
) -> Array[Op] {
  let ops : Array[Op] = []
  let targets = self.ids_in_range(pos, count)
  if targets.length() == 0 {
    return ops
  }
  let previous = self.mark_previous(targets, key)
  let mark : MarkOp = { id: self.next_id(), targets, key, value, }
  if self.integrate_mark(mark) {
    ops.push(Op::Mark(mark))
    self.record_mark(mark, previous)
  }
  ops
}

///|
/// Identifier of the mark that currently wins `key` at `pos`, if any.
///
/// Diagnostics only: when two replicas disagree about formatting while agreeing
/// about text, this is what tells you whether they hold the same marks.
pub fn Doc::attr_winner_at(self : Doc, pos : Int32, key : String) -> OpId? {
  match self.id_at(pos) {
    None => None
    Some(id) =>
      match self.index.get(id) {
        None => None
        Some(idx) =>
          match self.slab[idx].attrs.get(key) {
            None => None
            Some(entry) => {
              let (value, winner) = entry
              if value == "" {
                None
              } else {
                Some(winner)
              }
            }
          }
      }
  }
}

///|
/// Identifier of the visible character at `pos`. Diagnostics: two documents that
/// agree on text can still disagree on *which* insertion occupies a position when
/// concurrent inserts carry the same character, and only the identifiers show it.
pub fn Doc::id_at(self : Doc, pos : Int32) -> OpId? {
  let ids = self.ids_in_range(pos, 1)
  if ids.length() == 1 {
    Some(ids[0])
  } else {
    None
  }
}

///|
/// Identifiers of every visible character, in document order.
pub fn Doc::ids(self : Doc) -> Array[OpId] {
  let out : Array[OpId] = []
  let mut cur = self.head
  let mut steps = 0
  while cur != -1 && steps <= self.slab.length() {
    steps += 1
    let item = self.slab[cur]
    if !item.deleted {
      out.push(item.id)
    }
    cur = item.right
  }
  out
}

///|
/// Internal: identifiers of the visible characters in `[pos, pos + count)`.
fn Doc::ids_in_range(self : Doc, pos : Int32, count : Int32) -> Array[OpId] {
  let out : Array[OpId] = []
  if count <= 0 {
    return out
  }
  let start = if pos < 0 { 0 } else { pos }
  let stop = start + count
  let mut cur = self.head
  let mut seen = 0
  while cur != -1 {
    if !self.slab[cur].deleted {
      if seen >= start && seen < stop {
        out.push(self.slab[cur].id)
      }
      seen += 1
      if seen >= stop {
        break
      }
    }
    cur = self.slab[cur].right
  }
  out
}

///|
/// Internal: what each target's `key` was before a mark, for undo.
fn Doc::mark_previous(
  self : Doc,
  targets : Array[OpId],
  key : String,
) -> Array[(OpId, String)] {
  let out : Array[(OpId, String)] = []
  for target in targets {
    let value = match self.index.get(target) {
      None => ""
      Some(idx) =>
        match self.slab[idx].attrs.get(key) {
          None => ""
          Some(entry) => {
            let (text, _) = entry
            text
          }
        }
    }
    out.push((target, value))
  }
  out
}

///|
/// The attributes that actually render for one character: entries whose value has
/// been cleared by a later mark stay in the item as ordering tombstones, but they
/// are not formatting any more.
fn effective_attrs(attrs : Map[String, (String, OpId)]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for key, entry in attrs {
    let (value, _) = entry
    if value != "" {
      out[key] = value
    }
  }
  out
}

///|
/// Attributes of the character at `pos`, as a plain map. Empty for an
/// out-of-range position or a character without attributes.
pub fn Doc::attrs_at(self : Doc, pos : Int32) -> Map[String, String] {
  let idx = self.visible_index(pos)
  if idx == -1 {
    return Map([])
  }
  effective_attrs(self.slab[idx].attrs)
}

///|
/// Attributes of a character by identifier: the query a renderer or a peer uses
/// when it works from identifiers rather than positions.
pub fn Doc::attrs_of(self : Doc, id : OpId) -> Map[String, String] {
  match self.index.get(id) {
    None => Map([])
    Some(idx) => effective_attrs(self.slab[idx].attrs)
  }
}

///|
/// The attribute keys the document uses anywhere, in first-seen order.
pub fn Doc::attr_keys(self : Doc) -> Array[String] {
  let seen : Map[String, Unit] = Map([])
  let out : Array[String] = []
  for _, item in self.slab {
    for key, entry in item.attrs {
      let (value, _) = entry
      if value != "" && !seen.contains(key) {
        seen[key] = ()
        out.push(key)
      }
    }
  }
  out
}

///|
/// Internal: append a whole string to a character buffer.
fn push_text(chars : Array[Char], text : String) -> Unit {
  for ch in text.to_array() {
    chars.push(ch)
  }
}

///|
/// Internal: append one character, escaped for HTML.
fn push_escaped(chars : Array[Char], ch : Char) -> Unit {
  match ch {
    '<' => push_text(chars, "&lt;")
    '>' => push_text(chars, "&gt;")
    '&' => push_text(chars, "&amp;")
    '"' => push_text(chars, "&quot;")
    '\n' => push_text(chars, "<br>")
    _ => chars.push(ch)
  }
}

///|
/// Internal: close the tags opened for the previous run, innermost first.
fn close_tags(chars : Array[Char], opened : Array[String]) -> Unit {
  let mut i = opened.length() - 1
  while i >= 0 {
    push_text(chars, "</")
    push_text(chars, tag_name(opened[i]))
    push_text(chars, ">")
    i -= 1
  }
  opened.clear()
}

///|
/// Internal: the element name inside an opening tag, which may carry attributes.
fn tag_name(tag : String) -> String {
  let chars : Array[Char] = []
  for ch in tag.to_array() {
    if ch == ' ' {
      break
    }
    chars.push(ch)
  }
  String::from_array(chars)
}

///|
/// Render the document as an HTML fragment, one element per run of characters that
/// share the same attributes. `<b>`, `<i>`, `<u>`, `<s>`, `<code>` map from the
/// short key names; `a` becomes a link whose value is the href; anything else is
/// rendered as `<span data-KEY="value">` so unknown attributes stay visible.
pub fn Doc::to_html(self : Doc) -> String {
  let chars : Array[Char] = []
  let opened : Array[String] = []
  let mut previous : Map[String, String] = Map([])
  let mut started = false
  let mut cur = self.head
  while cur != -1 {
    let item = self.slab[cur]
    cur = item.right
    if item.deleted {
      continue
    }
    let attrs = effective_attrs(item.attrs)
    if !started || !same_attrs(previous, attrs) {
      close_tags(chars, opened)
      previous = attrs
      started = true
      for tag in tags_for(attrs) {
        push_text(chars, "<")
        push_text(chars, tag)
        push_text(chars, ">")
        opened.push(tag)
      }
    }
    push_escaped(chars, item.ch)
  }
  close_tags(chars, opened)
  String::from_array(chars)
}

///|
/// Internal: do two attribute maps render the same way?
fn same_attrs(a : Map[String, String], b : Map[String, String]) -> Bool {
  let mut na = 0
  for key, value in a {
    na += 1
    match b.get(key) {
      None => return false
      Some(other) => if other != value { return false }
    }
  }
  let mut nb = 0
  for _ in b {
    nb += 1
  }
  na == nb
}

///|
/// Internal: the opening tags for one attribute map, in a fixed order.
fn tags_for(attrs : Map[String, String]) -> Array[String] {
  let out : Array[String] = []
  if attrs.get("b") is Some(_) {
    out.push("b")
  }
  if attrs.get("i") is Some(_) {
    out.push("i")
  }
  if attrs.get("u") is Some(_) {
    out.push("u")
  }
  if attrs.get("s") is Some(_) {
    out.push("s")
  }
  if attrs.get("code") is Some(_) {
    out.push("code")
  }
  if attrs.get("a") is Some(href) {
    out.push("a href=\"" + href + "\"")
  }
  let keys : Array[String] = []
  for key, _ in attrs {
    keys.push(key)
  }
  let known = ["a", "b", "code", "i", "s", "u"]
  for key in keys {
    let mut is_known = false
    for name in known {
      if name == key {
        is_known = true
      }
    }
    if !is_known {
      let value = match attrs.get(key) {
        Some(v) => v
        None => ""
      }
      out.push("span data-" + key + "=\"" + value + "\"")
    }
  }
  out
}
