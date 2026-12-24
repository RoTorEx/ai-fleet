/* AI Fleet menu sketches, round 2: five layouts grouped by account.
   One fixture (sliced to 4 or 8 accounts), one menu chrome. Every page here is a stub that loads this file. */
(() => {
"use strict";

// ---------------------------------------------------------------- fixture
// The first four accounts and their eleven connections are exactly round 1's data.
// Accounts five to ten appear only in the 8- and 10-account views; ten is the app's badge limit.
// All names and emails are invented.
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
  { id: "i", badge: "ι", name: "Cobalt", email: "cobalt@example.dev" },
  { id: "j", badge: "κ", name: "Juniper", email: "juniper@example.org" },
];
const PROVIDERS = [ // vendor slots keep this order everywhere: by tool name
  { id: "antigravity", name: "Antigravity", short: "Agy", two: "Ag", canSwitch: true },
  { id: "claude", name: "Claude", short: "Claude", two: "Cl", canSwitch: true },
  { id: "codex", name: "Codex", short: "Codex", two: "Cx", canSwitch: true, update: "0.181 → 0.183" },
  { id: "glm", name: "GLM", short: "GLM", two: "GL", canSwitch: false },
  { id: "grok", name: "Grok", short: "Grok", two: "Gr", canSwitch: false },
  { id: "kimi", name: "Kimi", short: "Kimi", two: "Ki", canSwitch: true },
  { id: "qwen", name: "Qwen", short: "Qwen", two: "Qw", canSwitch: false },
];
const win = (l, q, p, at, left) => ({ l, q, p, at, left });
const ALL_CONNS = [
  { p: "antigravity", a: "a", dead: "?", detail: "Quota credentials expired", short: "expired", fix: "Sign in again" },
  { p: "antigravity", a: "d", plan: "AI Pro", credits: null, wins: [
    win("5h", null, 70, "17:40", "3h 8m"), win("7d", null, 90, "28 Dec 02:00", "4d 11h"),
    win("5h", "Claude", 35, "17:40", "3h 8m"), win("7d", "Claude", 60, "28 Dec 02:00", "4d 11h")] },
  { p: "antigravity", a: "g", plan: "AI Pro", credits: null, wins: [
    win("5h", null, 100, null, null), win("7d", null, 82, "29 Dec 20:00", "6d 5h"),
    win("5h", "Claude", 100, null, null), win("7d", "Claude", 95, "29 Dec 20:00", "6d 5h")] },
  { p: "antigravity", a: "j", plan: "AI Pro", credits: null, wins: [
    win("5h", null, 90, "18:20", "3h 48m"), win("7d", null, 71, "27 Dec 12:00", "3d 21h"),
    win("5h", "Claude", 58, "18:20", "3h 48m"), win("7d", "Claude", 64, "27 Dec 12:00", "3d 21h")] },
  { p: "claude", a: "a", plan: "Max 5x", credits: 1, wins: [
    win("5h", null, 64, "16:10", "1h 38m"), win("7d", null, 81, "27 Dec 09:00", "3d 18h"),
    win("7d", "Fable", 72, "27 Dec 09:00", "3d 18h")] },
  { p: "claude", a: "b", plan: "Max 20x", credits: 2, urgent: true, wins: [
    win("5h", null, 22, "15:40", "1h 8m"), win("7d", null, 38, "25 Dec 21:00", "2d 6h"),
    win("7d", "Fable", 9, "25 Dec 21:00", "2d 6h")] },
  { p: "claude", a: "c", plan: "Pro", credits: 0, wins: [
    win("5h", null, 100, null, null), win("7d", null, 96, "29 Dec 11:20", "5d 20h"),
    win("7d", "Fable", 100, "29 Dec 11:20", "5d 20h")] },
  { p: "claude", a: "e", plan: "Max 5x", credits: 0, wins: [
    win("5h", null, 55, "16:48", "2h 16m"), win("7d", null, 44, "26 Dec 18:00", "3d 3h"),
    win("7d", "Fable", 61, "26 Dec 18:00", "3d 3h")] },
  { p: "claude", a: "g", plan: "Pro", credits: 1, wins: [
    win("5h", null, 100, null, null), win("7d", null, 88, "30 Dec 14:00", "6d 23h"),
    win("7d", "Fable", 100, "30 Dec 14:00", "6d 23h")] },
  { p: "claude", a: "h", plan: "Max 20x", credits: 3, wins: [
    win("5h", null, 77, "17:30", "2h 58m"), win("7d", null, 59, "27 Dec 22:00", "4d 7h"),
    win("7d", "Fable", 83, "27 Dec 22:00", "4d 7h")] },
  { p: "claude", a: "i", plan: "Pro", credits: 0, wins: [
    win("5h", null, 31, "15:55", "1h 23m"), win("7d", null, 70, "28 Dec 19:00", "5d 4h"),
    win("7d", "Fable", 90, "28 Dec 19:00", "5d 4h")] },
  { p: "codex", a: "a", plan: "Plus", credits: 1, wins: [
    win("5h", null, 88, "17:02", "2h 30m"), win("7d", null, 18, "26 Dec 08:15", "2d 17h")] },
  { p: "codex", a: "b", plan: "Pro", credits: null, wins: [
    win("5h", null, 41, "16:25", "1h 53m"), win("7d", null, 67, "28 Dec 13:00", "4d 22h")] },
  { p: "codex", a: "e", plan: "Plus", credits: 1, wins: [
    win("5h", null, 100, null, null), win("7d", null, 92, "30 Dec 07:30", "6d 16h")] },
  { p: "codex", a: "f", plan: "Team", credits: null, wins: [
    win("5h", null, 12, "15:05", "33m"), win("7d", null, 73, "29 Dec 10:00", "5d 19h")] },
  { p: "codex", a: "j", plan: "Plus", credits: 0, wins: [
    win("5h", null, 66, "16:40", "2h 8m"), win("7d", null, 80, "29 Dec 15:00", "6d"),] },
  { p: "codex", a: "h", dead: "×", detail: "Sign in required", short: "sign in", fix: "Sign in" },
  { p: "glm", a: "a", plan: "Coding Plan", credits: 2, wins: [
    win("5h", null, 100, null, null), win("7d", null, 47, "27 Dec 16:00", "4d 1h")] },
  { p: "grok", a: null, dead: "?", detail: "CLI not installed", short: "not installed", fix: "Set up", setup: true },
  { p: "kimi", a: "a", plan: "Allegretto", credits: null, wins: [
    win("5h", null, 93, "18:05", "3h 33m"), win("7d", null, 78, "30 Dec 00:00", "6d 9h"),
    win("1m", null, 85, "14 Jan 00:00", "21d 9h")] },
  // 8-account view only: Kimi is set to ζ, whose login has expired, while α is healthy.
  { p: "kimi", a: "f", dead: "?", detail: "Quota credentials expired", short: "expired", fix: "Sign in again" },
  // A fresh account: every window full, so its cell reads 100%.
  { p: "kimi", a: "i", plan: "Allegretto", credits: null, wins: [
    win("5h", null, 100, null, null), win("7d", null, 100, null, null), win("1m", null, 100, null, null)] },
  { p: "qwen", a: "c", dead: "×", detail: "Sign in required", short: "sign in", fix: "Sign in" },
];
ALL_CONNS.forEach(c => { c.id = c.p + ":" + (c.a || "-"); });
const prov = id => PROVIDERS.find(p => p.id === id);

function world(n) {
  const accounts = ALL_ACCOUNTS.slice(0, n), ids = new Set(accounts.map(a => a.id));
  const conns = ALL_CONNS.filter(c => !c.a || ids.has(c.a));
  return {
    n, accounts, conns,
    current: { antigravity: "d", claude: "b", codex: "b", glm: "a", kimi: ids.has("f") ? "f" : "a" },
    slots: PROVIDERS.filter(p => conns.some(c => c.p === p.id && c.a)),
    acct: id => accounts.find(a => a.id === id),
    conn: id => conns.find(c => c.id === id),
    of: a => conns.filter(c => c.a === a),
    at: (a, p) => conns.find(c => c.a === a && c.p === p),
  };
}

const alive = c => !c.dead;
const tightWin = c => c.wins.reduce((m, x) => (x.p < m.p ? x : m));
const tight = c => tightWin(c).p;
const lvl = p => (p <= 10 ? "crit" : p <= 25 ? "low" : "");
const clvl = c => (alive(c) ? lvl(tight(c)) : "");
const isSel = (c, st) => !!c.a && st.current[c.p] === c.a;   // set for new sessions
const isUse = (c, st) => alive(c) && isSel(c, st);            // …and working
const selDead = (c, st) => !alive(c) && isSel(c, st);         // …but its login is dead
const canSwitchTo = (c, st) => alive(c) && prov(c.p).canSwitch && !isSel(c, st);
const lowestId = (w, st) => {
  const cur = w.conns.filter(c => isUse(c, st) && tight(c) > 0);
  return cur.length ? cur.reduce((m, c) => (tight(c) < tight(m) ? c : m)).id : null;
};
const mark = (w, c, st) => (c.dead ? c.dead : !isSel(c, st) ? "" : c.id === lowestId(w, st) ? "↓" : "→");
const stateCls = (c, st) => (isUse(c, st) ? "on" : selDead(c, st) ? "seldead" : alive(c) ? "" : "bad");
const full = (w, c) => `${prov(c.p).name} (${w.acct(c.a).badge})`;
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
const chip = a => `<span class="chip-b">${a.badge}</span>`;
const up = c => (prov(c.p).update ? '<span class="up" title="CLI update available">↑</span>' : "");
const sand = c => (alive(c)
  ? `<span class="sand${c.urgent ? " urgent" : ""}" title="One-time resets">${ICON.sand}${c.credits == null ? "—" : c.credits}</span>` : "");
const bar = p => `<span class="bar-t"><b class="${lvl(p)}" style="width:${Math.max(p, 4)}%"></b></span>`;
const winLines = c => c.wins.map(x => {
  const k = lvl(x.p);
  return `<div class="wl"><span class="l ${k}">${x.l}${x.q ? `<small> (${x.q})</small>` : ""}</span>` +
    `<span class="v ${k}">${x.p}%</span><span class="r">${reset(x)}</span></div>`;
}).join("");
const tipText = (w, c) => `${w.acct(c.a).badge} ${w.acct(c.a).name} · ${prov(c.p).name}\n` +
  c.wins.map(x => wlabel(x).padEnd(11) + (x.p + "%").padStart(4) + "  " + reset(x)).join("\n");
const deadText = (c, st) => (selDead(c, st) ? "Set for new sessions · " : "") + c.detail;

/** One vendor of one account in today's full format, with its switch control on the right. */
function vblock(w, c, st) {
  const k = clvl(c), cls = alive(c) ? "" : selDead(c, st) ? " is-seldead" : " is-dead";
  const action = isUse(c, st) ? '<span class="tag">in use</span>'
    : canSwitchTo(c, st) ? `<span class="pill" data-switch="${c.id}">Use</span>`
    : !alive(c) ? `<span class="pill">${c.fix}</span>` : "";
  return `<div class="vb${cls}"><div class="vh"><span class="mark ${k}">${mark(w, c, st)}</span>` +
    `<span class="nm ${k}">${prov(c.p).name}${up(c)}</span><span class="grow"></span>${sand(c)}${action}</div>` +
    `<div class="wins">${alive(c) ? winLines(c) : `<div class="dead">${deadText(c, st)}</div>`}</div></div>`;
}
const blocks = (w, a, st) => w.of(a.id).map(c => vblock(w, c, st)).join("");
/** Account-level switch. Not in the app today: Switch is per vendor. */
const useAll = (w, a, st) => (w.of(a.id).some(c => canSwitchTo(c, st))
  ? `<span class="pill useall" data-useall="${a.id}" title="New behaviour: switches every vendor this account can take over">Use ${a.badge} for all</span>` : "");
const setupLine = w => w.conns.filter(c => c.setup).map(c =>
  `<div class="setup"><span class="mark">${c.dead}</span>${prov(c.p).name} · ${c.detail}<span class="pill">${c.fix}…</span></div>`).join("");
/** Account signature: one vertical meter per vendor slot; an underline marks "in use". */
function eq(w, a, st, cls = "") {
  return `<span class="eq ${cls}">` + w.slots.map(p => {
    const c = w.at(a.id, p.id);
    if (!c) return `<i class="none" title="${p.name}: not connected"></i>`;
    if (!alive(c)) return `<i class="${selDead(c, st) ? "seldead" : "bad"}" title="${p.name}: ${deadText(c, st)}"></i>`;
    return `<i class="${isUse(c, st) ? "on" : ""}" title="${p.name}: ${tight(c)}%"><b class="${lvl(tight(c))}" style="height:${Math.max(tight(c), 10)}%"></b></i>`;
  }).join("") + `</span>`;
}
const lowestAcct = (w, st) => { const id = lowestId(w, st); return id ? w.conn(id).a : w.accounts[0].id; };

// ---------------------------------------------------------------- 01 account matrix
function grid(w, st) {
  const S = w.slots, sel = st.sel || lowestId(w, st);
  let g = `<span></span>` + S.map(p => `<span class="vhd" title="${p.name}">${p.short}${p.update ? '<span class="up">↑</span>' : ""}</span>`).join("");
  w.accounts.forEach(a => {
    g += `<span class="ah${sel === "acct:" + a.id ? " sel" : ""}" data-select="acct:${a.id}" title="${a.email}">${chip(a)}<span>${a.name}</span></span>`;
    S.forEach(p => {
      const c = w.at(a.id, p.id);
      if (!c) { g += `<span class="cell none" title="Connect ${p.name} to ${a.badge}"></span>`; return; }
      const cls = stateCls(c, st) + (sel === c.id ? " sel" : "");
      g += alive(c)
        ? `<span class="cell ${cls}" data-select="${c.id}"><span class="p ${lvl(tight(c))}">${tight(c)}%</span>${bar(tight(c))}</span>`
        : `<span class="cell ${cls}" data-select="${c.id}" title="${deadText(c, st)}"><span class="p">${c.dead}</span></span>`;
    });
  });
  let strip;
  if (String(sel).startsWith("acct:")) {
    const a = w.acct(sel.slice(5));
    strip = `<div class="t">${chip(a)}<b>${a.name}</b><span class="muted" style="font-size:10.5px">${a.email}</span>${useAll(w, a, st)}</div>` +
      w.of(a.id).map(c => {
        const p = prov(c.p), m = `<span class="mark">${mark(w, c, st)}</span>`;
        if (!alive(c)) return `<div class="al1 ${selDead(c, st) ? "is-seldead" : "is-dead"}">${m}<span>${p.name}</span><span class="dead">${deadText(c, st)}</span></div>`;
        const t = tightWin(c), k = lvl(t.p);
        return `<div class="al1"><span class="mark ${k}">${mark(w, c, st)}</span><span class="${k}">${p.name}${up(c)}</span>` +
          `<span class="seg">${c.wins.map(x => bar(x.p)).join("")}</span><span class="wl1">${wshort(t)}</span><span class="pc ${k}">${t.p}%</span>` +
          `<span class="x">${isUse(c, st) ? '<span class="tag">in use</span>' : canSwitchTo(c, st) ? `<span class="pill" data-switch="${c.id}">Use</span>` : ""}</span></div>`;
      }).join("");
  } else {
    const c = w.conn(sel), a = w.acct(c.a), k = clvl(c) || (selDead(c, st) ? "low" : alive(c) ? "" : "muted");
    const act = !alive(c) ? `<span class="pill go">${c.fix}</span>`
      : canSwitchTo(c, st) ? `<span class="pill go" data-switch="${c.id}">Switch</span>`
      : `<span>${prov(c.p).canSwitch ? "In use for new sessions" : "Only account · API key"}</span>`;
    strip = `<div class="t">${chip(a)}<b>${a.name}</b><span class="v ${k}"><span class="mark">${mark(w, c, st) || "·"}</span>${prov(c.p).name}${up(c)}</span>${sand(c)}</div>
      <div class="id">${a.email}${c.plan ? " · " + c.plan : ""}</div>
      <div class="wins">${alive(c) ? winLines(c) : `<div class="dead ${selDead(c, st) ? "low" : ""}">${deadText(c, st)}</div>`}</div>
      <div class="act">${act}${alive(c) ? '<span class="pill">Launch in Terminal</span>' : ""}<span class="pill">⋯</span></div>`;
  }
  return { html: `<div class="amx" style="grid-template-columns:80px repeat(${S.length},minmax(0,1fr))">${g}</div><div class="strip">${strip}</div>${setupLine(w)}` };
}

// ---------------------------------------------------------------- 02 account rail
function rail(w, st) {
  const a = w.acct(st.acct) || w.acct(lowestAcct(w, st));
  const items = w.accounts.map(x =>
    `<span class="rb${x === a ? " sel" : ""}" data-acct="${x.id}" title="${x.name} · ${x.email}"><b>${x.badge}</b>${eq(w, x, st, "sm")}</span>`).join("");
  return { html: `<div class="rl"><div class="rail">${items}</div><div class="pane">
    <div class="ph"><b>${a.name}</b><span>${a.email}</span>${useAll(w, a, st)}</div>${blocks(w, a, st)}</div></div>${setupLine(w)}` };
}

// ---------------------------------------------------------------- 03 accordion
function accordion(w, st) {
  const legend = `<div class="legend"><span></span><span></span><span></span><span class="eqh">${w.slots.map(p => `<span title="${p.name}">${p.two}</span>`).join("")}</span><span></span></div>`;
  const rows = w.accounts.map(a => {
    const open = st.open === a.id;
    const used = w.of(a.id).filter(c => isSel(c, st));
    const use = used.length
      ? "→ " + used.map(c => `<b class="${alive(c) ? clvl(c) : "low"}">${prov(c.p).name}${alive(c) ? "" : " " + c.dead}</b>`).join(", ")
      : "not in use";
    return `<div class="wrap${open ? " open" : ""}"><div class="row${open ? " open" : ""}" data-acct="${a.id}">
      <span class="chev">▶</span>${chip(a)}<span class="name">${a.name}</span>${eq(w, a, st)}<span class="use">${use}</span></div>` +
      (open ? `<div class="body"><div class="em"><span>${a.email}</span>${useAll(w, a, st)}</div>${blocks(w, a, st)}</div>` : "") + `</div>`;
  }).join("");
  return { html: `<div class="acc">${legend}${rows}</div>${setupLine(w)}` };
}

// ---------------------------------------------------------------- 04 tiles
function tiles(w, st) {
  const html = w.accounts.map(a => {
    if (st.open === a.id) {
      return `<div class="tile wide"><div class="th" data-acct="${a.id}">${chip(a)}<b>${a.name}</b><span class="em">${a.email}</span>${useAll(w, a, st)}<span class="chev">▶</span></div>
        <div class="body">${blocks(w, a, st)}</div></div>`;
    }
    const rows = w.of(a.id).map(c => {
      const p = prov(c.p);
      if (!alive(c)) return `<div class="tr ${selDead(c, st) ? "is-seldead" : "is-dead"}" title="${deadText(c, st)}"><span class="m">${c.dead}</span><span>${p.name}</span><span class="why">${c.short}</span></div>`;
      const k = clvl(c);
      return `<div class="tr"><span class="m ${k}">${mark(w, c, st)}</span><span class="${k}">${p.name}${up(c)}</span>${bar(tight(c))}<span class="pc ${k}">${tight(c)}%</span></div>`;
    }).join("");
    return `<div class="tile" data-acct="${a.id}"><div class="th">${chip(a)}<b>${a.name}</b><span class="chev">▶</span></div>${rows}</div>`;
  }).join("");
  return { html: `<div class="tiles">${html}</div>${setupLine(w)}` };
}

// ---------------------------------------------------------------- 05 switchboard
function board(w, st) {
  const html = w.accounts.map(a => {
    const all = w.of(a.id).some(c => canSwitchTo(c, st));
    const chips = w.of(a.id).map(c => {
      const p = prov(c.p), hov = st.hov === c.id;
      if (!alive(c)) return `<span class="vc ${selDead(c, st) ? "seldead" : "bad"}" title="${deadText(c, st)}">${p.name}<span class="pc">${c.dead}</span></span>`;
      const k = clvl(c), m = mark(w, c, st);
      return `<span class="vc ${stateCls(c, st)}${hov ? " hov" : ""}"${canSwitchTo(c, st) ? ` data-switch="${c.id}"` : ""}${hov ? " data-anchor" : ""}>` +
        `<span class="${k}">${m ? m + " " : ""}${p.name}${up(c)}</span><span class="pc ${k}">${tight(c)}%</span>${bar(tight(c))}</span>`;
    }).join("");
    return `<div class="ar"><span class="al"${all ? ` data-useall="${a.id}" title="New behaviour: use ${a.badge} for every vendor it can take over"` : ""}>${chip(a)}<span>${a.name}</span></span><span class="chips">${chips}</span></div>`;
  }).join("");
  const h = st.hov && w.conn(st.hov);
  return { html: `<div class="sw">${html}</div>${setupLine(w)}`,
    overlay: h ? { cls: "tip", html: tipText(w, h) + `\n<span class="muted">Click to switch</span>` } : null };
}

const LAYOUTS = { grid, rail, accordion, tiles, board };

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

function mount(host, kind, opt = {}) {
  const w = world(opt.n || 4);
  const st = { current: { ...w.current }, sel: opt.sel || null, acct: opt.acct || null, hov: opt.hov || null, toast: null };
  st.open = opt.open !== undefined ? opt.open : kind === "accordion" ? lowestAcct(w, st) : null;
  const menu = document.createElement("div");
  menu.className = "menu";
  host.append(menu);
  let timer, lastSel = { id: null, at: 0 };
  const draw = () => {
    const r = LAYOUTS[kind](w, st);
    menu.innerHTML = chrome(w, r.html, st);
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
  const say = text => {
    st.toast = text;
    clearTimeout(timer);
    timer = setTimeout(() => { st.toast = null; draw(); }, 2200);
  };
  const doSwitch = id => {
    const c = w.conn(id);
    if (!c || !canSwitchTo(c, st)) return;
    st.current[c.p] = c.a;
    say("Switched to " + full(w, c));
  };
  const doUseAll = aid => {
    const targets = w.of(aid).filter(c => canSwitchTo(c, st));
    if (!targets.length) return;
    targets.forEach(c => { st.current[c.p] = c.a; });
    say(targets.length === 1 ? "Switched to " + full(w, targets[0]) : `Switched ${targets.length} vendors to ${w.acct(aid).badge}`);
  };
  menu.addEventListener("click", e => {
    const hit = sel => e.target.closest(sel);
    let el;
    st.hov = null; // a staged hover ends at the first real interaction
    if ((el = hit("[data-switch]"))) doSwitch(el.dataset.switch);
    else if ((el = hit("[data-useall]"))) doUseAll(el.dataset.useall);
    else if ((el = hit("[data-select]"))) {
      const id = el.dataset.select, again = id === lastSel.id && e.timeStamp - lastSel.at < 450;
      lastSel = { id, at: e.timeStamp };
      st.sel = id;
      if (again) doSwitch(id); // second click on the same cell: switch
    } else if ((el = hit("[data-acct]"))) {
      const id = el.dataset.acct;
      if (kind === "rail") st.acct = id; else st.open = st.open === id ? null : id;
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
  { key: "grid", file: "01-account-matrix.html", title: "01 · Account matrix", tag: "Accounts down, vendors across: the round 1 Matrix turned on its side.",
    clicks: "2", staged: { label: "An account name clicked (α)", n: 4, opt: { sel: "acct:a" } },
    idea: ["Rows are accounts and columns are vendors, so a new account adds one 29 pt row instead of a column. The vendor columns are a fixed set: six are connected today and the app knows seven.",
      "A cell is one vendor of one account: its tightest window as a number and a meter. A solid outline means the account is in use for that vendor. A dashed amber outline means it is set for new sessions but its login is dead."],
    rest: ["Every account and every vendor with a number, in one grid.", "The strip opens on the in-use connection with the least quota left."],
    reveal: ["Click a cell: the strip shows that connection in today's full format with Switch.", "Click an account name: the strip lists the whole account, one line per vendor, each with Use."],
    switching: "Per vendor, as today. Click a cell, then Switch: 2 clicks. Clicking the same cell twice switches directly. “Use α for all” in the account view would be new: the app has no account-wide switch.",
    weak: ["A number in a cell does not say which window it is. Antigravity's 35% is the Claude 5h window; the label is only in the strip.",
      "Seven vendor columns are the ceiling at 354 pt. Tested with a seventh column: 100% still fits its cell with about 1 pt to spare and the column headers touch. An eighth would not fit.",
      "Accounts with one or two vendors leave most of their row empty.",
      "The strip costs about 110 pt whether or not it is being read."] },
  { key: "rail", file: "02-account-rail.html", title: "02 · Account rail", tag: "Badges down the left edge, one account in full on the right.",
    clicks: "2", staged: { label: "The account with most vendors (α)", n: 4, opt: { acct: "a" } },
    idea: ["Accounts become a vertical tab rail. Each tab is the Greek badge over a signature: one tiny meter per vendor, always in the same slot, underlined where the account is in use.",
      "The pane shows the selected account only: name, email and every vendor in today's full format, with nothing shortened."],
    rest: ["One account in full. It opens on the account that holds the lowest in-use quota.", "Every other account as a badge and a signature."],
    reveal: ["Click a badge: the pane changes to that account.", "Hover a badge: account name and email."],
    switching: "Per vendor: pick a badge, then Use on the vendor: 2 clicks. “Use β for all” would be new: the app has no account-wide switch.",
    weak: ["Only one account can be read at a time. The others are 4 pt meters: colour and rough height, no numbers.",
      "The rail shows badges, not names. It works only if the Greek letters are already memorised.",
      "The menu height follows the selected account: α has five vendors, δ has one, so the menu jumps when the selection changes.",
      "With few accounts the rail is shorter than the pane and saves nothing."] },
  { key: "accordion", file: "03-accordion.html", title: "03 · Accordion", tag: "One line per account, one account open.",
    clicks: "2", staged: { label: "Everything closed", n: 4, opt: { open: null } },
    idea: ["Every account is a 26 pt line: badge, name, a signature of six meters in fixed vendor slots, and the vendors it is in use for, coloured by how much they have left.",
      "One account is open at a time and shows its vendors in today's full format. Opening another closes the first."],
    rest: ["All accounts as lines, with a meter per vendor and the in-use vendors by name.", "One account open: the one that holds the lowest in-use quota."],
    reveal: ["Click a line: it opens in place with every window, reset time and the switch controls."],
    switching: "Per vendor: open the account, then Use: 2 clicks; 1 if it is already open. “Use β for all” would be new: the app has no account-wide switch.",
    weak: ["Closed lines have meters, not numbers. Exact percentages need a click.",
      "The two-letter legend (Ag Cl Cx GL Ki Qw) has to be learned, or read from tooltips.",
      "Opening an account pushes the lines below it down, so the list moves under the pointer.",
      "Height depends on which account is open. With ten accounts and the five-vendor account (α) open, the menu passes the 755 pt budget and the tab scrolls."] },
  { key: "tiles", file: "04-tiles.html", title: "04 · Tiles", tag: "Two columns of account tiles, each listing its vendors with numbers.",
    clicks: "2", staged: { label: "A tile opened (β)", n: 4, opt: { open: "b" } },
    idea: ["Each account is a tile; two tiles share a row. A tile lists its vendors by name with a meter and the tightest window, and an arrow where the account is in use.",
      "Nothing is abbreviated and there is no legend: this is the round 1 account cards at half the width and without the per-window stack."],
    rest: ["Every account, every vendor by name, with a number.", "No detail strip and nothing open."],
    reveal: ["Click a tile: it widens to the full row and shows today's full format with Use on each vendor.", "Click its header again to close it."],
    switching: "Per vendor: open the tile, then Use: 2 clicks. “Use β for all” would be new: the app has no account-wide switch.",
    weak: ["Vendors are not in fixed slots. Finding Claude in every tile means reading names, not scanning a column.",
      "Tiles in a row are as tall as the taller one: α has five vendors and β two, which leaves a hole.",
      "Reading order zig-zags (α β, then γ δ), and with an odd number of accounts the last tile sits alone.",
      "A tile is about 140 pt wide: enough for the name, a 24 pt meter and a number, with nothing to spare.",
      "An opened tile adds its full height on top of the grid. With ten accounts and α opened, the menu passes the 755 pt budget and the tab scrolls."] },
  { key: "board", file: "05-switchboard.html", title: "05 · Switchboard", tag: "Account on the left, its vendors as chips on the right; a chip is the switch.",
    clicks: "1", staged: { label: "Pointer on a spare chip (γ Claude)", n: 4, opt: { hov: "claude:c" } },
    idea: ["One row per account: badge and name in a fixed left column, then every vendor of that account as a labelled chip with its tightest window and a meter along the bottom edge.",
      "An outlined chip is in use. Any other working chip is a button: clicking it makes that account the one for new sessions of that vendor."],
    rest: ["Everything: every account, every vendor by name with a number, and what is in use."],
    reveal: ["Hover a chip: all its windows and reset times.", "Click a spare chip: switch.", "Click an account name: every vendor that can move to this account moves at once."],
    switching: "Per vendor in 1 click on a chip. Clicking the account name would be new: one action that performs several per-vendor switches. Antigravity's switch replaces the Keychain login and Codex and Claude have stop policies, so it would need a confirmation.",
    weak: ["Chips wrap, so vendors do not line up in columns across accounts.",
      "An account with five vendors takes three lines; most take one.",
      "A one-click switch is easy to trigger by accident, and the account name is a much larger accidental target.",
      "Full windows live only in a tooltip, and Sign in, Sign out and Launch need a right-click or Settings."] },
];

// ---------------------------------------------------------------- pages
const params = new URLSearchParams(location.search);
const theme = params.get("theme") || (matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");
const count = [8, 10].includes(+params.get("n")) ? +params.get("n") : 4;
document.documentElement.dataset.theme = theme;
const q = (n = count, t = theme) => `?theme=${t}&n=${n}`;
const h = html => { const t = document.createElement("template"); t.innerHTML = html.trim(); return t.content.firstElementChild; };

function topBar(activeFile, withCount) {
  const links = [{ file: "index.html", title: "Overview" }, ...SKETCHES]
    .map(s => `<a href="${s.file}${q()}"${s.file === activeFile ? ' aria-current="page"' : ""}>${s.title}</a>`).join("");
  const seg = withCount ? `<span class="seg">${[4, 8, 10].map(n => `<a href="${activeFile}${q(n)}"${n === count ? ' aria-current="true"' : ""}>${n} accounts</a>`).join("")}</span>` : "";
  const bar = h(`<div class="bar"><h1>AI Fleet · Providers menu · round 2</h1><nav>${links}</nav><span class="grow"></span>${seg}
    <a href="../index.html" style="font-size:12.5px">Round 1</a><button type="button">Light / dark</button></div>`);
  bar.querySelector("button").onclick = () => { location.search = q(count, theme === "dark" ? "light" : "dark"); };
  return bar;
}

function frame(parent, title, sub, kind, opt) {
  const f = h(`<section class="frame"><header>${title}<span>${sub || ""}</span><em></em></header><div class="slot"></div><footer></footer></section>`);
  parent.append(f); // attached first: overlays are positioned from measured layout
  f.menu = mount(f.querySelector(".slot"), kind, opt);
  f.height = Math.round(f.menu.getBoundingClientRect().height);
  const em = f.querySelector("em");
  em.textContent = f.height + " pt";
  if (f.height > BUDGET) { em.className = "over"; em.textContent += " · scrolls"; }
  return f;
}
// The tallest state of each layout: the account with most vendors (α) opened or selected.
const TALLEST = { grid: { sel: "acct:a" }, rail: { acct: "a" }, accordion: { open: "a" }, tiles: { open: "a" }, board: {} };
function measure(kind, n, opt = {}) {
  const probe = h(`<div style="position:absolute;left:-9999px;top:0"></div>`);
  document.body.append(probe);
  const ht = Math.round(mount(probe, kind, { n, ...opt }).getBoundingClientRect().height);
  probe.remove();
  return ht;
}
const budgetNote = `Reference screen: a 14-inch MacBook Pro at default scaling, 1512 × 982, about 944 pt visible. The app lets the menu grow to 80% of that, ${BUDGET} pt, before the tab scrolls.`;

function sketchPage(key) {
  const s = SKETCHES.find(x => x.key === key);
  document.title = "AI Fleet · " + s.title;
  document.body.append(topBar(s.file, false));
  const board = h(`<main class="board"><div class="stage"></div></main>`);
  document.body.append(board);
  const stage = board.firstElementChild;
  const f4 = frame(stage, "<b>4 accounts</b>", "today · live", key, { n: 4 });
  const f8 = frame(stage, "<b>8 accounts</b>", "live", key, { n: 8 });
  frame(stage, `<b>${s.staged.label}</b>`, "", key, { n: s.staged.n, ...s.staged.opt });
  const h10 = measure(key, 10), tall10 = measure(key, 10, TALLEST[key]);
  const list = items => `<ul>${items.map(i => `<li>${i}</li>`).join("")}</ul>`;
  stage.append(h(`<aside class="notes">
    <h2>${s.title}</h2><p class="tag">${s.tag}</p>
    <div class="facts five">
      <div class="fact"><b>${f4.height} pt</b><span>with 4 accounts</span></div>
      <div class="fact"><b>${f8.height} pt</b><span>with 8 accounts</span></div>
      <div class="fact"><b>${h10} pt</b><span>with 10, the app's limit</span></div>
      <div class="fact"><b${tall10 > BUDGET ? ' style="color:var(--danger)"' : ""}>${tall10} pt</b><span>with 10, tallest state${tall10 > BUDGET ? ": scrolls" : ""}</span></div>
      <div class="fact"><b>${s.clicks}</b><span>${s.clicks === "1" ? "click" : "clicks"} to switch one vendor</span></div>
    </div>
    <h3>Idea</h3>${list(s.idea)}
    <h3>At rest</h3>${list(s.rest)}
    <h3>On click or hover</h3>${list(s.reveal)}
    <h3>Switching</h3><p style="margin:0">${s.switching}</p>
    <h3>Weak spots</h3>${list(s.weak)}
    <h3>Reading the heights</h3><p style="margin:0;color:var(--ink-2);font-size:13px">${budgetNote} Heights are measured in this browser mock, so compare them with each other, not with SwiftUI points; they move by a point or two with the display scale.
      “Tallest state” is the account with most vendors (α) opened or selected. The 10-account view is on the overview page.</p>
    <h3>Fixture</h3><p style="margin:0;color:var(--ink-2);font-size:13px">The first four accounts are round 1's data unchanged: a low and a critical window, an expired login, a signed-out account,
      a vendor with no account, a CLI update and one-time resets. The 8- and 10-account views add invented accounts and one new hard case: Kimi is set to ζ, whose login has expired, while α is healthy. In the 10-account view ι has a full Kimi quota, so a cell reads 100%.</p>
  </aside>`));
}

function indexPage() {
  document.title = "AI Fleet · Providers menu sketches · round 2";
  document.body.append(topBar("index.html", true));
  const board = h(`<main class="board">
    <p class="lede"><b>Five ways to put the account first, with all its vendors inside it.</b> The menu itself stays as shipped: 354 pt wide,
      the same header, bookmark tabs, footer, colours and type. All five render one fixture and are live: click cells, lines, tiles and chips.
      Use <b>4 / 8 / 10 accounts</b> in the bar to see each sketch grow; ten is the app's limit. ${budgetNote}</p>
    <div class="gallery"></div>
    <h2 class="sec">Side by side</h2>
    <table class="cmp"><thead><tr><th>Layout</th><th>4 accounts</th><th>8 accounts</th><th>10 accounts</th><th>10, tallest state</th><th>Fits 10 without scrolling</th><th>Clicks to switch</th><th>At rest you see</th><th>Weak spot</th></tr></thead><tbody></tbody></table>
    <h2 class="sec">Reading the result</h2>
    <p class="lede" style="margin-top:6px"><b>01</b> is the direct answer to round 1: the same grid, but an account is a row, so it grows by 29 pt per account and still fits at ten in every state.
      <b>03</b> is the alternative if exact numbers for every account matter less than reading one account in full, in place; at ten accounts it scrolls when the largest account is open.
      <b>05</b> is the shortest at ten, the fastest to switch and the least aligned. <b>02</b> shows the most about one account and the least about the others.
      <b>04</b> puts names and numbers for every account on screen at rest, is the hardest to scan across accounts, and is the tallest once a tile is opened.
      “10, tallest state” is the account with most vendors (α) opened or selected; all heights are measured in this browser mock.</p>
  </main>`);
  document.body.append(board);
  const gallery = board.querySelector(".gallery"), body = board.querySelector("tbody");
  const rest = { grid: "every account × vendor as a number", rail: "one account in full; others as badge + meters",
    accordion: "meters per vendor for all; one account in full", tiles: "every vendor by name with a number", board: "every vendor by name with a number" };
  const weak = { grid: "cell number has no window label; 7 vendor columns max", rail: "one account readable at a time; badges without names",
    accordion: "no numbers until opened; list shifts on open; scrolls at 10 with α open", tiles: "vendors not aligned across accounts; uneven tiles; scrolls at 10 with α opened", board: "chips wrap, no columns; accidental switches" };
  SKETCHES.forEach(s => {
    const f = frame(gallery, `<a href="${s.file}${q()}">${s.title}</a>`, "", s.key, { n: count });
    f.querySelector("footer").textContent = s.tag;
    const h4 = measure(s.key, 4), h8 = measure(s.key, 8), h10 = measure(s.key, 10), tall = measure(s.key, 10, TALLEST[s.key]);
    body.append(h(`<table><tr><td><a href="${s.file}${q()}">${s.title}</a></td><td class="n">${h4} pt</td><td class="n">${h8} pt</td>
      <td class="n">${h10} pt</td><td class="n">${tall} pt</td><td class="${tall <= BUDGET ? "ok" : "no"}">${tall <= BUDGET ? "yes" : h10 <= BUDGET ? "only at rest" : "no, scrolls"}</td><td class="n">${s.clicks}</td>
      <td>${rest[s.key]}</td><td>${weak[s.key]}</td></tr></table>`).querySelector("tr"));
  });
}

const page = document.body.dataset.page;
if (page === "index") indexPage(); else if (page) sketchPage(page);
})();
