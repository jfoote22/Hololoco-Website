// Builds the library objects still made from simple shapes (the star and the speech
// bubble) as GLB files in public/library/. Each is scaled to fit a 1 m box, centred,
// and sitting on y = 0, so a drop's size and height map straight onto it. The rest
// of the library are hand-made models brought in by import-models.mjs.
//
// Run: node scripts/library/build-models.mjs
// Then: node scripts/library/render-thumbnails.mjs (needs Chrome) for the PNG thumbnails.

import { mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import * as THREE from "three";
import { GLTFExporter } from "three/addons/exporters/GLTFExporter.js";
import { mergeVertices } from "three/addons/utils/BufferGeometryUtils.js";

// GLTFExporter reads its output through FileReader, which Node doesn't have.
globalThis.FileReader ??= class {
  readAsArrayBuffer(blob) {
    blob.arrayBuffer().then((buffer) => {
      this.result = buffer;
      this.onloadend?.();
    });
  }
};

const outDir = fileURLToPath(new URL("../../public/library/", import.meta.url));

const std = (color, extra = {}) =>
  new THREE.MeshStandardMaterial({ color, roughness: 0.48, metalness: 0.05, ...extra });

const mesh = (geometry, material, x = 0, y = 0, z = 0) => {
  const m = new THREE.Mesh(geometry, material);
  m.position.set(x, y, z);
  return m;
};

const EXTRUDE = { depth: 0.22, bevelEnabled: true, bevelSize: 0.03, bevelThickness: 0.03, bevelSegments: 2 };

const build = {
  star() {
    const s = new THREE.Shape();
    for (let i = 0; i < 10; i++) {
      const r = i % 2 ? 0.22 : 0.5;
      const a = Math.PI / 2 + (i * Math.PI) / 5;
      if (i) s.lineTo(Math.cos(a) * r, Math.sin(a) * r);
      else s.moveTo(Math.cos(a) * r, Math.sin(a) * r);
    }
    s.closePath();
    const g = new THREE.Group();
    g.add(mesh(new THREE.ExtrudeGeometry(s, EXTRUDE), std(0xf2b705, { metalness: 0.25 })));
    return g;
  },

  note() {
    const s = new THREE.Shape();
    const w = 0.55, h = 0.36, r = 0.12;
    s.moveTo(-w + r, -h);
    s.lineTo(-0.1, -h);
    s.lineTo(-0.28, -h - 0.22);
    s.lineTo(-0.26, -h);
    s.lineTo(w - r, -h);
    s.quadraticCurveTo(w, -h, w, -h + r);
    s.lineTo(w, h - r);
    s.quadraticCurveTo(w, h, w - r, h);
    s.lineTo(-w + r, h);
    s.quadraticCurveTo(-w, h, -w, h - r);
    s.lineTo(-w, -h + r);
    s.quadraticCurveTo(-w, -h, -w + r, -h);
    const g = new THREE.Group();
    g.add(mesh(new THREE.ExtrudeGeometry(s, EXTRUDE), std(0x2f7fe0)));
    for (const x of [-0.25, 0, 0.25]) g.add(mesh(new THREE.SphereGeometry(0.07, 14, 12), std(0xffffff), x, 0, 0.27));
    return g;
  },
};

/** Scales an object to fit a 1 m box, centred on x and z, sitting on y = 0. */
function normalize(object) {
  const root = new THREE.Group();
  root.add(object);
  root.updateMatrixWorld(true);
  const box = new THREE.Box3().setFromObject(object);
  const size = box.getSize(new THREE.Vector3());
  const centre = box.getCenter(new THREE.Vector3());
  const k = 1 / (Math.max(size.x, size.y, size.z) || 1);
  object.scale.multiplyScalar(k);
  object.position.set(-centre.x * k, -box.min.y * k, -centre.z * k);
  return root;
}

function countTriangles(object) {
  let n = 0;
  object.traverse((node) => {
    if (!node.isMesh) return;
    const g = node.geometry;
    n += (g.index ? g.index.count : g.attributes.position.count) / 3;
  });
  return n;
}

await mkdir(outDir, { recursive: true });
const exporter = new GLTFExporter();

for (const [id, make] of Object.entries(build)) {
  const scene = new THREE.Scene();
  const object = normalize(make());
  object.name = id;
  // Mapbox's model loader needs indexed meshes; extruded shapes come out unindexed.
  object.traverse((node) => {
    if (node.isMesh && !node.geometry.index) node.geometry = mergeVertices(node.geometry);
  });
  scene.add(object);
  const glb = await exporter.parseAsync(scene, { binary: true });
  await writeFile(join(outDir, `${id}.glb`), Buffer.from(glb));
  console.log(`${id}.glb  ${(glb.byteLength / 1024).toFixed(1)} KB  ${countTriangles(object)} triangles`);
}
