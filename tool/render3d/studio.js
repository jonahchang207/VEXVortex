// The photo studio: one camera, one lighting rig, a path tracer, with the
// board's own light (above and slightly left, the one
// lib/ui/theme/machined.dart paints with).
import * as THREE from 'three/webgpu';
import { WebGPUPathTracer } from 'three-gpu-pathtracer/webgpu';
import { logos } from '/logo.js';

// An equirect studio: a dim room, a big softbox above left, a strip on the
// right for a rim, a faint bounce from below. Lit by the environment alone, so
// it converges fast and has no hard speckle.
function studioEnv({ key = 9, rim = 3.2, room = 0.16, front = 0.95 } = {}) {
  const w = 512, h = 256, data = new Float32Array(w * h * 4);
  const soft = (d, r, e) => 1 / (1 + Math.exp((d - r) / e));
  const dir = new THREE.Vector3();
  const boxes = [
    { at: new THREE.Vector3(-0.55, 0.95, 0.55).normalize(), r: 0.52, e: 0.05, v: key, c: [1, 0.985, 0.96] },
    { at: new THREE.Vector3(0.95, 0.25, -0.25).normalize(), r: 0.3, e: 0.05, v: rim, c: [0.9, 0.95, 1] },
    { at: new THREE.Vector3(-0.2, 0.15, 1).normalize(), r: 0.55, e: 0.2, v: front, c: [1, 1, 1] },
  ];
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const u = (x + 0.5) / w, v = (y + 0.5) / h;
    const phi = (u - 0.5) * 2 * Math.PI, th = v * Math.PI;
    dir.set(Math.cos(phi) * Math.sin(th), Math.cos(th), Math.sin(phi) * Math.sin(th));
    let r = room * (0.55 + 0.45 * dir.y), g = r, b = r * 1.06;
    r = Math.max(r, 0.03); g = Math.max(g, 0.03); b = Math.max(b, 0.032);
    for (const s of boxes) {
      const k = soft(Math.acos(THREE.MathUtils.clamp(dir.dot(s.at), -1, 1)), s.r, s.e) * s.v;
      r += k * s.c[0]; g += k * s.c[1]; b += k * s.c[2];
    }
    const i = ((h - 1 - y) * w + x) * 4;
    data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = 1;
  }
  const t = new THREE.DataTexture(data, w, h, THREE.RGBAFormat, THREE.FloatType);
  t.mapping = THREE.EquirectangularReflectionMapping;
  t.minFilter = t.magFilter = THREE.LinearFilter;
  t.needsUpdate = true;
  return t;
}

const renderer = new THREE.WebGPURenderer({ antialias: false, alpha: true });
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.setClearColor(0x000000, 0);
await renderer.init();
if (!renderer.backend.isWebGPUBackend) throw new Error('needs WebGPU');
document.body.append(renderer.domElement);
const pt = new WebGPUPathTracer(renderer);
Object.assign(pt, { maxBounces: 7, filterGlossyFactor: 0.4, minSamples: 1, renderDelay: 0, fadeDuration: 0, dynamicLowRes: false, frameBudget: 2000000, adaptiveFrameBudget: false });

window.shoot = async ({ name, size = 512, samples = 300 }) => {
  const { group, view = {} } = logos[name]();
  const scene = new THREE.Scene();
  scene.background = null;
  scene.environment = studioEnv(view.env);
  scene.environmentIntensity = 1;
  group.rotation.set(view.rx ?? 0.34, view.ry ?? -0.42, view.rz ?? 0, 'XYZ');
  scene.add(group);
  // Frame on what's really there, so the logo fills its square.
  scene.updateMatrixWorld(true);
  const cam = new THREE.PerspectiveCamera(view.fov ?? 18, 1, 0.1, 100);
  const box = new THREE.Box3().setFromObject(group, true);
  const c = view.frame ? new THREE.Vector3() : box.getCenter(new THREE.Vector3());
  const s = box.getSize(new THREE.Vector3());
  const half = view.frame ?? (Math.max(s.x, s.y) / 2) * (view.pad ?? 1.1);
  const dist = half / Math.tan(THREE.MathUtils.degToRad(cam.fov / 2)) + (view.frame ? 0 : s.z / 2);
  cam.position.set(c.x, c.y, c.z + dist);
  cam.lookAt(c);
  renderer.setPixelRatio(1);
  renderer.setSize(size, size);
  renderer.toneMappingExposure = view.exposure ?? 1;
  const t0 = performance.now();
  pt.maxSamples = samples;
  pt.setScene(scene, cam);
  while (!pt.complete && performance.now() - t0 < 100000) {
    await new Promise(requestAnimationFrame);
    pt.renderSample();
  }
  pt.renderSample();
  const url = renderer.domElement.toDataURL('image/png'); // same task as the draw, or it's blank
  const n = Math.round((await pt.getSampleCountsAsync()).avg);
  return { url, samples: n, ms: Math.round(performance.now() - t0) };
};
window.names = Object.keys(logos);
window.ready = true;
