/* The page around the islander: where it goes, what it does there, and the small copies of the app one can press. */
(function () {
'use strict';
const { Puppet, Spring, COLORS, drawPuppet, drawHand, rememberedHand, openHand, mixHands, miniIslander, clamp, strokePts } = window.Islander;
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const root = document.documentElement, world = $('#world');
const still = matchMedia('(prefers-reduced-motion: reduce)'), touch = matchMedia('(hover: none)');
const store = {
  get(k, d) { try { const v = localStorage.getItem('islet.' + k); return v == null ? d : JSON.parse(v); } catch (e) { return d; } },
  set(k, v) { try { localStorage.setItem('islet.' + k, JSON.stringify(v)); } catch (e) { /* private window: it forgets, that's fine */ } },
};
const zh = () => root.lang.startsWith('zh');
const t = (en, cn) => (zh() ? cn : en);
const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));


/* ================================================================== the islander's travels */

const puppet = new Puppet();
puppet.calm = still.matches;
still.addEventListener('change', () => { puppet.calm = still.matches; wake(); });
puppet.learned = new Set(store.get('signs', []).filter(Number.isInteger));

const canvas = $('#islander'), ctx = canvas.getContext('2d'), poke = $('#poke');
const BOX = { x0: -100, x1: 200, y0: -112, y1: 150 };
const PALE = Object.assign({}, COLORS, { rim: 'rgba(15,44,54,.34)', note: '#0F2C36' });

/* The mound's outline, solved for y: it walks over the hill, not through it */
const HILL = (() => {
  const r = [];
  for (let i = 0; i <= 200; i++) { const s = i / 200, u = 1 - s; r.push([3 * u * u * s * 9 + 3 * u * s * s * 52 + s * s * s * 100, u * u * u * 100 + 3 * u * u * s * 40]); }
  return (d) => { const x = 100 - Math.min(100, Math.abs(d)); let i = r.findIndex((p) => p[0] >= x); return r[i < 0 ? 200 : i][1] / 100; };
})();

const places = {};
$$('[data-perch]').forEach((el) => { places[el.dataset.perch] = { el, name: el.dataset.perch }; });
const spot = { hero: 0.5, ask: 0.74, faces: 0.5, looks: 0.5, cable: 0.5, empty: 0.74, mirror: 0.5, key: 0.5, get: 0.5 };

/* Where a place is right now, in the page's own pixels */
function measure(p) {
  const w = world.getBoundingClientRect(), r = p.el.getBoundingClientRect(), u = parseFloat(getComputedStyle(p.el).getPropertyValue('--unit')) || 1.4;
  const top = p.name === 'faces' ? r.top + $('.who', p.el).offsetHeight : r.top;
  p.u = u; p.w = r.width; p.h = r.height;
  p.x = r.left - w.left + r.width * spot[p.name]; p.y = top - w.top;
  p.range = p.name === 'mirror' || p.name === 'cable' ? 60 : p.name === 'faces' ? 80 : p.name === 'hero' || p.name === 'get' ? r.width * 0.47 / u : (Math.min(1 - spot[p.name], spot[p.name]) * r.width - 6) / u;
  p.hill = p.name === 'hero' || p.name === 'get' ? (x) => HILL(x * u / (r.width / 200)) * r.height / u : () => 0;
  return p;
}
let here = null, unit = 1.4, sized = 0, dpr = 1;

function size(u) {
  const d = Math.min(2, window.devicePixelRatio || 1);
  if (u === sized && d === dpr) return;
  sized = u; dpr = d;
  const w = (BOX.x1 - BOX.x0) * u, h = (BOX.y1 - BOX.y0) * u;
  canvas.width = Math.round(w * d); canvas.height = Math.round(h * d);
  canvas.style.width = w + 'px'; canvas.style.height = h + 'px';
}

/* Which place is in front of the visitor? The one it is at has a head start, so it doesn't fidget */
function choose() {
  const vh = innerHeight, top = world.getBoundingClientRect().top;
  let best = null, score = 1e9;
  for (const n in places) {
    const p = measure(places[n]), y = (p.y + top) / vh;
    if (y < 0.09 || y > 0.99) continue;
    const s = Math.abs(y - 0.60) - (p === here ? 0.14 : 0);
    if (s < score) { score = s; best = p; }
  }
  return best;
}

function travel(to, first) {
  const top = -world.getBoundingClientRect().top, from = here;
  let X, Y;
  if (from) {
    X = from.x + puppet.x.x * from.u; Y = from.y - puppet.lift.x * from.u;
    // From far away it drops in from just above the window, or climbs in from just below
    Y = clamp(Y, top - 30, top + innerHeight + 90 * to.u);
    X = clamp(X, 40, world.clientWidth - 40);
  } else { X = to.x + (first ? 0 : 60); Y = top - 20; }
  if (from && puppet.body === 'gone') Y = top - 20;
  if (from) directors[from.name]?.leave?.();
  here = to;
  size(Math.max(unit, to.u));
  puppet.reset(); puppet.range = to.range;
  puppet.depth = (to.name === 'hero' || to.name === 'get' ? to.h / to.u : (top + innerHeight - to.y) / to.u) + 96;
  directors[to.name]?.enter?.();
  puppet.flyFrom((X - to.x) / to.u, (to.y - Y) / to.u);
  if (puppet.calm) unit = to.u;
}

/* What it does at each place */
const directors = {
  hero: {}, 
  ask: { enter() { demo.attend(); } },
  faces: { enter() { puppet.lampOn = true; puppet.wide = 1.12; puppet.sleepAfter = 1e9; } },
  looks: { enter() { puppet.speed = 900; puppet.eager = 11; puppet.standing = true; looks.enter(); } },
  cable: { enter() { puppet.mustSleep = cable.night; } },
  empty: { enter() { puppet.look = { x: -0.2, y: 1 }; puppet.wide = 0.86; setTimeout(() => here === places.empty && !puppet.calm && puppet.shrug(), 1900); } },
  key: {},
  mirror: { enter() { puppet.mirror = person.seen; } },
  get: { enter() { puppet.standing = true; puppet.smiling = 0.8; puppet.hold = { x: 41, y: 60 }; puppet.sleepAfter = 1e9; }, leave() { trophy.up = false; } },
};

/* ---- one frame */
let running = false, lastScroll = scrollY, needChoice = true, pending = null, mouse = null, greeted = false;
const tickers = [];
function wake() { if (!running) { running = true; requestAnimationFrame(frame); } }

function frame(ms) {
  const now = ms / 1000;
  if (needChoice && !puppet.held) {
    needChoice = false;
    const p = choose();
    if (p && p !== here && !['held', 'pressed'].includes(puppet.body)) travel(p, !here && p.name === 'hero');
    else if (here) { measure(here); puppet.range = here.range; }
  }
  if (!here) { running = false; return; }
  // Scrolling is wind: the sprout bends
  const dy = scrollY - lastScroll; lastScroll = scrollY;
  if (dy && !puppet.calm) puppet.sprout.v += clamp(dy, -60, 60) * 3.2;

  if (mouse) puppet.setPointer(toPuppet(mouse));
  let near = false;
  for (const f of tickers) near = f(now) || near;
  puppet.step(now);
  unit += (here.u - unit) * (puppet.body === 'flying' ? 0.09 : 0.25);
  if (Math.abs(unit - here.u) < 0.004) unit = here.u;
  if (unit === here.u && puppet.body !== 'flying') size(here.u);
  draw();
  if (puppet.body === 'gone' && now - puppet.goneAt > 0.7) { back(); }

  const top = world.getBoundingClientRect().top, y = here.y + top;
  const onScreen = y > -40 && y < innerHeight + 110 * here.u;
  if (!document.hidden && (onScreen || near || puppet.body === 'flying' || puppet.body === 'held' || needChoice)) requestAnimationFrame(frame);
  else running = false;
}

function draw() {
  const pose = puppet.pose, u = unit, x = puppet.body === 'gone' ? -9e3 : here.x + pose.x * here.u, hill = pose.offEdge ? here.hill(here.range) : here.hill(pose.x);
  const y = here.y - (pose.lift - hill) * here.u;
  canvas.style.zIndex = ['held', 'falling', 'flying'].includes(puppet.body) ? 8 : '';   // off its island it passes in front of everything
  canvas.style.transform = `translate3d(${x + (BOX.x0 - 50) * sized}px,${y + (BOX.y0 - 90) * sized}px,0)`;
  ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.clearRect(0, 0, canvas.width, canvas.height);
  if (puppet.body === 'gone') return;
  ctx.save();
  // Into the water: cut off at the surface
  const water = here.y + here.h - 30;
  if (pose.offEdge && (here.name === 'hero' || here.name === 'get')) {
    ctx.beginPath(); ctx.rect(0, 0, canvas.width, Math.max(0, (water - y - (BOX.y0 - 90) * sized) * dpr)); ctx.clip();
    if (!puppet.wet && here.y - puppet.lift.x * here.u > water - 6) { puppet.wet = true; splash(x, water); }
  }
  ctx.scale(dpr, dpr); ctx.translate(-(BOX.x0 - 50) * sized, -(BOX.y0 - 90) * sized); ctx.scale(u, u); ctx.translate(-50, -90);
  ctx.translate(-pose.x, pose.lift - hill);
  drawPuppet(ctx, pose, here.el.closest('.pale') ? PALE : COLORS, pose.offEdge ? () => hill : here.hill, here.name === 'hero' || here.name === 'get');
  ctx.restore();
  poke.style.width = 74 * u + 'px'; poke.style.height = 74 * u + 'px';
  poke.style.transform = `translate3d(${x - 37 * u}px,${y - 72 * u}px,0) rotate(${pose.tilt}deg)`;
}

function splash(x, y) {
  const s = document.createElement('i'); s.className = 'splash'; s.style.left = x + 'px'; s.style.top = y + 'px';
  world.append(s); setTimeout(() => s.remove(), 1300);
}
/* Thrown off its island: it comes back from above, a little dizzy */
function back() {
  puppet.wet = false; puppet.pose.offEdge = false;
  const top = -world.getBoundingClientRect().top;
  puppet.flyFrom(0, (here.y - top + 30) / here.u);
  puppet.feel('dizzy', 2.6);
}

const toPuppet = (m) => { const w = world.getBoundingClientRect(); return { x: 50 + (m.x - w.left - here.x) / here.u, y: 90 + (m.y - w.top - here.y) / here.u }; };

addEventListener('scroll', () => { needChoice = true; wake(); }, { passive: true });
addEventListener('resize', () => { needChoice = true; cable.lay(); wake(); });
document.addEventListener('visibilitychange', wake);
document.addEventListener('pointermove', (e) => { mouse = { x: e.clientX, y: e.clientY }; wake(); }, { passive: true });
document.addEventListener('pointerdown', (e) => { mouse = { x: e.clientX, y: e.clientY }; wake(); }, { passive: true });
document.addEventListener('pointerleave', () => { mouse = null; puppet.setPointer(null); });
new ResizeObserver(() => { needChoice = true; cable.lay(); wake(); }).observe(world);

poke.addEventListener('pointerdown', (e) => {
  if (!here || e.button) return;
  try { poke.setPointerCapture(e.pointerId); } catch (_) { /* synthetic pointer */ }
  mouse = { x: e.clientX, y: e.clientY }; puppet.press(toPuppet(mouse)); wake();
});
poke.addEventListener('pointermove', (e) => { if (['pressed', 'held'].includes(puppet.body)) { mouse = { x: e.clientX, y: e.clientY }; puppet.drag(toPuppet(mouse)); } });
const letGo = () => { puppet.release(); needChoice = true; if (here === places.empty) puppet.shrug(); wake(); };
poke.addEventListener('pointerup', letGo); poke.addEventListener('pointercancel', letGo);
poke.addEventListener('click', (e) => { if (e.detail === 0) { puppet.press({ x: 60, y: 60 }); setTimeout(letGo, 110); wake(); } });

/* ================================================================== school: hand signs on the island */

const SIGNS = [[6, 'V', '耶'], [60, 'OK', 'OK'], [65, 'Thumbs up', '点赞'], [18, 'Rock on', '摇滚'], [17, 'Call me', '回头打给我'], [19, 'I love you', '我爱你']];
const hint = $('#hint'), signs = $('#signs');
let name = store.get('name', ''), quiet = 0;
if (typeof name !== 'string') name = '';
/* A Latin name gets a space on each side inside Chinese text */
const inZh = (n) => (/^[\x21-\x7e]/.test(n) ? ' ' : '') + n + (/[\x21-\x7e]$/.test(n) ? ' ' : '');
const say = (text) => { hint.textContent = text; };

function countLine() {
  const n = SIGNS.filter((s) => puppet.learned.has(s[0])).length;
  if (!n) return say(name ? t(`Teach ${name} a hand sign`, `教${inZh(name)}一个手势`) : t('Teach it a hand sign', '教它一个手势'));
  if (n === SIGNS.length) return say(t(`${name || 'It'} knows all six. In the app, show it your own.`, `六个全会了。别的手势，到 app 里当面教${name ? inZh(name).trimEnd() : '它'}。`));
  say(n === 1 ? t(`${name || 'It'} has learned 1 gesture. Show it another`, `${name ? inZh(name).trimStart() : '它'}学会了 1 个手势，再教一个`)
    : t(`${name || 'It'} has learned ${n} gestures. Show it another`, `${name ? inZh(name).trimStart() : '它'}学会了 ${n} 个手势，再教一个`));
}
SIGNS.forEach(([lesson, en, cn], i) => {
  const b = document.createElement('button'), c = document.createElement('canvas');
  b.type = 'button'; b.dataset.lesson = lesson; b.dataset.en = en; b.dataset.zh = cn;
  c.width = c.height = 144; b.append(c); signs.append(b);
  const g = c.getContext('2d'), hand = rememberedHand(lesson, i < 3 ? -1 : 1), xs = hand.map((p) => p.x), ys = hand.map((p) => p.y);
  const k = 47, cx = (Math.min(...xs) + Math.max(...xs)) / 2, cy = (Math.min(...ys) + Math.max(...ys)) / 2;
  drawHand(g, hand, { x: 72 - cx * k, y: 72 - cy * k }, k, COLORS);
  b.addEventListener('click', () => {
    clearTimeout(quiet);
    if (puppet.body === 'flying') { pending = [lesson, i]; return; }
    puppet.teach(lesson, i < 3 ? -1 : 1); wake();
  });
});
function markKnown() { $$('button', signs).forEach((b) => { const k = puppet.learned.has(+b.dataset.lesson); b.classList.toggle('known', k); b.setAttribute('aria-label', t(b.dataset.en, b.dataset.zh) + (k ? t(' (knows it)', '（会了）') : '')); }); }

puppet.on = (what, lesson) => {
  if (what === 'thinking') { say(t('Thinking…', '想一下……')); }
  if (what === 'learned') {
    store.set('signs', [...puppet.learned]); markKnown(); say(t('Got it!', '学会了！'));
    clearTimeout(quiet); quiet = setTimeout(countLine, 1700);
    if (here === places.hero && !name && !store.get('asked', false)) setTimeout(askName, 2300);
  }
  if (what === 'knew') { say(t('It knew that one.', '这个它会。')); clearTimeout(quiet); quiet = setTimeout(countLine, 1700); }
  if (what === 'landed') {
    if (here === places.key && !puppet.calm) dent(120);
    if (pending) { const [l, i] = pending; pending = null; puppet.teach(l, i < 3 ? -1 : 1); }
    else if (here === places.hero && !greeted && !puppet.calm) { greeted = true; setTimeout(() => here === places.hero && puppet.body === 'seated' && !puppet.act && puppet.greet(1), 350); }
  }
};

/* Its name, once it knows you a little */
const christen = $('#christen'), nameInput = $('#its-name');
function askName() { if (here !== places.hero || name) return; christen.hidden = false; puppet.greet(-1); wake(); }
christen.addEventListener('submit', (e) => {
  e.preventDefault();
  name = nameInput.value.trim().slice(0, 12); christen.hidden = true; store.set('asked', true);
  if (name) { store.set('name', name); say(t(`${name}. I like it.`, `${inZh(name).trimStart()}，好听。`)); puppet.feel('happy', 1.6); puppet.hop(); clearTimeout(quiet); quiet = setTimeout(countLine, 2600); }
  named(); wake();
});
nameInput.addEventListener('keydown', (e) => { if (e.key === 'Escape') { christen.hidden = true; store.set('asked', true); } });
const plain = { title: $('#get-title').innerHTML, terms: $('.terms').innerHTML };
function named() {
  poke.setAttribute('aria-label', name || t('The islander. Press to poke it', '小人。按一下戳戳它'));
  if (!name) { $('#get-title').innerHTML = plain.title; $('.terms').innerHTML = plain.terms; return; }
  $('#get-title').textContent = t(`Take ${name} home.`, `带${inZh(name)}回家吧。`);
  $('.terms').textContent = t('Open source, Apache 2.0, early version. The app hasn’t seen this page, so introduce yourselves again.', '开源，Apache 2.0，早期版本。app 没看过这个网页，见了面记得再报一次名字。');
}

/* ================================================================== the demo window */

const demo = (() => {
  const S = [
    { id: 'api', name: 'api-server', color: 'oat', sprout: 'bud', state: 'needs', branch: 'feat/rate-limit', task: ['Add rate limiting to /search', '给 /search 接口加限流'], tool: '<b>Bash</b> npm run test', ctx: '27%' },
    { id: 'web', name: 'web-app', color: 'lagoon', sprout: 'bud', state: 'edit', branch: 'feat/filters', task: ['Add filters to the dashboard', '仪表盘加上筛选'], tool: '<b>Edit</b> Dashboard.tsx', ctx: '41%' },
    { id: 'esp', name: 'esp32-fw', color: 'iris', sprout: 'triple', state: 'bash', branch: 'fix/reconnect', task: ['Why doesn’t Wi-Fi reconnect?', '查 Wi-Fi 断线后连不回来'], tool: '<b>Bash</b> pio run -t upload', ctx: '66%' },
    { id: 'docs', name: 'docs-site', color: 'sage', sprout: 'triple', state: 'done', branch: 'main', task: ['Document the filter API', '补上筛选 API 的文档'], tool: ['✓ Updated 6 pages', '✓ 更新了 6 个页面'], ctx: '18%' },
    { id: 'bill', name: 'billing-worker', color: 'mist', sprout: 'single', state: 'stopped', branch: 'main', task: ['Retry failed callbacks', '回调失败后自动重试'], tool: ['Hit the rate limit', '触发速率限制，已停止'], ctx: '88%' },
  ];
  const PILL = { needs: ['needs', 'NEEDS YOU'], edit: ['work', 'WORKING'], bash: ['work', 'WORKING'], think: ['work', 'WORKING'], done: ['done', 'DONE'], stopped: ['stop', 'STOPPED'] };
  const pick = (v) => (Array.isArray(v) ? t(v[0], v[1]) : v);
  const said = { api: [], web: [], esp: [], docs: [], bill: [] };   // what was added to each session on this page
  const base = {
    api: () => [
      ['you', t('> Add rate limiting to /search: 60 requests per IP per minute', '> 给 /search 接口加限流，每个 IP 每分钟 60 次')], ['', ''],
      ['', t('<b>●</b> Let me look at the existing middleware first.', '<b>●</b> 我先看一下现有的中间件结构。')], ['', ''],
      ['', '<span class="g">●</span> <b>Update</b>(src/middleware/rateLimit.ts)'], ['d', '  └ Added 31 lines, removed 1 line'],
      ['plus', '  12 + export function rateLimit(opts) {'], ['minus', '  28 - app.use(\'/search\', searchHandler)'], ['plus', '  28 + app.use(\'/search\', rateLimit({ perMinute: 60 }))'], ['', ''],
      ['', t('<b>●</b> Now let me run the tests to make sure nothing existing broke.', '<b>●</b> 现在跑一下测试，确认没有破坏现有行为。')], ['', ''],
    ],
    web: () => [['you', t('> Add date range and status filters to the dashboard', '> 仪表盘加上日期范围和状态筛选')], ['', ''], ['', '<span class="g">●</span> <b>Read</b>(src/components/Dashboard.tsx)'], ['d', '  └ Read 214 lines'], ['', ''],
      ['', '<span class="g">●</span> <b>Update</b>(src/components/Dashboard.tsx)'], ['plus', '  41 + const [range, setRange] = useState(week)'], ['plus', '  42 + const [status, setStatus] = useState(all)'], ['', ''], ['o', '✻ ' + t('Working on the filter bar…', '正在改筛选栏……')]],
    esp: () => [['you', t('> Find out why Wi-Fi doesn’t reconnect after a drop', '> 查一下 Wi-Fi 断线后为什么连不回来')], ['', ''], ['', t('<b>●</b> The event handler never calls connect again. Fixing that.', '<b>●</b> 断线事件里没有再调用 connect，我改一下。')], ['', ''],
      ['', '<span class="g">●</span> <b>Bash</b>(pio run -t upload)'], ['d', '  └ Writing at 0x0002c000…'], ['', ''], ['o', '✻ ' + t('Flashing the board…', '正在烧录……')]],
    docs: () => [['you', t('> Document the filter API', '> 补上筛选 API 的文档')], ['', ''], ['', '<span class="g">●</span> <b>Update</b>(docs/filters.md)'], ['d', '  └ Added 58 lines'], ['', ''], ['', t('<b>●</b> Updated 6 pages and fixed 3 broken links.', '<b>●</b> 更新了 6 个页面，修了 3 个死链。')]],
    bill: () => [['you', t('> Retry failed payment callbacks automatically', '> 支付回调失败后自动重试')], ['', ''], ['', '<span class="g">●</span> <b>Read</b>(src/worker/callbacks.ts)'], ['d', '  └ Read 96 lines'], ['', ''], ['r', t('● Hit the rate limit; stopped', '● 触发速率限制，已停止')]],
  };
  const QUESTION = () => [['p', '<b class="p">Bash command</b>'], ['', '  npm run test -- --coverage'], ['d', t('  Run the tests and generate a coverage report', '  运行测试并生成覆盖率报告')], ['', ''], ['', 'Do you want to proceed?'], ['p', '❯ 1. Yes'], ['d', '  2. No, and tell Claude what to do differently']];
  let on = 'api', split = false, step = 'waiting', timers = [], open = false, at = 0, query = '';
  const cards = $('#cards'), panes = $('#panes'), composer = $('#composer'), note = $('#demo-note'), palette = $('#palette'), keys = $('#keys');
  const get = (id) => S.find((s) => s.id === id);
  const row = ([c, h], fresh) => `<p class="${c}${fresh ? ' new' : ''}">${h || ' '}</p>`;

  function paint() {
    cards.innerHTML = S.map((s) => { const [c, w] = PILL[s.state]; return `<button type="button" class="card${s.id === on ? ' on' : ''}" data-id="${s.id}" aria-pressed="${s.id === on}">${miniIslander(s)}<span><span class="top"><b>${s.name}</b><span class="pill ${c}">${w}</span></span><small>${pick(s.task)}</small><small>${pick(s.tool)}</small></span></button>`; }).join('');
    const ids = split ? [on, on === 'web' ? 'api' : 'web'] : [on];
    panes.innerHTML = ids.map((id) => { const s = get(id); return `<div class="term" data-id="${id}"><div class="term-bar"><b>${s.name}</b><span>${s.branch}</span>${split ? '' : `<em>OPUS 5.5 · HIGH&nbsp;&nbsp;CTX ${s.ctx}</em>`}</div><div class="term-out">${base[id]().map((l) => row(l)).join('')}${said[id].map((l) => row(l())).join('')}${id === 'api' && step === 'waiting' ? QUESTION().map((l) => row(l)).join('') : ''}</div></div>`; }).join('');
    compose();
    $('[data-do="split"]', keys).setAttribute('aria-pressed', split);
    for (const k of ['allow', 'deny']) { const b = $(`[data-do="${k}"]`, keys); b.classList.toggle('done', step !== 'waiting'); b.classList.toggle('hot', step === 'waiting' && k === 'allow'); }
  }
  function compose() {
    if (open) return;
    if (on === 'api' && step === 'waiting') {
      composer.className = 'composer asks';
      composer.innerHTML = `<p><b>${t('Waiting for approval', '等待批准')}</b><code>Bash npm run test -- --coverage</code></p><button type="button" data-do="deny">${t('Deny', '拒绝')}<i>⌘.</i></button><button type="button" class="yes" data-do="allow">${t('Allow Once', '允许一次')}<i>⌘↩</i></button>`;
    } else {
      composer.className = 'composer';
      const label = t(`Message ${get(on).name}`, `给 ${get(on).name} 发消息`);
      composer.innerHTML = `<input type="text" maxlength="120" autocomplete="off" aria-label="${label}" placeholder="${label}…"><button type="button" class="send" data-do="send" aria-label="${t('Send', '发送')}">↩</button>`;
    }
  }
  function print(id, make) {
    said[id].push(make);
    const out = $(`.term[data-id="${id}"] .term-out`, panes);
    if (out) out.insertAdjacentHTML('beforeend', row(make(), true));
  }
  const tell = (html) => { note.innerHTML = html; };
  const again = () => `<button type="button" data-do="again">${t('Ask me again', '再问我一次')}</button>`;
  let lastNote = null;
  const later = (ms, f) => timers.push(setTimeout(f, puppet.calm ? ms * 0.5 : ms));
  const mood = (f) => { if (here === places.ask) { f(); wake(); } };
  const sign = (lesson, hold = 1.7) => { puppet.act = { lesson, side: -1, from: puppet.clock, solve: puppet.clock + 0.1, known: true, hold, quiet: true }; };

  function answer(yes) {
    if (step !== 'waiting') return;
    if (on !== 'api') { on = 'api'; }
    step = yes ? 'running' : 'denied';
    const s = get('api');
    if (yes) {
      s.state = 'bash';
      paint(); puppet.raise = 0; puppet.lampOn = false;
      mood(() => { puppet.feel('happy', 1.2); puppet.hop(); sign(65); });
      setNote(() => t('Off it goes. That was the whole job.', '去干了。你要做的就这一下。'));
      print('api', () => ['', '<span class="g">●</span> <b>Bash</b>(npm run test -- --coverage)']);
      const files = ['auth', 'search', 'rateLimit', 'session'];
      files.forEach((f, i) => later(650 + i * 420, () => print('api', () => ['d', `  ${i ? ' ' : '└'} <span class="g">✓</span> ${f}.test.ts`])));
      later(2700, () => { print('api', () => ['', ' ']); print('api', () => ['', t('<b>●</b> All green. /search now takes 60 requests per IP per minute.', '<b>●</b> 全部通过。/search 现在每个 IP 每分钟限 60 次。')]);
        s.state = 'done'; s.tool = ['✓ All tests pass', '✓ 测试全部通过']; step = 'done'; const v = $('input', composer)?.value; paint(); if (v) $('input', composer).value = v;
        mood(() => puppet.feel('happy', 1.4)); setNote(() => t('Done, and its eyes are closed.', '干完了，眼睛也闭上了。') + again()); });
    } else {
      s.state = 'done'; s.tool = ['Stopped: you said no', '停下了：你没同意'];
      print('api', () => ['d', t('  └ You said no. Nothing was run.', '  └ 你没同意，什么都没跑。')]);
      paint(); puppet.raise = 0; puppet.lampOn = false;
      mood(() => { puppet.feel('sad', 1.1); });
      setNote(() => t('Fair enough. Tell it what to do instead.', '行，那就不跑。想让它怎么做，直接跟它说。') + again());
    }
  }
  function setNote(f) { lastNote = f; tell(f()); }
  function reset() {
    timers.forEach(clearTimeout); timers = []; said.api = []; step = 'waiting'; on = 'api';
    const s = get('api'); s.state = 'needs'; s.tool = '<b>Bash</b> npm run test';
    paint(); setNote(() => t('There. It’s got its hand up again.', '好，它又把手举起来了。')); attend();
  }
  function attend() {
    if (here !== places.ask) return;
    const w = step === 'waiting';
    puppet.raise = w ? -1 : 0; puppet.lampOn = w; puppet.sleepAfter = w ? 1e9 : 28; wake();
  }
  function send() {
    const input = $('input', composer), v = input && input.value.trim();
    if (!v) { input?.focus(); return; }
    print(on, () => ['', ' ']); print(on, () => ['you', '> ' + esc(v)]); input.value = '';
    const id = on;
    later(900, () => { print(id, () => ['', ' ']); print(id, () => ['', t('<b>●</b> This is only a web page, so nobody’s reading. In the app, this would be Claude Code answering.', '<b>●</b> 这儿只是个网页，没人在看。在 app 里，回你的就是 Claude Code。')]); mood(() => puppet.shrug()); });
  }

  /* ⌘K: the input box becomes the search field, the list opens above it, as in the app */
  function hits() {
    const q = query.toLowerCase();
    return [...S.map((s) => ({ s, text: s.name + ' ' + pick(s.task) })), { act: 'split', text: t('Split right', '向右分屏') }].filter((h) => h.text.toLowerCase().includes(q));
  }
  function list() {
    const h = hits(); at = clamp(at, 0, Math.max(0, h.length - 1));
    palette.innerHTML = h.length ? h.map((x, i) => x.s ? `<button type="button" tabindex="-1" class="${i === at ? 'on' : ''}" data-hit="${i}">${miniIslander(x.s)}<b>${x.s.name}</b><small>${pick(x.s.task)}</small><span class="pill ${PILL[x.s.state][0]}">${PILL[x.s.state][1]}</span></button>`
      : `<button type="button" tabindex="-1" class="${i === at ? 'on' : ''}" data-hit="${i}"><kbd>⌘D</kbd><span>${split ? t('Back to one pane', '收回成一格') : x.text}</span></button>`).join('') : `<p>${t('No matches', '没有对得上的')}</p>`;
  }
  function jump(show = !open) {
    open = show; query = ''; at = 0; palette.hidden = !show;
    if (!show) { compose(); return; }
    composer.className = 'composer';
    composer.innerHTML = `<input type="text" id="find" autocomplete="off" aria-label="${t('Jump to a session or run an action', '跳到会话，或者执行操作')}" placeholder="${t('Jump to a session, or run an action…', '跳到会话，或者执行操作……')}">`;
    list();
    $('#find').addEventListener('input', (e) => { query = e.target.value; at = 0; list(); });
    if (!touch.matches) $('#find').focus({ preventScroll: true });
  }
  function take(i) {
    const h = hits()[i]; if (!h) return;
    jump(false);
    if (h.act) split = !split; else on = h.s.id;
    paint();
    (h.act ? $('[data-do="split"]', keys) : $(`.card[data-id="${on}"]`))?.focus({ preventScroll: true });
  }
  const acts = { allow: () => answer(true), deny: () => answer(false), again: reset, palette: () => jump(), split: () => { if (open) jump(false); split = !split; paint(); }, send };
  document.addEventListener('click', (e) => {
    const b = e.target.closest('#ask button'); if (!b) return;
    if (b.dataset.do) acts[b.dataset.do]();
    else if (b.dataset.hit) take(+b.dataset.hit);
    else if (b.dataset.id) { if (open) jump(false); on = b.dataset.id; paint(); $(`.card[data-id="${on}"]`)?.focus({ preventScroll: true }); }
  });
  let seen = false;
  new IntersectionObserver((e) => { seen = e[0].intersectionRatio > 0.35; }, { threshold: [0, 0.35, 0.6] }).observe($('#demo'));
  document.addEventListener('keydown', (e) => {
    if (!seen) return;
    const cmd = e.metaKey || e.ctrlKey, typing = e.target.closest('input') && !e.target.closest('#demo');
    if (typing) return;
    if (cmd && e.key === 'Enter' && step === 'waiting') { e.preventDefault(); answer(true); }
    else if (cmd && e.key === '.' && step === 'waiting') { e.preventDefault(); answer(false); }
    else if (cmd && e.key.toLowerCase() === 'k') { e.preventDefault(); jump(); }
    else if (open && e.key === 'Escape') { jump(false); $('[data-do="palette"]', keys).focus({ preventScroll: true }); }
    else if (open && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) { e.preventDefault(); at += e.key === 'ArrowDown' ? 1 : -1; list(); }
    else if (open && e.key === 'Enter' && e.target.id === 'find' && !e.isComposing) { e.preventDefault(); take(at); }
    else if (!open && e.key === 'Enter' && e.target.matches('.composer input') && !e.isComposing) { e.preventDefault(); send(); }
  });
  return { paint() { if (open) jump(false); paint(); if (lastNote) tell(lastNote()); else tell(t('This one is live. Go ahead, it’s waiting.', '这个窗口是活的。按吧，它等着呢。')); }, attend };
})();

/* ================================================================== two looks, and the edge between them */

const looks = (() => {
  const box = $('#compare'), input = $('#cut');
  let goal = 56, shown = 56, touched = false, tour = [];
  const put = (v) => { shown = v; box.style.setProperty('--cut', v.toFixed(2) + '%'); };
  const steer = () => { if (here === places.looks) puppet.goal = clamp((goal - 50) / 100 * here.w / here.u, -here.range + 14, here.range - 14); };
  input.addEventListener('input', () => { touched = true; tour.forEach(clearTimeout); goal = +input.value; steer(); wake(); });
  $('#shade').addEventListener('click', (e) => {
    const b = e.target.closest('button'); if (!b) return;
    box.classList.toggle('dark', b.dataset.shade === 'dark');
    $$('button', $('#shade')).forEach((x) => x.setAttribute('aria-pressed', x === b));
  });
  tickers.push(() => {
    if (here !== places.looks || puppet.calm) { if (Math.abs(goal - shown) > 0.05) { put(puppet.calm ? goal : shown + (goal - shown) * 0.2); return true; } return false; }
    if (['held', 'gone', 'flying'].includes(puppet.body)) return false;
    put(clamp(50 + puppet.x.x * here.u / here.w * 100, 0, 100));
    // The far ends: it stops a step short of the corner, the seam goes on
    if (goal > 96 && shown > 90) put(100); if (goal < 4 && shown < 10) put(0);
    return false;
  });
  return {
    enter() {
      steer();
      if (touched || puppet.calm) return;
      // Once by itself, so that one sees what the edge does
      tour = [[1500, 27], [3300, 78], [5300, 56]].map(([ms, v]) => setTimeout(() => { if (touched || here !== places.looks) return; goal = v; input.value = v; steer(); wake(); }, ms));
    },
  };
})();
function shots() {
  $$('.shot').forEach((im) => {
    const f = `assets/img/${zh() ? 'zh' : 'en'}-${im.dataset.shot}`;
    if (!im.dataset.altEn) im.dataset.altEn = im.alt;
    im.alt = zh() ? im.dataset.altZh : im.dataset.altEn;
    im.srcset = `${f}-900.webp 900w, ${f}-1760.webp 1760w`; im.src = `${f}-1760.webp`;
  });
}

/* ================================================================== two islands, one cable, one lid */

const cable = (() => {
  const strait = $('#strait'), section = $('#how'), log = $('#log'), away = $('#away'), lid = $('#lid'), laptop = $('#laptop');
  const JOBS = [['Edit rateLimit.ts', 'Edit rateLimit.ts'], ['Bash npm run test', 'Bash npm run test'], ['Read Dashboard.tsx', 'Read Dashboard.tsx'], ['Edit filters.md', 'Edit filters.md'], ['Bash pio run', 'Bash pio run'], ['Edit Dashboard.tsx', 'Edit Dashboard.tsx'], ['Bash npm run lint', 'Bash npm run lint'], ['Edit reconnect.c', 'Edit reconnect.c']];
  let night = false, n = 0, steps = 0, timer = 0, visible = false;
  const add = () => { const p = document.createElement('p'); p.textContent = JOBS[n++ % JOBS.length][0]; log.append(p); while (log.children.length > 3) log.firstChild.remove(); if (night) { steps++; words(); } };
  for (let i = 0; i < 3; i++) add();
  function words() {
    $$('span', lid).forEach((s) => { s.textContent = s.lang === 'en' ? (night ? 'Open it again' : 'Close the lid') : (night ? '再打开' : '合上盖子'); });
    laptop.setAttribute('aria-label', night ? t('Open the lid', '打开盖子') : t('Close the lid', '合上盖子')); laptop.setAttribute('aria-pressed', night);
    away.textContent = night ? t(`Lid closed, good night. Over there: ${steps} more ${steps === 1 ? 'step' : 'steps'} done.`, `盖子合上了，晚安。那边又干完了 ${steps} 步。`)
      : steps ? t(`Welcome back. ${steps} ${steps === 1 ? 'step' : 'steps'} happened while you were away.`, `回来啦。你不在的时候，它干完了 ${steps} 步。`) : '';
  }
  function toggle() { night = !night; if (night) steps = 0; section.classList.toggle('night', night); if (here === places.cable) { puppet.mustSleep = night; puppet.pointerMoved = puppet.clock; wake(); } words(); }
  lid.addEventListener('click', toggle); laptop.addEventListener('click', toggle);
  $('#route').addEventListener('click', (e) => {
    const b = e.target.closest('button'); if (!b) return;
    $$('button', $('#route')).forEach((x) => x.setAttribute('aria-pressed', x === b));
    $$('#routes [data-for]').forEach((p) => { p.hidden = p.dataset.for !== b.dataset.route; });
  });
  new IntersectionObserver((e) => { visible = e[0].isIntersecting; clearInterval(timer); if (visible) timer = setInterval(() => (night || !puppet.calm) && add(), 1900); }).observe(strait);
  function lay() {
    const s = strait.getBoundingClientRect(), a = $('.here .mound', strait).getBoundingClientRect(), b = $('.there .mound', strait).getBoundingClientRect(), r = $('#route').getBoundingClientRect();
    const ax = a.left - s.left + a.width * 0.78, bx = b.left - s.left + b.width * 0.22, y = a.bottom - s.top - 8, bed = r.top - s.top + r.height / 2, d = (bx - ax) * 0.3;
    const path = `M${ax} ${y}C${ax} ${bed} ${ax + d * 0.25} ${bed} ${ax + d} ${bed}L${bx - d} ${bed}C${bx - d * 0.25} ${bed} ${bx} ${bed} ${bx} ${y}`;
    $$('.wire path', strait).forEach((p) => p.setAttribute('d', path));
  }
  return { lay, words, get night() { return night; } };
})();

/* ================================================================== you, as dots */

const person = (() => {
  const stage = $('#stage'), cv = $('#person'), g = cv.getContext('2d');
  const seen = { roll: 0, yaw: 0, pitch: 0, gazeX: 0, gazeY: 0, eyeLeft: 1, eyeRight: 1, mouthOpen: 0, smile: 0, left: null, right: null };
  const sp = { roll: new Spring(), yaw: new Spring(), pitch: new Spring(), open: new Spring() };
  const mk = (s) => ({ s, x: new Spring(50 + s * 40), y: new Spring(104), up: new Spring(), lesson: 0, shape: openHand(s), turn: new Spring() });
  const hands = { '-1': mk(-1), '1': mk(1) };
  const LESSONS = [0, 6, 65, 18, 60, 19, 17];
  let W = 0, H = 0, visible = false, last = 0, moved = -99, ptr = null, chosen = { '-1': 0, '1': 0 }, shut = 0, began = 0;
  new IntersectionObserver((e) => { visible = e[0].isIntersecting; if (visible) { fit(); wake(); } }).observe(stage);
  function fit() { const d = Math.min(2, devicePixelRatio || 1); W = stage.clientWidth; H = stage.clientHeight; cv.width = W * d; cv.height = H * d; g.setTransform(d, 0, 0, d, 0, 0); }
  addEventListener('resize', () => visible && fit());
  const point = (e) => { const r = stage.getBoundingClientRect(); ptr = { x: clamp((e.clientX - r.left) / r.width * 2 - 1, -1, 1), y: clamp((e.clientY - r.top) / r.height, 0, 1) }; moved = performance.now() / 1000; wake(); };
  stage.addEventListener('pointermove', point);
  stage.addEventListener('pointerdown', (e) => { point(e); const s = ptr.x < 0 ? -1 : 1; chosen[s] = (chosen[s] + 1) % LESSONS.length; });

  /* Left alone, the dots go through a little routine */
  function routine(c) {
    const k = c % 17, r = { roll: 0, yaw: 0, pitch: 0, open: 0, L: null, R: null };
    if (k < 2) r.roll = -19; else if (k < 4) r.roll = 19;
    else if (k < 6.6) { r.yaw = 14; r.R = { x: 112, y: 8, turn: Math.sin(c * 11) * 17, lesson: 0 }; }
    else if (k < 10) { r.yaw = -12; r.L = { x: -10, y: 18, turn: 0, lesson: 6 }; }
    else if (k < 11.6) { r.open = 0.9; r.pitch = -6; }
    else if (k < 15) { r.roll = Math.sin(c * 4) * 11; r.L = { x: -14, y: 10, turn: 0, lesson: 18 }; r.R = { x: 114, y: 10, turn: 0, lesson: 18 }; }
    return r;
  }
  function steered() {
    const r = { roll: ptr.x * 17, yaw: ptr.x * 24, pitch: (ptr.y - 0.45) * 26, open: 0, L: null, R: null };
    const s = ptr.x < 0 ? -1 : 1, h = { x: 50 + s * (30 + Math.abs(ptr.x) * 62), y: -24 + ptr.y * 118, turn: 0, lesson: LESSONS[chosen[s]] };
    if (h.y < 84) { if (s < 0) r.L = h; else r.R = h; }
    return r;
  }
  const dot = (x, y, r = 2, a = 0.9, c = '244,240,231') => { g.fillStyle = `rgba(${c},${a})`; g.beginPath(); g.arc(x, y, r, 0, 7); g.fill(); };

  tickers.push((now) => {
    if (!visible || puppet.calm && last && now - moved > 0.6) return false;
    const dt = clamp(now - last, 0.001, 0.05); last = now;
    if (!W) fit();
    if (!began) began = now;
    const alone = now - moved > 3.2, r = puppet.calm ? (ptr ? steered() : routine(1)) : alone ? routine(now - began) : steered();
    sp.roll.step(r.roll, 2.2, 0.8, dt); sp.yaw.step(r.yaw, 2.4, 0.85, dt); sp.pitch.step(r.pitch, 2.4, 0.85, dt); sp.open.step(r.open, 3, 0.8, dt);
    if (now > shut + 0.14) shut = now + 2.4 + (Math.sin(now * 7) + 1) * 1.2;
    const lid = now > shut && !puppet.calm ? 0 : 1;
    Object.assign(seen, { roll: sp.roll.x, yaw: sp.yaw.x, pitch: sp.pitch.x, gazeX: clamp(sp.yaw.x / 24, -1, 1), gazeY: clamp(sp.pitch.x / 16, -1, 1), eyeLeft: lid, eyeRight: lid, blinks: true, mouthOpen: clamp(sp.open.x, 0, 1), smile: sp.open.x > 0.3 ? 0.7 : 0.1 });
    for (const s of [-1, 1]) {
      const h = hands[s], want = s < 0 ? r.L : r.R;
      h.up.step(want ? 1 : 0, 3, 0.9, dt);
      h.x.step(want ? want.x : 50 + s * 42, 3.4, 0.8, dt); h.y.step(want ? want.y : 112, 3.4, 0.8, dt); h.turn.step(want ? want.turn : 0, 6, 0.8, dt);
      if (want) h.lesson = want.lesson;
      h.shape = mixHands(h.shape, h.lesson && want ? rememberedHand(h.lesson, s, h.turn.x) : openHand(s, h.turn.x), 1 - Math.exp(-dt / 0.07));
      const out = Math.abs(h.x.x - 50);
      const o = want ? { x: 50 + s * clamp(36 + (out - 30) * 0.62, 36, 86), y: clamp(14 + (h.y.x + 10) * 0.86, 2, 100), turn: h.turn.x, lesson: h.lesson } : null;
      if (s < 0) seen.left = o; else seen.right = o;
    }

    /* drawing */
    const u = places.mirror.u ? places.mirror.u * 1.04 : 2, cx = W * (W < 700 ? 0.27 : 0.29), cy = H - (W < 700 ? 150 : 158);
    g.clearRect(0, 0, W, H);
    const P = (x, y) => ({ x: cx + (x - 50) * u, y: cy + (y - 90) * u });
    const roll = (x, y) => { const a = sp.roll.x * Math.PI / 180, dx = x - 50, dy = y - 60; return P(50 + dx * Math.cos(a) - dy * Math.sin(a), 60 + dx * Math.sin(a) + dy * Math.cos(a)); };
    const face = (dx, y) => { const a = Math.asin(clamp(dx / 21, -1, 1)) + sp.yaw.x * 0.9 * Math.PI / 180; return roll(50 + 21 * Math.sin(a), y + sp.pitch.x * 0.22); };
    const small = u < 1.4 ? 0.72 : 1;
    // Head
    for (let i = 0; i < 30; i++) { const a = i / 30 * 2 * Math.PI, p = roll(50 + Math.cos(a) * 21, 27 + Math.sin(a) * 26); dot(p.x, p.y, 1.7 * small, 0.62); }
    for (const s of [-1, 1]) {
      for (let i = 0; i < 4; i++) { const p = face(s * (4 + i * 3.6), 16.5 - Math.sin((i + 0.6) / 4 * 3) * 2); dot(p.x, p.y, 1.4 * small, 0.6); }
      for (let i = 0; i < 8; i++) { const a = i / 8 * 2 * Math.PI, p = face(s * 9 + Math.cos(a) * 4.2, 24 + Math.sin(a) * 2.5 * (lid || 0.1)); dot(p.x, p.y, 1.3 * small, 0.75); }
      if (lid) { const p = face(s * 9 + seen.gazeX * 1.5, 24 + seen.gazeY * 0.8); dot(p.x, p.y, 2.2 * small, 0.9); }
    }
    for (let i = 0; i < 3; i++) { const p = face(0, 27 + i * 3.4); dot(p.x, p.y, 1.3 * small, 0.5); }
    const o = seen.mouthOpen;
    if (o < 0.12) for (let i = 0; i < 7; i++) { const k = i / 3 - 1, p = face(k * 6, 43 - k * k * 2.2); dot(p.x, p.y, 1.4 * small, 0.75); }
    else for (let i = 0; i < 12; i++) { const a = i / 12 * 2 * Math.PI, p = face(Math.cos(a) * (6 - o), 43 + Math.sin(a) * 6 * o); dot(p.x, p.y, 1.4 * small, 0.8); }
    // Shoulders and arms
    const line = [];
    for (let i = 0; i <= 16; i++) { const k = i / 8 - 1; line.push(P(50 + k * 35, 72 + k * k * k * k * 9 - Math.max(0, 1 - Math.abs(k) * 2.4) * 11)); }
    line.forEach((p) => dot(p.x, p.y, 1.7 * small, 0.5));
    for (const s of [-1, 1]) for (let i = 1; i < 6; i++) { const p = P(50 + s * (36 - i * 0.7), 81 + i * 7); dot(p.x, p.y, 1.5 * small, 0.42 - i * 0.06); }
    for (const s of [-1, 1]) {
      const h = hands[s], a = clamp(h.up.x, 0, 1); if (a < 0.03) continue;
      const sh = P(50 + s * 34, 78), w = P(h.x.x, h.y.x), el = { x: (sh.x + w.x) / 2 + s * 15 * u, y: (sh.y + w.y) / 2 + 14 * u };
      g.globalAlpha = a;
      strokePts(g, [sh, el, w], 1, 'rgba(244,240,231,.22)');
      for (let i = 1; i < 4; i++) { dot(sh.x + (el.x - sh.x) * i / 4, sh.y + (el.y - sh.y) * i / 4, 1.5 * small, 0.45); dot(el.x + (w.x - el.x) * i / 4, el.y + (w.y - el.y) * i / 4, 1.5 * small, 0.45); }
      dot(el.x, el.y, 2.6 * small, 0.9);
      const q = h.shape.map((p) => ({ x: w.x + p.x * 15 * u, y: w.y + p.y * 15 * u }));
      for (let f = 0; f < 5; f++) strokePts(g, [q[0], ...q.slice(1 + f * 4, 5 + f * 4)], 1, 'rgba(110,222,162,.42)');
      q.forEach((p, i) => dot(p.x, p.y, (i % 4 === 0 ? 2.9 : 2.1) * small, 1, i % 4 === 0 && i ? '110,222,162' : '244,240,231'));
      g.globalAlpha = 1;
    }
    return !puppet.calm;
  });
  return { seen };
})();

/* ================================================================== it carries the download button */

const trophy = (() => {
  const el = $('#trophy'), a = $('a', el), y = new Spring(puppet.calm ? 1 : 0);
  let last = 0;
  const T = { up: puppet.calm };
  tickers.push((now) => {
    const dt = clamp(now - last, 0.001, 0.05); last = now;
    const p = places.get;
    if (puppet.calm) T.up = true;
    else if (here !== p) T.up = false;
    else T.up = puppet.standing && puppet.legs > 0.9 && ['seated', 'walkingHome', 'falling'].includes(puppet.body) && Math.abs(puppet.x.x) < 20;
    y.step(T.up ? 1 : 0, T.up ? 1.9 : 3.2, puppet.calm ? 1 : T.up ? 0.5 : 0.32, dt);
    if (y.x < 0) { y.x = 0; y.v *= -0.45; }
    if (here === p && puppet.hold) puppet.hold.y = 66 + (-6 - 66) * y.x;
    const wob = here === p && T.up && !puppet.calm ? (puppet.pose.lift - 13) * y.x : 0;
    el.style.transform = `translate(-50%, ${((1 - y.x) * 113 - wob) * (p.u || 2.5)}px)`;
    return here !== p && y.x > 0.001;
  });
  a.addEventListener('pointerenter', () => { if (here === places.get) { puppet.feel('happy', 1.2); wake(); } });
  return T;
})();
/* A key big enough to sit on. Press it and see */
const bigkey = $('#bigkey');
const dent = (ms) => { bigkey.classList.add('down'); setTimeout(() => bigkey.classList.remove('down'), ms); };
bigkey.addEventListener('pointerdown', () => { dent(160); if (here === places.key) { puppet.asleep = false; puppet.feel(puppet.random() < 0.5 ? 'surprised' : 'happy', 0.8); puppet.hop(190); wake(); } });
$$('.cta .solid').forEach((a) => a.addEventListener('pointerenter', () => { puppet.feel('happy', 1); wake(); }));

/* ================================================================== language */

const titles = { en: document.title.startsWith('islet：') ? 'islet: a native Mac window onto Claude Code on your other Mac' : document.title, zh: 'islet：坐在这台 Mac 前，看那台 Mac 上的 Claude Code 干活' };
function speak(l, chosen) {
  root.lang = l === 'zh' ? 'zh-Hans' : 'en'; document.title = titles[l];
  $$('[data-lang]').forEach((b) => b.setAttribute('aria-pressed', b.dataset.lang === l));
  $$('[data-href-zh]').forEach((a) => { a.dataset.hrefEn = a.dataset.hrefEn || a.href; a.href = l === 'zh' ? a.dataset.hrefZh : a.dataset.hrefEn; });
  if (chosen) {
    try { localStorage.setItem('islet.lang', l); } catch (e) { /* fine */ }
    if (/[?&]lang=/.test(location.search)) history.replaceState(null, '', location.pathname + location.hash);
  }
  shots(); demo.paint(); cable.words(); markKnown(); countLine(); named();
  signs.setAttribute('aria-label', t('Hand signs', '手势')); $('#route').setAttribute('aria-label', t('Connection', '连接方式')); $('#cut').setAttribute('aria-label', t('Compare the two looks', '对比两种外观'));
  $('#shade').setAttribute('aria-label', t('macOS Native: light or dark', 'macOS 原生风格：浅色或深色')); $('.finder').setAttribute('aria-label', t('An empty folder window: 0 items', '一个空的文件夹窗口：0 个项目'));
  $('#keys').setAttribute('aria-label', t('Try the app', '试一试'));
  requestAnimationFrame(() => { cable.lay(); needChoice = true; wake(); });
}
$$('[data-lang]').forEach((b) => b.addEventListener('click', () => {
  // Keep the same section under the eyes while the text around it changes length
  const s = $$('section').find((x) => x.getBoundingClientRect().bottom > 120), before = s.getBoundingClientRect().top;
  speak(b.dataset.lang, true);
  scrollBy({ top: s.getBoundingClientRect().top - before, behavior: 'instant' });
}));

/* Water, blinks and cable pulses rest when nobody sees them */
const io = new IntersectionObserver((es) => es.forEach((e) => e.target.classList.toggle('offscreen', !e.isIntersecting)));
$$('section').forEach((s) => io.observe(s));

speak(zh() ? 'zh' : 'en');
wake();
window.isletPage = { puppet, places, travel, get here() { return here; } };
})();
