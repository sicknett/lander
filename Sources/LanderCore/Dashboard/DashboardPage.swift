// The dashboard: one plain page served at /web/, with no build step. It signs in through the
// Jellyfin sign-in like any client, then uses Lander's own /lander/api/ requests.
enum DashboardPage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lander</title>
<style>
:root {
  --bg: #0f1115; --panel: #171a21; --line: #262a33; --text: #e8eaef; --muted: #9aa1ad; --accent: #6aa8ff; --danger: #ff6b6b; --ok: #4cc38a;
  color-scheme: dark;
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
header { display: flex; align-items: center; justify-content: space-between; padding: 16px 24px; border-bottom: 1px solid var(--line); }
header h1 { margin: 0; font-size: 20px; letter-spacing: .02em; }
header .who { color: var(--muted); font-size: 13px; }
main { max-width: 980px; margin: 0 auto; padding: 24px 16px 64px; }
section { background: var(--panel); border: 1px solid var(--line); border-radius: 12px; padding: 18px 20px; margin-bottom: 20px; }
section h2 { margin: 0 0 4px; font-size: 17px; }
section p.hint { margin: 0 0 14px; color: var(--muted); font-size: 13px; }
label { display: block; font-size: 13px; color: var(--muted); margin: 10px 0 4px; }
input[type=text], input[type=password], input[type=url], input[type=number], select {
  width: 100%; padding: 9px 11px; border-radius: 8px; border: 1px solid var(--line); background: #0c0e12; color: var(--text); font: inherit;
}
input[type=number] { width: 110px; }
button { font: inherit; padding: 8px 14px; border-radius: 8px; border: 1px solid var(--line); background: #222733; color: var(--text); cursor: pointer; }
button.primary { background: var(--accent); border-color: var(--accent); color: #08111f; font-weight: 600; }
button.danger { color: var(--danger); }
button.small { padding: 4px 9px; font-size: 13px; }
button:disabled { opacity: .5; cursor: default; }
.row { display: flex; gap: 10px; align-items: center; flex-wrap: wrap; }
.row > .grow { flex: 1; min-width: 200px; }
.list { list-style: none; margin: 0; padding: 0; }
.list > li { border-top: 1px solid var(--line); padding: 12px 0; }
.list > li:first-child { border-top: 0; }
.title { font-weight: 600; }
.sub { color: var(--muted); font-size: 13px; }
.chips { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
.chip { display: inline-flex; align-items: center; gap: 6px; padding: 4px 10px; border-radius: 999px; border: 1px solid var(--line); font-size: 13px; cursor: pointer; background: #11141a; }
.chip.on { border-color: var(--accent); color: var(--accent); }
.chip.off { opacity: .45; cursor: default; }
.msg { margin: 10px 0 0; font-size: 13px; min-height: 18px; }
.msg.err { color: var(--danger); } .msg.ok { color: var(--ok); }
.center { max-width: 380px; margin: 10vh auto; }
.grid2 { display: grid; grid-template-columns: 1fr 1fr; gap: 0 16px; }
@media (max-width: 640px) { .grid2 { grid-template-columns: 1fr; } }
code { background: #0c0e12; padding: 2px 6px; border-radius: 6px; }
.badge { font-size: 11px; padding: 2px 7px; border-radius: 6px; background: #222733; color: var(--muted); margin-left: 6px; }
</style>
</head>
<body>
<header><h1>Lander</h1><div class="who" id="who"></div></header>
<main id="app"><p class="sub">Loading…</p></main>
<script>
const $ = (s, el = document) => el.querySelector(s);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;","'":"&#39;"}[c]));
let token = null;
try { token = localStorage.getItem("lander.token"); } catch (e) {}
let deviceId = null;
try { deviceId = localStorage.getItem("lander.device"); if (!deviceId) { deviceId = Math.random().toString(16).slice(2) + Date.now().toString(16); localStorage.setItem("lander.device", deviceId); } } catch (e) { deviceId = "dashboard"; }
const authHeader = () => `MediaBrowser Client="Lander Dashboard", Device="Browser", DeviceId="${deviceId}", Version="1"` + (token ? `, Token="${token}"` : "");
let state = null;

async function call(method, path, body) {
  const res = await fetch(path, { method, headers: { "Content-Type": "application/json", "Authorization": authHeader() }, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  if (res.status === 401) { signOut(); throw new Error("Please sign in again."); }
  if (!res.ok) throw new Error(text || `The server answered ${res.status}.`);
  return text ? JSON.parse(text) : {};
}
function signOut() { token = null; try { localStorage.removeItem("lander.token"); } catch (e) {} start(); }
function say(el, text, ok) { el.textContent = text; el.className = "msg " + (ok ? "ok" : "err"); }

async function start() {
  const status = await fetch("/lander/api/status").then(r => r.json());
  $("#who").textContent = "";
  if (status.needsSetup) return showSetup();
  if (!token) return showSignIn();
  try { await load(); } catch (e) { showSignIn(e.message); }
}

function showSetup() {
  $("#app").innerHTML = `<section class="center"><h2>Welcome</h2><p class="hint">Make the admin account. You will sign in with it here and in your apps.</p>
    <label>Name</label><input id="n" type="text" autocomplete="username"><label>Password</label><input id="p" type="password" autocomplete="new-password">
    <div class="row" style="margin-top:14px"><button class="primary" id="go">Create admin</button></div><p class="msg" id="m"></p></section>`;
  $("#go").onclick = async () => {
    try { await call("POST", "/lander/api/setup", { name: $("#n").value, password: $("#p").value }); await signIn($("#n").value, $("#p").value); }
    catch (e) { say($("#m"), e.message); }
  };
}

function showSignIn(why) {
  $("#app").innerHTML = `<section class="center"><h2>Sign in</h2><p class="hint">An admin account is needed for the dashboard.</p>
    <label>Name</label><input id="n" type="text" autocomplete="username"><label>Password</label><input id="p" type="password" autocomplete="current-password">
    <div class="row" style="margin-top:14px"><button class="primary" id="go">Sign in</button></div><p class="msg" id="m"></p></section>`;
  if (why) say($("#m"), why);
  const go = async () => { try { await signIn($("#n").value, $("#p").value); } catch (e) { say($("#m"), e.message); } };
  $("#go").onclick = go;
  $("#p").onkeydown = e => { if (e.key === "Enter") go(); };
}

async function signIn(name, password) {
  const res = await fetch("/Users/AuthenticateByName", { method: "POST", headers: { "Content-Type": "application/json", "Authorization": authHeader() }, body: JSON.stringify({ Username: name, Pw: password }) });
  if (!res.ok) throw new Error("That name and password were not accepted.");
  const auth = await res.json();
  if (!auth.User.Policy.IsAdministrator) throw new Error("That account is not an admin.");
  token = auth.AccessToken;
  try { localStorage.setItem("lander.token", token); } catch (e) {}
  await load();
}

async function load() {
  state = await call("GET", "/lander/api/state");
  $("#who").innerHTML = `${esc(state.server.name)} · ${state.counts.titles} titles · <a href="#" id="out" style="color:var(--muted)">Sign out</a>`;
  $("#out").onclick = e => { e.preventDefault(); signOut(); };
  render();
}

function render() {
  const s = state.server;
  const st = state.status || {};
  const problems = [];
  if (!st.hasAddons) problems.push("No addons are added yet. Add a stream addon under Addons: without one there is nothing to play.");
  else if (!st.hasStreamAddons) problems.push("None of your addons gives sources to play. Add a stream addon under Addons.");
  if (!st.hasMetadata) problems.push("There is no metadata source: no metadata addon, the built-in Cinemeta is off and no TMDB key is set. Apps can still play titles by their IMDb id, but without names, pictures or episodes. Turn the built-in Cinemeta on under Server, or add a TMDB key.");
  if (!st.hasLibraries) problems.push("No library is chosen. Apps can still find and play titles from their own pages, but their Lander rows stay empty. Choose catalogues under Addons to make libraries.");
  $("#app").innerHTML = `
  ${problems.length ? `<section style="border-color:#7a5b16;background:#2a2312"><h2>${st.hasStreamAddons ? "Almost ready" : "Nothing to play yet"}</h2>${problems.map(p => `<p class="sub" style="color:#f0d9a0;margin:6px 0">${esc(p)}</p>`).join("")}</section>` : ""}
  <section><h2>Connect an app</h2>
    <p class="hint">In ROVE, Infuse, Swiftfin or any Jellyfin app, add a Jellyfin server at this address and sign in with a Lander user.</p>
    ${connectHTML()}</section>

  <section><h2>Addons</h2><p class="hint">Paste an addon's link. Links can carry keys: Lander keeps them only in its database and shows them hidden. Addons are asked in this order, and their sources are ranked in it.</p>
    <div class="row"><input class="grow" id="link" type="url" placeholder="https://…/manifest.json"><button class="primary" id="add">Add</button></div><p class="msg" id="addmsg"></p>
    <ul class="list" id="addons"></ul></section>

  <section><h2>Libraries</h2><p class="hint">Catalogues you turned into libraries, in the order apps show them. Each is read in the background and kept, so browsing never waits.</p>
    <ul class="list" id="libs"></ul><div class="row" style="margin-top:10px"><button id="refresh">Read all libraries now</button><span class="msg" id="refmsg"></span></div></section>

  <section><h2>Sources</h2><p class="hint">How a title's sources are ranked. The first is what Play uses.</p>
    <label><input type="checkbox" id="custom"> Use my own order (otherwise: addon order, then each addon's own)</label>
    <div id="rulebox"></div>
    <div class="grid2">
      <div><label>Highest resolution to pick automatically</label><select id="maxres"><option value="">Any</option><option>4K</option><option>1440p</option><option>1080p</option><option>720p</option><option>480p</option></select></div>
      <div><label>Sources per addon (0 for all)</label><input type="number" id="perlimit" min="0" max="50"></div>
    </div>
    <label><input type="checkbox" id="hdr"> Prefer HDR</label>
    <label><input type="checkbox" id="nodv"> Never pick Dolby Vision</label>
    <label><input type="checkbox" id="binge"> Keep to the release that played the last episode</label>
    <div class="row" style="margin-top:12px"><button class="primary" id="saverules">Save source rules</button><span class="msg" id="rulemsg"></span></div></section>

  <section><h2>Server</h2>
    <div class="grid2">
      <div><label>Name shown in apps</label><input id="sname" type="text" value="${esc(s.name)}"></div>
      <div><label>TMDB key ${s.tmdbKeySet ? '<span class="badge">set' + (s.tmdbFromEnvironment ? " from the environment" : "") + '</span>' : ""}</label><input id="tmdb" type="password" placeholder="${s.tmdbKeySet ? "Leave empty to keep" : "v3 key or v4 read token"}" autocomplete="off"></div>
      <div><label>Longest wait for sources (seconds)</label><input id="wait" type="number" min="1" max="30" value="${s.waitSeconds}"></div>
      <div><label>Keep found sources for (minutes)</label><input id="cache" type="number" min="1" max="1440" value="${Math.round(s.cacheMinutes)}"></div>
      <div><label>Metadata language</label><input id="lang" type="text" value="${esc(s.language)}"></div>
    </div>
    <label><input type="checkbox" id="builtin" ${s.builtInMeta ? "checked" : ""} ${s.builtInMetaFromEnvironmentOff ? "disabled" : ""}> Use Cinemeta for names, pictures and episodes when no metadata addon is added${s.builtInMetaFromEnvironmentOff ? " (turned off with LANDER_BUILTIN_METADATA)" : ""}</label>
    <label><input type="checkbox" id="trailers" ${s.trailers ? "checked" : ""} ${s.trailersFromEnvironmentOff ? "disabled" : ""}> Trailers from IMDb${s.trailersFromEnvironmentOff ? " (turned off with LANDER_TRAILERS)" : ""}</label>
    <div class="row" style="margin-top:12px"><button class="primary" id="saveserver">Save</button>${s.tmdbKeySet && !s.tmdbFromEnvironment ? '<button id="cleartmdb">Remove TMDB key</button>' : ""}<span class="msg" id="servermsg"></span></div>
    <p class="sub" style="margin-top:12px">Lander ${esc(s.version)} · answers as Jellyfin ${esc(s.jellyfinVersion)} · port ${s.port}</p></section>

  <section><h2>Users</h2><p class="hint">Each user has their own progress, favourites and Continue Watching.</p>
    <ul class="list" id="users"></ul>
    <div class="row" style="margin-top:10px"><input class="grow" id="un" type="text" placeholder="Name"><input class="grow" id="up" type="password" placeholder="Password" autocomplete="new-password">
      <label style="margin:0"><input type="checkbox" id="ua"> Admin</label><button class="primary" id="uadd">Add user</button></div><p class="msg" id="umsg"></p></section>`;

  renderAddons(); renderLibraries(); renderRules(); renderUsers();
  $("#add").onclick = async () => {
    const m = $("#addmsg"); m.textContent = "Asking the addon…"; m.className = "msg";
    try { const r = await call("POST", "/lander/api/addons", { url: $("#link").value }); await load(); say($("#addmsg"), `Added ${r.name}. Choose its catalogues below to make libraries.`, true); }
    catch (e) { say(m, e.message); }
  };
  $("#refresh").onclick = async () => { await call("POST", "/lander/api/refresh"); say($("#refmsg"), "Reading now; counts update in a minute.", true); };
  $("#saveserver").onclick = async () => {
    const body = { serverName: $("#sname").value, waitSeconds: Number($("#wait").value), cacheMinutes: Number($("#cache").value), language: $("#lang").value, trailers: $("#trailers").checked, builtInMeta: $("#builtin").checked };
    if ($("#tmdb").value) body.tmdbKey = $("#tmdb").value;
    try { await call("POST", "/lander/api/settings", body); await load(); say($("#servermsg"), "Saved.", true); } catch (e) { say($("#servermsg"), e.message); }
  };
  if ($("#cleartmdb")) $("#cleartmdb").onclick = async () => { await call("POST", "/lander/api/settings", { tmdbKey: "" }); await load(); };
  $("#uadd").onclick = async () => {
    try { await call("POST", "/lander/api/users", { name: $("#un").value, password: $("#up").value, isAdmin: $("#ua").checked }); await load(); }
    catch (e) { say($("#umsg"), e.message); }
  };
}

function connectHTML() {
  const c = state.connect || { addresses: [], port: 8096 };
  const list = c.addresses.slice();
  // The address this page was opened with works for others too, unless it means "this computer".
  const local = ["localhost", "127.0.0.1", "[::1]", "::1"].includes(location.hostname);
  if (!local && !list.includes(location.origin)) list.push(location.origin);
  if (list.length) return list.map(a => `<div style="margin:4px 0"><code>${esc(a)}</code></div>`).join("") +
    (c.publicURLSet ? "" : `<p class="sub" style="margin-top:8px">If one of these doesn't work from your TV, use the computer's own address (below).</p>`) + howToFind(c, !!list.length);
  return `<code>http://&lt;your computer's address&gt;:${c.port}</code>` + howToFind(c, false);
}

function howToFind(c, extra) {
  return `<p class="sub" style="margin-top:8px">${extra ? "" : "Use your computer's home-network address, for example 192.168.1.20. "}Find it on a Mac in System Settings → Wi-Fi → Details; on Windows run <code>ipconfig</code> (IPv4 Address); on Linux run <code>hostname -I</code>; on a NAS it's in its network settings.${c.inContainer ? " If you changed the port in Docker, use that port." : ""}</p>`;
}

function renderAddons() {
  const ul = $("#addons");
  if (!state.addons.length) { ul.innerHTML = `<li class="sub">No addons yet.</li>`; return; }
  ul.innerHTML = state.addons.map((a, i) => `<li>
    <div class="row"><div class="grow"><span class="title">${esc(a.name)}</span> <span class="sub">${esc(a.version)}</span>${a.enabled ? "" : '<span class="badge">off</span>'}
      <div class="sub">${esc(a.url)} · ${esc(a.resources.join(", "))}</div></div>
      <button class="small" data-move="${esc(a.id)}" data-by="-1" ${i === 0 ? "disabled" : ""}>Up</button>
      <button class="small" data-move="${esc(a.id)}" data-by="1" ${i === state.addons.length - 1 ? "disabled" : ""}>Down</button>
      <button class="small" data-toggle="${esc(a.id)}">${a.enabled ? "Turn off" : "Turn on"}</button>
      <button class="small danger" data-remove="${esc(a.id)}">Remove</button></div>
    ${a.catalogs.length ? `<div class="chips">${a.catalogs.map(c => `<span class="chip ${c.library ? "on" : ""} ${c.canBeLibrary ? "" : "off"}" ${c.canBeLibrary ? `data-addon="${esc(a.id)}" data-type="${esc(c.type)}" data-cat="${esc(c.id)}" data-lib="${esc(c.library || "")}"` : 'title="Needs a search or a genre to list anything"'}>${c.library ? "✓ " : ""}${esc(c.name)} · ${c.type === "series" ? "Shows" : c.type === "movie" ? "Films" : esc(c.type)}</span>`).join("")}</div>` : ""}
  </li>`).join("");
  ul.querySelectorAll("[data-move]").forEach(b => b.onclick = async () => { await call("POST", `/lander/api/addons/${encodeURIComponent(b.dataset.move)}/move`, { by: Number(b.dataset.by) }); await load(); });
  ul.querySelectorAll("[data-toggle]").forEach(b => b.onclick = async () => { const a = state.addons.find(x => x.id === b.dataset.toggle); await call("POST", `/lander/api/addons/${encodeURIComponent(a.id)}/enabled`, { enabled: !a.enabled }); await load(); });
  ul.querySelectorAll("[data-remove]").forEach(b => b.onclick = async () => { if (confirm("Remove this addon and its libraries?")) { await call("DELETE", `/lander/api/addons/${encodeURIComponent(b.dataset.remove)}`); await load(); } });
  ul.querySelectorAll(".chip[data-addon]").forEach(c => c.onclick = async () => {
    if (c.dataset.lib) await call("DELETE", `/lander/api/libraries/${c.dataset.lib}`);
    else await call("POST", "/lander/api/libraries", { addonId: c.dataset.addon, type: c.dataset.type, catalogId: c.dataset.cat });
    await load();
  });
}

function renderLibraries() {
  const ul = $("#libs");
  if (!state.libraries.length) { ul.innerHTML = `<li class="sub">No libraries yet. Choose catalogues under Addons.</li>`; return; }
  ul.innerHTML = state.libraries.map((l, i) => `<li><div class="row">
    <div class="grow"><input type="text" value="${esc(l.name)}" data-name="${l.id}"><div class="sub">${esc(l.addonName)} · ${l.count} titles${l.refreshed ? " · read " + new Date(l.refreshed).toLocaleString() : " · not read yet"}</div></div>
    <label style="margin:0">Keep</label><input type="number" min="20" max="2000" value="${l.limit}" data-limit="${l.id}">
    <button class="small" data-lmove="${l.id}" data-by="-1" ${i === 0 ? "disabled" : ""}>Up</button>
    <button class="small" data-lmove="${l.id}" data-by="1" ${i === state.libraries.length - 1 ? "disabled" : ""}>Down</button>
    <button class="small danger" data-lremove="${l.id}">Remove</button></div></li>`).join("");
  ul.querySelectorAll("[data-name]").forEach(i => i.onchange = async () => { await call("POST", `/lander/api/libraries/${i.dataset.name}`, { name: i.value }); await load(); });
  ul.querySelectorAll("[data-limit]").forEach(i => i.onchange = async () => { await call("POST", `/lander/api/libraries/${i.dataset.limit}`, { limit: Number(i.value) }); await load(); });
  ul.querySelectorAll("[data-lmove]").forEach(b => b.onclick = async () => { await call("POST", `/lander/api/libraries/${b.dataset.lmove}/move`, { by: Number(b.dataset.by) }); await load(); });
  ul.querySelectorAll("[data-lremove]").forEach(b => b.onclick = async () => { await call("DELETE", `/lander/api/libraries/${b.dataset.lremove}`); await load(); });
}

function renderRules() {
  const r = state.rules, order = r.order || {}, pick = r.pick || {};
  let rules = (order.sortRules || ["provider"]).slice();
  $("#custom").checked = !!order.customOrder;
  $("#maxres").value = pick.maxResolution || "";
  $("#perlimit").value = order.perProviderLimit || 0;
  $("#hdr").checked = !!pick.preferHDR;
  $("#nodv").checked = !!pick.avoidDolbyVision;
  $("#binge").checked = pick.preferBingeGroup !== false;
  const draw = () => {
    const all = state.sortRules;
    $("#rulebox").innerHTML = `<ul class="list">${rules.map((id, i) => { const d = all.find(x => x.id === id) || { label: id, hint: "" };
      return `<li><div class="row"><div class="grow"><span class="title">${i + 1}. ${esc(d.label)}</span><div class="sub">${esc(d.hint)}</div></div>
        <button class="small" data-up="${i}" ${i === 0 ? "disabled" : ""}>Up</button><button class="small" data-down="${i}" ${i === rules.length - 1 ? "disabled" : ""}>Down</button>
        <button class="small danger" data-drop="${i}">Remove</button></div></li>`; }).join("")}</ul>
      <div class="row"><select id="addrule" class="grow">${all.filter(x => !rules.includes(x.id)).map(x => `<option value="${x.id}">${esc(x.label)}</option>`).join("")}</select><button id="addrulebtn">Add rule</button></div>`;
    $("#rulebox").querySelectorAll("[data-up]").forEach(b => b.onclick = () => { const i = +b.dataset.up; [rules[i - 1], rules[i]] = [rules[i], rules[i - 1]]; draw(); });
    $("#rulebox").querySelectorAll("[data-down]").forEach(b => b.onclick = () => { const i = +b.dataset.down; [rules[i + 1], rules[i]] = [rules[i], rules[i + 1]]; draw(); });
    $("#rulebox").querySelectorAll("[data-drop]").forEach(b => b.onclick = () => { rules.splice(+b.dataset.drop, 1); draw(); });
    if ($("#addrulebtn")) $("#addrulebtn").onclick = () => { const v = $("#addrule").value; if (v) { rules.push(v); draw(); } };
    $("#rulebox").style.display = $("#custom").checked ? "" : "none";
  };
  $("#custom").onchange = draw;
  draw();
  $("#saverules").onclick = async () => {
    const newOrder = Object.assign({}, order, { customOrder: $("#custom").checked, sortRules: rules, perProviderLimit: Number($("#perlimit").value) || 0 });
    const newPick = Object.assign({}, pick, { preferHDR: $("#hdr").checked, avoidDolbyVision: $("#nodv").checked, preferBingeGroup: $("#binge").checked });
    if ($("#maxres").value) newPick.maxResolution = $("#maxres").value; else delete newPick.maxResolution;
    try { await call("POST", "/lander/api/rules", { order: newOrder, pick: newPick }); say($("#rulemsg"), "Saved. Sources are found again with the new rules.", true); }
    catch (e) { say($("#rulemsg"), e.message); }
  };
}

function renderUsers() {
  $("#users").innerHTML = state.users.map(u => `<li><div class="row"><div class="grow"><span class="title">${esc(u.name)}</span>${u.isAdmin ? '<span class="badge">admin</span>' : ""}
    <div class="sub">${u.lastLogin ? "Last signed in " + new Date(u.lastLogin).toLocaleString() : "Never signed in"}</div></div>
    <button class="small" data-pw="${u.id}">New password</button><button class="small" data-admin="${u.id}">${u.isAdmin ? "Make ordinary" : "Make admin"}</button>
    <button class="small danger" data-del="${u.id}">Remove</button></div></li>`).join("");
  $("#users").querySelectorAll("[data-pw]").forEach(b => b.onclick = async () => { const p = prompt("New password"); if (p) { await call("POST", `/lander/api/users/${b.dataset.pw}`, { password: p }); say($("#umsg"), "Password changed; that user signs in again on every device.", true); } });
  $("#users").querySelectorAll("[data-admin]").forEach(b => b.onclick = async () => { const u = state.users.find(x => x.id === b.dataset.admin); try { await call("POST", `/lander/api/users/${u.id}`, { isAdmin: !u.isAdmin }); await load(); } catch (e) { say($("#umsg"), e.message); } });
  $("#users").querySelectorAll("[data-del]").forEach(b => b.onclick = async () => { if (confirm("Remove this user and everything they watched?")) { try { await call("DELETE", `/lander/api/users/${b.dataset.del}`); await load(); } catch (e) { say($("#umsg"), e.message); } } });
}

start();
</script>
</body>
</html>
"""#
}
