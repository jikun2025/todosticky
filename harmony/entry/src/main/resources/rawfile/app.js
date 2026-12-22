"use strict";
/* TodoSticky mobile — data model fully compatible with desktop tasks.json */

/* ---------- compatibility shims (old system WebViews on GMS-free phones) ---------- */
if (!Element.prototype.closest) {
  Element.prototype.closest = function (sel) {
    var el = this;
    while (el && el.nodeType === 1) {
      if (el.matches ? el.matches(sel) : (el.msMatchesSelector && el.msMatchesSelector(sel))) return el;
      el = el.parentNode;
    }
    return null;
  };
}
if (typeof NodeList !== "undefined" && NodeList.prototype && !NodeList.prototype.forEach) {
  NodeList.prototype.forEach = Array.prototype.forEach;
}
if (typeof Promise === "undefined") {
  window.Promise = function (exec) {
    var state = 0, val, queue = [];
    var self = this;
    function settle(s, v) {
      if (state) return;
      state = s; val = v;
      for (var i = 0; i < queue.length; i++) run(queue[i]);
      queue = [];
    }
    function run(h) {
      setTimeout(function () {
        var cb = state === 1 ? h.ok : h.err;
        if (!cb) { (state === 1 ? h.res : h.rej)(val); return; }
        try {
          var r = cb(val);
          if (r && typeof r.then === "function") r.then(h.res, h.rej);
          else h.res(r);
        } catch (e) { h.rej(e); }
      }, 0);
    }
    this.then = function (ok, err) {
      return new window.Promise(function (res, rej) {
        var h = { ok: ok, err: err, res: res, rej: rej };
        if (state) run(h); else queue.push(h);
      });
    };
    this["catch"] = function (err) { return self.then(null, err); };
    try { exec(function (v) { settle(1, v); }, function (v) { settle(2, v); }); } catch (e) { settle(2, e); }
  };
  window.Promise.resolve = function (v) { return new window.Promise(function (r) { r(v); }); };
}

/* ================= state & storage ================= */
var LS_KEY = "***";
var DEFAULTS = {
  tasks: [], cats: ["未分类"], topmost: false,
  left: 0, top: 0, width: 0, height: 0, backupDir: "",
  theme: "雾霭灰", sort: "none", sideCollapsed: false,
  collapsedCats: {}, collapsedDoneCats: {},
  updatedAt: ""
};
var S = loadState();
var view = "todo";
var syncing = false;

function loadState() {
  var s = null;
  try { s = JSON.parse(localStorage.getItem(LS_KEY) || "null"); } catch (e) { s = null; }
  if (!s || typeof s !== "object") s = {};
  for (var k in DEFAULTS) if (!(k in s)) s[k] = DEFAULTS[k];
  if (!Array.isArray(s.tasks)) s.tasks = [];
  if (!Array.isArray(s.cats) || s.cats.length === 0) s.cats = ["未分类"];
  // normalize cats: always keep 未分类 first
  if (s.cats.indexOf("未分类") < 0) s.cats.unshift("未分类");
  s.tasks.forEach(normalizeTask);
  if (["none", "due", "urg"].indexOf(s.sort) < 0) s.sort = "none";
  if (typeof s.collapsedCats !== "object" || s.collapsedCats === null) s.collapsedCats = {};
  if (typeof s.collapsedDoneCats !== "object" || s.collapsedDoneCats === null) s.collapsedDoneCats = {};
  return s;
}

/* mirrors desktop Normalize-Task: fills missing fields, clamps urg */
function normalizeTask(t) {
  if (typeof t.text !== "string") t.text = String(t.text || "");
  t.done = !!t.done;
  if (typeof t.due !== "string") t.due = "";
  if (typeof t.progress !== "string") t.progress = "";
  if (typeof t.doneDate !== "string") t.doneDate = "";
  if (typeof t.cat !== "string" || !t.cat) t.cat = "未分类";
  var u = parseInt(t.urg, 10);
  t.urg = (u >= 1 && u <= 5) ? u : 3;
  return t;
}

function saveState(touch) {
  if (touch !== false) S.updatedAt = nowISO();
  try { localStorage.setItem(LS_KEY, JSON.stringify(S)); } catch (e) { toast("本地保存失败：" + e); }
  render();
}
function nowISO() {
  var d = new Date(), p = function (n) { return (n < 10 ? "0" : "") + n; };
  return d.getFullYear() + "-" + p(d.getMonth() + 1) + "-" + p(d.getDate()) +
    " " + p(d.getHours()) + ":" + p(d.getMinutes()) + ":" + p(d.getSeconds());
}
function todayStr() {
  var d = new Date(), p = function (n) { return (n < 10 ? "0" : "") + n; };
  return d.getFullYear() + "-" + p(d.getMonth() + 1) + "-" + p(d.getDate());
}

/* ================= urgency ================= */
var URG_COLORS = ["#90A4AE", "#42A5F1", "#E8912D", "#F2622E", "#E53935"];
var URG_BACK = ["#DFE6E9", "#D2E7FB", "#FBE8CB", "#FBDAC6", "#F9D3D0"];
var URG_NAMES = ["Ⅰ级 · 常规", "Ⅱ级 · 较低", "Ⅲ级 · 中等", "Ⅳ级 · 紧急", "Ⅴ级 · 特急"];

/* vector badges identical to desktop: dash / single / double arrow / bang / bolt */
function urgBadgeSVG(u) {
  var c = URG_COLORS[u - 1];
  var g = "";
  var sw = 'stroke="' + c + '" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" fill="none"';
  if (u === 1) g = '<line x1="4.5" y1="8.5" x2="12.5" y2="8.5" ' + sw + "/>";
  else if (u === 2) g = '<line x1="8.5" y1="12.5" x2="8.5" y2="5" ' + sw + '/><path d="M5 8 L8.5 4.5 L12 8" ' + sw + "/>";
  else if (u === 3) g = '<line x1="8.5" y1="13" x2="8.5" y2="6" ' + sw + '/><path d="M5 9.2 L8.5 5.7 L12 9.2" ' + sw + '/><path d="M5 12.4 L8.5 8.9 L12 12.4" ' + sw + "/>";
  else if (u === 4) g = '<line x1="8.5" y1="3.5" x2="8.5" y2="10" ' + sw + '/><circle cx="8.5" cy="13" r="1.15" fill="' + c + '"/>';
  else g = '<path d="M9.8 2.8 L4.6 9.4 L8.2 9.4 L7.2 14.2 L12.4 7.6 L8.8 7.6 Z" fill="' + c + '"/>';
  return '<svg class="ubadge" viewBox="0 0 17 17" width="17" height="17">' + g + "</svg>";
}

/* ================= sorting & countdown ================= */
function sortTasks(arr) {
  var a = arr.slice();
  if (S.sort === "due") {
    a.sort(function (x, y) {
      var dx = x.due || "9999-99-99", dy = y.due || "9999-99-99";
      if (dx === "9999-99-99" && dy !== "9999-99-99") return 1;
      if (dy === "9999-99-99" && dx !== "9999-99-99") return -1;
      return dx < dy ? -1 : dx > dy ? 1 : 0;
    });
  } else if (S.sort === "urg") {
    a.sort(function (x, y) { return y.urg - x.urg; });
  }
  return a;
}
function countdownHTML(t) {
  if (!t.due) return '<span class="due-cnt none">未设节点</span>';
  var d = new Date(t.due + "T00:00:00");
  if (isNaN(d.getTime())) return '<span class="due-cnt none">' + esc(t.due) + "</span>";
  var now = new Date();
  var today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  var diff = Math.round((d - today) / 86400000);
  if (diff < 0) return '<span class="due-cnt over">逾期' + (-diff) + "天</span>";
  if (diff === 0) return '<span class="due-cnt today">今天截止</span>';
  if (diff === 1) return '<span class="due-cnt tomorrow">明天截止</span>';
  return '<span class="due-cnt">剩' + diff + "天</span>";
}

/* ================= helpers ================= */
function esc(s) {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}
function toast(msg) {
  var t = document.getElementById("_toast");
  if (!t) {
    t = document.createElement("div");
    t.id = "_toast";
    t.style.cssText = "position:fixed;left:50%;bottom:80px;transform:translateX(-50%);z-index:99;" +
      "background:rgba(38,50,56,.92);color:#fff;padding:9px 16px;border-radius:20px;font-size:13px;" +
      "max-width:86vw;box-shadow:0 4px 14px rgba(0,0,0,.3);transition:opacity .25s;pointer-events:none";
    document.body.appendChild(t);
  }
  t.textContent = msg;
  t.style.opacity = "1";
  clearTimeout(t._tm);
  t._tm = setTimeout(function () { t.style.opacity = "0"; }, 2600);
}

/* ================= render ================= */
function render() {
  applyTheme();
  document.querySelectorAll("#tabs button").forEach(function (b) {
    b.classList.toggle("on", b.dataset.view === view);
  });
  document.getElementById("fab").style.display = (view === "set") ? "none" : "";
  var m = document.getElementById("main");
  document.getElementById("sortBtns").style.display = (view === "set") ? "none" : "flex";
  if (view === "set") { renderSettings(m); return; }
  var list = S.tasks.filter(function (t) { return (view === "done") === t.done; });
  document.getElementById("hdSub").textContent =
    view === "done" ? "已完 " + list.length + " 条" : "待办 " + list.length + " 条";
  if (list.length === 0) {
    m.innerHTML = '<div class="empty">' + (view === "done" ? "还没有已归档的事项" : "暂无待办，点右下角 ＋ 新建") + "</div>";
    return;
  }
  // group by category in S.cats order, unknown cats appended
  var order = S.cats.slice();
  list.forEach(function (t) { if (order.indexOf(t.cat) < 0) order.push(t.cat); });
  var html = "";
  order.forEach(function (cat) {
    var items = sortTasks(list.filter(function (t) { return t.cat === cat; }));
    if (items.length === 0) return;
    var foldMap = view === "done" ? S.collapsedDoneCats : S.collapsedCats;
    var folded = !!foldMap[cat];
    html += '<div class="catgrp' + (folded ? " folded" : "") + '" data-cat="' + esc(cat) + '">' +
      '<div class="cathead' + (view === "done" ? " done-head-folded" : "") + '">' +
      '<span class="cat-caret">▶</span>' +
      '<span class="cat-name">' + esc(cat) + "</span>" +
      '<span class="cat-cnt">' + items.length + "</span>" +
      (view === "todo" ? '<button class="cat-add" data-addcat="' + esc(cat) + '">＋新建</button>' : "") +
      "</div><div class=\"tasks\">";
    items.forEach(function (t) {
      var idx = S.tasks.indexOf(t);
      html += '<div class="trow' + (t.done ? " done" : "") + '" data-i="' + idx + '">' +
        '<div class="uchk" data-chk="' + idx + '"></div>' +
        '<div class="tbody">' +
        '<div class="tline1">' + urgBadgeSVG(t.urg) +
        '<div class="utext" style="background:' + (t.done ? "transparent" : URG_BACK[t.urg - 1]) + '">' + esc(t.text) + "</div></div>";
      var meta = "";
      if (t.done) {
        if (t.doneDate) meta += '<span class="donemd">完成于 ' + esc(t.doneDate) + "</span>";
        if (t.due) meta += '<span class="donemd">节点 ' + esc(t.due) + "</span>";
      } else {
        if (t.due) meta += '<span>节点 ' + esc(t.due) + "</span>";
        meta += countdownHTML(t);
      }
      if (meta) html += '<div class="tmeta">' + meta + "</div>";
      if (t.progress) html += '<div class="tprog">' + esc(t.progress) + "</div>";
      html += "</div>" +
        '<button class="tedit" data-edit="' + idx + '" title="编辑">✎</button>' +
        "</div>";
    });
    html += "</div></div>";
  });
  m.innerHTML = html;
}

/* ================= events (delegated) ================= */
document.getElementById("main").addEventListener("click", function (ev) {
  var el;
  if ((el = ev.target.closest("[data-chk]"))) { toggleTask(parseInt(el.dataset.chk, 10)); return; }
  if ((el = ev.target.closest("[data-edit]"))) { showTaskDialog(parseInt(el.dataset.edit, 10)); return; }
  if ((el = ev.target.closest("[data-addcat]"))) { showTaskDialog(-1, el.dataset.addcat); return; }
  var grp = ev.target.closest(".catgrp");
  if (grp && ev.target.closest(".cathead")) {
    var cat = grp.dataset.cat;
    var foldMap = view === "done" ? S.collapsedDoneCats : S.collapsedCats;
    foldMap[cat] = !foldMap[cat];
    saveState();
  }
});
document.querySelectorAll("#tabs button").forEach(function (b) {
  b.addEventListener("click", function () {
    if (syncing) return;
    view = b.dataset.view; render();
    window.scrollTo(0, 0);
  });
});
document.getElementById("sortBtns").addEventListener("click", function (ev) {
  var b = ev.target.closest(".sortbtn");
  if (!b) return;
  S.sort = b.dataset.sort;
  saveState();
});
document.getElementById("fab").addEventListener("click", function () { showTaskDialog(-1); });

function toggleTask(i) {
  var t = S.tasks[i];
  if (!t) return;
  if (!t.done) {
    confirmBox("归档确认", "确定完成「" + t.text + "」并移入已完？", function () {
      t.done = true;
      t.doneDate = todayStr();
      saveState();
      toast("已归档到已完事项");
    });
  } else {
    t.done = false;
    t.doneDate = "";
    saveState();
    toast("已恢复到待办");
  }
}
/* ================= theme (same 5 palettes as desktop) ================= */
var THEMES = {
  "柠檬黄": { a: "#C8A415", ad: "#8F7408", soft: "#FBF3D0" },
  "薄荷绿": { a: "#2E9E6B", ad: "#1F7A50", soft: "#DFF3E9" },
  "天空蓝": { a: "#2F80B4", ad: "#1F5E86", soft: "#DDEBF5" },
  "樱花粉": { a: "#D2698C", ad: "#A8476A", soft: "#FBE2EA" },
  "雾霭灰": { a: "#546E7A", ad: "#37474F", soft: "#ECEFF1" }
};
function applyTheme() {
  var t = THEMES[S.theme] || THEMES["雾霭灰"];
  var r = document.documentElement.style;
  r.setProperty("--accent", t.a);
  r.setProperty("--accent-dark", t.ad);
  r.setProperty("--accent-soft", t.soft);
}

/* ================= modal helpers (stackable) ================= */
function closeModal() {
  var masks = document.querySelectorAll("#modalRoot .mask");
  if (masks.length) masks[masks.length - 1].remove();
}
function openModal(html) {
  var mask = document.createElement("div");
  mask.className = "mask";
  mask.innerHTML = '<div class="dlg">' + html + "</div>";
  document.getElementById("modalRoot").appendChild(mask);
  return mask; // use mask.querySelector(...) for scoped lookups
}
document.getElementById("modalRoot").addEventListener("click", function (ev) {
  // 事件对象没有 classList，必须取触发元素；点遮罩本体才关闭，点对话框内容不关
  var t = ev.target;
  if (t && t.classList && t.classList.contains("mask")) t.remove();
});

function confirmBox(title, msg, onYes) {
  var m = openModal("<h3>" + esc(title) + "</h3><div style='font-size:14px;line-height:1.7'>" + msg +
    '</div><div class="btnrow"><button class="btn sec" id="_cno">取消</button><button class="btn pri" id="_cyes">确定</button></div>');
  m.querySelector("#_cno").onclick = closeModal;
  m.querySelector("#_cyes").onclick = function () { closeModal(); onYes(); };
}

function showInputDialog(title, def, onOk) {
  var m = openModal("<h3>" + esc(title) + '</h3><input type="text" id="_in" value="' + esc(def || "") +
    '"><div class="btnrow"><button class="btn sec" id="_cno">取消</button><button class="btn pri" id="_cyes">确定</button></div>');
  var inp = m.querySelector("#_in");
  setTimeout(function () { inp.focus(); inp.select(); }, 60);
  m.querySelector("#_cno").onclick = closeModal;
  m.querySelector("#_cyes").onclick = function () {
    var v = inp.value.trim();
    if (!v) { toast("名称不能为空"); return; }
    closeModal(); onOk(v);
  };
}

/* ================= task dialog (new / edit) ================= */
function catOptions(sel) {
  var order = S.cats.slice();
  if (sel && order.indexOf(sel) < 0) order.push(sel);
  return order.map(function (c) {
    return '<option value="' + esc(c) + '"' + (c === sel ? " selected" : "") + ">" + esc(c) + "</option>";
  }).join("");
}
function urgOptions(sel) {
  var h = '<div class="urgopts">';
  for (var u = 1; u <= 5; u++) {
    h += '<div class="urgopt' + (u === sel ? " on" : "") + '" data-urg="' + u + '">' +
      urgBadgeSVG(u) + "<span>" + URG_NAMES[u - 1] + "</span></div>";
  }
  return h + "</div>";
}
function showTaskDialog(idx, presetCat) {
  var t = idx >= 0 ? S.tasks[idx] : { text: "", done: false, due: "", progress: "", doneDate: "", cat: presetCat || "未分类", urg: 3 };
  var isNew = idx < 0;
  openModal("<h3>" + (isNew ? "新建事项" : "编辑事项") + "</h3>" +
    "<label>内容</label><textarea id=\"_txt\" placeholder=\"要做的事...\">" + esc(t.text) + "</textarea>" +
    "<label>节点日期（可留空）</label><input type=\"date\" id=\"_due\" value=\"" + esc(t.due) + "\">" +
    "<label>分类</label><div style='display:flex;gap:8px'><select id=\"_cat\" style=\"flex:1\">" + catOptions(t.cat) + "</select>" +
    "<button class=\"btn sec\" id=\"_newcat\" style=\"white-space:nowrap\">新建分类</button></div>" +
    "<label>紧急等级</label><div id=\"_urgwrap\">" + urgOptions(t.urg) + "</div>" +
    "<label>进展描述</label><textarea id=\"_prog\" placeholder=\"当前进展...\">" + esc(t.progress) + "</textarea>" +
    '<div class="btnrow">' + (isNew ? "" : '<button class="btn dan" id="_del">删除</button>') +
    '<button class="btn sec" id="_cno">取消</button><button class="btn pri" id="_cyes">' + (isNew ? "创建" : "保存") + "</button></div>");
  var urgVal = t.urg;
  document.getElementById("_urgwrap").addEventListener("click", function (ev) {
    var o = ev.target.closest(".urgopt");
    if (!o) return;
    urgVal = parseInt(o.dataset.urg, 10);
    this.querySelectorAll(".urgopt").forEach(function (x) { x.classList.toggle("on", x === o); });
  });
  document.getElementById("_newcat").onclick = function () {
    var cur = document.getElementById("_cat").value;
    showInputDialog("新建分类", "", function (name) {
      if (S.cats.indexOf(name) < 0) { S.cats.push(name); saveState(false); }
      var sel = document.getElementById("_cat");
      sel.innerHTML = catOptions(name);
    });
  };
  document.getElementById("_cno").onclick = closeModal;
  document.getElementById("_cyes").onclick = function () {
    var txt = document.getElementById("_txt").value.trim();
    if (!txt) { toast("内容不能为空"); return; }
    t.text = txt;
    t.due = document.getElementById("_due").value || "";
    t.cat = document.getElementById("_cat").value || "未分类";
    t.urg = urgVal;
    t.progress = document.getElementById("_prog").value.trim();
    normalizeTask(t);
    if (isNew) S.tasks.push(t);
    closeModal();
    saveState();
  };
  if (!isNew) {
    document.getElementById("_del").onclick = function () {
      confirmBox("删除确认", "确定删除「" + esc(t.text) + "」？此操作不可恢复。", function () {
        S.tasks.splice(idx, 1);
        closeModal();
        saveState();
      });
    };
  }
}

/* rename category: long-press category name */
var lpTimer = null;
document.getElementById("main").addEventListener("touchstart", function (ev) {
  var nm = ev.target.closest(".cat-name");
  if (!nm) return;
  lpTimer = setTimeout(function () {
    var grp = nm.closest(".catgrp");
    if (!grp) return;
    var old = grp.dataset.cat;
    showInputDialog("重命名分类", old, function (name) {
      if (name === old) return;
      if (S.cats.indexOf(name) >= 0) { toast("已有同名分类"); return; }
      var ci = S.cats.indexOf(old);
      if (ci >= 0) S.cats[ci] = name; else if (old !== "未分类") S.cats.push(name);
      if (old !== "未分类") {
        S.tasks.forEach(function (t) { if (t.cat === old) t.cat = name; });
        S.collapsedCats[name] = S.collapsedCats[old]; delete S.collapsedCats[old];
        S.collapsedDoneCats[name] = S.collapsedDoneCats[old]; delete S.collapsedDoneCats[old];
      }
      saveState();
    });
  }, 650);
}, { passive: true });
document.getElementById("main").addEventListener("touchend", function () { clearTimeout(lpTimer); });
document.getElementById("main").addEventListener("touchmove", function () { clearTimeout(lpTimer); });
/* ================= backup / restore (desktop-compatible) ================= */
function buildMdText() {
  var lines = [];
  S.tasks.forEach(function (t) {
    lines.push("- [" + (t.done ? "x" : " ") + "] " + t.text +
      " 截止:" + (t.due || "-") + " 完成:" + (t.doneDate || "-") +
      " 分类:" + t.cat + " 进展:" + (t.progress || "-") + " 紧急:" + t.urg);
  });
  return lines.join("\n");
}
function parseMdText(md) {
  var out = [];
  md.split(/\r?\n/).forEach(function (ln) {
    var m = ln.match(/^\s*-\s*\[([ xX])\]\s*(.*)$/);
    if (!m) return;
    var rest = m[2], t = { done: m[1].toLowerCase() === "x", text: "", due: "", progress: "", doneDate: "", cat: "未分类", urg: 3 };
    var fields = rest.split(/\s+(?=截止:|完成:|分类:|进展:|紧急:)/);
    fields.forEach(function (f) {
      var mm = f.match(/^(截止|完成|分类|进展|紧急):(.*)$/);
      if (!mm) { if (!t.text) t.text = f; return; }
      var v = (mm[2] || "").trim();
      if (v === "-" || v === "") v = "";
      if (mm[1] === "截止") t.due = v;
      else if (mm[1] === "完成") t.doneDate = v;
      else if (mm[1] === "分类") t.cat = v || "未分类";
      else if (mm[1] === "进展") t.progress = v;
      else if (mm[1] === "紧急") t.urg = parseInt(v, 10) || 3;
    });
    if (!t.text) return;
    out.push(normalizeTask(t));
  });
  return out;
}
/* merge two task lists by content key (text|cat|due): union, prefer done+progress-rich copies */
function mergeTasks(a, b) {
  var map = {};
  function keyOf(t) { return t.text + "" + t.cat + "" + t.due; }
  function put(t) {
    var k = keyOf(t);
    var e = map[k];
    if (!e) { map[k] = t; return; }
    var score = function (x) { return (x.done ? 1 : 0) * 4 + (x.progress ? 2 : 0) + (x.doneDate ? 1 : 0); };
    if (score(t) > score(e)) map[k] = t;
  }
  a.forEach(put); b.forEach(put);
  var out = [];
  for (var k in map) out.push(map[k]);
  return out;
}
function downloadText(name, text, mime) {
  /* HarmonyOS shell: async native save-to-file (toast comes back from native) */
  if (window.NativeIO && typeof window.NativeIO.saveTextAsync === "function") {
    try { window.NativeIO.saveTextAsync(name, utf8ToB64(text)); }
    catch (e) { toast("保存失败：" + e); }
    return;
  }
  if (window.NativeIO && typeof window.NativeIO.saveText === "function") {
    var r;
    try { r = JSON.parse(window.NativeIO.saveText(name, utf8ToB64(text))); } catch (e) { r = { ok: false, error: String(e) }; }
    if (r && r.ok) toast("已保存到 " + r.path);
    else toast("保存失败：" + (r && r.error || "未知错误"));
    return;
  }
  try {
    var a = document.createElement("a");
    a.href = "data:" + (mime || "text/plain") + ";charset=utf-8," + encodeURIComponent(text);
    a.download = name;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    toast("已导出 " + name + "（浏览器下载）");
  } catch (e) { toast("导出失败：" + e); }
}

/* file picker for import */
function pickFile(cb) {
  var inp = document.createElement("input");
  inp.type = "file";
  inp.accept = ".json,.md,.txt";
  inp.onchange = function () {
    var f = inp.files && inp.files[0];
    if (!f) return;
    var rd = new FileReader();
    rd.onload = function () { cb(String(rd.result)); };
    rd.readAsText(f, "utf-8");
  };
  inp.click();
}
function doImport(text, mode) {
  var tasks = null;
  var trimmed = text.replace(/^\uFEFF/, "").trim();
  if (trimmed.charAt(0) === "{") {
    try {
      var obj = JSON.parse(trimmed);
      tasks = Array.isArray(obj) ? obj : obj.tasks;
    } catch (e) { toast("JSON 解析失败：" + e); return; }
  } else {
    tasks = parseMdText(trimmed);
  }
  if (!Array.isArray(tasks)) { toast("未找到任务列表"); return; }
  tasks.forEach(normalizeTask);
  // import categories too (json form)
  try {
    var obj2 = JSON.parse(trimmed);
    if (obj2 && Array.isArray(obj2.cats)) {
      obj2.cats.forEach(function (c) { if (S.cats.indexOf(c) < 0) S.cats.push(c); });
    }
  } catch (e) { /* md form: no cats; fine */ }
  if (mode === "replace") S.tasks = tasks;
  else S.tasks = mergeTasks(S.tasks, tasks);
  saveState();
  toast("导入完成，共 " + tasks.length + " 条");
}

/* ================= settings page ================= */
function renderSettings(m) {
  var w = getWebdav();
  document.getElementById("hdSub").textContent = "";
  var th = "";
  for (var name in THEMES) {
    var t = THEMES[name];
    th += '<div class="theme-sw' + (S.theme === name ? " on" : "") + '" data-theme="' + name + '" ' +
      'style="background:linear-gradient(135deg,' + t.a + " 55%," + t.soft + ' 55%)"><span>' + name + "</span></div>";
  }
  m.innerHTML =
    '<div class="sect"><h4>主题</h4><div class="themes">' + th + '</div><div style="height:18px"></div></div>' +

    '<div class="sect"><h4>WebDAV 数据同步</h4>' +
    "<label>服务器地址（如 https://dav.example.com/TodoSticky）</label>" +
    '<input type="text" id="wUrl" value="' + esc(w.url || "") + '" placeholder="https://…/TodoSticky" autocomplete="off">' +
    "<label>用户名</label>" +
    '<input type="text" id="wUser" value="' + esc(w.user || "") + '" autocomplete="off">' +
    "<label>密码</label>" +
    '<input type="password" id="wPass" value="' + esc(w.pass || "") + '" autocomplete="off">' +
    '<div class="srow"><button class="sbtn" id="wTest">测试连接</button>' +
    '<button class="sbtn" id="wTestMkdir">建目录</button>' +
    '<button class="sbtn" id="wPull">拉取(远端为准)</button>' +
    '<button class="sbtn pri" id="wPush">推送(本机为准)</button>' +
    '<button class="sbtn" id="wMerge">双向合并</button></div>' +
    '<div class="switchrow"><span>自动同步（启动时并入远端更新，变更后延时推送）</span>' +
    '<select id="wAuto"><option value="0"' + (!w.auto ? " selected" : "") + ">关</option>" +
    '<option value="1"' + (w.auto ? " selected" : "") + '>开</option></select></div>' +
    '<div class="hint">同步文件：目录下 <b>sync.json</b>（updatedAt 新者胜出）。经原生桥发送，不受网页跨域限制；支持自签名证书。</div>' +
    '<div class="syncstat" id="syncStat"></div></div>' +

    '<div class="sect"><h4>备份与还原</h4>' +
    '<div class="srow"><button class="sbtn" id="bkJson">导出 JSON</button>' +
    '<button class="sbtn" id="bkMd">导出 Markdown</button>' +
    '<button class="sbtn" id="imFile">导入文件…</button></div>' +
    '<div class="hint">JSON 与桌面版 tasks.json 完全互通；Markdown 用 - [ ] / - [x] 带 截止:/完成:/分类:/进展:/紧急: 字段。导入后可选替换或合并。</div></div>' +

    '<div class="sect"><h4>数据</h4>' +
    '<div class="srow"><button class="sbtn dan" id="clrDone" style="background:#FBDAC6;color:#B03A1B">清除全部已完</button>' +
    '<button class="sbtn dan" id="clrAll" style="background:#FBDAC6;color:#B03A1B">清空全部数据</button></div>' +
    '<div class="hint">数据保存在手机本机（localStorage），卸载应用会一并清除，请先导出备份。</div></div>' +

    '<div class="about">待办便签 v1.0.0 · 数据本机存储<br>与 Windows 桌面版 tasks.json / sync.json 互通</div>';

  m.querySelectorAll(".theme-sw").forEach(function (el) {
    el.onclick = function () { S.theme = el.dataset.theme; saveState(false); render(); };
  });
  m.querySelector("#wUrl").onchange = saveWebdavFromInputs;
  m.querySelector("#wUser").onchange = saveWebdavFromInputs;
  m.querySelector("#wPass").onchange = saveWebdavFromInputs;
  m.querySelector("#wTest").onclick = function () { saveWebdavFromInputs(); webdavTest(false); };
  m.querySelector("#wTestMkdir").onclick = function () { saveWebdavFromInputs(); webdavTest(true); };
  m.querySelector("#wAuto").onchange = function () { saveWebdavFromInputs(); toast(this.value === "1" ? "自动同步已开启" : "自动同步已关闭"); };
  m.querySelector("#wPull").onclick = function () { saveWebdavFromInputs(); webdavPull(); };
  m.querySelector("#wPush").onclick = function () { saveWebdavFromInputs(); webdavPush(); };
  m.querySelector("#wMerge").onclick = function () { saveWebdavFromInputs(); webdavMerge(); };
  m.querySelector("#bkJson").onclick = function () {
    downloadText("tasks.json", JSON.stringify(exportObj(), null, 2), "application/json");
  };
  m.querySelector("#bkMd").onclick = function () { downloadText("tasks.md", buildMdText(), "text/markdown"); };
  m.querySelector("#imFile").onclick = function () {
    pickFile(function (text) {
      var mm = openModal("<h3>导入方式</h3><div style='font-size:14px;line-height:1.7'>" +
        "选择导入方式：<br>· <b>合并</b>：与现有数据按内容去重合并（推荐）<br>· <b>替换</b>：清空现有数据后导入文件内容</div>" +
        '<div class="btnrow" style="justify-content:space-between">' +
        '<button class="btn dan" id="_impRep">替换全部</button>' +
        '<span style="display:flex;gap:10px"><button class="btn sec" id="_cno">取消</button>' +
        '<button class="btn pri" id="_cyes">合并导入</button></span></div>');
      mm.querySelector("#_cno").onclick = closeModal;
      mm.querySelector("#_cyes").onclick = function () { closeModal(); doImport(text, "merge"); };
      mm.querySelector("#_impRep").onclick = function () {
        confirmBox("替换确认", "将清空现有 " + S.tasks.length + " 条数据，再导入文件内容。确定继续？", function () {
          closeModal(); // closes the import chooser (confirm box already closed itself)
          doImport(text, "replace");
        });
      };
    });
  };
  m.querySelector("#clrDone").onclick = function () {
    confirmBox("清除已完", "确定删除全部已归档事项？", function () {
      S.tasks = S.tasks.filter(function (t) { return !t.done; });
      saveState(); toast("已清除已完事项");
    });
  };
  m.querySelector("#clrAll").onclick = function () {
    confirmBox("清空数据", "确定清空全部任务？此操作不可恢复（建议先导出）。", function () {
      S.tasks = [];
      saveState(); toast("已清空");
    });
  };
  if (_lastSyncMsg) setSyncStat(_lastSyncMsg.cls, _lastSyncMsg.msg);
}
function exportObj() {
  var o = {};
  for (var k in DEFAULTS) o[k] = S[k];
  o.updatedAt = S.updatedAt || nowISO();
  return o;
}
function setSyncStat(cls, msg) {
  _lastSyncMsg = { cls: cls, msg: msg };
  var el = document.getElementById("syncStat");
  if (el) { el.className = "syncstat " + cls; el.textContent = msg; }
}
var _lastSyncMsg = null;

/* webdav config kept in a separate key so it never rides inside sync.json round-trips of desktop */
function getWebdav() {
  try { return JSON.parse(localStorage.getItem("todosticky.webdav") || "{}"); } catch (e) { return {}; }
}
function saveWebdavFromInputs() {
  var u = document.getElementById("wUrl"), us = document.getElementById("wUser"), p = document.getElementById("wPass"), au = document.getElementById("wAuto");
  if (!u) return;
  var w = { url: u.value.trim().replace(/\/+$/, ""), user: us.value, pass: p.value, auto: au && au.value === "1" ? 1 : 0 };
  localStorage.setItem("todosticky.webdav", JSON.stringify(w));
}
/* ================= WebDAV sync engine ================= */
function utf8ToB64(s) {
  try {
    var bytes = new TextEncoder().encode(s);
    var bin = "";
    for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return btoa(bin);
  } catch (e) {
    return btoa(unescape(encodeURIComponent(s)));
  }
}
function b64ToUtf8(b64) {
  try {
    var bin = atob(b64);
    var bytes = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return new TextDecoder("utf-8").decode(bytes);
  } catch (e) {
    return decodeURIComponent(escape(atob(b64)));
  }
}
/* one HTTP call: prefers native bridge (no CORS / auth-prompt limits), falls back to fetch for browser testing */
var davCbSeq = 1;
function davHttp(method, url, bodyText) {
  var w = getWebdav();
  return new Promise(function (resolve, reject) {
    /* HarmonyOS shell: ArkWeb javaScriptProxy can't block for a network
       response, so the native side is async: we hand it a global callback
       name and it calls back via runJavaScript. */
    if (window.NativeHttp && typeof window.NativeHttp.httpAsync === "function") {
      var bodyB64h = bodyText != null ? utf8ToB64(bodyText) : "";
      var cb = "__davCb_" + (davCbSeq++);
      window[cb] = function (status, error, bodyBase64) {
        try { delete window[cb]; } catch (e) { window[cb] = undefined; }
        if (status === 0) { reject(new Error(error || "网络请求失败")); return; }
        resolve({ status: status, body: bodyBase64 ? b64ToUtf8(bodyBase64) : "" });
      };
      try { window.NativeHttp.httpAsync(cb, method, url, w.user || "", w.pass || "", bodyB64h); }
      catch (e) { try { delete window[cb]; } catch (e2) {} reject(e); }
      return;
    }
    if (window.NativeHttp && typeof window.NativeHttp.http === "function") {
      var bodyB64 = bodyText != null ? utf8ToB64(bodyText) : "";
      var resStr;
      try {
        resStr = window.NativeHttp.http(method, url, w.user || "", w.pass || "", bodyB64);
      } catch (e) { reject(e); return; }
      var r;
      try { r = JSON.parse(resStr); } catch (e) { reject(e); return; }
      if (r.status === 0) { reject(new Error(r.error || "网络请求失败")); return; }
      resolve({ status: r.status, body: r.bodyBase64 ? b64ToUtf8(r.bodyBase64) : "" });
    } else {
      var hdr = { Depth: "1" };
      if (bodyText != null) hdr["Content-Type"] = "application/json; charset=utf-8";
      var auth = (w.user || "") + ":" + (w.pass || "");
      fetch(url, {
        method: method,
        headers: auth ? hdr : hdr,
        body: bodyText != null ? bodyText : undefined,
        mode: "cors"
      }).then(function (resp) {
        return resp.text().then(function (b) { resolve({ status: resp.status, body: b }); });
      }).catch(reject);
      void auth;
    }
  });
}
function syncUrl() {
  var w = getWebdav();
  if (!w.url) return null;
  return w.url.replace(/\/+$/, "") + "/sync.json";
}
function needUrl() {
  var u = syncUrl();
  if (!u) { toast("请先填写 WebDAV 服务器地址"); return null; }
  return u;
}
function propfindXml() {
  return '<?xml version="1.0" encoding="utf-8"?>' +
    '<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:getlastmodified/></d:prop></d:propfind>';
}
function webdavTest(withMkdir) {
  var u = syncUrl();
  if (!u) { toast("请先填写服务器地址"); return; }
  var dir = u.replace(/\/sync\.json$/, "");
  setSyncStat("", "测试连接 " + dir + " …");
  davHttp("PROPFIND", dir, propfindXml()).then(function (r) {
    if (r.status === 405 || r.status === 400 || r.status === 501) {
      // some servers reject PROPFIND at root path style; retry with GET
      return davHttp("GET", dir, null).then(function (r2) {
        if (r2.status < 400) okFound(r2.status);
        else if (r2.status === 404 && withMkdir) mkdirThen();
        else setSyncStat("err", "目录不存在或拒绝访问（HTTP " + r2.status + "）" + (withMkdir ? "" : "，可点「建目录」"));
      });
    }
    if (r.status === 207 || r.status === 200) okFound(r.status);
    else if (r.status === 404 && withMkdir) mkdirThen();
    else if (r.status === 401 || r.status === 403) setSyncStat("err", "认证失败（HTTP " + r.status + "），请检查用户名/密码");
    else setSyncStat("err", "HTTP " + r.status);
  }).catch(function (e) {
    setSyncStat("err", "连接失败：" + e.message);
  });
  function okFound(st) {
    setSyncStat("ok", "连接成功（HTTP " + st + "），目录可访问 · " + nowISO());
  }
  function mkdirThen() {
    setSyncStat("", "创建目录 " + dir + " …");
    davHttp("MKCOL", dir, null).then(function (r2) {
      if (r2.status === 201 || r2.status === 405 || r2.status < 400) setSyncStat("ok", "目录已就绪 · " + nowISO());
      else setSyncStat("err", "创建目录失败（HTTP " + r2.status + "）");
    }).catch(function (e) { setSyncStat("err", "创建目录失败：" + e.message); });
  }
}
function webdavPush() {
  var u = needUrl();
  if (!u) return;
  setSyncStat("", "推送中…");
  var obj = exportObj();
  obj.updatedAt = nowISO();
  davHttp("PUT", u, JSON.stringify(obj, null, 2)).then(function (r) {
    if (r.status === 201 || r.status === 204 || r.status === 200) {
      S.updatedAt = obj.updatedAt;
      saveState(false);
      setSyncStat("ok", "已推送 " + S.tasks.length + " 条任务 · " + S.updatedAt);
    } else if (r.status === 409) {
      setSyncStat("err", "远端目录不存在（409），请先点「建目录」");
    } else if (r.status === 401 || r.status === 403) setSyncStat("err", "认证失败（HTTP " + r.status + "）");
    else setSyncStat("err", "推送失败（HTTP " + r.status + "）");
  }).catch(function (e) { setSyncStat("err", "推送失败：" + e.message); });
}
function parseRemote(body) {
  var trimmed = body.replace(/^\uFEFF/, "").trim();
  if (trimmed.charAt(0) !== "{") throw new Error("远端 sync.json 不是有效 JSON");
  var o = JSON.parse(trimmed);
  if (!Array.isArray(o.tasks)) throw new Error("远端 sync.json 缺少 tasks 数组");
  o.tasks.forEach(normalizeTask);
  return o;
}
function webdavPull() {
  var u = needUrl();
  if (!u) return;
  setSyncStat("", "拉取中…");
  davHttp("GET", u, null).then(function (r) {
    if (r.status === 404) { setSyncStat("err", "远端还没有 sync.json，请先从桌面版或本机推送一次"); return; }
    if (r.status !== 200) { setSyncStat("err", "拉取失败（HTTP " + r.status + "）"); return; }
    var o;
    try { o = parseRemote(r.body); } catch (e) { setSyncStat("err", e.message); return; }
    S.tasks = o.tasks;
    if (Array.isArray(o.cats) && o.cats.length) {
      o.cats.forEach(function (c) { if (S.cats.indexOf(c) < 0) S.cats.push(c); });
      if (S.cats.indexOf("未分类") < 0) S.cats.unshift("未分类");
    }
    if (o.theme && THEMES[o.theme]) S.theme = o.theme;
    if (["none", "due", "urg"].indexOf(o.sort) >= 0) S.sort = o.sort;
    S.updatedAt = o.updatedAt || "";
    saveState(false);
    setSyncStat("ok", "已拉取 " + o.tasks.length + " 条（远端 updatedAt " + (o.updatedAt || "无") + "）· " + nowISO());
  }).catch(function (e) { setSyncStat("err", "拉取失败：" + e.message); });
}
function webdavMerge() {
  var u = needUrl();
  if (!u) return;
  setSyncStat("", "合并中…");
  davHttp("GET", u, null).then(function (r) {
    if (r.status !== 200 && r.status !== 404) { setSyncStat("err", "合并失败（HTTP " + r.status + "）"); return; }
    var remote = null;
    if (r.status === 200) {
      try { remote = parseRemote(r.body); } catch (e) { setSyncStat("err", e.message); return; }
    }
    if (!remote) {
      // nothing remote: behave like push
      webdavPush();
      return;
    }
    var remoteNewer = (remote.updatedAt || "") >= (S.updatedAt || "");
    var localTasks = S.tasks, remoteTasks = remote.tasks;
    function keyOf(t) { return t.text + "" + t.cat + "" + t.due; }
    var map = {}, order = [];
    function put(t, fromRemote) {
      var k = keyOf(t);
      if (!(k in map)) { map[k] = { t: t, r: fromRemote }; order.push(k); return; }
      var e = map[k];
      // same content key: prefer done-state and richer fields; ties go to the newer side
      var score = function (x) { return (x.done ? 4 : 0) + (x.progress ? 2 : 0) + (x.doneDate ? 1 : 0); };
      var ds = score(t) - score(e.t);
      if (ds > 0 || (ds === 0 && fromRemote !== e.r)) map[k] = { t: t, r: fromRemote };
    }
    localTasks.forEach(function (t) { put(t, false); });
    remoteTasks.forEach(function (t) { put(t, true); });
    // union of cats
    if (remote.cats && Array.isArray(remote.cats)) remote.cats.forEach(function (c) { if (S.cats.indexOf(c) < 0) S.cats.push(c); });
    if (S.cats.indexOf("未分类") < 0) S.cats.unshift("未分类");
    var merged = order.map(function (k) { return map[k].t; });
    var added = merged.length - Math.max(localTasks.length, remoteTasks.length);
    S.tasks = merged;
    if (remoteNewer && remote.theme && THEMES[remote.theme]) S.theme = remote.theme;
    saveState(); // stamps new updatedAt
    var obj = exportObj();
    return davHttp("PUT", u, JSON.stringify(obj, null, 2)).then(function (r2) {
      if (r2.status === 201 || r2.status === 204 || r2.status === 200) {
        setSyncStat("ok", "合并完成：本机 " + localTasks.length + " + 远端 " + remoteTasks.length +
          " → " + merged.length + " 条（净增 " + (added > 0 ? added : 0) + "）已回写 · " + nowISO());
      } else setSyncStat("err", "合并成功但回写失败（HTTP " + r2.status + "）");
    });
  }).catch(function (e) { setSyncStat("err", "合并失败：" + e.message); });
}

/* auto sync: startup pull-merge + debounced push, opt-in via config.auto */
var pushTimer = null;
function scheduleAutoPush() {
  var w = getWebdav();
  if (!w.auto || !w.url || syncing) return;
  clearTimeout(pushTimer);
  pushTimer = setTimeout(function () {
    syncing = true;
    webdavPushQuiet(function () { syncing = false; });
  }, 2500);
}
function webdavPushQuiet(cb) {
  var u = syncUrl();
  if (!u) { if (cb) cb(); return; }
  var obj = exportObj();
  obj.updatedAt = nowISO();
  davHttp("PUT", u, JSON.stringify(obj, null, 2)).then(function (r) {
    if (r.status === 201 || r.status === 204 || r.status === 200) { S.updatedAt = obj.updatedAt; saveState(false); }
    else _lastSyncMsg = { cls: "err", msg: "自动推送失败 HTTP " + r.status + " · " + nowISO() };
    if (cb) cb();
  }).catch(function (e) {
    _lastSyncMsg = { cls: "err", msg: "自动推送失败：" + e.message + " · " + nowISO() };
    if (cb) cb();
  });
}
function autoSyncOnBoot() {
  var w = getWebdav();
  if (!w.auto || !w.url) return;
  syncing = true;
  var u = syncUrl();
  davHttp("GET", u, null).then(function (r) {
    if (r.status === 200) {
      try {
        var remote = parseRemote(r.body);
        if ((remote.updatedAt || "") > (S.updatedAt || "")) {
          function keyOf(t) { return t.text + "" + t.cat + "" + t.due; }
          var map = {}, order = [];
          S.tasks.forEach(function (t) { var k = keyOf(t); if (!(k in map)) { map[k] = t; order.push(k); } });
          remote.tasks.forEach(function (t) { var k = keyOf(t); if (!(k in map)) { map[k] = t; order.push(k); } else if (t.done && !map[k].done) map[k] = t; });
          S.tasks = order.map(function (k) { return map[k]; });
          if (Array.isArray(remote.cats)) remote.cats.forEach(function (c) { if (S.cats.indexOf(c) < 0) S.cats.push(c); });
          _lastSyncMsg = { cls: "ok", msg: "启动自动合并：远端更新已并入（updatedAt " + remote.updatedAt + "）" };
          saveState(false);
        }
      } catch (e) { _lastSyncMsg = { cls: "err", msg: "启动自动合并失败：" + e.message }; }
    } else if (r.status === 404) {
      webdavPushQuiet(function () { });
    }
    syncing = false;
    render();
  }).catch(function (e) {
    syncing = false;
    _lastSyncMsg = { cls: "err", msg: "自动同步失败：" + e.message };
  });
}

/* ================= boot ================= */
window.addEventListener("beforeunload", function () {
  try { localStorage.setItem(LS_KEY, JSON.stringify(S)); } catch (e) { }
});
/* wrap saveState to chain auto-push */
var _saveState0 = saveState;
saveState = function (touch) { _saveState0(touch); scheduleAutoPush(); };
render();
setTimeout(autoSyncOnBoot, 400);
