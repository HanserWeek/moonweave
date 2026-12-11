///|
/// MoonWeave browser demo.
///
/// Two replicas live in the page. Editing a pane turns the keystrokes into
/// CRDT operations; when the "network" is on they are shipped to the other
/// replica through the same binary delta format the CLI uses. Switching the
/// network off lets both sides diverge and the next sync merges them.
/// All logic below is MoonBit compiled to JS; the DOM is reached through a
/// handful of one-line FFI shims.

///|
// IME aware: a Chinese/Japanese input method fires `input` for every partial
// composition ("ni" -> "你"), and pushing those to the CRDT would put the
// pinyin candidates on the wire and then delete them again -- dozens of ops per
// character, all of them garbage a peer has to integrate. While composing we
// publish nothing; on compositionend we publish the commit exactly once.
extern "js" fn js_on_input(id : String, cb : (String) -> Unit) -> Unit = "(id, cb) => { const el = document.getElementById(id); let composing = false; el.addEventListener('compositionstart', () => { composing = true; }); el.addEventListener('compositionend', () => { composing = false; cb(el.value); }); el.addEventListener('input', (e) => { if (composing || e.isComposing) return; cb(el.value); }); }"

///|
extern "js" fn js_on_click(id : String, cb : () -> Unit) -> Unit = "(id, cb) => { document.getElementById(id).addEventListener('click', () => cb()); }"

///|
extern "js" fn js_value(id : String) -> String = "(id) => document.getElementById(id).value"

///|
extern "js" fn js_set_value(id : String, v : String) -> Unit = "(id, v) => { const el = document.getElementById(id); if (el.value !== v) el.value = v; }"

///|
extern "js" fn js_set_text(id : String, v : String) -> Unit = "(id, v) => { document.getElementById(id).textContent = v; }"

///|
extern "js" fn js_toggle(id : String, name : String, on : Bool) -> Unit = "(id, name, on) => { document.getElementById(id).classList.toggle(name, on); }"

///|
extern "js" fn js_ready(cb : () -> Unit) -> Unit = "(cb) => { const run = () => cb(); if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', run); } else { run(); } }"

///|
/// What changed between two versions of a pane, expressed as a CRDT edit:
/// `pos` characters kept before the change, `del` characters removed there,
/// and `ins` characters inserted there.
fn diff(old : Array[Char], new : Array[Char]) -> (Int32, Int32, String) {
  let n_old = old.length()
  let n_new = new.length()
  let limit = if n_old < n_new { n_old } else { n_new }
  let mut prefix = 0
  while prefix < limit && old[prefix] == new[prefix] {
    prefix = prefix + 1
  }
  let mut suffix = 0
  while suffix < limit - prefix &&
        old[n_old - 1 - suffix] == new[n_new - 1 - suffix] {
    suffix = suffix + 1
  }
  let inserted : Array[Char] = []
  let mut i = prefix
  while i < n_new - suffix {
    inserted.push(new[i])
    i = i + 1
  }
  (prefix, n_old - prefix - suffix, String::from_array(inserted))
}

///|
priv struct App {
  mut a : @crdt.Doc
  mut b : @crdt.Doc
  mut online : Bool
  mut last_a : String
  mut last_b : String
  mut frames : Int32
  mut bytes : Int32
  mut merges : Int32
}

///|
fn App::new() -> App {
  {
    a: @crdt.Doc::new(1),
    b: @crdt.Doc::new(2),
    online: true,
    last_a: "",
    last_b: "",
    frames: 0,
    bytes: 0,
    merges: 0,
  }
}

///|
fn App::doc(self : App, which : Int32) -> @crdt.Doc {
  if which == 0 {
    self.a
  } else {
    self.b
  }
}

///|
fn App::last(self : App, which : Int32) -> String {
  if which == 0 {
    self.last_a
  } else {
    self.last_b
  }
}

///|
fn App::set_last(self : App, which : Int32, text : String) -> Unit {
  if which == 0 {
    self.last_a = text
  } else {
    self.last_b = text
  }
}

///|
/// Turn a pane's new text into operations on its replica.
fn App::edit(self : App, which : Int32, text : String) -> Unit {
  let doc = self.doc(which)
  let (pos, removed, inserted) = diff(
    self.last(which).to_array(),
    text.to_array(),
  )
  if removed > 0 {
    ignore(doc.delete(pos, removed))
  }
  if inserted.length() > 0 {
    ignore(doc.insert(pos, inserted))
  }
  self.set_last(which, text)
  if self.online {
    self.sync()
  }
  self.render()
}

///|
/// Exchange the missing operations in both directions, counting the bytes the
/// binary encoder actually produced.
fn App::exchange(self : App, from : @crdt.Doc, to : @crdt.Doc) -> Unit {
  let ops = from.ops_since(to.state_vector())
  if ops.length() > 0 {
    self.frames = self.frames + 1
    self.bytes = self.bytes + @codec.encode_delta(ops).length()
    ignore(to.apply_batch(ops))
  }
}

///|
fn App::sync(self : App) -> Unit {
  self.exchange(self.a, self.b)
  self.exchange(self.b, self.a)
  self.merges = self.merges + 1
  self.paint_panes()
}

///|
/// Push the replica state back into the text areas, leaving a pane the user is
/// typing in untouched because its text already matches.
fn App::paint_panes(self : App) -> Unit {
  let ta = self.a.text()
  let tb = self.b.text()
  js_set_value("paneA", ta)
  js_set_value("paneB", tb)
  self.last_a = ta
  self.last_b = tb
}

///|
fn App::render(self : App) -> Unit {
  let fa = self.a.fingerprint()
  let fb = self.b.fingerprint()
  js_set_text(
    "statA",
    "字符 " +
    self.a.len().to_string() +
    " · 墓碑 " +
    self.a.tombstones().to_string() +
    " · 待定 " +
    self.a.pending().to_string(),
  )
  js_set_text(
    "statB",
    "字符 " +
    self.b.len().to_string() +
    " · 墓碑 " +
    self.b.tombstones().to_string() +
    " · 待定 " +
    self.b.pending().to_string(),
  )
  js_set_text("fpA", fa)
  js_set_text("fpB", fb)
  let converged = fa == fb && self.a.pending() == 0 && self.b.pending() == 0
  js_set_text(
    "badge",
    if converged {
      "已收敛 ✓"
    } else {
      "未收敛 ✗"
    },
  )
  js_toggle("badge", "ok", converged)
  js_toggle("badge", "bad", !converged)
  js_set_text(
    "net",
    if self.online {
      "网络：已连接"
    } else {
      "网络：已断开"
    },
  )
  js_toggle("netdot", "live", self.online)
  js_set_text(
    "btnNet",
    if self.online {
      "断开网络"
    } else {
      "恢复连接"
    },
  )
  js_set_text(
    "wire",
    "同步 " +
    self.frames.to_string() +
    " 帧 · " +
    self.bytes.to_string() +
    " 字节 · " +
    self.merges.to_string() +
    " 轮",
  )
}

///|
fn App::toggle_network(self : App) -> Unit {
  self.online = !self.online
  if self.online {
    self.sync()
  }
  self.render()
}

///|
fn App::manual_sync(self : App) -> Unit {
  if self.online {
    self.sync()
  }
  self.render()
}

///|
fn App::scripted(self : App) -> Unit {
  self.online = false
  ignore(self.a.insert(self.a.len(), "【Alice 离线补的一句】"))
  ignore(self.b.insert(0, "【Bob 离线补的一句】"))
  ignore(self.b.insert(self.b.len(), "（Bob 又在末尾加了一句）"))
  ignore(self.a.set_meta("cursor", "alice:离线中"))
  ignore(self.b.set_meta("cursor", "bob:离线中"))
  self.paint_panes()
  self.online = true
  self.sync()
  self.render()
}

///|
fn App::reset(self : App) -> Unit {
  self.a = @crdt.Doc::new(1)
  self.b = @crdt.Doc::new(2)
  self.online = true
  self.frames = 0
  self.bytes = 0
  self.merges = 0
  ignore(
    self.a.insert(
      0, "MoonWeave：断网、乱序，也能合并成同一份文本。",
    ),
  )
  self.sync()
  self.render()
}

///|
fn App::share(self : App) -> Unit {
  let hex = @codec.to_hex(@codec.encode_snapshot(self.a))
  js_set_value("hex", hex)
  js_set_text(
    "hexinfo",
    "快照 " +
    hex.length().to_string() +
    " 个十六进制字符，可粘贴到另一个副本导入",
  )
}

///|
fn App::load_snapshot(self : App) -> Unit {
  let hex = js_value("hex")
  let data = @codec.from_hex(hex)
  let fresh = try {
    let frame = @codec.decode(data)
    let doc = @crdt.Doc::new(99)
    ignore(doc.apply_batch(frame.ops))
    for pair in frame.state_vector {
      let _ = pair
    }
    Some(doc)
  } catch {
    _ => None
  }
  match fresh {
    Some(doc) => {
      self.b = doc
      for key in doc.meta_keys() {
        match doc.meta(key) {
          Some(value) => self.b.meta_restore(key, value)
          None => ()
        }
      }
      self.paint_panes()
      self.render()
      js_set_text(
        "hexinfo", "已导入为 Bob 的副本，两边现在可以互相同步",
      )
    }
    None =>
      js_set_text("hexinfo", "这段 hex 不是合法的 MoonWeave 快照")
  }
}

///|
fn setup() -> Unit {
  let app = App::new()
  app.reset()
  js_on_input("paneA", fn(text) { app.edit(0, text) })
  js_on_input("paneB", fn(text) { app.edit(1, text) })
  js_on_click("btnNet", fn() { app.toggle_network() })
  js_on_click("btnSync", fn() { app.manual_sync() })
  js_on_click("btnDemo", fn() { app.scripted() })
  js_on_click("btnReset", fn() { app.reset() })
  js_on_click("btnShare", fn() { app.share() })
  js_on_click("btnLoad", fn() { app.load_snapshot() })
  app.render()
  tabs_setup()
}

///|
fn main {
  js_ready(fn() { setup() })
}
