/* End-to-end test: loads the REAL assets/app.js in a DOM-stub Node context,
   drives the real sync engine against test/webdav_mini.py via a synchronous
   curl bridge that mirrors the Java NativeHttp contract:
     http(method,url,user,pass,bodyBase64) -> {status, bodyBase64}
*/
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SRC = path.join(__dirname, "..", "assets", "app.js");
const WEBROOT = path.join(__dirname, "webroot", "TodoSticky", "sync.json");
const BASE = "http://127.0.0.1:8877/TodoSticky";

/* ---------- DOM stubs ---------- */
class El {
  constructor() {
    this.style = {}; this.dataset = {}; this.children = [];
    this.innerHTML = ""; this.textContent = ""; this.value = ""; this.className = "";
    this.classList = { toggle() { }, add() { }, remove() { }, contains: () => false };
  }
  set onchange(f) { this._onchange = f; } get onchange() { return this._onchange; }
  set onclick(f) { this._onclick = f; } get onclick() { return this._onclick; }
  appendChild(c) { this.children.push(c); return c; }
  insertBefore(n) { this.children.push(n); return n; }
  removeChild() { } remove() { } closest() { return null; } matches() { return false; }
  querySelector() { return null; } querySelectorAll() { return []; }
  addEventListener() { } focus() { } select() { } click() { }
  get parentNode() { return null; }
  set disabled(_) { }
}
const byId = new Map();
const documentStub = {
  getElementById(id) { if (!byId.has(id)) byId.set(id, new El()); return byId.get(id); },
  createElement: () => new El(),
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener() { },
  documentElement: Object.assign(new El(), { style: { setProperty() { } } }),
  body: new El(),
};
const store = new Map();
const localStorageStub = {
  getItem: k => (store.has(k) ? store.get(k) : null),
  setItem: (k, v) => store.set(k, String(v)),
  removeItem: k => store.delete(k),
};

/* ---------- synchronous curl bridge (mirrors Java bridge) ---------- */
function bridgeHttp(method, url, user, pass, bodyB64) {
  const args = ["-s", "-S", "-o", "-", "-w", "\n__ST__%{http_code}", "-X", method, "--max-time", "8"];
  if (user || pass) args.push("-u", `${user}:${pass}`);
  if (method === "PROPFIND") args.push("-H", "Depth: 1");
  if (bodyB64) args.push("--data-binary", "@-", "-H", "Content-Type: application/json");
  const input = bodyB64 ? Buffer.from(bodyB64, "base64") : undefined;
  const r = spawnSync("curl", args.concat([url]), { input, maxBuffer: 8 << 20 });
  if (r.error) return JSON.stringify({ status: 0, error: String(r.error.message) });
  const out = (r.stdout || Buffer.alloc(0)).toString("utf8");
  const i = out.lastIndexOf("\n__ST__");
  if (i < 0) return JSON.stringify({ status: 0, error: (r.stderr || Buffer.alloc(0)).toString("utf8").slice(0, 200) });
  const status = parseInt(out.slice(i + 7), 10);
  const body = out.slice(0, i);
  return JSON.stringify({ status, bodyBase64: Buffer.from(body, "utf8").toString("base64") });
}

const windowStub = {
  NativeHttp: { http: bridgeHttp },
  addEventListener() { },
  location: { href: "file:///android_asset/index.html" },
};

// Element/NodeList stand-ins so app.js compat shims don't throw ReferenceError.
// closest/matches exist on the real prototype, so shims become no-ops like a modern WebView.
class ElementStub { }
ElementStub.prototype.closest = function () { return null; };
ElementStub.prototype.matches = function () { return false; };
ElementStub.prototype.addEventListener = function () { };
ElementStub.prototype.querySelector = function () { return null; };
ElementStub.prototype.querySelectorAll = function () { return []; };
class NodeListStub extends Array { }

const ctx = vm.createContext({
  window: windowStub, document: documentStub, localStorage: localStorageStub,
  navigator: { userAgent: "node-test" }, location: windowStub.location,
  setTimeout, clearTimeout, setInterval, clearInterval,
  btoa: s => Buffer.from(s, "binary").toString("base64"),
  atob: s => Buffer.from(s, "base64").toString("binary"),
  TextEncoder, TextDecoder, console,
  Element: ElementStub, NodeList: NodeListStub,
  Promise, JSON, Math, Date, parseInt, parseFloat, isNaN,
  String, Number, Array, Object, Error, RegExp, encodeURIComponent, decodeURIComponent, escape, unescape,
  Uint8Array,
});
// Element/NodeList from host: closest & forEach already exist on host prototypes.
vm.runInContext(fs.readFileSync(SRC, "utf8"), ctx, { filename: "app.js" });
const E = code => vm.runInContext(code, ctx);
const sleep = ms => new Promise(r => setTimeout(r, ms));

/* ---------- scenarios ---------- */
const results = [];
const ok = (name, cond, extra = "") => { results.push([cond, name, extra]); };

function setCfg(extra = {}) {
  E(`localStorage.setItem('todosticky.webdav', ${JSON.stringify(JSON.stringify({ url: BASE, user: "dav", pass: "davpass", auto: 0, ...extra }))});`);
}
const stat = () => documentStub.getElementById("syncStat").textContent;

// 1. connection test (PROPFIND)
setCfg();
E("webdavTest(false)"); await sleep(600);
ok("PROPFIND 连接测试", /连接成功/.test(stat()), stat());

// 2. push 3 tasks, verify file on server matches desktop schema
E(`S.cats=['未分类','工作','家']; S.tasks=[
 {text:'写周报',done:false,due:'2026-12-15',progress:'',doneDate:'',cat:'工作',urg:3},
 {text:'买菜',done:false,due:'',progress:'',doneDate:'',cat:'未分类',urg:1},
 {text:'修水管',done:true,due:'',progress:'已约师傅',doneDate:'2026-12-10',cat:'家',urg:4}];
 saveState(false); webdavPush();`);
await sleep(600);
ok("推送 3 条", /已推送 3 条/.test(stat()), stat());
let robj = JSON.parse(fs.readFileSync(WEBROOT, "utf8"));
ok("远端 sync.json 结构兼容桌面", robj.tasks.length === 3 && robj.tasks.every(t => ["text", "done", "due", "progress", "doneDate", "cat", "urg"].every(k => k in t)) && Array.isArray(robj.cats), JSON.stringify(robj.tasks[0]));

// 3. pull after "desktop" edited remote
robj.tasks.push({ text: "交房租", done: false, due: "2026-12-20", progress: "", doneDate: "", cat: "家", urg: 5 });
robj.updatedAt = "2099-01-01 00:00:00";
fs.writeFileSync(WEBROOT, JSON.stringify(robj, null, 2));
E("webdavPull()"); await sleep(600);
ok("拉取覆盖为远端 4 条", /已拉取 4 条/.test(stat()) && E("S.tasks.length") === 4, stat());

// 4. two-way merge keeps both sides
E(`S.tasks.push({text:'本地新增任务',done:false,due:'',progress:'',doneDate:'',cat:'未分类',urg:2}); saveState(false);`);
robj = JSON.parse(fs.readFileSync(WEBROOT, "utf8"));
robj.tasks.push({ text: "远端新增任务", done: false, due: "", progress: "", doneDate: "", cat: "工作", urg: 3 });
robj.updatedAt = "2099-01-02 00:00:00";
fs.writeFileSync(WEBROOT, JSON.stringify(robj, null, 2));
E("webdavMerge()"); await sleep(1000);
const texts = E("S.tasks.map(function(t){return t.text}).join('|')");
ok("合并取并集 6 条并回写", E("S.tasks.length") === 6 && /合并完成/.test(stat()), stat());
ok("合并保留双方新增", texts.includes("本地新增任务") && texts.includes("远端新增任务"), texts);
ok("合并结果已回写远端", JSON.parse(fs.readFileSync(WEBROOT, "utf8")).tasks.length === 6);

// 5. auth failure surfaces friendly error
setCfg({ pass: "wrong" });
E("webdavPush()"); await sleep(600);
ok("错误密码返回 401 提示", /401/.test(stat()), stat());

// 6. pull from empty remote -> friendly guidance
setCfg();
E("localStorage.setItem('todosticky.webdav', JSON.stringify({url:'http://127.0.0.1:8877/NoEmpty',user:'dav',pass:'davpass'}));");
fs.mkdirSync(path.join(__dirname, "webroot", "NoEmpty"), { recursive: true });
E("webdavPull()"); await sleep(600);
ok("远端无文件时给出引导", /还没有 sync\.json/.test(stat()), stat());

/* ---------- report ---------- */
let fails = 0;
for (const [pass, name, extra] of results) {
  console.log(`[${pass ? "PASS" : "FAIL"}] ${name}${extra ? "  — " + extra : ""}`);
  if (!pass) fails++;
}
console.log(`\n${results.length - fails}/${results.length} passed`);
process.exit(fails ? 1 : 0);
