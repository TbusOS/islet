/* The islander, ported from the app's own Swift (Sources/IsletPlay: Hand.swift, Puppet.swift, PuppetArt.swift).
   Same outline, same joints, same springs. Units are those of the drawing: 100 = its square, y down.
   Here the island's top edge is y 90, x 50 is the middle. No timers in this file: give it the time, it gives a pose. */
(function () {
'use strict';

const PI = Math.PI;
const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
const len = (p) => Math.hypot(p.x, p.y);
const sub = (a, b) => ({ x: a.x - b.x, y: a.y - b.y });
const add = (a, b, k = 1) => ({ x: a.x + b.x * k, y: a.y + b.y * k });
const rotated = (p, deg, c = { x: 0, y: 0 }) => {
  const a = deg * PI / 180, x = p.x - c.x, y = p.y - c.y;
  return { x: c.x + x * Math.cos(a) - y * Math.sin(a), y: c.y + x * Math.sin(a) + y * Math.cos(a) };
};

/* Damped spring: `hz` = how fast it answers, `damping` 1 = no overshoot */
class Spring {
  constructor(x = 0) { this.x = x; this.v = 0; }
  step(goal, hz, damping, dt) {
    const w = 2 * PI * hz, n = Math.max(1, Math.ceil(dt * w * 2.5)), h = dt / n;
    for (let i = 0; i < n; i++) {
      this.v += (w * w * (goal - this.x) - 2 * damping * w * this.v) * h;
      this.x += this.v * h;
    }
    if (Math.abs(this.x - goal) < 0.0015 && Math.abs(this.v) < 0.01) { this.x = goal; this.v = 0; }
  }
  set(x) { this.x = x; this.v = 0; }
}

/* ------------------------------------------------------------------ hands */

/* 21 joints: 0 wrist, then four per finger from base to tip (thumb, index, middle, ring, little).
   The wrist is the origin, 1 = the palm's length. side: -1 = screen left, 1 = screen right */
const BASES = [[-0.33, -0.97], [-0.08, -1.0], [0.17, -0.95], [0.40, -0.82]];
const LENGTHS = [0.86, 0.96, 0.88, 0.70], FAN = [-13, -3, 8, 21];

function makeHand(out, { turned = 0, side = 1, pinch = false } = {}) {
  const P = (x, y) => ({ x, y }), p = [P(0, 0)];
  if (pinch) p.push(P(-0.32, -0.28), P(-0.60, -0.60), P(-0.74, -0.96), P(-0.70, -1.24));
  else if (out.includes(0)) p.push(P(-0.32, -0.25), P(-0.62, -0.48), P(-0.86, -0.68), P(-1.06, -0.86));
  else p.push(P(-0.32, -0.25), P(-0.44, -0.52), P(-0.22, -0.68), P(0.02, -0.70));
  for (let i = 0; i < 4; i++) {
    const dir = rotated(P(0, -1), FAN[i]), b = P(BASES[i][0], BASES[i][1]), l = LENGTHS[i];
    if (pinch && i === 0) p.push(b, add(b, P(-0.20, -0.40)), add(b, P(-0.40, -0.46)), P(-0.66, -1.26));
    else if (out.includes(i + 1)) p.push(b, add(b, dir, l * 0.46), add(b, dir, l * 0.76), add(b, dir, l));
    else p.push(b, add(b, dir, l * 0.34), add(b, dir, l * 0.18), add(b, dir, -l * 0.10));
  }
  return p.map((q) => { const r = rotated(q, turned); return side > 0 ? r : { x: -r.x, y: r.y }; });
}

/* `lesson` = the app's number for a gesture: finger bits, 32 = thumb and index make a ring, bits 6+ = which way one finger points */
function rememberedHand(lesson, side, extra = 0) {
  const out = [0, 1, 2, 3, 4].filter((i) => lesson & (1 << i)), way = lesson >> 6;
  let turned = 0;
  if (out.length === 1 && out[0] === 0) turned = [0, 50, -40, -130][way] || 0;
  if (out.length === 1 && out[0] === 1) turned = [0, 0, 90, 180][way] || 0;
  return makeHand(out, { turned: turned + extra * side, side, pinch: !!(lesson & 32) });
}
const openHand = (side, turned = 0) => makeHand([0, 1, 2, 3, 4], { side, turned: turned * side });
const mixHands = (a, b, k) => a.map((p, i) => ({ x: p.x + (b[i].x - p.x) * k, y: p.y + (b[i].y - p.y) * k }));

/* Which of the four long fingers are straight (FingerReading, measured in the app on photos of 1351 people) */
function straightFingers(p) {
  const k = Math.max(0.01, len(sub(p[9], p[0])), len(sub(p[5], p[17])) * 1.2, len(sub(p[5], p[0])) * 0.95);
  const further = [0.03, 0.12, 0.09, 0.19], beyond = [0.31, 0.40, 0.37, 0.39], r = [];
  for (let f = 1; f <= 4; f++) {
    const base = p[1 + f * 4], mid = p[2 + f * 4], tip = p[4 + f * 4];
    const a = (len(sub(tip, p[0])) - len(sub(mid, p[0]))) / k - further[f - 1];
    const u = sub(base, p[0]), ul = Math.max(1e-4, len(u)), t = sub(tip, base);
    const b = (t.x * u.x + t.y * u.y) / ul / k - beyond[f - 1];
    r.push(0.5 + (a / 0.5 + b / 0.7) * 0.5 > 0.5);
  }
  return r;
}

/* ------------------------------------------------------------------ drawing */

const COLORS = {
  body: '#D8D2C4', bodyLight: '#E7E2D7', bodyDeep: '#C9C1B0', shade: '#948B78', ink: '#0F1C22', glint: '#F4F0E7',
  sprout: '#6EDEA2', blush: '#D98E78', tongue: '#C9776A', note: '#F4F0E7', rim: null, amber: '#FFB334',
};

const bodyPath = new Path2D('M50 24C71 24 86 45 86 70C86 86 76 94 50 94C24 94 14 86 14 70C14 45 29 24 50 24Z');
const sproutPath = new Path2D('M50 19Q46 2 29 6Q33 23 50 19ZM50 19Q53 6 66 9Q63 22 50 19Z');
const stemPath = new Path2D('M48 19a2 2 0 0 1 4 0v6a2 2 0 0 1-4 0Z');
const SIDES = [-1, 1];
const PALM = 16.5, GROUND = 92;

const ell = (c, x, y, rx, ry) => { c.beginPath(); c.ellipse(x, y, Math.max(0, rx), Math.max(0, ry), 0, 0, 2 * PI); c.fill(); };
const alpha = (hex, a) => {
  const v = parseInt(hex.slice(1), 16);
  return `rgba(${v >> 16 & 255},${v >> 8 & 255},${v & 255},${clamp(a, 0, 1)})`;
};
const quadAt = (a, q, b, t) => {
  const u = 1 - t;
  return { x: u * u * a.x + 2 * u * t * q.x + t * t * b.x, y: u * u * a.y + 2 * u * t * q.y + t * t * b.y };
};

function strokePts(c, pts, width, color) {
  c.beginPath();
  pts.forEach((p, i) => (i ? c.lineTo(p.x, p.y) : c.moveTo(p.x, p.y)));
  c.lineWidth = width; c.strokeStyle = color; c.lineCap = 'round'; c.lineJoin = 'round';
  c.stroke();
}

/* First `share` of a polyline, by length */
function trimPts(pts, share) {
  let total = 0;
  for (let i = 1; i < pts.length; i++) total += len(sub(pts[i], pts[i - 1]));
  let left = total * share;
  const r = [pts[0]];
  for (let i = 1; i < pts.length && left > 0; i++) {
    const d = len(sub(pts[i], pts[i - 1]));
    if (d >= left) { r.push(add(pts[i - 1], sub(pts[i], pts[i - 1]), d ? left / d : 0)); break; }
    r.push(pts[i]); left -= d;
  }
  return r;
}

/* Five fingers from the joints: straight ones behind the palm, folded ones over it */
function drawHand(c, hand, wrist, k, C) {
  if (k <= 0.5) return;
  const P = (i) => ({ x: wrist.x + hand[i].x * k, y: wrist.y + hand[i].y * k });
  const mid = (a, b) => ({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 });
  const w = k * 0.36, edge = k * 0.085;
  const fingers = [0, 1, 2, 3, 4].map((f) => {
    const j = [0, 1, 2, 3].map((n) => P(1 + f * 4 + n)), m1 = mid(j[0], j[1]), m2 = mid(j[1], j[2]), pts = [j[0], m1];
    for (let t = 1; t <= 7; t++) pts.push(quadAt(m1, j[1], m2, t / 7));
    for (let t = 1; t <= 7; t++) pts.push(quadAt(m2, j[2], j[3], t / 7));
    return pts;
  });
  const stroke = (f) => {
    const width = w * (f === 0 ? 1.12 : f === 4 ? 0.88 : 1);
    strokePts(c, fingers[f], width + 2 * edge, C.shade);
    strokePts(c, fingers[f], width, C.body);
  };
  const out = straightFingers(hand);
  for (let f = 4; f >= 1; f--) if (out[f - 1]) stroke(f);
  const ring = [0, 1, 5, 9, 13, 17].map(P);
  const m = { x: ring.reduce((s, p) => s + p.x, 0) / 6, y: ring.reduce((s, p) => s + p.y, 0) / 6 };
  const palm = () => {
    c.beginPath();
    ring.forEach((p, i) => {
      const x = m.x + (p.x - m.x) * 0.86, y = m.y + (p.y - m.y) * 0.86;
      if (i) c.lineTo(x, y); else c.moveTo(x, y);
    });
    c.closePath();
  };
  c.lineCap = c.lineJoin = 'round';
  palm(); c.lineWidth = w * 1.05 + 2 * edge; c.strokeStyle = C.shade; c.stroke();
  for (let f = 1; f <= 4; f++) if (out[f - 1]) strokePts(c, trimPts(fingers[f], 0.55), w * 0.96, C.body);
  palm(); c.lineWidth = w * 1.05; c.strokeStyle = C.body; c.stroke(); c.fillStyle = C.body; c.fill();
  for (let f = 1; f <= 4; f++) if (!out[f - 1]) stroke(f);
  stroke(0);
  strokePts(c, trimPts(fingers[0], 0.4), w * 1.1, C.body);
}

/* A point on the front of the head after turning and nodding: like dots on a ball */
function onHead(dx, y, pose) {
  const r = 35, a = Math.asin(clamp(dx / r, -1, 1)), t = a + pose.yaw * 0.85 * PI / 180;
  return { x: 50 + r * Math.sin(t), y: y + 26 * Math.sin(pose.pitch * PI / 180), q: Math.max(0, Math.cos(t)) / Math.max(0.2, Math.cos(a)) };
}

function drawFace(c, pose, C) {
  const line = (w = 2.8) => { c.lineWidth = w; c.lineCap = c.lineJoin = 'round'; c.strokeStyle = C.ink; c.stroke(); };
  if (pose.blush > 0.02) {
    c.fillStyle = alpha(C.blush, 0.42 * pose.blush);
    for (const s of SIDES) { const p = onHead(s * 23.5, 74, pose); ell(c, p.x, p.y, 5.5 * p.q, 3); }
  }
  const closed = (x, y, q) => { c.beginPath(); c.moveTo(x - 6 * q, y); c.quadraticCurveTo(x, y + 5, x + 6 * q, y); line(); };
  for (const s of SIDES) {
    const e = onHead(s * 13, 64, pose), q = e.q;
    if (q <= 0.12) continue;
    let lid = s < 0 ? pose.eyeLeft : pose.eyeRight;
    const m = pose.think > 0.3 ? 'calm' : pose.mood;   // a puzzled face goes before any mood
    if (m === 'happy') { c.beginPath(); c.moveTo(e.x - 6 * q, e.y + 2.5); c.quadraticCurveTo(e.x, e.y - 8, e.x + 6 * q, e.y + 2.5); line(); continue; }
    if (m === 'sleepy' || (m === 'wink' && s > 0)) { closed(e.x, e.y, q); continue; }
    if (m === 'squeezed') { c.beginPath(); c.moveTo(e.x + s * 5 * q, e.y - 5); c.lineTo(e.x - s * 4 * q, e.y); c.lineTo(e.x + s * 5 * q, e.y + 5); line(); continue; }
    if (m === 'dizzy') {
      const turn = pose.clock * 7 * s;
      c.beginPath();
      for (let i = 0; i <= 40; i++) {
        const a = i / 40 * 4.2 * PI, r = 0.6 + i / 40 * 7, x = e.x + Math.cos(a + turn) * r * q, y = e.y + Math.sin(a + turn) * r;
        if (i) c.lineTo(x, y); else c.moveTo(x, y);
      }
      line(1.9); continue;
    }
    if (m === 'surprised') lid *= 1.18;
    const ax = e.x + pose.gazeX * 3.4 * q, ay = e.y + pose.gazeY * 3.2;
    if (lid <= 0.16) { closed(ax, ay + 1, q); continue; }
    const ry = 8.6 * lid, rx = 6.5 * (lid > 1 ? 1 + (lid - 1) * 0.5 : 1) * q, cy = ay + (8.6 - Math.min(8.6, ry)) * 0.55;
    c.fillStyle = C.ink; ell(c, ax, cy, rx, ry);
    if (lid > 0.45) { c.fillStyle = C.glint; ell(c, ax - 2.2 * q + pose.gazeX * 0.8, cy - ry * 0.40, 2.2 * q, 2.2); }
  }
  // Mouth
  const p = onHead(0, 78, pose), sad = pose.mood === 'sad' || pose.mood === 'dizzy';
  if (pose.think > 0.3) {
    // A small mouth pulled to one side, a little wavy: "hm"
    const x = p.x + pose.ponder * 4 * pose.think;
    c.beginPath(); c.moveTo(x - 4.6 * p.q, p.y + 1.2);
    c.bezierCurveTo(x - 1.6 * p.q, p.y - 3.4, x + 1.2 * p.q, p.y + 3.6, x + 4.6 * p.q, p.y - 0.6);
    c.lineWidth = 2.3; c.lineCap = 'round'; c.strokeStyle = alpha(C.ink, 0.85); c.stroke();
    return;
  }
  const o = pose.mood === 'surprised' ? Math.max(0.35, pose.mouthOpen) : pose.mouthOpen, s = pose.smile, w = (3.2 + 3 * s + 2.2 * o) * p.q;
  if (o < 0.07) {
    const y = p.y - (sad ? -1.5 : 0.5);
    c.beginPath(); c.moveTo(p.x - w, y); c.quadraticCurveTo(p.x, p.y + (sad ? -2.5 : 3.6 + 2.6 * s), p.x + w, y);
    c.lineWidth = 2.1; c.lineCap = 'round'; c.strokeStyle = alpha(C.ink, 0.85); c.stroke();
    return;
  }
  const h = 2.4 + 12.5 * o, top = p.y - 1.5 - 1.5 * o, ty = top + 1.2 * (1 - s);
  const jaw = () => {
    c.beginPath(); c.moveTo(p.x - w, ty);
    c.quadraticCurveTo(p.x, top - 1.8 * (1 - s) + 0.8 * s, p.x + w, ty);
    c.bezierCurveTo(p.x + w * 1.05, top + h * 1.25, p.x - w * 1.05, top + h * 1.25, p.x - w, ty);
    c.closePath();
  };
  jaw(); c.fillStyle = C.ink; c.fill();
  if (o > 0.25) { c.save(); jaw(); c.clip(); c.fillStyle = C.tongue; ell(c, p.x, top + h * 1.02, w * 0.75, h * 0.4); c.restore(); }
}

/* What head and body turn around when it leans */
const HINGE = { x: 50, y: 80 };

/* The body, stretched and bent: everything from the cheeks up turns, the bottom stays where it sits */
function bodyOutline(c, pose) {
  const wide = 1 / Math.sqrt(Math.max(0.3, pose.stretch));
  const P = (x, y) => {
    const p = { x: 50 + (x - 50) * wide, y: GROUND - (GROUND - y) * pose.stretch }, t = clamp((94 - y) / 8, 0, 1);
    const bent = t * t * (3 - 2 * t), k = bent + (1 - bent) * pose.stiff, r = rotated(p, pose.tilt, HINGE);
    return [p.x + (r.x - p.x) * k, p.y + (r.y - p.y) * k];
  };
  c.beginPath(); c.moveTo(...P(50, 24));
  c.bezierCurveTo(...P(71, 24), ...P(86, 45), ...P(86, 70)); c.bezierCurveTo(...P(86, 86), ...P(76, 94), ...P(50, 94));
  c.bezierCurveTo(...P(24, 94), ...P(14, 86), ...P(14, 70)); c.bezierCurveTo(...P(14, 45), ...P(29, 24), ...P(50, 24));
  c.closePath();
}

/* Draws one pose. The context's origin is the design space's; y 90 is the edge it sits behind.
   edge(x) = how far the island's top is below y 90 there (0 for a flat card) */
function drawPuppet(c, pose, C, edge = () => 0, shadow = true) {
  const legs = pose.legs;
  c.save();
  // Its own small shadow, smaller the higher it is
  const high = Math.max(0, pose.lift - pose.leanLift - 13 * legs);
  if (shadow && legs > 0.02 && !pose.offEdge && high < 56) {
    const r = 26 * (1 - high / 90);
    c.fillStyle = `rgba(0,0,0,${0.34 * legs * (1 - high / 56)})`;
    ell(c, 50 + pose.x, 91.5 + edge(pose.x), r, 2);
  }
  c.translate(pose.x, -pose.lift + edge(pose.x));

  if (legs > 0.02) {
    for (const s of SIDES) {
      const phase = pose.stride * PI + (s < 0 ? 0 : PI), step = Math.cos(phase) * 8 * pose.walking, up = Math.max(0, Math.sin(phase)) * 6 * pose.walking;
      const hx = 50 + s * 13, hy = 86, fx = 50 + s * 14 + step, fy = 90 + 13 * legs - up;
      c.beginPath(); c.moveTo(hx, hy); c.quadraticCurveTo((hx + fx) / 2 + step * 0.3, (hy + fy) / 2, fx, fy);
      c.lineWidth = 7.5; c.lineCap = 'round'; c.strokeStyle = C.bodyDeep; c.stroke();
      c.beginPath(); c.roundRect(fx - 7 + s * 2, fy - 3.6, 14, 7.6, 3.8); c.fillStyle = C.shade; c.fill();
    }
  }

  // Everything that a sitting body hides behind the edge
  c.save();
  if (legs < 0.98) {
    // Along the edge, also where the hill slopes
    const y = 90 + pose.lift + legs * 26, e0 = edge(pose.x);
    c.beginPath(); c.moveTo(-400, -600); c.lineTo(-400, y);
    for (let x = -60; x <= 160; x += 5) c.lineTo(x, y + edge(pose.x + x - 50) - e0);
    c.lineTo(500, y); c.lineTo(500, -600); c.clip();
  }
  for (const s of SIDES) drawArm(c, pose, s, C, true);
  const lean = () => {
    c.save();
    c.translate(HINGE.x, HINGE.y); c.rotate(pose.tilt * PI / 180); c.translate(-HINGE.x, -HINGE.y);
    c.translate(50, GROUND); c.scale(1 / Math.sqrt(Math.max(0.3, pose.stretch)), pose.stretch); c.translate(-50, -GROUND);
  };
  lean();
  // Sprout
  c.save();
  c.translate(50 + pose.yaw * 0.10, 25); c.rotate((pose.sprout + pose.yaw * 0.12) * PI / 180);
  c.scale(1 - Math.abs(pose.yaw) / 160, 1 - pose.asleep * 0.12); c.translate(-50, -25);
  c.fillStyle = C.sprout; c.fill(stemPath); c.fill(sproutPath);
  c.restore();
  c.restore();
  bodyOutline(c, pose);
  if (C.rim) { c.lineWidth = 2; c.strokeStyle = C.rim; c.stroke(); }
  const lit = rotated({ x: 40, y: 40 }, pose.tilt * 0.5, HINGE), g = c.createRadialGradient(lit.x, lit.y, 6, 50, 62, 52);
  g.addColorStop(0, C.bodyLight); g.addColorStop(0.55, C.body); g.addColorStop(1, C.bodyDeep);
  c.fillStyle = g; c.fill();
  lean();
  drawFace(c, pose, C);
  c.restore();
  c.restore();

  for (const s of SIDES) drawArm(c, pose, s, C, false);
  drawNotes(c, pose, C);
  c.restore();
}

function drawArm(c, pose, s, C, behind) {
  const a = s < 0 ? pose.left : pose.right;
  if (a.out <= 0.03) return;
  const st = pose.stretch;
  const root = rotated({ x: 50 + s * 31 / Math.sqrt(Math.max(0.4, st)), y: GROUND - (GROUND - 72) * st }, pose.tilt, HINGE);
  const wrist = { x: root.x + (a.x - root.x) * a.out, y: root.y + (a.y - root.y) * a.out };
  const d = len(sub(wrist, root)), slack = Math.max(0, 46 - d) * 0.75;
  const elbow = { x: (root.x + wrist.x) / 2 + s * slack * 0.8, y: (root.y + wrist.y) / 2 + 5 + slack * 0.45 };
  const part = (from) => { const r = []; for (let i = 0; i <= 14; i++) r.push(quadAt(root, elbow, wrist, from + (1 - from) * i / 14)); return r; };
  if (behind) { strokePts(c, part(0), 8, C.body); return; }
  strokePts(c, part(0.22), 9.4, C.shade);
  strokePts(c, part(0.05), 8, C.body);
  drawHand(c, a.shape, wrist, PALM * Math.min(1, a.out * 1.5) * (1 + a.pop * 0.7), C);
}

function drawNotes(c, pose, C) {
  if (pose.think > 0.02) {
    for (let i = 0; i < 3; i++) {
      // Growing dots, up and away from the head
      const beat = Math.max(0, Math.sin(pose.clock * 8 - i * 1.1)), r = (2.1 + i) * pose.think * (0.85 + 0.25 * beat);
      c.fillStyle = alpha(C.note, (0.6 + 0.4 * beat) * pose.think);
      ell(c, 57 + i * 9.5, 1 - i * 5.5 - beat * 1.8, r, r);
    }
  }
  if (pose.idea > 0.02) {
    // Got it: rays that shoot out and thin away
    const near = 5 + 9 * Math.sqrt(1 - pose.idea), far = near + 7 * pose.idea;
    for (let i = 0; i < 5; i++) {
      const a = (-150 + i * 30) * PI / 180, at = (r) => ({ x: 50 + Math.cos(a) * r * 1.5, y: 2 + Math.sin(a) * r });
      strokePts(c, [at(near), at(far)], 2.6 * pose.idea + 0.6, alpha(C.sprout, Math.min(1, pose.idea * 1.6)));
    }
  }
  if (pose.asleep > 0.02) {
    for (let i = 0; i < 3; i++) {
      const t = (pose.clock * 0.32 + i / 3) % 1, s = 3 + 4.5 * t, x = 74 + t * 17 + Math.sin(t * 6) * 2, y = 26 - t * 26;
      strokePts(c, [{ x, y }, { x: x + s, y }, { x, y: y + s }, { x: x + s, y: y + s }], 1.5, alpha(C.note, Math.sin(t * PI) * 0.8 * pose.asleep));
    }
  }
  // The amber light of the app icon: "needs you"
  if (pose.lamp > 0.02) {
    const k = pose.lamp, r = 5.4 * (0.4 + 0.6 * k);
    c.fillStyle = alpha(C.amber, 0.26 * k); ell(c, 88, 20, r * 1.9, r * 1.9);
    c.fillStyle = alpha(C.amber, k); ell(c, 88, 20, r, r);
  }
}

/* ------------------------------------------------------------------ motion */

const STUDY = 1.3;   // how long it thinks about a sign it has never seen; the app takes 0.95 s, but there the hand is already up

const newArm = (side) => ({ out: 0, x: 50, y: 74, shape: openHand(side), pop: 0 });

class Puppet {
  constructor() {
    this.pose = {
      x: 0, lift: 0, tilt: 0, stretch: 1, yaw: 0, pitch: 0, gazeX: 0, gazeY: 0, eyeLeft: 1, eyeRight: 1, mouthOpen: 0, smile: 0,
      mood: 'calm', blush: 0, sprout: 0, left: newArm(-1), right: newArm(1), legs: 0, leanLift: 0, stride: 0, walking: 0,
      think: 0, ponder: 0, idea: 0, stiff: 0, asleep: 0, clock: 0, lamp: 0, offEdge: false,
    };
    this.calm = false;                 // Reduce Motion: it answers, but nothing moves by itself
    this.range = 90;                   // how far its ground reaches to each side
    this.pointer = null;               // in its own space
    this.mirror = null;                // the person it copies
    this.learned = new Set();          // gestures it has worked out before
    this.reset();
    this.body = 'seated'; this.clock = 0; this.started = false; this.seed = 0x9E3779B9;
    this.x = new Spring(); this.lift = new Spring(); this.stretch = new Spring(1); this.tilt = new Spring(); this.sprout = new Spring();
    this.rise = new Spring(); this.legs = 0; this.gravity = 900;
    this.pressedAt = 0; this.pressPoint = { x: 0, y: 0 }; this.grab = { x: 0, y: 0 }; this.clicks = []; this.pointerMoved = 0;
    this.mood = 'calm'; this.moodUntil = 0; this.blinkAt = 2; this.glanceAt = 5; this.glance = { x: 0, y: 0 };
    this.asleep = false; this.hello = null; this.act = null; this.tricks = 0; this.shrugAt = -9; this.ideaAt = -9;
    this.arms = { '-1': this.freshArm(), '1': this.freshArm() };
    this.on = () => {};                // events for the page: thinking, learned, knew, landed, fell
  }
  freshArm() { return { x: new Spring(50), y: new Spring(74), pop: new Spring(), out: 0, puzzling: 0, studied: 0, shown: 0 }; }

  /* What the page asks of it at this spot */
  reset() {
    this.goal = 0; this.speed = 60; this.raise = 0; this.hold = null; this.lampOn = false; this.look = null; this.mustSleep = false;
    this.mirror = null; this.standing = false; this.smiling = 0; this.wide = 1; this.eager = 7; this.sleepAfter = 28;
  }

  random() { this.seed ^= this.seed << 13; this.seed ^= this.seed >>> 17; this.seed ^= this.seed << 5; return (this.seed >>> 0) % 10000 / 10000; }
  feel(mood, seconds) { this.mood = mood; this.moodUntil = this.clock + seconds; }
  setPointer(p) { if (p && (!this.pointer || Math.abs(p.x - this.pointer.x) + Math.abs(p.y - this.pointer.y) > 0.4)) this.pointerMoved = this.clock; this.pointer = p; }
  get flying() { return this.body === 'flying'; }

  /* ---- mouse */
  press(p) {
    if (this.body === 'gone') return;
    this.body = 'pressed'; this.pressedAt = this.clock; this.pressPoint = p;
    this.grab = { x: this.x.x + 50 - p.x, y: -this.lift.x + 60 - p.y };
    this.asleep = false; this.pointerMoved = this.clock; this.hello = null; this.act = null;
  }
  drag(p) {
    this.pointerMoved = this.clock; this.pointer = p;
    if (this.body === 'pressed' && len(sub(p, this.pressPoint)) > 5) { this.body = 'held'; this.feel('surprised', 0.5); }
  }
  release() {
    if (this.body !== 'pressed' && this.body !== 'held') return;
    const wasClick = this.body === 'pressed';
    this.gravity = 900;
    this.body = this.lift.x > 1 || Math.abs(this.x.x - this.goal) > 1 ? 'falling' : 'seated';
    if (!wasClick) return;
    this.clicks = this.clicks.filter((t) => this.clock - t < 1.8); this.clicks.push(this.clock);
    if (!this.calm) { this.stretch.v += 5.5; this.lift.v += 60; this.body = 'falling'; }
    if (this.clicks.length >= 5) { this.clicks = []; this.feel('dizzy', 2.4); return; }
    this.feel(...[['happy', 1.1], ['wink', 0.7], ['squeezed', 0.6], ['happy', 1.3]][Math.floor(this.random() * 4)]);
    if (this.clicks.length !== 1 || this.mirror) return;
    const side = this.pressPoint.x - 50 < this.x.x ? -1 : 1, known = [...this.learned].sort((a, b) => a - b);
    this.tricks++;
    if (this.tricks % 2 === 1 && known.length) this.act = { lesson: known[(this.tricks >> 1) % known.length], side, from: this.clock, solve: this.clock, known: true, hold: 1.9 };
    else this.hello = { side, from: this.clock };
  }

  greet(side = 1) { this.hello = { side, from: this.clock }; this.feel('happy', 1.4); this.asleep = false; }
  hop(v = 95) {
    if (this.calm || !['seated', 'walkingHome'].includes(this.body)) return;
    this.stretch.v += 3.2; this.lift.v += v; this.gravity = 900; this.body = 'falling';
  }
  shrug() { this.shrugAt = this.clock; }

  /* Someone shows it a hand sign. New: it looks at its hand, then away, chin on its fist, and thinks. Known: there it is */
  teach(lesson, side) {
    const known = this.learned.has(lesson);
    this.asleep = false; this.hello = null; this.pointerMoved = this.clock;
    if (!known) this.mood = 'calm';   // thinking looks like thinking, whatever it felt a moment ago
    this.act = { lesson, side, from: this.clock, solve: this.clock + (known ? 0.12 : STUDY), known, hold: known ? 1.9 : 2.5 };
    this.on(known ? 'knows' : 'thinking', lesson);
  }

  /* Jump to where it now belongs. (x, lift) is where it is, measured from the new place */
  flyFrom(x, lift) {
    this.x.set(x); this.lift.set(lift);
    if (this.calm) { this.x.set(this.goal); this.lift.set(0); this.body = 'seated'; this.legs = 0; this.act = this.hello = null; this.on('landed'); return; }
    const apex = Math.max(lift + 34, 58);
    this.gravity = clamp(1000 + Math.abs(apex) * 2.2, 1000, 3200);
    this.lift.v = Math.sqrt(2 * this.gravity * (apex - lift));
    const t = this.lift.v / this.gravity + Math.sqrt(2 * apex / this.gravity);
    this.x.v = (this.goal - x) / t;
    this.stretch.v += 2.5;
    this.asleep = false; this.act = this.hello = null; this.body = 'flying';
  }

  /* ---- one step */
  step(now) {
    if (!this.started) { this.started = true; this.clock = now; this.pointerMoved = now; this.blinkAt = now + 1.5; this.glanceAt = now + 3; }
    const dt = clamp(now - this.clock, 0.001, 0.05);
    this.clock = now;
    this.stepBody(dt); this.stepArms(dt); this.stepFace(dt);
    this.pose.clock = now;
  }
  ease(o, key, to, tau, dt) { o[key] += (to - o[key]) * (1 - Math.exp(-dt / tau)); if (Math.abs(o[key] - to) < 0.0005) o[key] = to; }

  stepBody(dt) {
    const { pose, x, lift, stretch, tilt, calm } = this, before = x.x, seen = this.mirror;
    let stretchGoal = 1, tiltGoal = 0, legsGoal = 0, walk = false;
    switch (this.body) {
      case 'pressed': stretchGoal = this.clock - this.pressedAt > 0.5 ? 0.74 : 0.80; break;
      case 'held': {
        const p = add(this.pointer || this.pressPoint, this.grab), hz = calm ? 6 : 3.6, d = calm ? 1 : 0.62;
        x.step(p.x - 50, hz, d, dt); lift.step(60 - p.y, hz, d, dt);
        legsGoal = 1;
        tiltGoal = clamp(-x.v * 0.09, -42, 42);
        stretchGoal = 1 + clamp(Math.abs(lift.v) * 0.0009 + Math.hypot(x.v, lift.v) * 0.0002, 0, 0.30);
        break;
      }
      case 'flying': case 'falling': {
        lift.v -= this.gravity * dt; lift.x += lift.v * dt; x.x += x.v * dt;
        if (this.body === 'falling') x.v *= Math.exp(-dt * 2.5);
        legsGoal = lift.x > 14 || this.body === 'flying' ? 1 : 0;
        tiltGoal = clamp(x.v * 0.04, -20, 20);
        const off = Math.abs(x.x) > this.range;
        pose.offEdge = off && lift.x < 4;
        if (this.body === 'falling' && off) {
          if (lift.x < -this.depth) { this.body = 'gone'; this.goneAt = this.clock; this.on('fell'); }
          break;
        }
        if (lift.x <= 0 && lift.v < 0) {
          const hit = -lift.v, flew = this.body === 'flying';
          lift.set(0); x.v = 0;
          if (flew) x.x = this.goal;
          if (!calm) stretch.v -= clamp(hit * 0.02, 0.5, 8);
          if (hit > 330 && !flew) this.feel('squeezed', 0.45);
          pose.offEdge = false;
          this.body = Math.abs(x.x - this.goal) > 3 ? 'walkingHome' : 'seated';
          this.on('landed');
        }
        break;
      }
      case 'gone': return;
      default: lift.step(0, 5, 1, dt);
    }
    if (this.body === 'seated' || this.body === 'walkingHome') {
      const gap = this.goal - x.x;
      if (Math.abs(gap) > 2.5) this.body = 'walkingHome';
      if (this.standing) legsGoal = 1;
      if (this.body === 'walkingHome' && Math.abs(gap) > 0.5) {
        legsGoal = 1; walk = this.legs > 0.55;
        if (calm) { x.set(this.goal); } else if (walk) {
          const want = clamp(gap * this.eager, -this.speed, this.speed);
          x.v += (want - x.v) * (1 - Math.exp(-dt / 0.06)); x.x += x.v * dt;
        }
      } else {
        x.v *= Math.exp(-dt * 14); x.x += x.v * dt; this.body = 'seated';
      }
      tiltGoal = clamp(x.v * 0.035, -12, 12);
    }

    this.ease(pose, 'walking', walk && Math.abs(x.v) > 6 ? 1 : 0, 0.07, dt);
    pose.stride += Math.abs(x.x - before) * 0.13;
    this.ease(this, 'legs', legsGoal, legsGoal > this.legs ? 0.09 : 0.14, dt);
    this.rise.step(this.legs, 4.5, calm ? 1 : 0.6, dt);
    stretch.step(stretchGoal, calm ? 6 : 3.4, calm ? 1 : 0.34, dt);
    if (seen && this.body !== 'held' && this.body !== 'pressed') {
      const k = 1 - Math.exp(-dt / 0.03);
      tilt.x += (clamp(seen.roll, -55, 55) - tilt.x) * k; tilt.v = 0;
    } else tilt.step(tiltGoal, calm ? 5 : 2.6, calm ? 1 : 0.38, dt);
    pose.tilt = tilt.x - (calm ? 0 : pose.ponder * pose.think * 6);

    pose.x = x.x;
    pose.legs = this.legs;
    pose.stretch = clamp(stretch.x, 0.55, 1.45);
    // Leaning over an edge lifts the middle a little, or the face would sink into the island
    pose.leanLift = Math.abs(Math.sin(pose.tilt * PI / 180)) * 3 * (1 - this.legs);
    this.ease(pose, 'stiff', this.body === 'held' || this.body === 'flying' || this.body === 'falling' && lift.x > 14 ? 1 : 0, 0.10, dt);
    pose.lift = lift.x + this.rise.x * 13 + (calm ? 0 : Math.abs(Math.sin(pose.stride * PI)) * 2.2 * pose.walking) + pose.leanLift;
    // The sprout lags behind everything the head does
    this.sprout.step(calm ? 0 : clamp(-(x.v * 0.10) - tilt.v * 0.03 - pose.tilt * 0.25, -45, 45), 2.3, 0.25, dt);
    pose.sprout = clamp(this.sprout.x, -60, 60);
    this.ease(pose, 'lamp', this.lampOn && this.body !== 'gone' ? 1 : 0, 0.12, dt);
  }

  stepArms(dt) {
    const { pose, body, calm, clock } = this, seen = this.mirror;
    let thinking = false;
    for (const s of SIDES) {
      const a = this.arms[s], p = s < 0 ? pose.left : pose.right;
      let gx = 50 + s * 34, gy = 80, out = 0, quick = false, shape = openHand(s);
      const act = this.act && this.act.side === s ? this.act : null;
      const free = body === 'seated' || body === 'walkingHome' || body === 'falling';
      if (body === 'held') {
        out = 1; gx = 50 + s * 50; gy = 44 + (calm ? 0 : Math.sin(clock * 17 + (s < 0 ? 0 : 1.7)) * 5);
      } else if (body === 'flying' || (body === 'falling' && this.lift.x > 14 && !act && !seen)) {
        out = 1; gx = 50 + s * 44; gy = 34;
      } else if (act && free) {
        const t = clock - act.from;
        if (clock < act.solve) {
          // Works it out: an open hand, fingers feeling their way
          out = 1; gx = 50 + s * 50; gy = 47;
          if (!act.known) {
            thinking = true;
            shape = this.attempt(openHand(s), rememberedHand(act.lesson, s), t / STUDY);
          }
        } else if (clock < act.solve + act.hold) {
          if (!act.shown) {
            act.shown = true;
            if (!act.quiet) this.learned.add(act.lesson);
            if (!calm) { a.pop.v += act.known ? 2.5 : 6; if (!act.known) this.hop(); }
            if (!act.known) { this.feel('happy', 1.3); this.ideaAt = clock; }
            if (!act.quiet) this.on(act.known ? 'knew' : 'learned', act.lesson);
          }
          out = 1; gx = 50 + s * 52; gy = 50 + (calm ? 0 : Math.sin((clock - act.solve) * 2 * PI * 1.6) * 2.5);
          shape = rememberedHand(act.lesson, s);
        } else this.act = null;
      } else if (seen && free) {
        const h = s < 0 ? seen.left : seen.right;
        if (h) {
          out = 1; quick = true; gx = h.x; gy = h.y;
          shape = this.watch(h, s, a, dt);
          if (a.puzzling) thinking = true;
        } else {
          a.puzzling = 0; a.shown = 0;
          if (this.arms[-s].puzzling) [out, gx, gy, shape] = this.chin(s);
        }
      } else if (this.act && free && !this.act.known && clock < this.act.solve) {
        [out, gx, gy, shape] = this.chin(s);
      } else if (this.hold) {
        out = 1; gx = 50 + s * this.hold.x; gy = this.hold.y;
        shape = openHand(s, 6);
      } else if (this.hello && this.hello.side === s) {
        const t = clock - this.hello.from;
        if (t < 1.5) {
          out = 1; gx = 50 + s * 50; gy = 44;
          shape = makeHand([0, 1, 2, 3, 4], { side: s, turned: s * 8 + (calm ? 0 : Math.sin(t * 2 * PI * 2.4) * 17) });
        } else this.hello = null;
      } else if (this.raise === s) {
        out = 1; gx = 50 + s * 47; gy = 22 + (calm ? 0 : Math.sin(clock * 2.6) * 1.6);
        shape = makeHand([0, 1, 2, 3, 4], { side: s, turned: calm ? 0 : Math.sin(clock * 2.6) * 6 });
      } else if (clock - this.shrugAt < 1.3) {
        out = 1; gx = 50 + s * 54; gy = 66; shape = openHand(s, 62);
      }

      if (a.out < 0.05 && out > 0) { a.x.set(50 + s * 34); a.y.set(78); }
      this.ease(a, 'out', out, out > a.out ? 0.05 : 0.09, dt);
      if (quick && a.out > 0.8) {
        const k = 1 - Math.exp(-dt / 0.03);
        a.x.x += (gx - a.x.x) * k; a.y.x += (gy - a.y.x) * k; a.x.v = a.y.v = 0;
      } else {
        a.x.step(gx, calm ? 5 : 4.5, calm ? 1 : 0.6, dt); a.y.step(gy, calm ? 5 : 4.5, calm ? 1 : 0.6, dt);
      }
      a.pop.step(0, 3.2, calm ? 1 : 0.35, dt);
      p.out = a.out; p.x = a.x.x; p.y = a.y.x; p.pop = a.pop.x;
      p.shape = mixHands(p.shape, shape, 1 - Math.exp(-dt / 0.045));
    }
    this.ease(pose, 'think', thinking ? 1 : 0, thinking ? 0.06 : 0.09, dt);
    this.thinking = thinking;
  }

  /* While it thinks: two half-hearted tries between an open hand and the real thing... */
  attempt(open, sign, share) { return mixHands(open, sign, this.calm ? 0.3 : 0.62 * Math.pow(Math.sin(clamp(share, 0, 1) * 2 * PI), 2)); }
  /* ...and the chin rests on the free fist, which taps it */
  chin(s) { return [1, 50 + s * 20, 100 - (this.calm ? 0 : Math.max(0, Math.sin(this.clock * 11)) * 2.4), makeHand([], { side: s, turned: s * -14 })]; }

  /* The person's hand: an open one is copied at once, a new sign has to be worked out first */
  watch(h, s, a, dt) {
    if (!h.lesson) { a.puzzling = 0; a.shown = 0; return openHand(s, h.turn || 0); }
    const want = rememberedHand(h.lesson, s, h.turn || 0);
    if (a.shown === h.lesson) return want;
    const known = this.learned.has(h.lesson);
    if (!known) {
      if (a.puzzling !== h.lesson) { a.puzzling = h.lesson; a.studied = 0; }
      a.studied += dt;
      if (a.studied < STUDY) return this.attempt(openHand(s, h.turn || 0), want, a.studied / STUDY);
      this.learned.add(h.lesson); this.feel('happy', 1.2); this.ideaAt = this.clock; this.on('learned', h.lesson);
      if (!this.calm) { a.pop.v += 6; this.hop(); }
    } else if (!this.calm) a.pop.v += 2.5;
    a.puzzling = 0; a.shown = h.lesson;
    return want;
  }

  stepFace(dt) {
    const { pose, calm, clock } = this, seen = this.mirror;
    if (this.mood !== 'calm' && clock > this.moodUntil) this.mood = 'calm';
    const f = { yaw: 0, pitch: 0, gx: 0, gy: 0 };
    let left = this.wide, right = this.wide, open = 0, smile = this.smiling, tau = 0.07;
    if (seen) {
      this.asleep = false; tau = 0.03;
      f.yaw = seen.yaw; f.pitch = seen.pitch; f.gx = seen.gazeX; f.gy = seen.gazeY;
      left = seen.eyeLeft; right = seen.eyeRight; open = seen.mouthOpen; smile = seen.smile;
    } else this.faceAlone(f);
    if (this.thinking) {
      // It looks up at the hand, then away to the other side
      const s = this.act ? this.act.side : this.arms[1].puzzling ? 1 : -1, spent = this.act ? clock - this.act.from : Math.max(this.arms[1].studied, this.arms[-1].studied);
      this.ease(pose, 'ponder', spent < STUDY * 0.55 ? s : -s, 0.05, dt);
    }
    pose.idea = clamp(1 - (clock - this.ideaAt) / 0.9, 0, 1);
    if (pose.think > 0.05) {
      // One eye narrowed, the other wide, the mouth pulled aside
      f.gx = pose.ponder * 0.95; f.gy = -0.95; f.pitch = seen ? f.pitch - 5 : -7; if (!seen) f.yaw = pose.ponder * 12;
      if (left > 0.4) [left, right] = pose.ponder > 0 ? [0.55, 1.18] : [1.18, 0.55];
      open = 0;
    } else if (this.act && this.act.shown && clock < this.act.solve + 0.5) { f.gx = this.act.side * 0.7; f.gy = -0.4; }
    if (!seen || !seen.blinks) {
      if (clock > this.blinkAt + 0.13) this.blinkAt = clock + 2 + this.random() * 3.5;
      if (clock > this.blinkAt && !this.asleep && !calm) left = right = 0;
    }
    if (this.body === 'held') { left = right = 1.25; open = Math.max(open, 0.45); }
    this.ease(pose, 'yaw', clamp(f.yaw, -60, 60), tau, dt); this.ease(pose, 'pitch', clamp(f.pitch, -40, 40), tau, dt);
    this.ease(pose, 'gazeX', f.gx, 0.05, dt); this.ease(pose, 'gazeY', f.gy, 0.05, dt);
    this.ease(pose, 'eyeLeft', left, 0.016, dt); this.ease(pose, 'eyeRight', right, 0.016, dt);
    this.ease(pose, 'mouthOpen', open, 0.022, dt);
    this.ease(pose, 'smile', Math.max(smile, this.mood === 'happy' ? 1 : 0), 0.05, dt);
    this.ease(pose, 'blush', this.mood === 'happy' || smile > 0.6 ? 1 : 0, 0.12, dt);
    this.ease(pose, 'asleep', this.asleep ? 1 : 0, 0.3, dt);
    pose.mood = this.asleep ? 'sleepy' : this.mood;
  }

  /* It watches the pointer, looks around when nothing happens, and dozes off after a while */
  faceAlone(f) {
    const still = this.clock - this.pointerMoved;
    if (this.mustSleep && this.body === 'seated' && !this.act) { this.asleep = true; f.pitch = 9; return; }
    if (this.asleep) {
      if (still < 0.3 || !this.mustSleep && still < this.sleepAfter) { this.asleep = false; this.feel('surprised', 0.5); }
      f.pitch = 9; return;
    }
    if (still > this.sleepAfter && !this.calm && this.body === 'seated' && !this.raise && !this.hold && !this.act) { this.asleep = true; return; }
    if (this.look) { f.gx = this.look.x; f.gy = this.look.y; f.yaw = this.look.x * 20; f.pitch = this.look.y * 21; if (still > 2.5 || this.look.firm) return; }
    if (this.pointer && still < 6) {
      const dx = this.pointer.x - 50 - this.x.x, dy = this.pointer.y - 62 + this.lift.x;
      f.yaw = clamp(dx * 0.12, -20, 20); f.pitch = clamp(dy * 0.11, -16, 14);
      f.gx = clamp(dx / 60, -1, 1); f.gy = clamp(dy / 60, -1, 1);
      return;
    }
    if (this.calm) return;
    if (this.clock > this.glanceAt) {
      this.glanceAt = this.clock + 1.6 + this.random() * 3.4;
      this.glance = this.random() < 0.45 ? { x: 0, y: 0 } : { x: this.random() * 2 - 1, y: this.random() * 1.2 - 0.7 };
    }
    f.yaw = this.glance.x * 20; f.pitch = this.glance.y * 8; f.gx = this.glance.x; f.gy = this.glance.y;
  }
}

/* ------------------------------------------------------------------ the small ones on the session cards (Islander.swift) */

const MINI = { oat: '#D8D2C4', lagoon: '#71C7D1', iris: '#B9A5E0', sage: '#A3C69C', periwinkle: '#A2B5EF', mist: '#ABBAC2' };
const MINI_SPROUT = {
  pair: 'M50 19Q46 2 29 6Q33 23 50 19ZM50 19Q53 6 66 9Q63 22 50 19Z',
  single: 'M50 19Q48 3 64 3Q66 19 50 19Z',
  triple: 'M50 19Q43 9 50 1Q57 9 50 19ZM50 19Q45 7 32 11Q37 23 50 19ZM50 19Q55 7 68 11Q63 23 50 19Z',
  bud: 'M44 8a6 6 0 1 0 12 0a6 6 0 1 0-12 0ZM50 21Q52 13 61 14Q59 22 50 21Z',
};
/* Where the eyes look and how tall they are, per state */
const MINI_EYES = { read: [-2, 2, 8.5], edit: [2, 2, 8.5], bash: [0, 1, 7], think: [0, -3, 8.5], needs: [0, 0, 9.5] };

function miniIslander({ color = 'oat', sprout = 'pair', state = 'think' }) {
  const stopped = state === 'stopped', done = state === 'done', ink = '#0F1C22';
  const body = stopped ? '#6B6B6B' : MINI[color], green = stopped ? '#8b8a84' : '#6EDEA2';
  const stem = sprout === 'bud' ? 'M48 12v15h4v-15Z' : 'M48 18v9h4v-9Z';
  let eyes;
  if (stopped) eyes = `<path d="M32.3 64h9.4M58.3 64h9.4" stroke="${ink}" stroke-width="2.6" stroke-linecap="round"/>`;
  else if (done) eyes = `<path d="M31 64Q37 69 43 64M57 64Q63 69 69 64" fill="none" stroke="${ink}" stroke-width="2.6" stroke-linecap="round"/>`;
  else {
    const [dx, dy, ry] = MINI_EYES[state];
    eyes = `<g class="mini-eyes">${[37, 63].map((x) => `<ellipse cx="${x + dx}" cy="${64 + dy}" rx="6.5" ry="${ry}" fill="${ink}"/><circle cx="${x - 2.2 + dx}" cy="${60.6 + dy}" r="2.2" fill="#F4F0E7"/>`).join('')}</g>`;
  }
  const lamp = state === 'needs' ? '<g class="mini-lamp"><circle cx="88" cy="30" r="10" fill="#FFB334" opacity=".28"/><circle cx="88" cy="30" r="6" fill="#FFB334"/></g>' : '';
  return `<svg class="mini mini-${state}" viewBox="0 0 100 100" aria-hidden="true" focusable="false"><g class="mini-all"><g${stopped ? ' transform="rotate(35 50 24)"' : ''} fill="${green}"><path d="${stem}"/><path d="${MINI_SPROUT[sprout]}"/></g><path d="M50 24C71 24 86 45 86 70C86 86 76 94 50 94C24 94 14 86 14 70C14 45 29 24 50 24Z" fill="${body}"/><path d="M47 77Q50 82 53 77Z" fill="${ink}" opacity=".8"/>${eyes}</g>${lamp}</svg>`;
}

window.Islander = { Puppet, Spring, COLORS, drawPuppet, drawHand, makeHand, rememberedHand, openHand, mixHands, straightFingers, miniIslander, clamp, alpha, strokePts };
})();
