///|
/// Multi-tab mode: the same engine, but the peer is a real browser tab.
///
/// The transport here is `BroadcastChannel` + `localStorage`, which is the
/// smallest honest version of a network: messages arrive out of order on a slow
/// machine, a tab can be closed mid-edit, and a reloaded tab starts from whatever
/// it last stored. None of that is special-cased — the messages are the same
/// frames the CLI ships, and the storage blob is the same snapshot.
extern "js" fn t_bc_open(cb : (String) -> Unit) -> Unit = "(cb) => { if (!window.__mw_bc) { window.__mw_bc = new BroadcastChannel('moonweave'); } window.__mw_bc.onmessage = (e) => cb(e.data); }"

///|
extern "js" fn t_bc_post(msg : String) -> Unit = "(m) => { if (window.__mw_bc) window.__mw_bc.postMessage(m); }"

///|
extern "js" fn t_ls_set(key : String, value : String) -> Unit = "(k, v) => { try { localStorage.setItem(k, v); } catch (e) {} }"

///|
extern "js" fn t_ls_get(key : String) -> String = "(k) => { try { return localStorage.getItem(k) || ''; } catch (e) { return ''; } }"

///|
extern "js" fn t_ls_clear(key : String) -> Unit = "(k) => { try { localStorage.removeItem(k); } catch (e) {} }"

///|
extern "js" fn t_rand_id() -> Int32 = "() => Math.floor(Math.random() * 90000) + 1"

///|
extern "js" fn t_caret(id : String) -> Int32 = "(id) => { const el = document.getElementById(id); return el ? (el.selectionStart | 0) : 0; }"

///|
extern "js" fn t_focused(id : String) -> Bool = "(id) => { const el = document.getElementById(id); return !!el && document.activeElement === el; }"

///|
extern "js" fn t_set_html(id : String, html : String) -> Unit = "(id, html) => { const el = document.getElementById(id); if (el) el.innerHTML = html; }"

///|
extern "js" fn t_now() -> Double = "() => Date.now()"

///|
extern "js" fn t_every(ms : Int32, cb : () -> Unit) -> Unit = "(ms, cb) => { setInterval(cb, ms); }"

///|
extern "js" fn t_disabled(id : String, off : Bool) -> Unit = "(id, off) => { const el = document.getElementById(id); if (el) { el.disabled = off; el.style.opacity = off ? 0.45 : 1; } }"

///|
extern "js" fn t_relay_connect(
  url : String,
  on_frame : (String) -> Unit,
  on_status : (String) -> Unit,
) -> Unit = "(url, onFrame, onStatus) => { try { if (window.__mw_es) window.__mw_es.close(); const es = new EventSource(url.replace(/\/+$/, '') + '/stream'); window.__mw_es = es; es.onopen = () => onStatus('中继已连接'); es.onerror = () => onStatus('中继断开，正在重连…'); es.onmessage = (e) => { if (e.data) onFrame(e.data); }; } catch (err) { onStatus('中继连接失败：' + err); } }"

///|
extern "js" fn t_relay_post(url : String, hex : String) -> Unit = "(url, hex) => { fetch(String(url).replace(/\/+$/, '') + '/frame', { method: 'POST', body: hex }).catch(() => {}); }"

///|
/// One tab's replica plus its view of everybody else in the room.
struct Tab {
  session : @session.Session
  me : String
  mut last : String
  mut frames : Int32
  mut bytes : Int32
  mut inbound : Int32
  /// Wall-clock milliseconds of the last frame from each peer, so a tab that was
  /// closed stops showing up instead of lingering in the presence list forever.
  seen : Map[Int32, Double]
  /// Relay URL when this tab is also talking to a `web/relay.mjs` instance, so
  /// a second machine joins the same room. Empty means "BroadcastChannel only".
  mut relay : String
}

///|
const TAB_STORAGE : String = "moonweave.tab.snapshot"

///|
fn Tab::new() -> Tab {
  let client = t_rand_id()
  let session = @session.Session::new("browser")
  let me = "tab-" + client.to_string()
  session.join(me, client)
  {
    session,
    me,
    last: "",
    frames: 0,
    bytes: 0,
    inbound: 0,
    seen: Map([]),
    relay: "",
  }
}

///|
/// Remember that every peer in the merged presence was alive just now.
fn Tab::mark_seen(self : Tab) -> Unit {
  let now = t_now()
  for peer in self.session.presence() {
    self.seen[peer.client] = now
  }
}

///|
/// Presence heartbeat: announce our cursor and forget peers that have been
/// silent for longer than the grace window (a closed tab cannot say goodbye).
fn Tab::heartbeat(self : Tab) -> Unit {
  self.mark_seen()
  self.publish_presence()
  let now = t_now()
  for peer in self.session.presence() {
    if peer.client != self.session.peer(self.me).replica() {
      match self.seen.get(peer.client) {
        Some(stamp) => if now - stamp > 7000.0 { self.seen.remove(peer.client) }
        None => ()
      }
    }
  }
  self.render()
}

///|
fn Tab::doc(self : Tab) -> @crdt.Doc {
  self.session.peer(self.me)
}

///|
/// Broadcast the operations a local edit produced, then persist.
fn Tab::publish(self : Tab, ops : Array[@crdt.Op]) -> Unit {
  if ops.length() == 0 {
    return
  }
  let wire = @codec.encode_delta(ops)
  self.frames = self.frames + 1
  self.bytes = self.bytes + wire.length()
  let hex = @codec.to_hex(wire)
  t_bc_post(hex)
  if self.relay != "" {
    t_relay_post(self.relay, hex)
  }
  self.save_local()
}

///|
/// Publish presence (cursor position included) on the discardable channel.
fn Tab::publish_presence(self : Tab) -> Unit {
  self.session.set_cursor(self.me, t_caret("tabText"))
  let wire = self.session.aware_frame()
  let hex = @codec.to_hex(wire)
  t_bc_post(hex)
  if self.relay != "" {
    t_relay_post(self.relay, hex)
  }
}

///|
fn Tab::save_local(self : Tab) -> Unit {
  let blob = self.session.save(self.me)
  t_ls_set(TAB_STORAGE, @codec.to_hex(blob))
}

///|
/// Restore this tab's replica from the last snapshot it stored. This is a merge,
/// not an overwrite — if another tab moved ahead while this one was closed, the
/// next frame brings the rest.
fn Tab::restore_local(self : Tab) -> Int32 {
  let hex = t_ls_get(TAB_STORAGE)
  if hex.length() == 0 {
    return 0
  }
  let data = @codec.from_hex(hex)
  let applied = self.session.load(self.me, data)
  self.last = self.doc().text()
  applied
}

///|
/// Apply whatever arrived on the channel: a presence frame changes cursors, a
/// delta changes text.
fn Tab::receive(self : Tab, hex : String) -> Unit {
  if hex.length() == 0 {
    return
  }
  let data = @codec.from_hex(hex)
  self.inbound = self.inbound + 1
  if @aware.is_aware_frame(data) {
    ignore(self.session.merge_aware(data))
    self.mark_seen()
  } else {
    let frame = @codec.decode_lenient(data)
    self.bytes = self.bytes + data.length()
    ignore(self.doc().apply_batch(frame.ops))
  }
  self.render()
}

///|
/// Turn the textarea's new content into operations, exactly like the two-pane
/// sandbox does.
fn Tab::edit(self : Tab, text : String) -> Unit {
  let doc = self.doc()
  let (pos, removed, inserted) = diff(self.last.to_array(), text.to_array())
  let ops : Array[@crdt.Op] = []
  if removed > 0 {
    for op in doc.delete(pos, removed) {
      ops.push(op)
    }
  }
  if inserted.length() > 0 {
    for op in doc.insert(pos, inserted) {
      ops.push(op)
    }
  }
  self.last = doc.text()
  self.publish(ops)
  self.publish_presence()
  self.render()
}

///|
fn Tab::undo(self : Tab) -> Unit {
  let ops = self.session.undo(self.me)
  self.publish(ops)
  self.last = self.doc().text()
  self.render()
}

///|
fn Tab::redo(self : Tab) -> Unit {
  let ops = self.session.redo(self.me)
  self.publish(ops)
  self.last = self.doc().text()
  self.render()
}

///|
fn Tab::clear(self : Tab) -> Unit {
  t_ls_clear(TAB_STORAGE)
  let doc = self.doc()
  let ops = doc.delete(0, doc.len())
  self.publish(ops)
  self.last = doc.text()
  self.render()
}

///|
fn Tab::render(self : Tab) -> Unit {
  let doc = self.doc()
  if !t_focused("tabText") {
    js_set_value("tabText", doc.text())
    self.last = doc.text()
  }
  js_set_text("tabMe", "本标签 " + self.me)
  js_set_text(
    "tabStat",
    "字符 " +
    doc.len().to_string() +
    " · 墓碑 " +
    doc.tombstones().to_string() +
    " · 待定 " +
    doc.pending().to_string() +
    " · 指纹 " +
    doc.fingerprint(),
  )
  js_set_text(
    "tabWire",
    "发出 " +
    self.frames.to_string() +
    " 帧 · 收到 " +
    self.inbound.to_string() +
    " 条 · " +
    self.bytes.to_string() +
    " 字节",
  )
  js_set_text(
    "tabUndo",
    "可撤销 " +
    doc.undo_depth().to_string() +
    " · 可重做 " +
    doc.redo_depth().to_string(),
  )
  t_disabled("btnUndo", !doc.can_undo())
  t_disabled("btnRedo", !doc.can_redo())
  let peers = self.session.presence()
  let now = t_now()
  let me = self.doc().replica()
  let html = StringBuilder()
  html.write_string("<div class=\"peerrow\">")
  for peer in peers {
    if peer.client != me {
      let fresh = match self.seen.get(peer.client) {
        Some(stamp) => now - stamp < 8000.0
        None => false
      }
      if !fresh {
        continue
      }
    }
    let color = "#" + hex6(peer.color)
    let cursor = if peer.cursor < 0 {
      "无光标"
    } else {
      "光标 @" + peer.cursor.to_string()
    }
    html.write_string(
      "<span class=\"peer\"><span class=\"pdot\" style=\"background:" +
      color +
      "\"></span>" +
      peer.name +
      " <em>" +
      cursor +
      "</em></span>",
    )
  }
  html.write_string("</div>")
  t_set_html("peerList", html.to_string())
}

///|
fn hex6(color : Int32) -> String {
  let digits : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let mut out = ""
  for shift in [20, 16, 12, 8, 4, 0] {
    out = out + digits[(color >> shift) & 0xF].to_string()
  }
  out
}

///|
fn tabs_setup() -> Unit {
  let tab = Tab::new()
  let restored = tab.restore_local()
  if restored > 0 {
    js_set_text(
      "tabNote",
      "从上次离开处恢复 " + restored.to_string() + " 个操作",
    )
  } else {
    js_set_text(
      "tabNote", "新副本；多开一个标签页就能看到合并",
    )
  }
  t_every(2000, fn() { tab.heartbeat() })
  t_bc_open(fn(message) { tab.receive(message) })
  js_on_input("tabText", fn(text) { tab.edit(text) })
  js_on_click("btnUndo", fn() { tab.undo() })
  js_on_click("btnRedo", fn() { tab.redo() })
  js_on_click("btnTabClear", fn() { tab.clear() })
  js_on_click("btnRelay", fn() {
    let url = js_value("relayUrl")
    if url == "" {
      js_set_text("relayStat", "先填一个中继地址")
      return
    }
    tab.relay = url
    t_relay_connect(url, fn(hex) { tab.receive(hex) }, fn(state) {
      js_set_text("relayStat", state)
    })
    // A fresh peer may have missed everything: send our presence, and let the
    // next sync frame carry the ops it does not have.
    tab.publish_presence()
    tab.render()
  })
  // announce ourselves so an already-open tab learns the name and colour
  tab.publish_presence()
  tab.render()
}
