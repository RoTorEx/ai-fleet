/* AI Fleet menu sketches, round 3: today's menu with one change, nesting by account.
   One fixture (sliced to 4 or 8 accounts), today's rows, five ways the nesting can behave.
   Every page here is a stub that loads this file. */
(() => {
"use strict";

// ---------------------------------------------------------------- fixture
// Round 2's data, unchanged: the first four accounts are round 1's. All names and emails are invented.
// "Now" is Wed 23 Dec 2026, 14:32.
const ALL_ACCOUNTS = [
  { id: "a", badge: "α", name: "Personal", email: "alex@example.com" },
  { id: "b", badge: "β", name: "Work", email: "alex@work.example" },
  { id: "c", badge: "γ", name: "Studio", email: "studio@example.org" },
  { id: "d", badge: "δ", name: "Lab", email: "lab@example.net" },
  { id: "e", badge: "ε", name: "Atlas", email: "atlas@example.dev" },
  { id: "f", badge: "ζ", name: "Nimbus", email: "nimbus@example.io" },
  { id: "g", badge: "η", name: "Quartz", email: "quartz@example.org" },
  { id: "h", badge: "θ", name: "Harbor", email: "harbor@example.net" },
];
const PROVIDERS = [ // sorted by tool name, as shipped
  { id: "antigravity", name: "Antigravity", canSwitch: true },
  { id: "claude", name: "Claude", canSwitch: true },
  { id: "codex", name: "Codex", canSwitch: true, update: true },
  { id: "glm", name: "GLM", canSwitch: false },
  { id: "grok", name: "Grok", canSwitch: false },
  { id: "kimi", name: "Kimi", canSwitch: true },
  { id: "qwen", name: "Qwen", canSwitch: false },
];
const win = (l, q, p, at) => ({ l, q, p, at });
const ALL_CONNS = [
  { p: "antigravity", a: "a", dead: "?", detail: "Quota credentials expired", short: "expired", fix: "Sign in again" },
  { p: "antigravity", a: "d", plan: "AI Pro", credits: null, wins: [
    win("5h", null, 70, "17:40"), win("7d", null, 90, "28 Dec 02:00"),
    win("5h", "Claude", 35, "17:40"), win("7d", "Claude", 60, "28 Dec 02:00")] },
  { p: "antigravity", a: "g", plan: "AI Pro", credits: null, wins: [
    win("5h", null, 100, null), win("7d", null, 82, "29 Dec 20:00"),
    win("5h", "Claude", 100, null), win("7d", "Claude", 95, "29 Dec 20:00")] },
  { p: "claude", a: "a", plan: "Max 5x", credits: 1, wins: [
    win("5h", null, 64, "16:10"), win("7d", null, 81, "27 Dec 09:00"), win("7d", "Fable", 72, "27 Dec 09:00")] },
  { p: "claude", a: "b", plan: "Max 20x", credits: 2, urgent: true, wins: [
    win("5h", null, 22, "15:40"), win("7d", null, 38, "25 Dec 21:00"), win("7d", "Fable", 9, "25 Dec 21:00")] },
  { p: "claude", a: "c", plan: "Pro", credits: 0, wins: [
    win("5h", null, 100, null), win("7d", null, 96, "29 Dec 11:20"), win("7d", "Fable", 100, "29 Dec 11:20")] },
  { p: "claude", a: "e", plan: "Max 5x", credits: 0, wins: [
    win("5h", null, 55, "16:48"), win("7d", null, 44, "26 Dec 18:00"), win("7d", "Fable", 61, "26 Dec 18:00")] },
  { p: "claude", a: "g", plan: "Pro", credits: 1, wins: [
    win("5h", null, 100, null), win("7d", null, 88, "30 Dec 14:00"), win("7d", "Fable", 100, "30 Dec 14:00")] },
  { p: "claude", a: "h", plan: "Max 20x", credits: 3, wins: [
    win("5h", null, 77, "17:30"), win("7d", null, 59, "27 Dec 22:00"), win("7d", "Fable", 83, "27 Dec 22:00")] },
  { p: "codex", a: "a", plan: "Plus", credits: 1, wins: [win("5h", null, 88, "17:02"), win("7d", null, 18, "26 Dec 08:15")] },
  { p: "codex", a: "b", plan: "Pro", credits: null, wins: [win("5h", null, 41, "16:25"), win("7d", null, 67, "28 Dec 13:00")] },
  { p: "codex", a: "e", plan: "Plus", credits: 1, wins: [win("5h", null, 100, null), win("7d", null, 92, "30 Dec 07:30")] },
  { p: "codex", a: "f", plan: "Team", credits: null, wins: [win("5h", null, 12, "15:05"), win("7d", null, 73, "29 Dec 10:00")] },
  { p: "codex", a: "h", dead: "×", detail: "Sign in required", short: "sign in", fix: "Sign in" },
  { p: "glm", a: "a", plan: "Coding Plan", credits: 2, wins: [win("5h", null, 100, null), win("7d", null, 47, "27 Dec 16:00")] },
  { p: "grok", a: null, dead: "?", detail: "CLI not installed" },
  { p: "kimi", a: "a", plan: "Allegretto", credits: null, wins: [
    win("5h", null, 93, "18:05"), win("7d", null, 78, "30 Dec 00:00"), win("1m", null, 85, "14 Jan 00:00")] },
  // 8-account view only: Kimi is set to ζ, whose login has expired, while α is healthy.
  { p: "kimi", a: "f", dead: "?", detail: "Quota credentials expired", short: "expired", fix: "Sign in again" },
  { p: "qwen", a: "c", dead: "×", detail: "Sign in required", short: "sign in", fix: "Sign in" },
];
ALL_CONNS.forEach(c => { c.id = c.p + ":" + (c.a || "-"); });
const prov = id => PROVIDERS.find(p => p.id === id);

function world(n) {
  const accounts = ALL_ACCOUNTS.slice(0, n), ids = new Set(accounts.map(a => a.id));
  const conns = ALL_CONNS.filter(c => !c.a || ids.has(c.a));
  const alive1 = c => !c.dead;
  return {
    n, accounts, conns,
    current: { antigravity: "d", claude: "b", codex: "b", glm: "a", kimi: ids.has("f") ? "f" : "a" },
    acct: id => accounts.find(a => a.id === id),
    conn: id => conns.find(c => c.id === id),
    // inside an account the shipped rule still holds: working ones first, then by tool name
    of: a => { const cs = conns.filter(c => c.a === a); return [...cs.filter(alive1), ...cs.filter(c => !alive1(c))]; },
    loose: conns.filter(c => !c.a),
  };
}

const alive = c => !c.dead;
const tightWin = c => c.wins.reduce((m, x) => (x.p < m.p ? x : m));
const tight = c => tightWin(c).p;
const lvl = p => (p <= 10 ? "crit" : p <= 25 ? "low" : "");
const isSel = (c, st) => !!c.a && st.current[c.p] === c.a;   // set for new sessions
const isUse = (c, st) => alive(c) && isSel(c, st);            // …and working
const selDead = (c, st) => !alive(c) && isSel(c, st);         // …but its login is dead
const klass = (c, st) => (alive(c) ? lvl(tight(c)) : selDead(c, st) ? "low" : "muted");
const canSwitchTo = (c, st) => alive(c) && prov(c.p).canSwitch && !isSel(c, st);
const lowestId = (w, st) => {
  const cur = w.conns.filter(c => isUse(c, st) && tight(c) > 0);
  return cur.length ? cur.reduce((m, c) => (tight(c) < tight(m) ? c : m)).id : null;
};
const lowestAcct = (w, st) => { const id = lowestId(w, st); return id ? w.conn(id).a : w.accounts[0].id; };
const mark = (w, c, st) => (c.dead ? c.dead : !isSel(c, st) ? "" : c.id === lowestId(w, st) ? "↓" : "→");
const full = (w, c) => `${prov(c.p).name} (${w.acct(c.a).badge})`;
const reset = x => (x.at ? "↻ " + x.at : "—");
const deadText = (c, st) => (selDead(c, st) ? "Set for new sessions · " + c.short : c.detail);

// ---------------------------------------------------------------- today's rows
const ICON = {
  refresh: '<svg width="13" height="13" viewBox="0 0 13 13" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M11 6.5a4.5 4.5 0 1 1-1.6-3.45"/><path d="M9.6 1.2v2.1H7.5"/></svg>',
  more: '<svg width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.2"><circle cx="7" cy="7" r="5.6"/><g fill="currentColor" stroke="none"><circle cx="4.4" cy="7" r=".85"/><circle cx="7" cy="7" r=".85"/><circle cx="9.6" cy="7" r=".85"/></g></svg>',
  warn: '<svg width="13" height="13" viewBox="0 0 13 13" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><circle cx="6.5" cy="6.5" r="5.3"/><path d="M6.5 3.6v3.3"/><circle cx="6.5" cy="9.1" r=".5" fill="currentColor"/></svg>',
  sand: '<svg width="8" height="10" viewBox="0 0 8 10" fill="none" stroke="currentColor" stroke-width="1.1" stroke-linejoin="round" stroke-linecap="round"><path d="M1 .8h6M1 9.2h6M1.6.8c0 2.6 2.4 3 2.4 4.2S1.6 6.6 1.6 9.2M6.4.8c0 2.6-2.4 3-2.4 4.2s2.4 1.6 2.4 4.2"/></svg>',
};
const up = c => (prov(c.p).update ? '<span class="up" title="CLI update available">↑</span>' : "");
const sand = c => (alive(c)
  ? `<span class="sand${c.urgent ? " urgent" : ""}" title="One-time resets">${ICON.sand}${c.credits == null ? "—" : c.credits}</span>` : "");
const winLabel = (x, k) => `<span class="l ${k}">${x.l}${x.q ? `<small> (${x.q})</small>` : ""}</span>`;
const winLines = c => c.wins.map(x => {
  const k = lvl(x.p);
  return `<div class="wl">${winLabel(x, k)}<span class="v ${k}">${x.p}%</span><span class="r">${reset(x)}</span></div>`;
}).join("");
const stateCls = (c, st) => (alive(c) ? "" : selDead(c, st) ? " is-seldead" : " is-dead");
/** The vendor name. Clicking it opens the native menu, as shipped; the badge is dropped inside an account. */
const name = (w, c, st, o) => {
  const badge = o.badge ? ` <span class="badge">(${c.a ? w.acct(c.a).badge : "Unassigned"})</span>` : "";
  const menu = c.a ? ` data-menu="${c.id}"${st.menu === c.id ? " data-anchor" : ""}` : "";
  return `<span class="nm ${o.plain ? "" : klass(c, st)}"${menu}>${prov(c.p).name}${badge}${up(c)}</span>`;
};
/** One connection exactly as the menu shows it today. */
function block(w, c, st, o = {}) {
  const shippedDead = o.badge && !alive(c); // today's menu does not single out a dead login that is still selected
  const k = shippedDead ? "muted" : klass(c, st);
  return `<div class="vb${shippedDead ? " is-dead" : stateCls(c, st)}"${o.fold ? ` data-vendor="${c.id}"` : ""}>
    <div class="hd"><span class="mark ${k}">${mark(w, c, st)}</span>${name(w, c, st, o)}${sand(c)}</div>
    <div class="wins">${alive(c) ? winLines(c) : `<div class="dead">${o.badge ? c.detail : deadText(c, st)}</div>`}</div></div>`;
}
/** One connection on one line: its tightest window. */
function line(w, c, st) {
  const k = klass(c, st), m = `<span class="mark ${k}">${mark(w, c, st)}</span>`;
  if (!alive(c)) {
    return `<div class="vl${stateCls(c, st)}">${m}${name(w, c, st, {})}<span class="msg">${deadText(c, st)}</span></div>`;
  }
  const t = tightWin(c), tk = lvl(t.p);
  return `<div class="vl" data-vendor="${c.id}">${m}${name(w, c, st, {})}${winLabel(t, tk)}<span class="v ${tk}">${t.p}%</span><span class="r">${reset(t)}</span></div>`;
}

// ---------------------------------------------------------------- 00 today
function today(w, st) {
  const rows = [...w.conns.filter(alive), ...w.conns.filter(c => !alive(c))]; // working first, as shipped
  return `<div class="cur">${rows.map(c => block(w, c, st, { badge: true, plain: !alive(c) })).join("")}</div>`;
}

// ---------------------------------------------------------------- the account row
/** What a folded account says: its vendors by name, with today's marks and colours; optionally the tightest window. */
function summary(w, a, st, numbers) {
  return w.conns.filter(c => c.a === a.id).map(c => {
    const m = mark(w, c, st), k = alive(c) ? lvl(tight(c)) : selDead(c, st) ? "low" : "";
    return `<span class="it ${k || (isUse(c, st) ? "use" : "")}">${m ? m + " " : ""}${prov(c.p).name}${numbers && alive(c) ? " " + tight(c) + "%" : ""}</span>`;
  }).join("");
}
function accountRow(w, a, o = {}) {
  const inline = o.sum && !o.below ? `<span class="sum">${o.sum}</span>` : "";
  return `<div class="ar${o.fold ? " fold" : ""}${o.open ? " open" : ""}"${o.fold ? ` data-acct="${a.id}"` : ""} title="${a.email}">` +
    `${o.fold ? '<span class="chev">›</span>' : ""}<span class="ab">${a.badge}</span><span class="an">${a.name}</span>${inline}</div>` +
    (o.sum && o.below ? `<div class="sum below" data-acct="${a.id}">${o.sum}</div>` : "");
}
const inside = (w, a, st, fn, cls = "") => `<div class="in ${cls}">${w.of(a.id).map(c => fn(w, c, st)).join("")}</div>`;
const looseBlocks = (w, st) => w.loose.map(c => `<div class="loose">${block(w, c, st, { plain: true })}</div>`).join("");
const looseLines = (w, st) => w.loose.map(c =>
  `<div class="vl loose"><span class="mark">${c.dead}</span><span class="nm">${prov(c.p).name}</span><span class="msg">${c.detail}</span></div>`).join("");

// ---------------------------------------------------------------- 01 always open
function open(w, st) {
  return `<div class="nest">${w.accounts.map(a => `<div class="ag">${accountRow(w, a)}${inside(w, a, st, block)}</div>`).join("")}${looseBlocks(w, st)}</div>`;
}

// ---------------------------------------------------------------- 02, 03, 05 folding accounts
function folding(w, st, below) {
  return `<div class="nest folding">${w.accounts.map(a => {
    const isOpen = st.open.has(a.id);
    return `<div class="ag${isOpen ? " open" : ""}">` +
      accountRow(w, a, { fold: true, open: isOpen, sum: isOpen ? "" : summary(w, a, st, below), below }) +
      (isOpen ? inside(w, a, st, block) : "") + `</div>`;
  }).join("")}${looseLines(w, st)}</div>`;
}
const folds = (w, st) => folding(w, st, false);
const one = (w, st) => folding(w, st, false);
const closed = (w, st) => folding(w, st, true);

// ---------------------------------------------------------------- 04 one line per vendor
function lines(w, st) {
  const row = (w2, c, st2) => (st2.vopen.has(c.id) ? block(w2, c, st2, { fold: true }) : line(w2, c, st2));
  return `<div class="nest">${w.accounts.map(a => `<div class="ag">${accountRow(w, a)}${inside(w, a, st, row, "rows")}</div>`).join("")}${looseLines(w, st)}</div>`;
}

const LAYOUTS = { today, open, folds, one, lines, closed };

// ---------------------------------------------------------------- menu chrome
function chrome(w, inner, st) {
  const saved = w.conns.filter(c => c.a), measured = saved.filter(alive);
  return `<div class="m-head"><span class="m-dot"></span><span class="m-title">Active</span>
      <span class="m-info" title="Status needs attention">${ICON.warn}</span><span class="m-grow"></span>
      <span class="m-icon" title="Refresh (⌘R)">${ICON.refresh}</span>
      <span class="m-icon" title="Options · CLI updates available">${ICON.more}<i></i></span></div>
    <div class="m-body"><div class="m-tabs">
      <span class="m-tab on">Providers <small>${measured.length}/${saved.length}</small></span>
      <span class="m-tab">Agents <small>6</small><u></u></span>
      <span class="m-tab">Processes <small>14</small></span></div>
      <div class="m-page">${inner}</div></div>
    <div class="m-foot"><span>Last refresh: 14:32:07</span><span>v2.1.4</span></div>
    ${st.toast ? `<div class="m-toast">${st.toast}</div>` : ""}`;
}
/** The menu behind a vendor name, with the items the app has today. */
function popup(w, c, st) {
  const a = w.acct(c.a);
  return `<div class="dis">${a.email}</div>${c.plan ? `<div class="dis">(${c.plan})</div>` : ""}<hr>` +
    (alive(c) ? "<div>Sign out</div>" : `<div>${c.fix}…</div>`) +
    (canSwitchTo(c, st) ? `<div data-switch="${c.id}"${st.hl ? ' class="sel"' : ""}>Switch to ${full(w, c)}</div>` : "") +
    (alive(c) ? "<div>Launch in Terminal</div>" : "") + "<div>Remove…</div>";
}

function mount(host, kind, opt = {}) {
  const w = world(opt.n || 4);
  const st = { current: { ...w.current }, open: new Set(), vopen: new Set(), menu: opt.menu || null, hl: !!opt.menu, toast: null };
  // What is open at the start
  if (kind === "folds") w.accounts.forEach(a => { if (w.of(a.id).some(c => isSel(c, st))) st.open.add(a.id); });
  if (kind === "one") st.open.add(lowestAcct(w, st));
  if (opt.open) st.open = new Set(opt.open);
  if (opt.vopen) st.vopen = new Set(opt.vopen);
  if (opt.all) { // the tallest state: everything unfolded; "one" can only open its largest account
    st.open = new Set(kind === "one" ? ["a"] : w.accounts.map(a => a.id));
    st.vopen = new Set(w.conns.map(c => c.id));
  }
  const menu = document.createElement("div");
  menu.className = "menu";
  host.append(menu);
  let timer;
  const draw = () => {
    menu.innerHTML = chrome(w, LAYOUTS[kind](w, st), st);
    const anchor = menu.querySelector("[data-anchor]");
    if (!st.menu || !anchor) return;
    const o = document.createElement("div");
    o.className = "popup";
    o.innerHTML = popup(w, w.conn(st.menu), st);
    menu.append(o);
    const m = menu.getBoundingClientRect(), b = anchor.getBoundingClientRect();
    o.style.top = b.bottom - m.top + 4 + "px";
    o.style.left = Math.max(8, Math.min(b.left - m.left, m.width - o.offsetWidth - 8)) + "px";
  };
  const doSwitch = id => {
    const c = w.conn(id);
    if (!c || !canSwitchTo(c, st)) return;
    st.current[c.p] = c.a;
    st.toast = "Switched to " + full(w, c);
    clearTimeout(timer);
    timer = setTimeout(() => { st.toast = null; draw(); }, 2200);
  };
  const flip = (set, id) => { if (set.has(id)) set.delete(id); else set.add(id); };
  menu.addEventListener("click", e => {
    const hit = sel => e.target.closest(sel);
    let el;
    st.hl = false; // the staged highlight ends at the first real interaction
    if ((el = hit("[data-switch]"))) { doSwitch(el.dataset.switch); st.menu = null; }
    else if (hit(".popup")) st.menu = null;            // the other menu items do nothing in a sketch
    else if ((el = hit("[data-menu]"))) st.menu = st.menu === el.dataset.menu ? null : el.dataset.menu;
    else if (st.menu) st.menu = null;                   // a click elsewhere closes the menu
    else if ((el = hit("[data-vendor]"))) flip(st.vopen, el.dataset.vendor);
    else if ((el = hit("[data-acct]"))) {
      const id = el.dataset.acct;
      if (kind === "one") st.open = new Set(st.open.has(id) ? [] : [id]); else flip(st.open, id);
    }
    draw();
  });
  draw();
  return menu;
}

// ---------------------------------------------------------------- sketches
// 14-inch MacBook Pro at default scaling: 1512 × 982, about 944 pt visible below the menu bar.
// The app lets the menu grow to 80% of the visible height before the active tab scrolls.
const BUDGET = 755;
const SKETCHES = [
  { key: "open", file: "01-always-open.html", title: "01 · Always open", tag: "Today's menu with an account line above each group.",
    clicks: "2", staged: { label: "Switching (γ Claude)", opt: { menu: "claude:c" } },
    idea: "Nothing folds. Each account is one line, α Personal, and its vendors sit under it exactly as today, without the (α) after every name.",
    start: "Everything is open, always.", folded: "Nothing folds.",
    weak: "It is taller than today's menu by one line per account, and today's menu already scrolls." },
  { key: "folds", file: "02-in-use-open.html", title: "02 · In use open", tag: "Accounts fold; the ones you are using start open.",
    clicks: "2, or 3 from a folded account", staged: { label: "Everything open", opt: { all: true } },
    idea: "Each account folds on its own. Open, it is 01. Folded, it is one line; an account with five or more vendors needs two.",
    start: "The accounts that are set for new sessions are open; spare accounts are folded.",
    folded: "Its vendors by name, with today's marks and colours: Claude, × Qwen.",
    weak: "An account in use for one vendor opens all of its vendors: α is open for GLM and Kimi and shows five blocks, so the menu scrolls even at 4 accounts. A folded account with five or more vendors wraps to a second line." },
  { key: "one", file: "03-one-open.html", title: "03 · One open", tag: "One account open at a time.",
    clicks: "2, or 3 from a folded account", staged: { label: "The largest account open (α)", opt: { open: ["a"] } },
    idea: "Like 02, but opening an account closes the one that was open, so the menu never holds more than one account's rows.",
    start: "One account: the one that holds the lowest in-use quota.",
    folded: "Its vendors by name, with today's marks and colours: → GLM, → Kimi.",
    weak: "Numbers for the other accounts are one click away, and the list moves when the open account changes. A folded account with five or more vendors wraps to a second line." },
  { key: "lines", file: "04-vendor-lines.html", title: "04 · One line per vendor", tag: "Nothing folds; each vendor is one line until clicked.",
    clicks: "2", staged: { label: "A vendor opened (β Claude)", opt: { vopen: ["claude:b"] } },
    idea: "Accounts stay open. A vendor is one line with its tightest window: label, percent and reset. Clicking the numbers unfolds today's full rows for that vendor.",
    start: "Every account and every vendor, one line each.", folded: "Accounts do not fold; a folded vendor shows its tightest window.",
    weak: "At 8 accounts it is right at the height limit; a ninth account makes it scroll. Only the tightest window is on screen, the one-time reset counter moves behind a click, and a line has two click targets: the name opens the menu, the numbers unfold." },
  { key: "closed", file: "05-all-folded.html", title: "05 · All folded", tag: "Every account starts folded and says its numbers in a line.",
    clicks: "3", staged: { label: "One account opened (β)", opt: { open: ["b"] } },
    idea: "The menu opens as a list of accounts. Under each name, one line lists its vendors with the tightest window as a number. Open any account for today's rows.",
    start: "Nothing is open.", folded: "Every vendor with a number: ↓ Claude 9%, → Codex 41%.",
    weak: "No window labels or reset times until an account is opened, and every switch costs one more click. An account with five vendors takes two lines of numbers." },
];
const TODAY = { key: "today", title: "Today's menu", tag: "As shipped: one block per connection, working ones first." };

// ---------------------------------------------------------------- pages
const params = new URLSearchParams(location.search);
const theme = params.get("theme") || (matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");
const count = params.get("n") === "8" ? 8 : 4;
document.documentElement.dataset.theme = theme;
const q = (n = count, t = theme) => `?theme=${t}&n=${n}`;
const h = html => { const t = document.createElement("template"); t.innerHTML = html.trim(); return t.content.firstElementChild; };

function topBar(activeFile, withCount) {
  const links = [{ file: "index.html", title: "Overview" }, ...SKETCHES]
    .map(s => `<a href="${s.file}${q()}"${s.file === activeFile ? ' aria-current="page"' : ""}>${s.title}</a>`).join("");
  const seg = withCount ? `<span class="seg">${[4, 8].map(n => `<a href="${activeFile}${q(n)}"${n === count ? ' aria-current="true"' : ""}>${n} accounts</a>`).join("")}</span>` : "";
  const bar = h(`<div class="bar"><h1>AI Fleet · Providers menu · round 3</h1><nav>${links}</nav><span class="grow"></span>${seg}
    <span class="rounds"><a href="../index.html">Round 1</a><a href="../round-2/index.html">Round 2</a></span><button type="button">Light / dark</button></div>`);
  bar.querySelector("button").onclick = () => { location.search = q(count, theme === "dark" ? "light" : "dark"); };
  return bar;
}
function frame(parent, title, sub, kind, opt) {
  const f = h(`<section class="frame"><header>${title}<span>${sub || ""}</span><em></em></header><div class="slot"></div><footer></footer></section>`);
  parent.append(f); // attached first: the menu behind a name is positioned from measured layout
  f.menu = mount(f.querySelector(".slot"), kind, opt);
  f.height = Math.round(f.menu.getBoundingClientRect().height);
  const em = f.querySelector("em");
  em.textContent = f.height + " pt";
  if (f.height > BUDGET) { em.className = "over"; em.textContent += " · scrolls"; }
  else if (f.height > BUDGET - 10) { em.className = "over"; em.textContent += " · at the limit"; }
  return f;
}
function measure(kind, n, opt = {}) {
  const probe = h(`<div style="position:absolute;left:-9999px;top:0"></div>`);
  document.body.append(probe);
  const ht = Math.round(mount(probe, kind, { n, ...opt }).getBoundingClientRect().height);
  probe.remove();
  return ht;
}
const over = v => (v > BUDGET - 10 ? " over" : ""); // within 10 pt of the limit counts as over: mock heights move a few points with scale
const budgetNote = `Heights are measured in this browser mock. They move by a few points with the display scale, so read them as approximate. Red means the tab would scroll, or is within 10 pt of scrolling, on a 14-inch MacBook Pro at default scaling, where the app lets the menu grow to ${BUDGET} pt.`;

function sketchPage(key) {
  const s = SKETCHES.find(x => x.key === key);
  document.title = "AI Fleet · " + s.title;
  document.body.append(topBar(s.file, false));
  const board = h(`<main class="board"><div class="stage"></div></main>`);
  document.body.append(board);
  const stage = board.firstElementChild;
  frame(stage, "<b>Today's menu</b>", "4 accounts", "today", { n: 4 });
  const f4 = frame(stage, "<b>4 accounts</b>", "live", key, { n: 4 });
  const f8 = frame(stage, "<b>8 accounts</b>", "live", key, { n: 8 });
  frame(stage, `<b>${s.staged.label}</b>`, "", key, { n: 4, ...s.staged.opt });
  const all8 = measure(key, 8, { all: true }), t4 = measure("today", 4), t8 = measure("today", 8);
  stage.append(h(`<aside class="notes">
    <h2>${s.title}</h2><p class="tag">${s.tag}</p>
    <div class="facts">
      <div class="fact"><b class="${over(f4.height)}">${f4.height} pt</b><span>4 accounts · today ${t4}</span></div>
      <div class="fact"><b class="${over(f8.height)}">${f8.height} pt</b><span>8 accounts · today ${t8}</span></div>
      <div class="fact"><b class="${over(all8)}">${all8} pt</b><span>8 accounts, ${key === "one" ? "largest account open" : "everything open"}</span></div>
    </div>
    <h3>Idea</h3><p>${s.idea}</p>
    <h3>Open at the start</h3><p>${s.start}</p>
    <h3>A folded account says</h3><p>${s.folded}</p>
    <h3>Switching</h3><p>As today: click a vendor name, then Switch to… in its menu. Clicks: ${s.clicks}.</p>
    <h3>Weak spot</h3><p>${s.weak}</p>
    <h3>Notes</h3><p class="fine">${budgetNote} Same invented data as round 2. A login that is set for new sessions but has expired (Kimi on ζ, 8-account view) is amber and says so; today's menu shows it as any other dead row.</p>
  </aside>`));
}

function indexPage() {
  document.title = "AI Fleet · Providers menu sketches · round 3";
  document.body.append(topBar("index.html", true));
  const board = h(`<main class="board">
    <p class="lede"><b>Today's menu, nested under accounts.</b> Same rows, type and spacing as shipped. The only change is that an account sits on top and its vendors are inside it,
      so the (α) after each vendor name is gone. The five differ in how the nesting behaves. All are live: fold accounts, click a vendor name and switch from its menu.</p>
    <div class="gallery"></div>
    <h2 class="sec">Side by side</h2>
    <table class="cmp"><thead><tr><th>Layout</th><th>4 accounts</th><th>8 accounts</th><th>8, everything open</th><th>Open at the start</th><th>A folded account says</th><th>Clicks to switch</th><th>Weak spot</th></tr></thead><tbody></tbody></table>
    <p class="lede" style="margin-top:14px">${budgetNote} For 03, “everything open” is its largest account open.</p>
  </main>`);
  document.body.append(board);
  const gallery = board.querySelector(".gallery"), body = board.querySelector("tbody");
  const cell = v => `<td class="n${over(v)}">${v} pt</td>`;
  [TODAY, ...SKETCHES].forEach(s => {
    const f = frame(gallery, s.file ? `<a href="${s.file}${q()}">${s.title}</a>` : `<b>${s.title}</b>`, "", s.key, { n: count });
    f.querySelector("footer").textContent = s.tag;
    const isToday = s.key === "today";
    body.append(h(`<table><tr><td>${s.file ? `<a href="${s.file}${q()}">${s.title}</a>` : s.title}</td>${cell(measure(s.key, 4))}${cell(measure(s.key, 8))}
      ${isToday ? '<td class="n">—</td>' : cell(measure(s.key, 8, { all: true }))}
      <td>${isToday ? "Everything; there is nothing to open." : s.start}</td><td>${isToday ? "—" : s.folded}</td><td>${isToday ? "2" : s.clicks}</td>
      <td>${isToday ? "The account is a suffix on every row, so finding one means reading down the whole list." : s.weak}</td></tr></table>`).querySelector("tr"));
  });
}

const page = document.body.dataset.page;
if (page === "index") indexPage(); else if (page) sketchPage(page);
})();
