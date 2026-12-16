import * as THREE from 'three';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';

// ───────────────────────── palette ─────────────────────────
const PHASE = {
  idle:       { c: '#5fb6cc', e: 0.25, label: 'Standing by' },
  thinking:   { c: '#4de8ff', e: 1.0,  label: 'Reasoning' },
  working:    { c: '#ffb02e', e: 0.85, label: 'Running tools' },
  observing:  { c: '#7cf3ff', e: 0.7,  label: 'Looking at the screen' },
  browsing:   { c: '#b48cff', e: 0.8,  label: 'Driving the browser' },
  chrome:     { c: '#9e73ff', e: 1.1,  label: 'Using your Chrome' },
  operating:  { c: '#c77dff', e: 0.9,  label: 'Operating an app in the background' },
  arming:     { c: '#ff8a1f', e: 2.2,  label: 'Requesting the screen' },
  control:    { c: '#ff3b30', e: 1.5,  label: 'Controlling your mouse & keyboard' },
  waiting:    { c: '#ff4fd8', e: 0.35, label: 'Waiting on you' },
  compacting: { c: '#6aa8ff', e: 1.2,  label: 'Compacting context' },
  agents:     { c: '#b48cff', e: 0.7,  label: 'Reply finished, helpers still running' },
  done:       { c: '#4dff9e', e: 0.3,  label: 'Task complete' },
  error:      { c: '#ff3b30', e: 0.5,  label: 'Turn failed' },
  ended:      { c: '#56707a', e: 0.1,  label: 'Offline' },
};
const KIND = {
  takeover: '#ff3b30', appControl: '#c77dff', observe: '#7cf3ff', release: '#4dff9e', access: '#ff4fd8',
  browser: '#b48cff', chrome: '#9e73ff', agent: '#9d7bff', ask: '#ff4fd8', plan: '#ff4fd8', shell: '#ffb02e', edit: '#ffd166',
  read: '#8ecae6', search: '#4de8ff', web: '#4cc9f0', skill: '#a0ff6b', mcp: '#2ee6c5', other: '#8aa4ad',
};
const EVC = {
  PROMPT: '#ffffff', DONE: '#4dff9e', ASK: '#ff4fd8', NOTE: '#ff4fd8', ARMING: '#ff8a1f', CONTROL: '#ff3b30',
  RELEASED: '#4dff9e', BLOCKED: '#ff3b30', FAIL: '#ff3b30', DENIED: '#ff3b30', 'AGENT+': '#b48cff', 'AGENT✓': '#4dff9e',
  CHROME: '#9e73ff', 'CHROME✓': '#4dff9e', START: '#4de8ff', END: '#56707a', COMPACT: '#6aa8ff', EVENT: '#8aa4ad', 'TASK+': '#ffb02e', 'TASK✓': '#4dff9e',
};

// ───────────────────────── state ─────────────────────────
let snap = null;
const RC = Object.assign({ size: 100, glow: 100, motion: 100, off: false }, JSON.parse(localStorage.getItem('reactor') || '{}'));
let feedItems = [];
let clockSkew = 0;
const $ = (id) => document.getElementById(id);
/** Replace an element's content only when it actually changed. Rewriting identical content restarts animations (blinking). */
const setHTML = (el, html) => { if (el && el.__html !== html) { el.innerHTML = html; el.__html = html; } };
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const now = () => Date.now() + clockSkew;
const dur = (ms) => {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m ${String(s % 60).padStart(2, '0')}s`;
  return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
};
const hhmmss = (t) => new Date(t).toTimeString().slice(0, 8);

// ───────────────────────── 3D scene ─────────────────────────
const canvas = $('gl');
const renderer = new THREE.WebGLRenderer({ canvas, antialias: true, powerPreference: 'high-performance' });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.setClearColor(0x02070b, 1);
const scene = new THREE.Scene();
scene.fog = new THREE.FogExp2(0x02070b, 0.03);
const camera = new THREE.PerspectiveCamera(42, 1, 0.1, 200);
camera.position.set(0, 1.1, 10.5);
const composer = new EffectComposer(renderer);
composer.addPass(new RenderPass(scene, camera));
const bloom = new UnrealBloomPass(new THREE.Vector2(1, 1), 0.8, 0.45, 0.12);
composer.addPass(bloom);
composer.addPass(new OutputPass());

const tinted = [];          // materials that follow the phase colour
const accent = new THREE.Color(PHASE.idle.c);
const target = new THREE.Color(PHASE.idle.c);
const white = new THREE.Color('#cfefff');
function mat(color, opacity, follow = true) {
  const m = new THREE.MeshBasicMaterial({ color, transparent: true, opacity, blending: THREE.AdditiveBlending, side: THREE.DoubleSide, depthWrite: false });
  if (follow) tinted.push({ m, mix: 1 });
  return m;
}
function lineMat(color, opacity, follow = true, mix = 1) {
  const m = new THREE.LineBasicMaterial({ color, transparent: true, opacity, blending: THREE.AdditiveBlending, depthWrite: false });
  if (follow) tinted.push({ m, mix });
  return m;
}

const rig = new THREE.Group();          // tilted reactor
rig.rotation.x = -0.42;
scene.add(rig);

function arcRing(r, w, segs, gap, opacity, follow = true) {
  const g = new THREE.Group();
  const step = (Math.PI * 2) / segs;
  const m = mat(follow ? accent : white, opacity, follow);
  for (let i = 0; i < segs; i++) g.add(new THREE.Mesh(new THREE.RingGeometry(r, r + w, 24, 1, i * step, step * (1 - gap)), m));
  return g;
}
function tickRing(r, n, len, opacity, every = 5) {
  const pts = [];
  for (let i = 0; i < n; i++) {
    const a = (i / n) * Math.PI * 2, l = i % every === 0 ? len * 2.2 : len;
    pts.push(Math.cos(a) * r, Math.sin(a) * r, 0, Math.cos(a) * (r + l), Math.sin(a) * (r + l), 0);
  }
  const geo = new THREE.BufferGeometry();
  geo.setAttribute('position', new THREE.Float32BufferAttribute(pts, 3));
  return new THREE.LineSegments(geo, lineMat(accent, opacity, true, 0.7));
}
function circle(r, opacity, follow = true, mix = 1) {
  const pts = [];
  for (let i = 0; i <= 256; i++) { const a = (i / 256) * Math.PI * 2; pts.push(new THREE.Vector3(Math.cos(a) * r, Math.sin(a) * r, 0)); }
  return new THREE.Line(new THREE.BufferGeometry().setFromPoints(pts), lineMat(follow ? accent : white, opacity, follow, mix));
}

// core
const coreGlow = new THREE.Mesh(new THREE.SphereGeometry(0.34, 32, 32), mat(accent, 0.8));
const coreShell = new THREE.Mesh(new THREE.IcosahedronGeometry(0.78, 1), new THREE.MeshBasicMaterial({ color: accent, wireframe: true, transparent: true, opacity: 0.55, blending: THREE.AdditiveBlending }));
tinted.push({ m: coreShell.material, mix: 1 });
const coreCage = new THREE.Mesh(new THREE.IcosahedronGeometry(1.02, 0), new THREE.MeshBasicMaterial({ color: white, wireframe: true, transparent: true, opacity: 0.12, blending: THREE.AdditiveBlending }));
scene.add(coreGlow, coreShell, coreCage);

// rings (each: [object, base speed])
const rings = [
  [arcRing(1.35, 0.05, 3, 0.18, 0.85), 0.6],
  [arcRing(1.55, 0.015, 48, 0.45, 0.6), -0.25],
  [tickRing(1.78, 120, 0.06, 0.55), 0.08],
  [arcRing(2.05, 0.11, 7, 0.35, 0.35), -0.35],
  [circle(2.32, 0.35), 0],
  [arcRing(2.45, 0.025, 2, 0.55, 0.9), 0.9],
  [tickRing(2.75, 72, 0.1, 0.35, 6), -0.05],
  [arcRing(3.05, 0.012, 90, 0.5, 0.35, false), 0.12],
  [circle(3.4, 0.16, false), 0],
  [arcRing(3.55, 0.06, 4, 0.7, 0.4), -0.18],
];
rings.forEach(([o]) => rig.add(o));

// gyroscope rings for "thinking"
const gyros = [0, 1, 2].map((i) => {
  const g = circle(1.15 + i * 0.08, 0.5);
  g.rotation.set(Math.PI / 2 * (i === 1 ? 1 : 0.3), i * 1.1, 0);
  scene.add(g);
  return g;
});

// floor grid
const polar = new THREE.PolarGridHelper(9, 24, 12, 96, 0x0b3a4a, 0x0b3a4a);
polar.position.y = -2.6;
polar.material.transparent = true; polar.material.opacity = 0.5;
scene.add(polar);

// particle field
function makeField(n, rMin, rMax, flat, size, opacity) {
  const pos = new Float32Array(n * 3);
  for (let i = 0; i < n; i++) {
    const r = rMin + Math.pow(Math.random(), 0.8) * (rMax - rMin);
    const a = Math.random() * Math.PI * 2;
    const y = (Math.random() - 0.5) * flat * (1 - (r - rMin) / (rMax - rMin + 0.01) * 0.5);
    pos.set([Math.cos(a) * r, y, Math.sin(a) * r], i * 3);
  }
  const geo = new THREE.BufferGeometry();
  geo.setAttribute('position', new THREE.BufferAttribute(pos, 3));
  const m = new THREE.PointsMaterial({ color: accent, size, transparent: true, opacity, blending: THREE.AdditiveBlending, depthWrite: false, sizeAttenuation: true });
  tinted.push({ m, mix: 0.6 });
  return new THREE.Points(geo, m);
}
const galaxy = makeField(2600, 1.4, 8.5, 0.9, 0.035, 0.75);
const halo = makeField(900, 0.9, 1.3, 2.2, 0.03, 0.9);
scene.add(galaxy, halo);

// comets + shockwaves
const comets = [];
const waves = [];
const cometGeo = new THREE.SphereGeometry(0.05, 8, 8);
function spawnComet(color) {
  const a = Math.random() * Math.PI * 2;
  const from = new THREE.Vector3(Math.cos(a) * 7.5, (Math.random() - 0.3) * 3, Math.sin(a) * 4 - 1);
  const mid = from.clone().multiplyScalar(0.45).add(new THREE.Vector3(0, 1.4, 0));
  const curve = new THREE.QuadraticBezierCurve3(from, mid, new THREE.Vector3());
  const m = new THREE.MeshBasicMaterial({ color, transparent: true, blending: THREE.AdditiveBlending, depthWrite: false });
  const head = new THREE.Mesh(cometGeo, m);
  const trailPts = curve.getPoints(40);
  const trail = new THREE.Line(new THREE.BufferGeometry().setFromPoints(trailPts), new THREE.LineBasicMaterial({ color, transparent: true, opacity: 0, blending: THREE.AdditiveBlending }));
  trail.geometry.setDrawRange(0, 0);
  scene.add(head, trail);
  comets.push({ head, trail, curve, t: 0, color, speed: 0.9 + Math.random() * 0.4 });
  if (comets.length > 40) killComet(comets.shift());
}
function killComet(c) { scene.remove(c.head, c.trail); c.head.material.dispose(); c.trail.geometry.dispose(); c.trail.material.dispose(); }
function spawnWave(color, big = false) {
  const m = new THREE.Mesh(new THREE.RingGeometry(0.98, 1, 96), new THREE.MeshBasicMaterial({ color, transparent: true, opacity: 0.9, blending: THREE.AdditiveBlending, side: THREE.DoubleSide, depthWrite: false }));
  rig.add(m);
  waves.push({ m, t: 0, max: big ? 6 : 3.8 });
}

// session nodes + subagent satellites
const nodes = new Map();   // key -> {group, mesh, ring, color, born, gone}
const nodeGeo = new THREE.OctahedronGeometry(0.16, 0);
const satGeo = new THREE.OctahedronGeometry(0.08, 0);
function upsertNode(key, color, isAgent) {
  let n = nodes.get(key);
  if (!n) {
    const mesh = new THREE.Mesh(isAgent ? satGeo : nodeGeo, new THREE.MeshBasicMaterial({ color, wireframe: !isAgent, transparent: true, blending: THREE.AdditiveBlending }));
    const glow = new THREE.Mesh(new THREE.SphereGeometry(isAgent ? 0.045 : 0.07, 12, 12), new THREE.MeshBasicMaterial({ color, transparent: true, blending: THREE.AdditiveBlending }));
    const g = new THREE.Group(); g.add(mesh, glow);
    scene.add(g);
    n = { g, mesh, glow, color: new THREE.Color(color), isAgent, phase: Math.random() * Math.PI * 2, alive: true, fade: 1 };
    nodes.set(key, n);
    spawnWave(color);
  }
  n.color.set(color); n.alive = true;
  return n;
}

let energy = PHASE.idle.e;
let targetEnergy = energy;
let mx = 0, my = 0;
addEventListener('pointermove', (e) => { mx = e.clientX / innerWidth - 0.5; my = e.clientY / innerHeight - 0.5; });

function resize() {
  const w = innerWidth, h = innerHeight;
  renderer.setSize(w, h, false);
  composer.setSize(w, h);
  bloom.setSize(w, h);
  camera.aspect = w / h;
  // Center the reactor in the free area between the side columns, the top bar and the bottom panels.
  const bottom = parseFloat(getComputedStyle(document.body).getPropertyValue('--bottom')) || 118;
  const rw = $('rightcol').getBoundingClientRect().width, lw = document.querySelector('.left').getBoundingClientRect().width;
  camera.setViewOffset(w, h, (rw - lw) / 2, (bottom + 14 - 64) / 2 + 40, w, h);
  // Lanes fill the window: no room left for the reactor and its readout, so hide them (status stays in the top bar).
  document.body.classList.toggle('no-center', w - rw - lw - 28 < 320);
  // The bottom strip (screen control, timeline, tool mix) sits left of the feed. When the feed is so wide that the strip
  // would be too narrow to read, it runs along the whole bottom instead, so it never disappears.
  document.body.classList.toggle('full-bottom', w - rw - 40 < 700);
  camera.zoom = RC.size / 100;
  camera.updateProjectionMatrix();
  sizeCanvas($('lanes')); sizeCanvas($('spark'));
}
addEventListener('resize', resize);

const clock = new THREE.Clock();
let mt = 0;
function frame() {
  if (RC.off) { clock.getDelta(); setTimeout(() => requestAnimationFrame(frame), 250); return; }
  const rdt = Math.min(clock.getDelta(), 0.05);
  const dt = rdt * (RC.motion / 100);       // animation time follows the MOTION slider
  mt += dt;
  const t = mt;
  energy += (targetEnergy - energy) * Math.min(1, rdt * 2.5);
  accent.lerp(target, Math.min(1, rdt * 3));
  for (const { m, mix } of tinted) {
    if (m.color !== accent) m.color.copy(white).lerp(accent, mix);
  }
  const ph = snap?.phase ?? 'idle';
  const e = energy;
  rings.forEach(([o, s], i) => { o.rotation.z += dt * s * (0.35 + e * 1.4) * (ph === 'arming' && i % 2 ? -2 : 1); });
  coreShell.rotation.x += dt * 0.3 * (0.5 + e); coreShell.rotation.y += dt * 0.45 * (0.5 + e);
  coreCage.rotation.y -= dt * 0.15 * (0.5 + e); coreCage.rotation.z += dt * 0.05;
  const beat = ph === 'waiting' ? 0.5 + 0.5 * Math.sin(t * 2.2) : ph === 'arming' ? 0.5 + 0.5 * Math.sin(t * 16) : ph === 'control' ? 0.5 + 0.5 * Math.sin(t * 7) : 0.5 + 0.5 * Math.sin(t * (1.5 + e * 3));
  coreGlow.scale.setScalar(0.85 + beat * 0.25 * (0.4 + e * 0.5));
  coreGlow.material.opacity = 0.55 + beat * 0.45;
  gyros.forEach((g, i) => {
    const on = ph === 'thinking' || ph === 'compacting' ? 1 : ph === 'arming' ? 1 : 0.0;
    g.material.opacity += ((on ? 0.55 : 0.0) - g.material.opacity) * dt * 3;
    g.rotation.x += dt * (0.8 + i * 0.4) * (0.4 + e); g.rotation.y += dt * (0.5 - i * 0.3) * (0.4 + e);
  });
  galaxy.rotation.y += dt * 0.03 * (0.3 + e);
  halo.rotation.y -= dt * 0.4 * (0.3 + e); halo.rotation.x += dt * 0.1;
  bloom.strength = (0.62 + e * 0.22 + (ph === 'arming' ? beat * 0.8 : 0)) * (RC.glow / 100);

  for (let i = comets.length - 1; i >= 0; i--) {
    const c = comets[i];
    c.t += dt * c.speed;
    const k = Math.min(1, c.t);
    c.head.position.copy(c.curve.getPoint(k));
    const n = Math.floor(k * 40);
    c.trail.geometry.setDrawRange(Math.max(0, n - 14), Math.min(14, n));
    c.trail.material.opacity = 0.8 * (1 - k * 0.5);
    if (k >= 1) { spawnWave(c.color); killComet(c); comets.splice(i, 1); }
  }
  for (let i = waves.length - 1; i >= 0; i--) {
    const w = waves[i];
    w.t += dt * 1.4;
    const s = 1.2 + w.t * w.max;
    w.m.scale.setScalar(s);
    w.m.material.opacity = Math.max(0, 0.8 * (1 - w.t));
    if (w.t >= 1) { rig.remove(w.m); w.m.geometry.dispose(); w.m.material.dispose(); waves.splice(i, 1); }
  }
  // orbiting session nodes / satellites
  let si = 0, ai = 0;
  for (const [key, n] of nodes) {
    n.fade += ((n.alive ? 1 : 0) - n.fade) * dt * 2;
    if (!n.alive && n.fade < 0.02) { scene.remove(n.g); nodes.delete(key); continue; }
    const r = n.isAgent ? 1.9 + (ai++ % 4) * 0.18 : 4.15;
    const sp = n.isAgent ? 0.6 : 0.12;
    n.phase += dt * sp * (0.4 + e);
    const a = n.phase + (n.isAgent ? 0 : si++ * 2.1);
    const p = new THREE.Vector3(Math.cos(a) * r, Math.sin(a) * r, 0).applyEuler(rig.rotation);
    if (n.isAgent) p.y += Math.sin(a * 2) * 0.35;
    n.g.position.copy(p);
    n.mesh.rotation.x += dt * 2; n.mesh.rotation.y += dt * 1.5;
    n.mesh.material.color.copy(n.color); n.glow.material.color.copy(n.color);
    n.mesh.material.opacity = n.fade; n.glow.material.opacity = n.fade;
  }
  camera.position.x += (mx * 1.6 - camera.position.x) * dt * 1.5;
  camera.position.y += (1.1 - my * 1.0 - camera.position.y) * dt * 1.5;
  camera.lookAt(0, 0, 0);
  composer.render();
  requestAnimationFrame(frame);
}

// ───────────────────────── 2D panels ─────────────────────────
function sizeCanvas(c) {
  const r = c.getBoundingClientRect();
  c.width = Math.max(1, r.width * devicePixelRatio);
  c.height = Math.max(1, r.height * devicePixelRatio);
}

const ACTIVE = new Set(['thinking', 'working', 'observing', 'browsing', 'chrome', 'operating', 'arming', 'control', 'waiting', 'compacting', 'agents']);
const IDLE_AFTER = 30 * 60000;   // a chat with no activity for 30 minutes is history: its lane and card are hidden
const AGENT_AFTER = 120000;      // a finished subagent's lane goes 2 minutes after it finishes
/** Lanes you closed with ×: key -> time closed. A closed lane stays hidden until that chat or agent does something new. */
const closed = new Map(Object.entries(JSON.parse(localStorage.getItem('closedLanes') || '{}')));
const saveClosed = () => localStorage.setItem('closedLanes', JSON.stringify(Object.fromEntries(closed)));
/** Newest thing that happened on a lane (feed line, or the subagent's own last event). */
const laneActivity = (key, a) => Math.max((laneFeeds.get(key) || []).reduce((m, f) => Math.max(m, f.t), 0), a ? (a.lastEvent || 0) : 0);
const pinned = new Set();        // chats you asked to see anyway (click its session card)
let showIdle = false;            // list idle chats on the left too (click "idle chats hidden")
/** Time since the chat last did anything (tool, prompt, reply, narration). */
const idleFor = (s) => now() - Math.max(s.lastEvent || 0, s.narrationAt || 0);
/** Idle for 30+ minutes, even if it still claims to be thinking (an interrupted turn). A chat waiting on you never counts as idle. */
const isStale = (s) => s.phase !== 'waiting' && idleFor(s) >= IDLE_AFTER;
const isLive = (s) => ACTIVE.has(s.phase) && !isStale(s);
/** Nothing to show: on standby (no turn since the HUD started) or nothing in its feed. Comes back as soon as it starts working. */
const isDormant = (s) => !ACTIVE.has(s.phase) && (s.phase === 'idle' || s.phase === 'ended' || !(laneFeeds.get(s.id + '|main') || []).length);
/** Hidden from the lanes and the session list: idle 30+ min, or dormant. */
const isHidden = (s) => isStale(s) || isDormant(s);
const laneShown = (s) => pinned.has(s.id) || !isHidden(s);
const ago = (ms) => ms < 60000 ? `${Math.floor(ms / 1000)}s ago` : ms < 3600000 ? `${Math.floor(ms / 60000)}m ago` : `${Math.floor(ms / 3600000)}h ${Math.floor((ms % 3600000) / 60000)}m ago`;
/** The chat's own name (saved title or first message); the folder name if the app has not seen it yet. */
const chatName = (s) => s.chatTitle || s.name;
/** Context in use, like the Claude app's Context panel: tokens used of the usable window (the auto-compact point when it is
 *  below the model's window). Tokens come from whichever reading is newest, the usage mod or the transcript's last reply;
 *  the window only from the mod (it is not guessed). */
const ctxInfo = (s) => {
  const c = s.usage?.context;
  const fromMod = c && c.tokens > 0 ? c.tokens : 0;
  const used = s.tokens > 0 && (!fromMod || (s.tokensAt || 0) > (s.usageAt || 0)) ? s.tokens : fromMod;
  if (!used) return null;
  const limit = c ? (c.autocompactAt && (!c.window || c.autocompactAt < c.window) ? c.autocompactAt : c.window) || 0 : 0;
  return { used, limit, pct: limit ? Math.round((used / limit) * 100) : null };
};
const fmtTok = (n) => n >= 999500 ? (n / 1e6).toFixed(n >= 1e7 ? 0 : 1).replace(/\.0$/, '') + 'M' : n >= 1000 ? Math.round(n / 1000) + 'K' : String(n);
/** "128K / 400K · 32%" (or "128K tokens" when the window is unknown). */
const ctxText = (x) => x.limit ? `${fmtTok(x.used)} / ${fmtTok(x.limit)} · ${x.pct}%` : `${fmtTok(x.used)} tokens`;
/** One lane's context row: label, numbers and a bar. */
const ctxRow = (s) => {
  const x = ctxInfo(s); if (!x) return '';
  const col = x.pct != null ? pctColor(x.pct) : '#7fe9ff';
  const bar = x.pct != null ? `<div class="cx-bar"><i style="width:${Math.min(100, x.pct)}%;background:${col};box-shadow:0 0 8px ${col}"></i></div>` : '';
  return `<div class="cx"><span class="cx-l">CONTEXT</span><b style="color:${col}">${ctxText(x)}</b>${bar}</div>`;
};
/** What the session is doing right now, in plain words. */
const doingNow = (s) => s.phase === 'waiting' ? '⚑ ' + (s.waitReason || 'Waiting for your response')
  : s.phase === 'agents' ? `⧗ Waiting on ${s.waitingOn || 'helpers'}`
  : '▶ ' + (s.tool ? describe(s.tool, s.detail, s.kind).text : (PHASE[s.phase] ?? PHASE.idle).label);
/** Status line for a chat: what it does now and for how long (for "waiting on agents": since its own reply finished). */
const statusLine = (s, live, doneWord) => live
  ? (s.phase === 'agents' ? `${doingNow(s)} · reply finished ${ago(now() - s.phaseSince)}` : `${doingNow(s)} · ${dur(now() - s.phaseSince)}${s.waitingOn ? ` · ${s.waitingOn} running` : ''}`)
  : isStale(s) ? `Idle · last activity ${ago(idleFor(s))}`
  : s.phase === 'done' ? `✓ ${doneWord} ${doneWord === 'Done' ? ago(now() - s.phaseSince) : dur(now() - s.phaseSince) + ' ago'}` : (PHASE[s.phase] ?? PHASE.idle).label;
/** How a subagent ended, in plain words. */
const endWords = (r) => !r ? 'Finished' : r === 'lost' ? 'Stopped reporting' : r === 'chat restarted' ? 'Stopped: chat restarted'
  : r === 'chat closed' ? 'Stopped: chat closed' : r === 'killed' || r === 'stopped' ? 'Stopped' : r === 'failed' || r === 'error' ? 'Failed' : r.charAt(0).toUpperCase() + r.slice(1);

/** Compact session cards: live ones first and bright, finished ones dimmed below. */
function renderSessions() {
  const box = $('sessions');
  const all = (snap?.sessions ?? []).filter((s) => s.phase !== 'ended' || now() - s.lastEvent < 60000)
    .sort((a, b) => (isLive(b) - isLive(a)) || (isStale(a) - isStale(b)) || (rank(b.phase) - rank(a.phase)) || (b.lastEvent - a.lastEvent));
  const stale = all.filter((s) => isHidden(s) && !pinned.has(s.id));
  const list = showIdle ? all : all.filter((s) => !stale.includes(s));
  const more = stale.length ? `<div class="sess-more" data-more>${stale.length} idle or empty chat${stale.length > 1 ? 's' : ''} hidden · <b>${showIdle ? 'hide' : 'show'}</b></div>` : '';
  const ALERT = ['arming', 'control'];   // only screen takeover flashes; everything else stays steady
  // empty states
  if (!list.length) {
    setHTML(box, more ? `<div class="empty">Nothing running right now.</div>${more}` : `<div class="empty">NO LIVE SESSIONS<br><br>Every Claude Code session on this Mac reports here through
      <b>hooks</b>: tool calls, thinking, permission prompts, subagents and screen control arrive as they happen.<br><br>
      Nothing here costs tokens. Start or continue a Claude session to light it up.</div>`);
    return;
  }
  if (box.__html !== undefined) { box.innerHTML = ''; box.__html = undefined; }   // leaving an empty state
  const want = new Set(list.map((s) => s.id));
  for (const el of [...box.children]) if (!el.classList.contains('sess-more') && !want.has(el.dataset.sid)) el.remove();
  list.forEach((s, i) => {
    let el = box.querySelector(`.sess[data-sid="${CSS.escape(s.id)}"]`);
    if (!el) {
      el = document.createElement('div');
      el.dataset.sid = s.id;
      el.innerHTML = '<div class="sess-h"></div><div class="sess-now"></div><div class="sess-sub"></div><div class="agents"></div>';
    }
    const cards = box.querySelectorAll('.sess');
    if (cards[i] !== el) box.insertBefore(el, cards[i] || box.querySelector('.sess-more'));
    const P = PHASE[s.phase] ?? PHASE.idle;
    const live = isLive(s);
    const line = statusLine(s, live, 'Done');
    const cx = ctxInfo(s);
    const sub = [esc(s.app && s.app !== s.name ? `${s.app} · ${s.name}` : s.name), cx ? `<span class="cx-s" style="color:${cx.pct != null ? pctColor(cx.pct) : '#7fe9ff'}">${ctxText(cx)}</span>` : '',
      s.usage?.costUsd != null ? '$' + Number(s.usage.costUsd).toFixed(2) : '', `${s.toolCount} tools`].filter(Boolean).join(' · ');
    const run = (s.agents || []).filter((a) => !a.ended), cmds = (s.tasks || []).filter((t) => !t.ended);
    const agents = run.slice(-3).map((a) =>
      `<div class="agent"><i></i><span class="t">${esc(a.type)}</span><span class="d">${esc(a.desc)}</span></div>`).join('')
      + (run.length > 3 ? `<div class="agent more">+${run.length - 3} more agent${run.length - 3 > 1 ? 's' : ''}</div>` : '')
      + cmds.slice(-2).map((t) => `<div class="agent cmd"><i></i><span class="t">command</span><span class="d">${esc(t.label)}</span></div>`).join('');
    const shown = laneShown(s), pin = pinned.has(s.id);
    const tip = pin ? 'Lane pinned: click to let it hide again' : shown ? 'Click to keep its lane showing' : 'Lane hidden: click to show it';
    const cls = `sess ${live ? 'live' : 'idle'} ${isStale(s) ? 'stale' : ''} ${ALERT.includes(s.phase) ? 'hot' : ''} ${pin ? 'pinned' : ''}`;
    if (el.className !== cls) el.className = cls;
    if (el.style.getPropertyValue('--c') !== P.c) el.style.setProperty('--c', P.c);
    const title = `${tip} · ${s.cwd}`;
    if (el.title !== title) el.title = title;
    setHTML(el.children[0], `<i class="dot"></i><div class="sess-name">${esc(chatName(s))}</div><div class="sess-phase">${esc(s.title)}</div>`);
    setHTML(el.children[1], `${esc(line)}${!shown ? ' · <span class="lane-off">hidden</span>' : pin ? ' · <span class="lane-pin">pinned</span>' : ''}`);
    setHTML(el.children[2], sub);
    setHTML(el.children[3], agents);
  });
  let m = box.querySelector('.sess-more');
  if (more) {
    if (!m) { m = document.createElement('div'); m.className = 'sess-more'; m.dataset.more = '1'; box.appendChild(m); }
    setHTML(m, more.replace(/^<div[^>]*>|<\/div>$/g, ''));
  } else m?.remove();
}

/** Level colour: green while there is room, then yellow, amber and red as it fills. */
const pctColor = (p) => p >= 90 ? '#ff3b3b' : p >= 75 ? '#ff9a1f' : p >= 50 ? '#ffe03a' : '#3dff8f';
const clockTime = (iso) => { const d = new Date(iso); return isNaN(d) ? '' : d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }); };

function renderLimits() {
  const L = snap?.limits ?? [];
  const name = { five_hour: '5-HOUR', seven_day: 'WEEK', seven_day_opus: 'WEEK · OPUS', seven_day_sonnet: 'WEEK · SONNET' };
  // Total context in use across the chats on screen (each chat's latest reading).
  const shown = (snap?.sessions ?? []).filter((s) => !isHidden(s) || pinned.has(s.id));
  const xs = shown.map(ctxInfo).filter(Boolean);
  const tot = xs.reduce((a, x) => a + x.used, 0);
  const tok = xs.length ? `<div class="lim tok" title="Tokens in context, summed over the ${xs.length} chat${xs.length > 1 ? 's' : ''} on screen">
      <div><b>${fmtTok(tot)}</b><span>TOKENS<em> · ${xs.length} chat${xs.length > 1 ? 's' : ''}</em></span></div></div>` : '';
  setHTML($('limits'), tok + L.map((l) => {
    const p = Math.round(l.percentUsed), col = pctColor(p), C = 2 * Math.PI * 12;
    return `<div class="lim" style="--lc:${col}" title="${esc(l.kind)}${l.resetsAt ? ' · resets ' + clockTime(l.resetsAt) : ''}"><svg viewBox="0 0 30 30"><circle class="bg" cx="15" cy="15" r="12"/><circle cx="15" cy="15" r="12" stroke="${col}" stroke-dasharray="${C}" stroke-dashoffset="${C * (1 - p / 100)}" style="filter:drop-shadow(0 0 4px ${col})"/></svg>
      <div><b style="color:${col}">${p}%</b><span>${name[l.kind] ?? esc(l.kind.replace(/_/g, ' ').toUpperCase())}<em class="rs">${l.resetsAt ? ' · resets ' + clockTime(l.resetsAt) : ''}</em></span></div></div>`;
  }).join(''));
}

const laneKey = (f) => f.sid + '|' + (f.agentId || 'main');
const laneFeeds = new Map();   // laneKey -> items
function storeFeed(f) {
  const k = laneKey(f);
  if (!laneFeeds.has(k)) laneFeeds.set(k, []);
  const a = laneFeeds.get(k); a.push(f); if (a.length > 150) a.shift();
}

/** One lane per chat and one per subagent, side by side, in a fixed order:
 *  chats in the order they started, each followed by its own subagents. Lanes not in use hide (see laneShown). */
function activeLanes() {
  const out = [], seen = new Set();
  let shut = 0;
  const add = (L) => {
    if (seen.has(L.key)) return;   // one lane per chat / agent, however often it was started
    seen.add(L.key);
    const c = closed.get(L.key);
    if (c != null) {
      if (laneActivity(L.key, L.a) > c) { closed.delete(L.key); saveClosed(); }   // something new happened: it comes back
      else { shut++; return; }
    }
    out.push(L);
  };
  for (const s of snap?.sessions ?? []) {
    if (s.phase === 'ended' && now() - s.lastEvent > 30000) continue;
    if (laneShown(s)) add({ key: s.id + '|main', s, a: null, live: isLive(s) });
    for (const a of s.agents || []) if (!a.ended || now() - a.ended < AGENT_AFTER) add({ key: s.id + '|' + a.id, s, a, live: !a.ended });
  }
  // Forget closed lanes that would have gone anyway (finished long ago).
  for (const k of [...closed.keys()]) if (!seen.has(k) && now() - closed.get(k) > 6 * 3600000) closed.delete(k);
  activeLanes.closedCount = shut;
  return out;
}

/** Panel heading: which chat this is, what it is doing now (or that it finished), and where it runs. */
function laneHead(L) {
  const { s, a } = L;
  const P = PHASE[s.phase] ?? PHASE.idle;
  const items = laneFeeds.get(L.key) || [];
  const rate = items.filter((f) => f.t > now() - 60000).length;
  const x = `<button class="lx" data-close title="Close this lane. It comes back when this ${a ? 'agent' : 'chat'} does something new.">×</button>`;
  if (a) {
    const st = !a.ended ? `▶ ${a.last ? describe(a.last, a.lastDetail, '').text : 'Working'} · ${dur(now() - a.started)}`
      : `${a.endReason ? '■' : '✓'} ${endWords(a.endReason)} ${dur(now() - a.ended)} ago · ran ${dur(a.ended - a.started)}`;
    const chip = !a.ended ? 'RUNNING' : !a.endReason ? 'DONE' : a.endReason === 'lost' ? 'NO SIGNAL' : a.endReason === 'failed' ? 'FAILED' : 'STOPPED';
    return [`<i class="dot"></i><div class="ln"><small>SUBAGENT</small>${esc(a.type)}: ${esc(a.desc)}</div><div class="lp">${chip}</div>${x}`,
      `<span class="st">${esc(st)}</span><span class="in">in ${esc(chatName(s))} · ${a.tools} tools · ${rate}/m</span>`];
  }
  const st = statusLine(s, L.live, 'Finished');
  const where = s.app && s.app !== s.name ? `${s.app} · ${s.name}` : s.name;
  return [`<i class="dot"></i><div class="ln" title="${esc(s.cwd)}">${esc(chatName(s))}</div><div class="lp">${esc(s.title)}</div>${x}`,
    `<span class="st">${esc(st)}</span><span class="in">${esc(where)} · ${s.toolCount} tools · ${rate}/m</span>`, ctxRow(s)];
}

/** The newest line of a live panel is "now"; every other line is earlier. */
function markNow(el) {
  const live = el.classList.contains('live');
  el.querySelectorAll('.feed > .fi').forEach((r, i) => r.classList.toggle('now', live && i === 0));
}

function renderLanes() {
  const grid = $('laneGrid'), row = $('liveGrid');
  const lanes = activeLanes();
  $('laneCount').textContent = lanes.length;
  const nc = activeLanes.closedCount || 0;
  setHTML($('closedLink'), nc ? ` · ${nc} closed · <b>show</b>` : '');
  // The feed column widens with each lane (see --rw in hud.css); past what fits, the row scrolls sideways.
  const n = Math.max(1, lanes.length);
  if (String(n) !== document.documentElement.style.getPropertyValue('--n')) {
    document.documentElement.style.setProperty('--n', n);
    resize();
  }
  const want = new Set(lanes.map((l) => l.key));
  for (const el of [...grid.querySelectorAll('.lane:not(.lane-none)')]) if (!want.has(el.dataset.key)) el.remove();
  if (lanes.length) row.querySelector('.lane-none')?.remove();
  lanes.forEach((L, i) => {
    let el = row.querySelector(`.lane[data-key="${CSS.escape(L.key)}"]`);
    if (!el) {
      el = document.createElement('section');
      el.className = 'panel lane' + (L.a ? ' lane-agent' : '');
      el.dataset.key = L.key;
      el.innerHTML = '<div class="lh"><div class="lh1"></div><div class="lh2"></div><div class="lh3"></div></div><div class="feed"></div>';
      const items = laneFeeds.get(L.key) || [];
      el.querySelector('.feed').innerHTML = items.length ? items.slice(-80).reverse().map(feedRow).join('') : '<div class="lane-empty">No events yet on this line of work.</div>';
    }
    if (row.children[i] !== el) row.insertBefore(el, row.children[i] || null);
    const P = PHASE[L.s.phase] ?? PHASE.idle;
    const c = L.a ? (!L.a.ended ? '#b48cff' : L.a.endReason ? '#8aa4ad' : '#4dff9e') : P.c;
    if (el.style.getPropertyValue('--c') !== c) el.style.setProperty('--c', c);
    el.classList.toggle('live', L.live);
    el.classList.toggle('hot', !L.a && ['arming', 'control'].includes(L.s.phase));   // only screen takeover flashes
    const [h1, h2, h3 = ''] = laneHead(L);
    setHTML(el.querySelector('.lh1'), h1);
    setHTML(el.querySelector('.lh2'), h2);
    setHTML(el.querySelector('.lh3'), h3);
    markNow(el);
  });
  if (!lanes.length) {
    let none = row.querySelector('.lane-none');
    if (!none) { none = document.createElement('section'); none.className = 'panel lane lane-none'; row.appendChild(none); }
    setHTML(none, `<div class="lane-empty">${(snap?.sessions ?? []).length
      ? `Nothing running right now. A lane appears as soon as a chat starts working, and tucks itself away after 30 minutes without activity.<br><br>Click a session on the left to bring its lane back.${activeLanes.closedCount ? ' Lanes you closed come back with <b>show</b> above.' : ''}`
      : 'Each chat and subagent gets its own live lane here while it runs.'}</div>`);
  }
}

const ICON = { shell: '❯', edit: '✎', read: '≡', search: '⌕', web: '◍', agent: '◆', ask: '?', plan: '☰', skill: '✦', mcp: '⬡',
  takeover: '✋', appControl: '⧉', observe: '◎', browser: '◍', release: '↺', access: '⚿', other: '•' };
const host = (u) => { try { return new URL(u).host.replace(/^www\./, ''); } catch { return u; } };

/** Turn a tool call into plain English. Returns { text, code }: code is the technical bit, shown small and dim. */
function describe(label, detail, kind) {
  const d = detail || '';
  const [server, tool] = label.includes('·') ? label.split('·') : ['', label];
  switch (label) {
    case 'Bash': case 'PowerShell':
      return d.startsWith('$ ') ? { text: 'Running a command', code: d.slice(2) } : { text: d || 'Running a command', code: '' };
    case 'Read': return { text: `Reading ${d}`, code: '' };
    case 'Edit': case 'MultiEdit': return { text: `Editing ${d}`, code: '' };
    case 'Write': return { text: `Writing ${d}`, code: '' };
    case 'NotebookEdit': return { text: `Editing notebook ${d}`, code: '' };
    case 'Grep': return { text: 'Searching the code', code: d };
    case 'Glob': return { text: 'Finding files', code: d };
    case 'ToolSearch': return { text: 'Loading tools', code: '' };
    case 'WebFetch': return { text: `Reading ${d || 'a web page'}`, code: '' };
    case 'WebSearch': return { text: `Searching the web: ${d}`, code: '' };
    case 'Agent': case 'Task': return { text: `Delegating to a subagent: ${d}`, code: '' };
    case 'Skill': return { text: `Using the ${d} skill`, code: '' };
    case 'AskUserQuestion': return { text: `Asking you: ${d}`, code: '' };
    case 'ExitPlanMode': return { text: 'Plan ready for your review', code: '' };
    case 'TaskStop': return { text: 'Stopping a background task', code: '' };
  }
  if (server === 'computer') {
    const t = { screenshot: 'Looking at your screen', zoom: 'Zooming in on your screen', app_screenshot: 'Looking at an app', request_access: 'Asking for screen access',
      request_full_control: 'Asking to take the screen', release_full_control: 'Handing the screen back', open_application: 'Opening an app',
      list_apps: 'Checking which apps are open', type: 'Typing', key: 'Pressing keys', left_click: 'Clicking', double_click: 'Double-clicking',
      scroll: 'Scrolling', computer_batch: 'Using your mouse & keyboard', read_clipboard: 'Reading the clipboard', write_clipboard: 'Copying to the clipboard' }[tool];
    return { text: t || (kind === 'appControl' ? 'Operating an app in the background' : `Screen: ${tool.replace(/_/g, ' ')}`), code: t && d === tool ? '' : d };
  }
  if (server === 'chrome' || server === 'browser') {
    const where = d && /^https?:/.test(d) ? host(d) : d;
    const t = { navigate: 'Opening', computer: 'Using the browser', browser_batch: 'Using the browser', preview_start: 'Opening a preview', read_page: 'Reading the page', get_page_text: 'Reading the page', find: 'Looking for', form_input: 'Filling in a form', javascript_tool: 'Running a check in the page', screenshot: 'Looking at the page' }[tool];
    return { text: `${t || 'Browser: ' + tool.replace(/_/g, ' ')}${where && t !== 'Using the browser' && where.length < 60 ? ' ' + where : ''}`, code: '' };
  }
  if (server === 'ccd_turn') return { text: 'Updating the task list', code: '' };
  if (server) return { text: `${server}: ${tool.replace(/_/g, ' ')}`, code: d };
  return { text: label, code: d };
}

/** One feed line: time on the left, what happened on the right. */
function feedRow(f) {
  const t = `<span class="t">${hhmmss(f.t)}</span>`;
  if (f.ev === 'PROMPT') {
    return `<div class="fi prompt" style="--k:#ffffff">${t}<div class="b clamp"><span class="tag">${f.kind === 'user' ? 'YOU' : esc(f.label.toUpperCase())}</span>${esc(f.detail)}</div></div>`;
  }
  if (f.ev === 'SAY') {
    return `<div class="fi say" style="--k:#4de8ff">${t}<div class="b clamp"><span class="tag">CLAUDE</span>${esc(f.detail)}</div></div>`;
  }
  if (f.ev === 'DONE') {
    return `<div class="fi done" style="--k:#4dff9e">${t}<div class="b clamp"><span class="tag">✓ DONE</span>${esc(f.detail || 'Turn complete')}</div></div>`;
  }
  if (f.ev === 'TOOL') {
    const c = KIND[f.kind] ?? KIND.other;
    const { text, code } = describe(f.label, f.detail, f.kind);
    const who = !f.agentId && f.agent ? `<span class="s">${esc(f.agent)} · </span>` : '';
    return `<div class="fi tool one" style="--k:${c}">${t}<div class="b"><span class="ic">${ICON[f.kind] ?? '•'}</span>${who}${esc(text)}${code ? ` <code>${esc(code)}</code>` : ''}</div></div>`;
  }
  const c = EVC[f.ev] ?? '#8aa4ad';
  return `<div class="fi ev one" style="--k:${c}">${t}<div class="b"><span class="tag">${esc(f.ev)}</span>${esc(f.label)}${f.detail ? ` <i>· ${esc(f.detail)}</i>` : ''}</div></div>`;
}
function addFeed(f) {
  feedItems.push(f);
  if (feedItems.length > 400) feedItems.shift();
  storeFeed(f);
  const el = $('laneGrid').querySelector(`.lane[data-key="${CSS.escape(laneKey(f))}"]`);
  const lane = el?.querySelector('.feed');
  if (lane) {
    lane.querySelector('.lane-empty')?.remove();
    lane.insertAdjacentHTML('afterbegin', feedRow(f));
    // Only a line that just arrived slides in, once. Existing lines never replay it (that replay was the text blinking).
    const row = lane.firstElementChild; row.classList.add('new'); setTimeout(() => row.classList.remove('new'), 600);
    while (lane.children.length > 80) lane.lastChild.remove();
    markNow(el);
  } else if (snap) renderLanes();
  const color = f.ev === 'TOOL' ? (KIND[f.kind] ?? KIND.other) : (EVC[f.ev] ?? '#4de8ff');
  spawnComet(color);
  if (['ARMING', 'CONTROL', 'RELEASED', 'DONE', 'PROMPT', 'BLOCKED'].includes(f.ev)) spawnWave(color, true);
}

function drawSpark() {
  const c = $('spark'), g = c.getContext('2d');
  const W = c.width, H = c.height, dpr = devicePixelRatio;
  g.clearRect(0, 0, W, H);
  const bins = 60, span = 5 * 60000, end = now();
  const counts = new Array(bins).fill(0);
  for (const f of feedItems) { const k = Math.floor((f.t - (end - span)) / (span / bins)); if (k >= 0 && k < bins) counts[k]++; }
  const max = Math.max(4, ...counts);
  const bw = W / bins;
  const acc = getComputedStyle(document.body).getPropertyValue('--accent').trim() || '#4de8ff';
  counts.forEach((n, i) => {
    const h = (n / max) * (H - 8 * dpr);
    g.fillStyle = acc; g.globalAlpha = 0.25 + 0.75 * (i / bins);
    g.fillRect(i * bw + 1, H - h - 2 * dpr, bw - 2, h);
  });
  g.globalAlpha = 1;
  const lastMin = feedItems.filter((f) => f.t > end - 60000).length;
  $('rate').textContent = `${lastMin} ev/min`;
}

function drawLanes() {
  const c = $('lanes'), g = c.getContext('2d');
  const W = c.width, H = c.height, dpr = devicePixelRatio;
  g.clearRect(0, 0, W, H);
  const list = (snap?.sessions ?? []).slice(-6);
  const span = 15 * 60000, end = now(), start = end - span;
  const padL = 110 * dpr, padR = 10 * dpr, top = 10 * dpr, axis = 16 * dpr;
  const lanesH = H - top - axis;
  g.font = `${10 * dpr}px ui-monospace, Menlo`;
  g.textBaseline = 'middle';
  // grid
  for (let m = 0; m <= 15; m++) {
    const x = padL + ((W - padL - padR) * m) / 15;
    g.strokeStyle = m % 5 === 0 ? 'rgba(77,232,255,.22)' : 'rgba(77,232,255,.07)';
    g.beginPath(); g.moveTo(x, top); g.lineTo(x, top + lanesH); g.stroke();
    if (m % 5 === 0) { g.fillStyle = 'rgba(190,235,255,.45)'; g.fillText(m === 15 ? 'now' : `-${15 - m}m`, x - 10 * dpr, H - axis / 2); }
  }
  if (!list.length) { g.fillStyle = 'rgba(190,235,255,.35)'; g.fillText('waiting for sessions…', padL + 10 * dpr, top + lanesH / 2); return; }
  const lh = Math.min(22 * dpr, lanesH / list.length);
  list.forEach((s, i) => {
    const y = top + i * lh + lh * 0.18, h = lh * 0.64;
    g.fillStyle = 'rgba(216,246,255,.8)';
    const nm = chatName(s); g.fillText(nm.length > 14 ? nm.slice(0, 13) + '…' : nm, 8 * dpr, y + h / 2);
    g.fillStyle = 'rgba(255,255,255,.03)'; g.fillRect(padL, y, W - padL - padR, h);
    const hist = s.history || [];
    for (let k = 0; k < hist.length; k++) {
      const a = Math.max(start, hist[k].t), b = Math.min(end, k + 1 < hist.length ? hist[k + 1].t : end);
      if (b <= a) continue;
      const x0 = padL + ((a - start) / span) * (W - padL - padR), x1 = padL + ((b - start) / span) * (W - padL - padR);
      const col = (PHASE[hist[k].p] ?? PHASE.idle).c;
      g.fillStyle = col; g.globalAlpha = ['idle', 'done', 'ended'].includes(hist[k].p) ? 0.25 : 0.85;
      g.fillRect(x0, y, Math.max(1, x1 - x0), h);
      g.globalAlpha = 1;
    }
  });
  // now cursor
  g.strokeStyle = '#4de8ff'; g.shadowColor = '#4de8ff'; g.shadowBlur = 8;
  g.beginPath(); g.moveTo(W - padR, top); g.lineTo(W - padR, top + lanesH); g.stroke(); g.shadowBlur = 0;
}

function renderLegend() {
  const keys = ['thinking', 'working', 'agents', 'observing', 'browsing', 'chrome', 'operating', 'arming', 'control', 'waiting', 'done'];
  $('legend').innerHTML = keys.map((k) => `<span><i style="background:${PHASE[k].c}"></i>${k === 'agents' ? 'HELPERS' : k.toUpperCase()}</span>`).join('');
}

function renderMix() {
  const tot = {};
  for (const s of snap?.sessions ?? []) for (const [k, v] of Object.entries(s.kinds || {})) tot[k] = (tot[k] || 0) + v;
  const rows = Object.entries(tot).sort((a, b) => b[1] - a[1]).slice(0, 5);
  const sum = rows.reduce((a, [, v]) => a + v, 0);
  const max = Math.max(1, ...rows.map(([, v]) => v));
  $('toolTotal').textContent = `${Object.values(tot).reduce((a, b) => a + b, 0)} calls`;
  setHTML($('mix'), rows.length ? rows.map(([k, v]) => `<div class="mb"><span>${k.toUpperCase()}</span><span class="bar"><i style="width:${(v / max) * 100}%;background:${KIND[k] ?? KIND.other};box-shadow:0 0 8px ${KIND[k] ?? KIND.other}"></i></span><span class="n">${v}</span></div>`).join('')
    : '<div class="empty" style="padding:6px 0">No tool calls yet.</div>');
  void sum;
}

function renderScreen() {
  const p = $('screenPanel');
  const ctl = snap?.control ?? {}, gate = snap?.gate, set = snap?.settings ?? {};
  let state = 'safe', title = 'SCREEN IS YOURS', detail = 'Claude will warn you before it touches the mouse or keyboard.', count = '';
  if (!set.gate) { state = 'off'; title = 'GUARD OFF'; detail = 'Claude can take the screen without a countdown.'; }
  if (gate) {
    state = gate.userBusy ? 'busy' : 'arming';
    title = gate.userBusy ? 'LET GO OF THE MOUSE' : `TAKING SCREEN IN ${Math.ceil(gate.remaining)}`;
    detail = `${gate.session} wants ${gate.label}${gate.detail ? ` · ${gate.detail}` : ''}`;
    count = gate.userBusy ? '✋' : Math.ceil(gate.remaining);
  } else if (ctl.active) {
    state = 'control';
    const quiet = now() - ctl.lastActivity;
    title = ctl.executing ? 'CLAUDE HAS THE SCREEN' : 'CLAUDE HOLDING SCREEN';
    detail = ctl.executing ? `${ctl.session} · ${ctl.detail || ctl.label}` : `Between actions · hands off for ${Math.max(0, Math.ceil(ctl.hold - quiet / 1000))}s more`;
  } else if (snap?.chrome?.active) {
    const ch = snap.chrome;
    state = ch.arming ? 'arming' : 'chrome';
    title = ch.title || (ch.arming ? 'ABOUT TO USE CHROME' : 'CLAUDE IS USING CHROME');
    detail = `${ch.extension ? 'Claude in Chrome side panel' : ch.session}${ch.detail || ch.label ? ' · ' + (ch.detail || ch.label) : ''} · your mouse is free`;
  } else if (snap?.app?.active) {
    const ap = snap.app;
    state = ap.arming ? 'arming' : 'chrome';
    title = ap.title || `CLAUDE IS USING ${(ap.app || 'AN APP').toUpperCase()}`;
    detail = `${ap.session}${ap.detail || ap.label ? ' · ' + (ap.detail || ap.label) : ''} · hands off ${ap.app || 'that app'}, your mouse is free`;
  } else if (ctl.returnedAt && now() - ctl.returnedAt < 60000) {
    state = 'returned'; title = 'SCREEN IS YOURS'; detail = `Claude released control ${dur(now() - ctl.returnedAt)} ago.`;
  }
  p.dataset.state = state;
  $('screenState').textContent = title;
  $('screenDetail').textContent = detail;
  $('monCount').textContent = count;
  $('monGlyph').style.display = count ? 'none' : '';
  $('screenHint').textContent = set.gate ? `guard armed · ${set.countdown}s` : 'guard off';
  for (const el of document.querySelectorAll('[data-set]')) el.checked = !!set[el.dataset.set];
  for (const b of document.querySelectorAll('[data-cd]')) b.classList.toggle('on', Number(b.dataset.cd) === set.countdown);

  // full-window alarm
  document.body.classList.toggle('alarming', !!gate);
  document.body.classList.toggle('busy', !!gate?.userBusy);
  if (gate) {
    $('alarmNum').textContent = gate.userBusy ? '✋' : Math.ceil(gate.remaining);
    $('alarmArc').style.strokeDashoffset = String(540.35 * (1 - gate.remaining / gate.full));
    $('alarmSub').textContent = gate.userBusy ? `You're using the computer — Claude is waiting for you to let go (auto-block in ${Math.max(0, 30 - Math.floor(gate.waited))}s)`
      : `${gate.session} · ${gate.label}${gate.detail ? ' · ' + gate.detail : ''}`;
  }
}

function renderTop() {
  const ph = snap?.phase ?? 'idle';
  const P = PHASE[ph] ?? PHASE.idle;
  document.body.dataset.phase = ph;
  target.set(P.c);
  targetEnergy = P.e;
  $('topTitle').textContent = snap?.title ?? 'STANDBY';
  $('roTitle').textContent = ph === 'agents' ? 'RUNNING' : snap?.title ?? 'STANDBY';   // the counts are in the line below
  const live = (snap?.sessions ?? []).filter((s) => s.phase !== 'ended' && !isHidden(s));   // idle 30+ min or empty chats don't count
  const nAgents = (snap?.sessions ?? []).filter((s) => s.phase !== 'ended').reduce((a, s) => a + (s.agents || []).filter((x) => !x.ended).length, 0);
  setStat('sess', live.length, 'SESSION', 'SESSIONS');
  setStat('agent', nAgents, 'SUBAGENT', 'SUBAGENTS');
  setStat('ev', snap?.events ?? 0, 'EVENT', 'EVENTS');
  // headline: the session that decides the global phase
  const lead = live.slice().sort((a, b) => (rank(b.phase) - rank(a.phase)) || (b.lastEvent - a.lastEvent))[0];
  let sub = P.label, meta = '';
  if (snap?.gate) { sub = `Hands off — ${snap.gate.label}${snap.gate.detail ? ' · ' + snap.gate.detail : ''}`; meta = snap.gate.session; }
  else if (snap?.control?.active) { sub = snap.control.executing ? `${snap.control.label} · ${snap.control.detail}` : 'Holding the screen between actions'; meta = snap.control.session; }
  else if (snap?.app?.active) { sub = `Using ${snap.app.app || 'an app'}${snap.app.detail ? ' · ' + snap.app.detail : ''}`; meta = snap.app.session.toUpperCase(); }
  else if (snap?.chrome?.active) { sub = `Using Chrome${snap.chrome.detail ? ' · ' + snap.chrome.detail : ''}`; meta = snap.chrome.extension ? 'CLAUDE IN CHROME' : snap.chrome.session.toUpperCase(); }
  else if (lead) {
    if (lead.phase === 'waiting') sub = lead.waitReason || 'Waiting for your response';
    else if (lead.phase === 'agents') sub = `Reply finished; still running ${lead.waitingOn}`;
    else if (lead.narration && now() - lead.narrationAt < 90000 && lead.narrationAt >= (lead.lastPromptAt || 0)) sub = lead.narration;
    else if (lead.tool) sub = describe(lead.tool, lead.detail, lead.kind).text;
    else if (lead.phase === 'done' && lead.lastMessage) sub = lead.lastMessage;
    meta = `${lead.name.toUpperCase()} · ${dur(now() - lead.phaseSince)} IN STATE`;
  }
  $('roSub').textContent = sub;
  $('roMeta').textContent = meta;
  // 3D nodes
  for (const n of nodes.values()) n.alive = false;
  for (const s of live) {
    upsertNode('s:' + s.id, (PHASE[s.phase] ?? PHASE.idle).c, false);
    for (const a of s.agents || []) if (!a.ended || now() - a.ended < 8000) upsertNode('a:' + a.id, a.ended ? '#4dff9e' : '#b48cff', true);
  }
}
function setStat(id, n, one, many) {
  $(id + 'Count').textContent = n.toLocaleString();
  $(id + 'Lbl').textContent = n === 1 ? one : many;
  $(id + 'Count').parentElement.classList.toggle('zero', n === 0);
}
const rank = (p) => ({ arming: 12, control: 11, waiting: 10, operating: 9, chrome: 9, browsing: 8, working: 7, observing: 7, compacting: 6, agents: 6, thinking: 5, error: 4, done: 3, idle: 2, ended: 1 }[p] ?? 0);

const VLABEL = { screen: 'SCREEN', needs: 'NEEDS YOU', done: 'DONE', summary: 'SUMMARY', errors: 'ERRORS', agents: 'SUBAGENTS' };
const VNICE = (v) => ({ bm_george: 'George (UK)', bm_lewis: 'Lewis (UK)', bm_fable: 'Fable (UK)', bm_daniel: 'Daniel (UK)', bf_emma: 'Emma (UK)', bf_isabella: 'Isabella (UK)', bf_alice: 'Alice (UK)', bf_lily: 'Lily (UK)' }[v] || v);
function renderVoice() {
  const v = snap?.voice; if (!v) return;
  $('vcOn').textContent = v.on ? 'ON' : 'OFF';
  $('vcOn').classList.toggle('off', !v.on);
  $('vcEngine').textContent = v.engine === 'kokoro' ? 'KOKORO' : v.engine === 'starting' ? 'LOADING…' : 'SYSTEM';
  const sel = $('vcName');
  const list = (v.voices && v.voices.length ? v.voices : [v.name]);
  const sig = list.join(',') + '|' + v.name;
  if (sel.dataset.sig !== sig && document.activeElement !== sel) {
    const order = (x) => (x.startsWith('bm') ? 0 : x.startsWith('bf') ? 1 : x.startsWith('am') ? 2 : 3);
    sel.innerHTML = list.slice().sort((a, b) => order(a) - order(b) || a.localeCompare(b)).map((x) => `<option value="${esc(x)}" ${x === v.name ? 'selected' : ''}>${esc(VNICE(x))}</option>`).join('');
    sel.dataset.sig = sig;
  }
  if (document.activeElement !== $('vcSpeed')) $('vcSpeed').value = Math.round(v.speed * 100);
  $('vcSpeedV').textContent = Number(v.speed).toFixed(2) + '×';
  setHTML($('vcEvents'), Object.keys(VLABEL).map((k) => `<button data-vev="${k}" class="${v.events[k] ? 'on' : ''}">${VLABEL[k]}</button>`).join(''));
}

function renderAll() { renderVoice(); renderLimits(); renderTop(); renderSessions(); renderScreen(); renderMix(); renderLanes(); }

// ───────────────────────── wiring ─────────────────────────
async function post(action, value) {
  try {
    const r = await fetch('/control', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-AgentHUD': '1' }, body: JSON.stringify({ action, value }) });
    snap = await r.json(); renderAll();
  } catch {}
}
document.addEventListener('click', (e) => {
  const a = e.target.closest('[data-act]'); if (a) post(a.dataset.act);
  const cd = e.target.closest('[data-cd]'); if (cd) post('countdown', Number(cd.dataset.cd));
});
$('sessions').addEventListener('click', (e) => {
  if (e.target.closest('[data-more]')) { showIdle = !showIdle; renderSessions(); return; }
  const c = e.target.closest('[data-sid]'); if (!c) return;
  const id = c.dataset.sid;
  if (pinned.has(id)) pinned.delete(id); else { pinned.add(id); closed.delete(id + '|main'); saveClosed(); }
  renderSessions(); renderLanes();
});
$('liveGrid').addEventListener('click', (e) => {
  const b = e.target.closest('[data-close]'); if (!b) return;
  const lane = b.closest('.lane'); if (!lane) return;
  closed.set(lane.dataset.key, now()); saveClosed();
  lane.remove(); renderLanes();
});
$('closedLink').addEventListener('click', () => { closed.clear(); saveClosed(); renderLanes(); });
document.addEventListener('change', (e) => { const s = e.target.closest('[data-set]'); if (s) post(s.dataset.set, s.checked); });

function connect() {
  const es = new EventSource('/stream');
  es.addEventListener('snapshot', (m) => {
    snap = JSON.parse(m.data);
    clockSkew = snap.now - Date.now();
    renderAll();
  });
  es.addEventListener('feed', (m) => addFeed(JSON.parse(m.data)));
  es.onopen = () => $('link').classList.add('on');
  es.onerror = () => { $('link').classList.remove('on'); };
}

function applyReactor() {
  localStorage.setItem('reactor', JSON.stringify(RC));
  $('rcSize').value = RC.size; $('rcGlow').value = RC.glow; $('rcMotion').value = RC.motion;
  $('rcSizeV').textContent = RC.size + '%'; $('rcGlowV').textContent = RC.glow + '%'; $('rcMotionV').textContent = RC.motion + '%';
  canvas.style.filter = RC.glow < 100 ? `brightness(${0.25 + 0.75 * RC.glow / 100})` : '';
  document.body.classList.toggle('reactor-off', RC.off);
  $('rcOff').classList.toggle('on', RC.off);
  $('rcOff').textContent = RC.off ? 'ON' : 'OFF';
  camera.zoom = RC.size / 100; camera.updateProjectionMatrix();
}
for (const k of ['size', 'glow', 'motion']) {
  $('rc' + k[0].toUpperCase() + k.slice(1)).addEventListener('input', (e) => { RC[k] = Number(e.target.value); applyReactor(); });
}
$('rcOff').addEventListener('click', () => { RC.off = !RC.off; applyReactor(); });
$('vcOn').addEventListener('click', () => post('voice'));
$('vcTest').addEventListener('click', () => post('voiceTest'));
$('vcName').addEventListener('change', (e) => post('voiceName', e.target.value));
$('vcSpeed').addEventListener('change', (e) => post('voiceSpeed', Number(e.target.value) / 100));
$('vcSpeed').addEventListener('input', (e) => { $('vcSpeedV').textContent = (Number(e.target.value) / 100).toFixed(2) + '×'; });
$('vcEvents').addEventListener('click', (e) => { const b = e.target.closest('[data-vev]'); if (b) post('voiceEvent', { name: b.dataset.vev, on: !b.classList.contains('on') }); });

async function boot() {
  applyReactor();
  renderLegend();
  resize();
  try {
    const r = await fetch('/state');
    const j = await r.json();
    snap = j.snapshot; feedItems = j.feed || [];
    feedItems.forEach(storeFeed);
    clockSkew = snap.now - Date.now();
    renderAll();
  } catch {}
  connect();
  setInterval(() => { $('clock').textContent = new Date().toTimeString().slice(0, 8); }, 250);
  setInterval(() => { if (snap) { renderSessions(); renderScreen(); renderTop(); renderLanes(); } drawSpark(); drawLanes(); }, 1000);
  requestAnimationFrame(frame);
}
boot();
