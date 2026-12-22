// Materials and part-cutting helpers shared by the objects and the logo.
import * as THREE from 'three';
import { toCreasedNormals } from 'three/addons/utils/BufferGeometryUtils.js';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { SVGLoader } from 'three/addons/loaders/SVGLoader.js';

const phys = (o) => new THREE.MeshPhysicalMaterial(o);
export const mat = {
  // Bead-blasted graphite: panels, bodies.
  graphite: () => phys({ color: '#4a4e56', metalness: 0.85, roughness: 0.48 }),
  // The same graphite for small parts, a step lighter so they hold on a panel.
  part: () => phys({ color: '#787f8a', metalness: 0.6, roughness: 0.44 }),
  // Satin aluminium with some diffuse in it: flat faces stay light.
  satin: () => phys({ color: '#e4e8ed', metalness: 0.82, roughness: 0.33 }),
  // The board's own black, for the logo's field.
  ink: () => phys({ color: '#24272c', metalness: 0.55, roughness: 0.5 }),
  dark: () => phys({ color: '#1b1d21', metalness: 0.6, roughness: 0.5 }),
  // The inside of a milled well: dark, but never a hole.
  well: () => phys({ color: '#33373e', metalness: 0.5, roughness: 0.55 }),
  // Satin aluminium: the part you look at.
  steel: () => phys({ color: '#cdd2d9', metalness: 1, roughness: 0.3 }),
  // White powder coat, the flap ink.
  white: () => phys({ color: '#f2f3f5', metalness: 0, roughness: 0.42 }),
  // VEX red enamel: selected, primary.
  red: () => phys({ color: '#a90611', metalness: 0, roughness: 0.34, clearcoat: 0.7, clearcoatRoughness: 0.18 }),
  redDeep: () => phys({ color: '#8f0d16', metalness: 0, roughness: 0.45 }),
  // Signal green, lit: only for live.
  green: () => phys({ color: '#1fae58', metalness: 0, roughness: 0.3, clearcoat: 0.8, clearcoatRoughness: 0.1, emissive: '#1fae58', emissiveIntensity: 0.35 }),
  // A lens seen on a dark panel: smoked, with one clean reflection.
  lens: () => phys({ color: '#3a424d', metalness: 0.2, roughness: 0.12, clearcoat: 1, clearcoatRoughness: 0.03 }),
  glass: () => phys({ color: '#aeb8c6', metalness: 0.1, roughness: 0.08, clearcoat: 1, clearcoatRoughness: 0.03 }),
};
// Two finishes of the same object: steel (at rest) and red (selected).
export const tones = {
  steel: { main: mat.satin, body: mat.part, deep: mat.dark },
  red: { main: mat.red, body: mat.redDeep, deep: mat.dark },
  green: { main: mat.green, body: mat.part, deep: mat.dark },
};

export const mesh = (geo, m, [x = 0, y = 0, z = 0] = [], rot = [0, 0, 0]) => {
  const o = new THREE.Mesh(geo, m);
  o.position.set(x, y, z);
  o.rotation.set(...rot);
  return o;
};
export const group = (...parts) => { const g = new THREE.Group(); g.add(...parts); return g; };

export const box = (w, h, d, r = 0.06) => new RoundedBoxGeometry(w, h, d, 5, Math.min(r, w / 2.01, h / 2.01, d / 2.01));

// A flat outline given thickness and a soft chamfer. Centred on z.
export const extrude = (shape, depth, bevel = 0.05, segs = 48) => {
  const g = new THREE.ExtrudeGeometry(shape, {
    depth: Math.max(0.001, depth - 2 * bevel), bevelEnabled: bevel > 0,
    bevelThickness: bevel, bevelSize: bevel, bevelOffset: -bevel, bevelSegments: 6, curveSegments: segs,
  });
  g.translate(0, 0, -(depth - 2 * bevel) / 2);
  return toCreasedNormals(g, 0.6);
};
// SVG path data on a 24-grid, y down, to shapes on a unit-ish square, y up.
export const svg = (d, scale = 1 / 12, cx = 12, cy = 12) => {
  const { paths } = new SVGLoader().parse(`<svg xmlns="http://www.w3.org/2000/svg"><path d="${d}"/></svg>`);
  const flip = (p) => new THREE.Vector2((p.x - cx) * scale, (cy - p.y) * scale);
  return paths.flatMap((p) => SVGLoader.createShapes(p)).map((s) => {
    const { shape, holes } = s.extractPoints(40);
    const out = new THREE.Shape(shape.map(flip));
    out.holes = holes.map((h) => new THREE.Path(h.map(flip)));
    return out;
  });
};
export const poly = (pts) => new THREE.Shape(pts.map(([x, y]) => new THREE.Vector2(x, y)));

// Turned on a lathe from an [r, y] profile; `round` softens the corners.
export const lathe = (pts, segs = 96) =>
  toCreasedNormals(new THREE.LatheGeometry(pts.map(([x, y]) => new THREE.Vector2(x, y)), segs), 0.5);
// The same, but the profile is a smooth curve through the points.
export const turned = (pts, segs = 128) => {
  const c = new THREE.SplineCurve(pts.map(([x, y]) => new THREE.Vector2(x, y)));
  return new THREE.LatheGeometry(c.getPoints(140).map((p) => new THREE.Vector2(Math.max(0, p.x), p.y)), segs);
};
export const cyl = (r, h, bevel = 0.03, segs = 72) =>
  lathe([[0, -h / 2], [r - bevel, -h / 2], [r - bevel * 0.3, -h / 2 + bevel * 0.3], [r, -h / 2 + bevel], [r, h / 2 - bevel], [r - bevel * 0.3, h / 2 - bevel * 0.3], [r - bevel, h / 2], [0, h / 2]], segs);
export const ball = (r) => new THREE.SphereGeometry(r, 64, 48);
export const torus = (R, r, arc = Math.PI * 2) => new THREE.TorusGeometry(R, r, 32, 128, arc);
// A round bar along a smooth path, capped.
export const tube = (pts, r, m) => {
  const curve = new THREE.CatmullRomCurve3(pts.map((p) => new THREE.Vector3(...p)), false, 'catmullrom', 0.5);
  const a = pts[0], b = pts[pts.length - 1];
  return group(mesh(new THREE.TubeGeometry(curve, 120, r, 24), m), mesh(ball(r), m, a), mesh(ball(r), m, b));
};
export { THREE };
