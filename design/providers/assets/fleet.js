/* AI Fleet menu sketches: one fixture, one menu chrome, six Providers layouts.
   Every page in this folder is a stub that loads this file; edit data or layouts here. */
(() => {
"use strict";

// ---------------------------------------------------------------- fixture
// Shape follows a real setup (Claude ×3, Codex ×2, Antigravity ×2, Kimi ×1) plus the
// awkward cases a layout must survive. All names and emails are invented.
// "Now" is Wed 23 Dec 2026, 14:32.
const ACCOUNTS = [
  { id: "a", badge: "α", name: "Personal", email: "alex@example.com" },
  { id: "b", badge: "β", name: "Work", email: "alex@work.example" },
  { id: "c", badge: "γ", name: "Studio", email: "studio@example.org" },
  { id: "d", badge: "δ", name: "Lab", email: "lab@example.net" },
];
const PROVIDERS = [ // menu order: by tool name
  { id: "antigravity", name: "Antigravity", canSwitch: true },
  { id: "claude", name: "Claude", canSwitch: true },
  { id: "codex", name: "Codex", canSwitch: true, update: "0.181 → 0.183" },
  { id: "glm", name: "GLM", canSwitch: false },
  { id: "grok", name: "Grok", canSwitch: false },
  { id: "kimi", name: "Kimi", canSwitch: true },
  { id: "qwen", name: "Qwen", canSwitch: false },
];
const w = (l, q, p, at, left) => ({ l, q, p, at, left });
const CONNS = [
  { p: "antigravity", a: "a", dead: "?", detail: "Quota credentials expired", fix: "Sign in again" },
  { p: "antigravity", a: "d", plan: "AI Pro", credits: null, wins: [
    w("5h", null, 70, "17:40", "3h 8m"), w("7d", null, 90, "28 Dec 02:00", "4d 11h"),
    w("5h", "Claude", 35, "17:40", "3h 8m"), w("7d", "Claude", 60, "28 Dec 02:00", "4d 11h")] },
  { p: "claude", a: "a", plan: "Max 5x", credits: 1, wins: [
    w("5h", null, 64, "16:10", "1h 38m"), w("7d", null, 81, "27 Dec 09:00", "3d 18h"),
    w("7d", "Fable", 72, "27 Dec 09:00", "3d 18h")] },
  { p: "claude", a: "b", plan: "Max 20x", credits: 2, urgent: true, wins: [
    w("5h", null, 22, "15:40", "1h 8m"), w("7d", null, 38, "25 Dec 21:00", "2d 6h"),
    w("7d", "Fable", 9, "25 Dec 21:00", "2d 6h")] },
  { p: "claude", a: "c", plan: "Pro", credits: 0, wins: [
    w("5h", null, 100, null, null), w("7d", null, 96, "29 Dec 11:20", "5d 20h"),
    w("7d", "Fable", 100, "29 Dec 11:20", "5d 20h")] },
  { p: "codex", a: "a", plan: "Plus", credits: 1, wins: [
    w("5h", null, 88, "17:02", "2h 30m"), w("7d", null, 18, "26 Dec 08:15", "2d 17h")] },
  { p: "codex", a: "b", plan: "Pro", credits: null, wins: [
    w("5h", null, 41, "16:25", "1h 53m"), w("7d", null, 67, "28 Dec 13:00", "4d 22h")] },
  { p: "glm", a: "a", plan: "Coding Plan", credits: 2, wins: [
    w("5h", null, 100, null, null), w("7d", null, 47, "27 Dec 16:00", "4d 1h")] },
  { p: "grok", a: null, dead: "?", detail: "CLI not installed", fix: "Set up", setup: true },
  { p: "kimi", a: "a", plan: "Allegretto", credits: null, wins: [
    w("5h", null, 93, "18:05", "3h 33m"), w("7d", null, 78, "30 Dec 00:00", "6d 9h"),
    w("1m", null, 85, "14 Jan 00:00", "21d 9h")] },
  { p: "qwen", a: "c", dead: "×", detail: "Sign in required", fix: "Sign in" },
];
CONNS.forEach(c => { c.id = c.p + ":" + (c.a || "-"); });
const CURRENT0 = { antigravity: "d", claude: "b", codex: "b", glm: "a", kimi: "a" };

const acct = id => ACCOUNTS.find(a => a.id === id);
const prov = id => PROVIDERS.find(p => p.id === id);
const conn = id => CONNS.find(c => c.id === id);
const alive = c => !c.dead;
const tightWin = c => c.wins.reduce((m, x) => (x.p < m.p ? x : m));
const tight = c => tightWin(c).p;
const lvl = p => (p <= 10 ? "crit" : p <= 25 ? "low" : "");
const clvl = c => (alive(c) ? lvl(tight(c)) : "muted");
const isCur = (c, st) => alive(c) && st.current[c.p] === c.a;
const lowestId = st => {
  const cur = CONNS.filter(c => isCur(c, st) && tight(c) > 0);
  return cur.length ? cur.reduce((m, c) => (tight(c) < tight(m) ? c : m)).id : null;
};
const mark = (c, st) => (c.dead ? c.dead : !isCur(c, st) ? "" : c.id === lowestId(st) ? "↓" : "→");
const badge = c => (c.a ? acct(c.a).badge : "Unassigned");
const full = c => `${prov(c.p).name} (${badge(c)})`;
const canSwitchTo = (c, st) => alive(c) && prov(c.p).canSwitch && !isCur(c, st);
const wlabel = x => x.l + (x.q ? ` (${x.q})` : "");
const wshort = x => x.l + (x.q ? "·" + x.q : "");
const reset = x => (x.at ? "↻ " + x.at : "—");

// ---------------------------------------------------------------- pieces
const ICON = {
  refresh: '<svg width="13" height="13" viewBox="0 0 13 13" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M11 6.5a4.5 4.5 0 1 1-1.6-3.45"/><path d="M9.6 1.2v2.1H7.5"/></svg>',
  more: '<svg width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.2"><circle cx="7" cy="7" r="5.6"/><g fill="currentColor" stroke="none"><circle cx="4.4" cy="7" r=".85"/><circle cx="7" cy="7" r=".85"/><circle cx="9.6" cy="7" r=".85"/></g></svg>',
  warn: '<svg width="13" height="13" viewBox="0 0 13 13" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><circle cx="6.5" cy="6.5" r="5.3"/><path d="M6.5 3.6v3.3"/><circle cx="6.5" cy="9.1" r=".5" fill="currentColor"/></svg>',
  sand: '<svg width="8" height="10" viewBox="0 0 8 10" fill="none" stroke="currentColor" stroke-width="1.1" stroke-linejoin="round" stroke-linecap="round"><path d="M1 .8h6M1 9.2h6M1.6.8c0 2.6 2.4 3 2.4 4.2S1.6 6.6 1.6 9.2M6.4.8c0 2.6-2.4 3-2.4 4.2s2.4 1.6 2.4 4.2"/></svg>',
};
const up = c => (prov(c.p).update ? '<span class="up" title="CLI update available">↑</span>' : "");
const sand = c => (alive(c)
  ? `<span class="sand${c.urgent ? " urgent" : ""}" title="One-time resets">${ICON.sand}${c.credits == null ? "—" : c.credits}</span>` : "");
const bar = (p, cls = "") => `<span class="bar-t ${cls}"><b class="${lvl(p)}" style="width:${Math.max(p, 3)}%"></b></span>`;
const winLines = c => c.wins.map(x => {
  const k = lvl(x.p);
  return `<div class="wl"><span class="l ${k}">${x.l}${x.q ? `<small> (${x.q})</small>` : ""}</span>` +
    `<span class="v ${k}">${x.p}%</span><span class="r">${reset(x)}</span></div>`;
}).join("");
const tipText = c => `${full(c)} · ${acct(c.a).name}\n` +
  c.wins.map(x => wlabel(x).padEnd(11) + (x.p + "%").padStart(4) + "  " + reset(x)).join("\n");

// ---------------------------------------------------------------- 00 current
function current(st, opt) {
  const rows = [...CONNS.filter(alive), ...CONNS.filter(c => !alive(c))]; // working first, as shipped
  const html = rows.map(c => {
    const k = clvl(c);
    return `<div class="${alive(c) ? "" : "is-dead"}">
      <div class="hd"><span class="mark ${k}">${mark(c, st)}</span>
        <span class="nm ${k}"${c.id === opt.menu ? " data-anchor" : ""}>${prov(c.p).name} <span class="badge">(${badge(c)})</span>${up(c)}</span>${sand(c)}</div>
      <div class="wins">${alive(c) ? winLines(c) : `<div class="dead">${c.detail}</div>`}</div></div>`;
  }).join("");
  let overlay = null;
  if (opt.menu) {
    const c = conn(opt.menu), a = acct(c.a);
    overlay = { cls: "popup", html: `<div class="dis">${a.email}</div><div class="dis">(${c.plan})</div><hr>
      <div>Sign out</div><div class="sel">Switch to ${full(c)}</div><div>Launch in Terminal</div><div>Remove…</div>` };
  }
  return { html: `<div class="cur">${html}</div>`, overlay };
}

// ---------------------------------------------------------------- 01 provider shelves
function shelf(st, opt) {
  const html = PROVIDERS.map(p => {
    const cs = CONNS.filter(c => c.p === p.id);
    const live = cs.filter(alive);
    if (!live.length) {
      return cs.map(c => `<div class="solo"><span class="mark">${c.dead}</span><b>${p.name}</b>` +
        `<span class="badge">(${badge(c)})</span><span class="dead">${c.detail}</span></div>`).join("");
    }
    const cols = live[0].wins, n = cols.length, cw = n >= 4 ? 50 : 56;
    const head = `<div class="gh"><span class="nm">${p.name}${up(cs[0])}</span>` +
      cols.map(x => `<span class="col">${x.q ? (n >= 4 ? `<small class="top">${x.q}</small>${x.l}` : `${x.l}<small>·${x.q}</small>`) : x.l}</span>`).join("") +
      `<span class="col sand">${ICON.sand}</span></div><span class="rule"></span>`;
    const rows = cs.map(c => {
      const a = acct(c.a), on = isCur(c, st), sw = canSwitchTo(c, st), hov = st.hov === c.id;
      const who = `<span class="who"${hov ? " data-anchor" : ""}><span class="chip-b">${a.badge}</span><span>${a.name}</span></span>`;
      if (!alive(c)) {
        return `<div class="r is-dead"><span class="mark muted">${c.dead}</span>${who}` +
          `<span class="msg" style="grid-column: span ${n + 1}">${c.detail}</span></div>`;
      }
      return `<div class="r${on ? " on" : ""}${hov ? " hov" : ""}${sw ? " sw" : ""}">` +
        `<span class="mark ${clvl(c)}"${sw ? ` data-switch="${c.id}" title="Switch to ${full(c)}"` : ""}>${mark(c, st) || (sw ? '<span class="ghost">→</span>' : "")}</span>${who}` +
        c.wins.map(x => `<span class="c ${lvl(x.p)}">${x.p}%<small>${x.left || "—"}</small></span>`).join("") +
        `<span class="c cr">${c.credits == null ? "—" : c.credits}<small>&nbsp;</small></span></div>`;
    }).join("");
    return `<div class="g" style="grid-template-columns:14px minmax(0,1fr) repeat(${n},${cw}px) 24px">${head}${rows}</div>`;
  }).join("");
  const h = st.hov && conn(st.hov);
  return { html: `<div class="shelf">${html}</div>`,
    overlay: h ? { cls: "tip", html: `Switch to ${full(h)}` } : null };
}

// ---------------------------------------------------------------- 02 account cards
function cards(st) {
  const html = ACCOUNTS.map(a => {
    const rows = CONNS.filter(c => c.a === a.id).map(c => {
      const p = prov(c.p);
      if (!alive(c)) {
        return `<div class="row is-dead"><span class="mark">${c.dead}</span><span class="nm">${p.name}</span>` +
          `<span class="dead">${c.detail}</span><span class="pill">${c.fix}</span></div>`;
      }
      const t = tightWin(c), k = lvl(t.p), sw = canSwitchTo(c, st), open = st.open === c.id;
      const showSw = sw && st.hov === c.id;
      return `<div class="row${st.hov === c.id ? " hov" : ""}" data-toggle="${c.id}">
        <span class="mark ${k}">${mark(c, st)}</span><span class="nm ${k}">${p.name}${up(c)}</span>
        <span class="stk">${c.wins.map(x => bar(x.p)).join("")}</span>
        <span class="wl1">${wshort(t)}</span><span class="pc ${k}">${t.p}%</span>
        <span class="rs">${sw ? `<span class="pill sw" data-switch="${c.id}"${showSw ? "" : " hidden"}>Switch</span>` : ""}` +
        `<span class="t"${showSw ? " hidden" : ""}>${t.left || "—"}</span></span></div>` +
        (open ? `<div class="xp"><div class="wins">${winLines(c)}</div></div>` : "");
    }).join("");
    return `<div class="card"><div class="ch"><span class="chip-b">${a.badge}</span><b>${a.name}</b><span>${a.email}</span></div>${rows}</div>`;
  }).join("");
  const rest = CONNS.filter(c => c.setup).map(c =>
    `<div class="rest"><span class="mark">${c.dead}</span>${prov(c.p).name} · ${c.detail}<span class="pill" style="margin-left:auto">${c.fix}…</span></div>`).join("");
  return { html: `<div class="cards">${html}${rest}</div>` };
}

// ---------------------------------------------------------------- 03 matrix
function matrix(st) {
  const sel = conn(st.sel) || conn(lowestId(st));
  let grid = `<span></span>` + ACCOUNTS.map(a => `<span class="hd"><b>${a.badge}</b><small>${a.name}</small></span>`).join("");
  PROVIDERS.forEach(p => {
    const cs = CONNS.filter(c => c.p === p.id);
    const setup = cs.find(c => c.setup);
    grid += `<span class="pn${cs.some(alive) ? "" : " muted"}">${p.name}${up({ p: p.id })}</span>`;
    if (setup) {
      grid += `<span class="cell bad${sel === setup ? " sel" : ""}" style="grid-column: span ${ACCOUNTS.length}" data-select="${setup.id}">` +
        `<span class="p">${setup.detail}</span></span>`;
      return;
    }
    ACCOUNTS.forEach(a => {
      const c = cs.find(x => x.a === a.id);
      if (!c) { grid += `<span class="cell none" title="Connect ${p.name} to ${a.badge}"></span>`; return; }
      const cls = (isCur(c, st) ? " on" : "") + (sel === c ? " sel" : "");
      grid += alive(c)
        ? `<span class="cell${cls}" data-select="${c.id}"><span class="p ${lvl(tight(c))}">${tight(c)}%</span>${bar(tight(c))}</span>`
        : `<span class="cell bad${cls}" data-select="${c.id}"><span class="p">${c.dead}</span></span>`;
    });
  });
  const k = clvl(sel), a = sel.a && acct(sel.a);
  const act = !alive(sel) ? `<span class="pill go">${sel.fix}${sel.setup ? "…" : ""}</span>`
    : canSwitchTo(sel, st) ? `<span class="pill go" data-switch="${sel.id}">Switch</span>`
    : `<span>${prov(sel.p).canSwitch ? "In use for new sessions" : "Only account · API key"}</span>`;
  const detail = `<div class="mx-d">
    <div class="t"><span class="mark ${k}">${mark(sel, st) || "·"}</span><b class="${k}">${prov(sel.p).name}</b><span class="badge ${k}">(${badge(sel)})</span>${up(sel)}${sand(sel)}</div>
    ${a ? `<div class="id">${a.name} · ${a.email}${sel.plan ? " · " + sel.plan : ""}</div>` : ""}
    <div class="wins">${alive(sel) ? winLines(sel) : `<div class="dead">${sel.detail}</div>`}</div>
    <div class="act">${act}${alive(sel) ? '<span class="pill">Launch in Terminal</span>' : ""}<span class="pill">⋯</span></div></div>`;
  return { html: `<div class="mx" style="grid-template-columns:84px repeat(${ACCOUNTS.length},1fr)">${grid}</div>${detail}` };
}

// ---------------------------------------------------------------- 04 in use + spares
function use(st) {
  const blocks = [], attention = [];
  PROVIDERS.forEach(p => {
    const cs = CONNS.filter(c => c.p === p.id);
    const cur = cs.find(c => isCur(c, st));
    if (!cur) { attention.push(...cs); return; }
    const k = clvl(cur);
    const spares = cs.filter(c => c !== cur).map(c => alive(c)
      ? `<span class="sc ${lvl(tight(c))}${st.hov === c.id ? " hov" : ""}" data-switch="${c.id}"${st.hov === c.id ? " data-anchor" : ""}><b>${badge(c)}</b>${tight(c)}%</span>`
      : `<span class="sc bad" title="${c.detail}"><b>${badge(c)}</b>${c.dead}</span>`).join("");
    blocks.push(`<div><div class="hd"><span class="mark ${k}">${mark(cur, st)}</span>
      <span class="nm ${k}">${p.name} <span class="badge">(${badge(cur)})</span>${up(cur)}</span>${sand(cur)}</div>
      <div class="wins">${winLines(cur)}</div>
      ${spares ? `<div class="sp"><span class="lbl">switch to</span>${spares}</div>` : ""}</div>`);
  });
  const att = attention.length ? `<div class="att"><div class="sec-l">Needs attention</div>` + attention.map(c =>
    `<div class="ln"><span class="mark">${c.dead}</span><span>${prov(c.p).name} <span class="badge">(${badge(c)})</span></span>` +
    `<span class="dead">${c.detail}</span><span class="pill">${c.fix}</span></div>`).join("") + `</div>` : "";
  const h = st.hov && conn(st.hov);
  return { html: `<div class="use">${blocks.join("")}${att}</div>`,
    overlay: h ? { cls: "tip", html: tipText(h) + `\n<span class="muted">Click to switch</span>` } : null };
}

// ---------------------------------------------------------------- 05 ledger
function ledger(st) {
  const inUse = CONNS.filter(c => isCur(c, st)).sort((x, y) => tight(x) - tight(y));
  const standby = CONNS.filter(c => alive(c) && !isCur(c, st)).sort((x, y) => tight(y) - tight(x));
  const dead = CONNS.filter(c => !alive(c));
  const row = c => {
    const p = prov(c.p), b = c.a ? `<span class="chip-b">${acct(c.a).badge}</span>` : "<span></span>";
    if (!alive(c)) {
      return `<div class="row is-dead"><span class="mark">${c.dead}</span><span class="nm">${p.name}</span>${b}<span class="dead">${c.detail}</span></div>`;
    }
    const t = tightWin(c), k = lvl(t.p), open = st.open === c.id, a = acct(c.a);
    const act = (canSwitchTo(c, st) ? `<span class="pill go" data-switch="${c.id}">Switch</span>` : "") +
      `<span class="pill">Launch in Terminal</span><span class="pill">Sign out</span><span class="pill">⋯</span>`;
    return `<div class="row${open ? " open" : ""}" data-toggle="${c.id}">
      <span class="mark ${k}">${mark(c, st)}</span><span class="nm ${k}">${p.name}${up(c)}</span>${b}
      <span class="seg">${c.wins.map(x => bar(x.p)).join("")}</span>
      <span class="tp ${k}"><small>${wshort(t)}</small>${t.p}%</span><span class="rs">${t.left || "—"}</span></div>` +
      (open ? `<div class="xp"><div class="id"><span>${a.name} · ${a.email} · ${c.plan}</span>${sand(c)}</div>
        <div class="wins">${winLines(c)}</div><div class="act">${act}</div></div>` : "");
  };
  return { html: `<div class="led">
    <div class="sec-l">In use <em>lowest first</em></div>${inUse.map(row).join("")}
    <div class="sec-l">Standby <em>fullest first</em></div>${standby.map(row).join("")}
    <div class="sec-l">Unavailable</div>${dead.map(row).join("")}</div>` };
}

const LAYOUTS = { current, shelf, cards, matrix, use, ledger };

// ---------------------------------------------------------------- menu chrome
function chrome(inner, st) {
  const saved = CONNS.filter(c => c.a), measured = saved.filter(alive);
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

function mount(host, kind, opt = {}) {
  const st = { current: { ...CURRENT0 }, open: opt.open || null, sel: opt.sel || null, hov: opt.hov || null, toast: null };
  const menu = document.createElement("div");
  menu.className = "menu";
  host.append(menu);
  let live = opt, timer, lastSel = { id: null, at: 0 };
  const draw = () => {
    const r = LAYOUTS[kind](st, live);
    menu.innerHTML = chrome(r.html, st);
    const anchor = menu.querySelector("[data-anchor]");
    if (r.overlay && anchor) {
      const o = document.createElement("div");
      o.className = r.overlay.cls;
      o.innerHTML = r.overlay.html;
      menu.append(o);
      const m = menu.getBoundingClientRect(), b = anchor.getBoundingClientRect();
      o.style.top = b.bottom - m.top + 4 + "px";
      o.style.left = Math.max(8, Math.min(b.left - m.left, m.width - o.offsetWidth - 8)) + "px";
    }
  };
  const doSwitch = id => {
    const c = conn(id);
    if (!c || !canSwitchTo(c, st)) return;
    st.current[c.p] = c.a;
    st.toast = "Switched to " + full(c);
    clearTimeout(timer);
    timer = setTimeout(() => { st.toast = null; draw(); }, 2200);
  };
  menu.addEventListener("click", e => {
    const hit = sel => e.target.closest(sel);
    let el;
    st.hov = null; live = {}; // a staged hover or popup ends at the first real interaction
    if ((el = hit("[data-switch]"))) doSwitch(el.dataset.switch);
    else if ((el = hit("[data-select]"))) {
      const id = el.dataset.select, again = id === lastSel.id && e.timeStamp - lastSel.at < 450;
      lastSel = { id, at: e.timeStamp };
      st.sel = id;
      if (again) doSwitch(id); // second click on the same cell: switch
    }
    else if ((el = hit("[data-toggle]"))) st.open = st.open === el.dataset.toggle ? null : el.dataset.toggle;
    draw();
  });
  // Account cards: the Switch pill replaces the reset time while the pointer is on a spare's row.
  menu.addEventListener("mouseover", e => {
    if (kind !== "cards") return;
    menu.querySelectorAll(".rs").forEach(rs => {
      const pill = rs.querySelector(".sw"), on = rs.closest(".row").contains(e.target);
      if (pill && !st.hov) { pill.hidden = !on; rs.querySelector(".t").hidden = on; }
    });
  });
  draw();
  return menu;
}

// ---------------------------------------------------------------- sketches
const SKETCHES = [
  { key: "current", file: "00-current.html", title: "Current layout", tag: "Baseline: one block per connection, working ones first.",
    clicks: "2", stateB: { label: "Click a name: native actions menu", opt: { menu: "claude:c" } },
    idea: ["Every connection is its own block: <code>Provider (badge)</code>, then one line per quota window with its reset time.",
      "Working connections come first, sorted by tool name, then badge; unavailable ones sink to the bottom."],
    changes: [],
    hidden: ["Email and plan, in the actions menu.", "Reset countdown and estimated tokens left, on hover."],
    risks: ["The provider name repeats for every account, so the eye has to re-find “Claude” three times.",
      "Comparing two accounts of one provider means reading across blocks 60 pt apart.",
      "The list is the tallest of all six and scrolls on a 13″ screen once a couple more accounts are added.",
      "Switching is always two clicks through a native menu, even when the better account is in plain sight."],
    jobs: [["●●●", "every window and reset is on screen"], ["●○○", "spares are far apart and look like the current row"], ["●○○", "name → menu → Switch"]] },
  { key: "shelf", file: "01-provider-shelves.html", title: "01 · Provider shelves", tag: "One block per provider; accounts are rows, quota windows are columns.",
    clicks: "1", stateB: { label: "Pointer on a spare account (γ)", opt: { hov: "claude:c" } },
    idea: ["The provider is named once. Its accounts stack beneath as rows of a small table, so the same window of every account sits in one column and can be compared top to bottom.",
      "The account used for new sessions keeps its <code>→</code> / <code>↓</code> mark and gets a quiet highlight.",
      "Each value carries the time left to its reset underneath; the one-time reset count is the last column."],
    changes: ["Rows read <code>β Work</code> under a provider header instead of <code>Claude (β)</code>.",
      "Unavailable accounts stay inside their provider in badge order; they no longer sink to the bottom of the menu.",
      "Still sorted by tool name, then badge. Still one leading mark per row."],
    hidden: ["The reset date and clock time: the cell shows time left, hover swaps it for <code>↻ 25 Dec 21:00</code> (the reverse of today).",
      "Email and plan stay in the actions menu."],
    switchHow: "Click the mark slot of a spare (a ghost → appears there when the pointer is on the row): 1 click. Clicking the name still opens the actions menu (not drawn here).",
    risks: ["Antigravity's four windows leave about 80 pt for the account name and already need a two-line column header; a fifth window would not fit at 354 pt.",
      "Rows are two lines tall. Dropping the time-left line saves about 13 pt per account but hides resets.",
      "The ghost arrow is a 14 pt target and is not discoverable without the legend."],
    jobs: [["●●●", "all windows, all accounts, aligned"], ["●●●", "same column, adjacent rows"], ["●●○", "one click, but hidden until hover"]] },
  { key: "cards", file: "02-account-cards.html", title: "02 · Account cards", tag: "One card per account, mirroring Settings → Accounts.",
    clicks: "1", stateB: { label: "Row expanded (β) · pointer on a spare (α)", opt: { open: "claude:b", hov: "claude:a" } },
    idea: ["The menu is organised the way accounts are created and ordered in Settings: a card per Greek badge with its name and email, and one line per connected provider.",
      "A line shows the tightest window as a number and every window as a stack of hairline bars, so a low secondary window is still visible.",
      "Providers that are not connected to anything collapse into one line at the bottom."],
    changes: ["Sort order flips to badge, then tool name. The accepted rule is tool name, then badge.",
      "The badge moves from every row to the card header; rows carry only the provider name.",
      "A row shows one window, not all of them."],
    hidden: ["Other windows' numbers and reset dates, and the one-time reset count: click the row to expand it in place.",
      "The actions menu moves to a right-click or the expanded row."],
    switchHow: "Hover a spare: the reset time turns into a Switch pill. 1 click.",
    risks: ["Answering “which Claude account is fullest?” means scanning three cards.",
      "Works best when the mental model is identities (personal / work). With one provider per account it degrades into a taller version of today.",
      "The Switch pill replaces the reset time on hover, so the two can't be read together."],
    jobs: [["●●○", "tightest window only; rest behind a click"], ["●○○", "one provider's accounts are spread over cards"], ["●●●", "hover and click"]] },
  { key: "matrix", file: "03-matrix.html", title: "03 · Matrix", tag: "Providers down, accounts across; one cell per connection.",
    clicks: "2", stateB: { label: "A spare cell selected (Claude γ)", opt: { sel: "claude:c" } },
    idea: ["A grid: providers are rows, accounts are columns. A cell shows the tightest remaining window with a meter; the outlined cell with the arrow is the account used for new sessions.",
      "The strip below shows the selected connection in today's full format with its actions. It opens on the lowest current account.",
      "Empty cells show where a provider could still be connected to an account."],
    changes: ["There are no connection rows, so <code>Provider (badge)</code> and the leading mark survive only in the detail strip.",
      "Only one connection's windows are visible at a time.",
      "Height no longer grows with the number of accounts, only with providers."],
    hidden: ["Every window, reset time and reset count except for the selected cell."],
    switchHow: "Click a cell, then Switch: 2 clicks. Double-clicking a cell switches directly.",
    risks: ["At 354 pt the grid holds about five account columns. The app allows ten badges, so a wider setup needs horizontal scrolling or hiding empty columns.",
      "With few connections per account the grid is mostly empty cells.",
      "A percentage without its window label can mislead (Antigravity's 35% is the Claude 5h window). The label is in the strip, not in the cell."],
    jobs: [["●●○", "tightest per cell; details for one"], ["●●●", "a row is a provider's whole bench"], ["●●○", "select, then Switch"]] },
  { key: "use", file: "04-in-use-and-spares.html", title: "04 · In use + spares", tag: "Today's row for the current account; other accounts become one-click chips.",
    clicks: "1", stateB: { label: "Pointer on a spare chip (γ)", opt: { hov: "claude:c" } },
    idea: ["Each provider shows only the account used for new sessions, in exactly today's format: name, badge, windows, reset times, reset count.",
      "Its other accounts shrink to chips on a “switch to” line: badge plus tightest remaining window, coloured by the same thresholds.",
      "Providers with nothing usable move under one “Needs attention” rule with the fix next to them."],
    changes: ["Spare accounts lose their own rows.",
      "Row format, naming, marks and tool-name order are unchanged: the smallest step from today.",
      "Unavailable providers are grouped under a labelled rule instead of trailing the list unlabeled."],
    hidden: ["A spare's individual windows and reset times (hover the chip).", "A spare's one-time reset count and its actions menu (right-click the chip)."],
    switchHow: "Click a chip: 1 click. The existing toast confirms it.",
    risks: ["A chip shows one number. A spare with 64% on 5h but 5% weekly shows 5%, which is right, but the reason is behind hover.",
      "One-click switching is easy to trigger by accident. Switch only changes the default for new launches, so it is cheap to undo.",
      "Sign in / Sign out for a spare needs a second path (right-click or Settings).",
      "Not drawn: the account selected for new sessions is itself signed out or expired while a healthy spare exists. That is the moment the menu is opened to switch, so the dead current account should keep its block, with the spare chips directly under it, instead of the whole provider dropping to “Needs attention”."],
    jobs: [["●●●", "unchanged, and nothing else competes with it"], ["●●○", "next to the row, but one number each"], ["●●●", "one click on the chip"]] },
  { key: "ledger", file: "05-ledger.html", title: "05 · Ledger", tag: "One line per connection, ordered by role and urgency; rows expand in place.",
    clicks: "2", stateB: { label: "A standby row expanded (Claude γ)", opt: { open: "claude:c" } },
    idea: ["Every connection is a single line: mark, provider, badge, one meter segment per window, the tightest window and the time to its reset.",
      "Three labelled groups: In use (lowest first, so the account about to run out is always on top), Standby (fullest first, so the best spare is on top), Unavailable.",
      "Clicking a row opens it in place: identity, all windows as today, and the actions as buttons instead of a native menu."],
    changes: ["Order is role, then urgency. The accepted rule is tool name, then badge, stable when quota changes; here rows move as quota moves.",
      "The badge becomes a chip after the name instead of <code>(β)</code>.",
      "Actions are inline buttons, not the native pop-up menu."],
    hidden: ["Window numbers other than the tightest, reset dates, reset count, email and plan: all in the expanded row."],
    switchHow: "Click a row, then Switch: 2 clicks.",
    risks: ["Rows reorder between refreshes, which costs muscle memory.",
      "A provider's accounts are split between In use and Standby.",
      "Three meter segments at 20 pt each show roughly, not precisely."],
    jobs: [["●●○", "on top and sorted, but one number each"], ["●●○", "top of Standby is the fullest, across all providers"], ["●●○", "expand, then Switch"]] },
];

// ---------------------------------------------------------------- pages
const theme = new URLSearchParams(location.search).get("theme") ||
  (matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");
document.documentElement.dataset.theme = theme;
const q = () => "?theme=" + document.documentElement.dataset.theme;
const h = (html) => { const t = document.createElement("template"); t.innerHTML = html.trim(); return t.content.firstElementChild; };

function topBar(activeFile) {
  const links = [{ file: "index.html", title: "Overview" }, ...SKETCHES]
    .map(s => `<a href="${s.file}${q()}"${s.file === activeFile ? ' aria-current="page"' : ""}>${s.title.replace("Current layout", "00 · Current")}</a>`).join("");
  const bar = h(`<div class="bar"><h1>AI Fleet · Providers menu</h1><nav>${links}</nav><span class="grow"></span><button type="button">Light / dark</button></div>`);
  bar.querySelector("button").onclick = () => {
    const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
    location.search = "?theme=" + next;
  };
  return bar;
}

function frame(parent, title, sub, kind, opt) {
  const f = h(`<section class="frame"><header>${title}<span>${sub || ""}</span></header><div class="slot"></div><footer></footer></section>`);
  parent.append(f); // attached first: overlays are positioned from measured layout
  const menu = mount(f.querySelector(".slot"), kind, opt);
  f.menu = menu;
  return f;
}
const heightOf = f => Math.round(f.menu.getBoundingClientRect().height);

function sketchPage(key) {
  const s = SKETCHES.find(x => x.key === key);
  document.title = "AI Fleet · " + s.title;
  document.body.append(topBar(s.file));
  const board = h(`<main class="board"><div class="stage"></div></main>`);
  document.body.append(board);
  const stage = board.firstElementChild;
  const a = frame(stage, "<b>Default</b>", key === "current" ? "as shipped" : "click it: the sketch is live", key, {});
  frame(stage, `<b>${s.stateB.label}</b>`, "", key, s.stateB.opt);
  // Baseline height, measured off-screen on the same fixture.
  const probe = h(`<div style="position:absolute;left:-9999px;top:0"></div>`);
  document.body.append(probe);
  const base = Math.round(mount(probe, "current").getBoundingClientRect().height);
  probe.remove();
  const ht = heightOf(a), diff = Math.round((ht / base - 1) * 100);
  const list = (items) => `<ul>${items.map(i => `<li>${i}</li>`).join("")}</ul>`;
  const jobNames = ["See what's current and how much is left", "Spot the best account to switch to", "Switch"];
  stage.append(h(`<aside class="notes">
    <h2>${s.title}</h2><p class="tag">${s.tag}</p>
    <div class="facts">
      <div class="fact"><b>${ht} pt</b><span>menu height on this fixture</span></div>
      <div class="fact"><b>${key === "current" ? "—" : (diff > 0 ? "+" : "") + diff + "%"}</b><span>against today's ${base} pt</span></div>
      <div class="fact"><b>${s.clicks}</b><span>${s.clicks === "1" ? "click" : "clicks"} to switch account</span></div>
    </div>
    <h3>Idea</h3>${list(s.idea)}
    ${s.changes.length ? `<h3>What changes against the accepted rules</h3>${list(s.changes)}` : ""}
    <h3>Behind a hover or a click</h3>${list(s.hidden)}
    ${s.switchHow ? `<h3>Switching</h3><p style="margin:0">${s.switchHow}</p>` : ""}
    <h3>${key === "current" ? "What hurts today" : "Risks and open questions"}</h3>${list(s.risks)}
    <h3>Three jobs</h3><div class="jobs">${s.jobs.map((j, i) => `<span>${jobNames[i]}</span><span class="score">${j[0]}</span><span class="why">${j[1]}</span>`).join("")}</div>
    <h3>Fixture</h3><p style="margin:0;color:var(--ink-2);font-size:13px">Four accounts, seven providers, eleven connections: three Claude accounts and two Codex,
      a low and a critical window, an expired login, a signed-out account, a provider with no account, a CLI update and one-time resets. Same data in every sketch.</p>
  </aside>`));
}

function indexPage() {
  document.title = "AI Fleet · Providers menu sketches";
  document.body.append(topBar("index.html"));
  const board = h(`<main class="board">
    <p class="lede"><b>Five ways to arrange providers and accounts in the Providers tab.</b> The menu itself stays as shipped: 354 pt wide,
      the same header, bookmark tabs, footer, colours and type. Only the content of the tab changes. All six menus render the same fixture;
      the five sketches are live: click a spare, a row or a cell. Heights are measured in this browser mock, so read them against each other, not as SwiftUI points.</p>
    <div class="gallery"></div>
    <h2 class="sec">Side by side</h2>
    <table class="cmp"><thead><tr><th>Layout</th><th>Height</th><th>vs. today</th><th>Clicks to switch</th><th>Grouped by</th><th>Costs</th></tr></thead><tbody></tbody></table>
    <h2 class="sec">Reading the result</h2>
    <p class="lede" style="margin-top:6px"><b>04</b> is the smallest step: nothing is relearned, spares stop competing with the current account, and switching drops to one click.
      <b>01</b> answers “which account should I use?” best, because every window of every account lines up, at the price of a new row format.
      <b>03</b> is the only one whose height stops growing with accounts, and the only one that breaks past about five of them.
      <b>02</b> and <b>05</b> each reverse an accepted sorting rule. 04's “Needs attention” group and 01's table can be combined.</p>
  </main>`);
  document.body.append(board);
  const gallery = board.querySelector(".gallery"), body = board.querySelector("tbody");
  const grouped = { current: "connection", shelf: "provider", cards: "account", matrix: "provider × account", use: "provider (current only)", ledger: "role, then urgency" };
  const cost = { current: "tallest; provider name repeated; spares far apart",
    shelf: "new row format; reset date behind hover", cards: "sort order flips; one provider spread over cards",
    matrix: "one connection's detail at a time; about five accounts wide", use: "spares show one number", ledger: "rows move as quota moves" };
  let base = 0;
  SKETCHES.forEach(s => {
    const f = frame(gallery, `<a href="${s.file}${q()}">${s.title}</a>`, "", s.key, {});
    f.querySelector("footer").textContent = s.tag;
    const ht = heightOf(f);
    if (s.key === "current") base = ht;
    const diff = Math.round((ht / base - 1) * 100);
    body.append(h(`<table><tr><td><a href="${s.file}${q()}">${s.title}</a></td><td class="n">${ht} pt</td>
      <td class="n">${s.key === "current" ? "—" : (diff > 0 ? "+" : "") + diff + "%"}</td><td class="n">${s.clicks}</td>
      <td>${grouped[s.key]}</td><td>${cost[s.key]}</td></tr></table>`).querySelector("tr"));
  });
}

const page = document.body.dataset.page;
if (page === "index") indexPage(); else if (page) sketchPage(page);
})();
