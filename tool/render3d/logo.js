// The logo: three currents turning into one vortex, one of them VEX red.
import { THREE, mat, mesh, group, box, extrude, poly, cyl, ball, torus, lathe } from '/parts.js';

// A ribbon swept along a curve in the xy-plane that may also climb in z.
// at(t) -> { x, y, z, w (width), h (thickness) }, t in 0..1.
export function ribbon(at, material, { n = 260, m = 40, k = 5 } = {}) {
  const pos = [], idx = [];
  const ring = Array.from({ length: m }, (_, i) => {
    const a = (i / m) * Math.PI * 2, c = Math.cos(a), s = Math.sin(a);
    // Superellipse: a rounded bar, not a sausage.
    return [Math.sign(c) * Math.abs(c) ** (2 / k), Math.sign(s) * Math.abs(s) ** (2 / k)];
  });
  for (let i = 0; i <= n; i++) {
    const t = i / n, p = at(t), a = at(Math.max(0, t - 1e-3)), b = at(Math.min(1, t + 1e-3));
    const tx = b.x - a.x, ty = b.y - a.y, l = Math.hypot(tx, ty) || 1;
    const nx = -ty / l, ny = tx / l;
    for (const [u, v] of ring) pos.push(p.x + nx * u * p.w / 2, p.y + ny * u * p.w / 2, p.z + v * p.h / 2);
  }
  for (let i = 0; i < n; i++) for (let j = 0; j < m; j++) {
    const a = i * m + j, b = i * m + (j + 1) % m, c = a + m, d = b + m;
    idx.push(a, b, c, b, d, c);
  }
  for (const [s, flip] of [[0, false], [n, true]]) {
    const p = at(s / n), c = pos.length / 3; pos.push(p.x, p.y, p.z);
    for (let j = 0; j < m; j++) { const a = s * m + j, b = s * m + (j + 1) % m; idx.push(...(flip ? [c, a, b] : [c, b, a])); }
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setIndex(idx); g.computeVertexNormals();
  const out = new THREE.Mesh(g, material); material.side = THREE.DoubleSide; return out;
}

// iOS-style continuous-corner tile outline.
export const squircle = (r, n = 5, steps = 240) => poly(Array.from({ length: steps }, (_, i) => {
  const a = (i / steps) * Math.PI * 2, c = Math.cos(a), s = Math.sin(a);
  return [r * Math.sign(c) * Math.abs(c) ** (2 / n), r * Math.sign(s) * Math.abs(s) ** (2 / n)];
}));

const vShape = (w, top, bottom, t) => {
  // An upright V: outer edge down to a flat foot, inner edge back up.
  const f = t * 0.34;
  return poly([[-w, top], [-w + t, top], [0, bottom + t * 1.25], [w - t, top], [w, top], [f, bottom], [-f, bottom]]);
};
const ease = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t); };

// The tile: a graphite block with a shallow bowl turned into its face, so the
// currents have somewhere to run down to.
function tile({ bowl = 0.84, deep = 0.1, body = mat.graphite(), well = mat.well() } = {}) {
  const s = squircle(1.0);
  s.holes.push(new THREE.Path(new THREE.EllipseCurve(0, 0, bowl, bowl, 0, Math.PI * 2).getPoints(200)));
  well.side = THREE.DoubleSide;
  const profile = Array.from({ length: 40 }, (_, i) => { const r = i / 39; return [r * (bowl + 0.03), 0.05 - deep * (1 - r * r)]; });
  return group(
    mesh(extrude(s, 0.26, 0.035, 8), body),
    mesh(lathe(profile, 200), well, [0, 0, 0], [Math.PI / 2, 0, 0]));
}
// The same block with a plain face, for marks that stand straight on it.
const slab = (body = mat.graphite()) => mesh(extrude(squircle(1.0), 0.26, 0.05, 8), body, [0, 0, -0.13]);
const swirl = (from, turns, r0, r1, z0, z1, w0, h, dir = -1) => (t) => {
  const a = from + dir * turns * 2 * Math.PI * t, r = r0 + (r1 - r0) * t;
  const w = w0 * ease(0, 0.1, t + 0.02) * (1 - t) ** 0.7 + 0.004;
  return { x: r * Math.cos(a), y: r * Math.sin(a), z: z0 + (z1 - z0) * t, w, h: h * (0.35 + 0.65 * (1 - t)) };
};
const view = { rx: 0, ry: 0, fov: 14, frame: 1.06 };
const shot = (parts, v = {}) => ({ group: group(...parts), view: { ...view, ...v } });

// A smooth ribbon through points [x, y, z, width], arc-length parametrised.
const through = (pts, h) => {
  const c = new THREE.CatmullRomCurve3(pts.map(([x, y, z]) => new THREE.Vector3(x, y, z)), false, 'centripetal');
  c.arcLengthDivisions = 800; const L = c.getLengths(), total = L[L.length - 1];
  // Width follows the control points' own place along the curve.
  const at = pts.map((_, i) => L[Math.round(i / (pts.length - 1) * 800)] / total);
  return (t) => {
    const p = c.getPointAt(t); let i = 0; while (i < at.length - 2 && t > at[i + 1]) i++;
    const u = ease(at[i], at[i + 1], t), w = pts[i][3] + (pts[i + 1][3] - pts[i][3]) * u;
    return { x: p.x, y: p.y, z: p.z, w: Math.max(w, 0.004), h: h * (0.35 + 0.65 * Math.min(1, w / 0.16)) };
  };
};
const polar = (deg, r, z, w) => [r * Math.cos(deg * Math.PI / 180), r * Math.sin(deg * Math.PI / 180), z, w];

const blades = (n, { sweep, r0, r1, w, z0 = 0.02, z1 = 0.1, h = 0.18, start = 90, curve = 0.75, tail = 0.62, head = 0.2 }, m) =>
  Array.from({ length: n }, (_, i) => ribbon((t) => {
    const a = (start - i * 360 / n - sweep * t) * Math.PI / 180, r = r0 + (r1 - r0) * t ** curve;
    const env = Math.sin(Math.PI * Math.min(1, t / (2 * head))) * (t < head) + (t >= head) * Math.cos((t - head) / (1 - head) * Math.PI / 2) ** tail;
    return { x: r * Math.cos(a), y: r * Math.sin(a), z: z0 + (z1 - z0) * t, w: Math.max(0.006, w * env), h: h * (0.3 + 0.7 * env) };
  }, m(i)));

const currents = (scale, z, red = mat.red, rest = mat.steel) => {
  const g = group(...blades(3, { sweep: 215, r0: 0.13, r1: 0.7, w: 0.31, z0: -0.03, z1: 0.1, h: 0.22, start: 200, head: 0.42 }, (i) => i ? rest() : red()));
  g.scale.set(scale, scale, 1); g.position.z = z; return g;
};
// The app icon: the mark lying on a field that runs off every edge, because
// iOS and Android cut the icon's outline themselves.
const icon = (scale, field, red, rest) => () => shot([
  mesh(box(4, 4, 0.2, 0.01), field(), [0, 0, -0.14]),
  currents(scale, 0.08, red, rest),
], { frame: 1 });
const grey = (color, roughness = 0.4) => () => new THREE.MeshPhysicalMaterial({ color, metalness: 0, roughness });

// What export.mjs turns into the shipped files.
export const logos = {
  mark: () => shot([currents(1.42, 0)]),
  tile: () => shot([slab(mat.ink()), currents(1.16, 0.08)]),
  icon: icon(1.04, mat.ink),
  iconDark: icon(1.04, mat.dark),
  // iOS tints this by its lightness: pale currents, the red one mid-grey.
  iconTinted: icon(1.04, grey('#050505', 0.9), grey('#6a6a6a'), grey('#f4f4f4')),
  // Android may crop to a circle: everything inside the middle 80%.
  maskable: icon(0.86, mat.ink),
};
