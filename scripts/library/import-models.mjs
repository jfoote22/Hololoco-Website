// Imports the hand-made library objects into public/library/ from their source GLBs
// (made with Tripo and Houdini; the sources are large and stay out of the repo).
// Each one is reduced to a triangle budget, and the detail the reduction drops is
// carried into a normal map baked for the reduced mesh (transfer.mjs), so it shades
// like the original. Its textures are cut down to small JPEGs, extensions the app and
// the map don't use are dropped, and it's scaled to fit a 1 m box, centred and sitting
// on y = 0, like the rest of the library.
//
// Run: node scripts/library/import-models.mjs <folder with the sources> [ids...]
// Then: node scripts/library/render-thumbnails.mjs (needs Chrome) for the PNG thumbnails.
// The star and the speech bubble are still made from simple shapes by build-models.mjs.

import { mkdir, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { NodeIO, VertexLayout, getBounds } from "@gltf-transform/core";
import { ALL_EXTENSIONS } from "@gltf-transform/extensions";
import {
  cloneDocument,
  dedup,
  mergeDocuments,
  prune,
  resample,
  tangents,
  textureCompress,
  unweld,
  weld,
} from "@gltf-transform/functions";
import { MeshoptDecoder, MeshoptSimplifier } from "meshoptimizer";
import { generateTangents } from "mikktspace";
import sharp from "sharp";
import { bakeNormalMap, simplifyKeepingSurface } from "./transfer.mjs";

/**
 * Where each object's source is, inside the sources folder. An object made of parts
 * lists them: each is placed (scaled, then raised) in the first part's space.
 */
const SOURCES = {
  pizza: "Pizza/pizza.glb",
  cup: "CoffeCup/coffeeCup.glb",
  // The box is open at the top; its lid (with the bow) is a little bigger and sits over
  // the box's top edge. They stay separate nodes, "box" and "lid", so the lid could open.
  gift: [
    { name: "box", path: "GiftBox/gift_box.glb" },
    { name: "lid", path: "GiftBox/gift_lid.glb", scale: 1.04, raise: 0.565 - 0.12 },
  ],
  heart: "Heart/Heart.glb",
  burger: "Burger/Burger.glb",
  popcorn: "Popcorn/popcorn.glb",
};

/**
 * Most triangles a library object keeps. They're small on the map and on a phone's
 * screen, and a bag or a Scan can show many at once; but round rims (a cup's lid, a
 * bucket's edge) start to look dented below about 12,000.
 */
const TRIANGLES = 12000;
/**
 * How much the reduction weighs keeping each vertex's normal and UV against keeping the
 * shape, and the most it may move the surface (relative to the model's size). The baked
 * normal map carries the shading, so the shape comes first: heavier normal weights let
 * nearby shells (a cup and its sleeve, popcorn and its bucket) poke through each other.
 */
const REDUCE = { normalWeight: 0.1, uvWeight: 0.25, error: 0.02 };
/** Longest side of each texture, in pixels: the colour matters most up close. */
const TEXTURE_SIDE = { baseColorTexture: 1024, metallicRoughnessTexture: 512 };
/**
 * The baked normal map's side. It carries the detail the reduced mesh no longer has, so
 * it's kept as large as the colour. Stored as a JPEG without colour subsampling: a normal
 * map's direction lives in its red and green, which subsampling would blur.
 */
const NORMAL_MAP = { side: 1024, quality: 92 };
/** Extensions the sources carry that nothing here uses. */
const DROPPED_EXTENSIONS = ["KHR_materials_volume"];

const [sourceDir, ...only] = process.argv.slice(2);
if (!sourceDir) throw new Error("Usage: node scripts/library/import-models.mjs <sources folder> [ids...]");
const outDir = process.env.LIBRARY_OUT ?? fileURLToPath(new URL("../../public/library/", import.meta.url));

await MeshoptDecoder.ready;
await MeshoptSimplifier.ready;
// Mapbox's model loader (the website's map) reads each vertex attribute from its own
// buffer view and indices as 16-bit numbers, as lib/upload/model.ts writes uploads.
const io = new NodeIO()
  .registerExtensions(ALL_EXTENSIONS)
  .registerDependencies({ "meshopt.decoder": MeshoptDecoder })
  .setVertexLayout(VertexLayout.SEPARATE);

const sceneOf = (doc) => doc.getRoot().getDefaultScene() ?? doc.getRoot().listScenes()[0];

function trianglesIn(prim) {
  return prim.getMode() === 4 ? (prim.getIndices()?.getCount() ?? prim.getAttribute("POSITION").getCount()) / 3 : 0;
}

function triangles(doc) {
  let n = 0;
  for (const mesh of doc.getRoot().listMeshes()) for (const p of mesh.listPrimitives()) n += trianglesIn(p);
  return Math.round(n);
}

/** Reads an object's source: one file, or its parts merged into one scene under named nodes. */
async function readSource(source) {
  if (typeof source === "string") return io.read(join(sourceDir, source));
  let doc;
  for (const part of source) {
    const partDoc = await io.read(join(sourceDir, part.path));
    let scene;
    if (!doc) {
      doc = partDoc;
      scene = sceneOf(doc);
    } else {
      const map = mergeDocuments(doc, partDoc);
      scene = map.get(sceneOf(partDoc));
    }
    const node = doc.createNode(part.name).setScale(new Array(3).fill(part.scale ?? 1)).setTranslation([0, part.raise ?? 0, 0]);
    for (const child of scene.listChildren()) {
      scene.removeChild(child);
      node.addChild(child);
    }
    sceneOf(doc).addChild(node);
    if (scene !== sceneOf(doc)) scene.dispose();
  }
  // A GLB holds one buffer: the parts' data goes into the first one's.
  const [buffer, ...others] = doc.getRoot().listBuffers();
  for (const accessor of doc.getRoot().listAccessors()) accessor.setBuffer(buffer);
  for (const other of others) other.dispose();
  return doc;
}

/** Stores every primitive's indices as 16-bit numbers, for Mapbox. */
function shortIndices(doc) {
  for (const mesh of doc.getRoot().listMeshes())
    for (const prim of mesh.listPrimitives()) {
      const indices = prim.getIndices();
      if (!(indices?.getArray() instanceof Uint32Array)) continue;
      if (prim.getAttribute("POSITION").getCount() > 65535) throw new Error("A part has too many points for the map.");
      indices.setArray(new Uint16Array(indices.getArray()));
    }
}

/** Scales and moves the scene so it fits a 1 m box, centred, on y = 0 (no-op when it already does). */
function fitToMetre(doc) {
  const scene = sceneOf(doc);
  const { min, max } = getBounds(scene);
  const widest = Math.max(max[0] - min[0], max[1] - min[1], max[2] - min[2]);
  const k = 1 / widest;
  const shift = [-(min[0] + max[0]) / 2, -min[1], -(min[2] + max[2]) / 2];
  if (Math.abs(k - 1) < 0.01 && shift.every((v) => Math.abs(v) < 0.005)) return;
  const root = doc.createNode("library_root").setScale([k, k, k]).setTranslation(shift.map((v) => v * k));
  for (const child of scene.listChildren()) {
    scene.removeChild(child);
    root.addChild(child);
  }
  scene.addChild(root);
}

/** MikkTSpace tangents, which need each triangle's corners apart while they're made. */
const withTangents = [unweld(), tangents({ generateTangents, overwrite: true }), weld()];

/**
 * Bakes each normal map again for the reduced parts that use it, from the original
 * parts (same order in both documents), and stores it as a small JPEG.
 */
async function bakeNormalMaps(doc, original) {
  const parts = (d) => d.getRoot().listMeshes().flatMap((mesh) => mesh.listPrimitives());
  const highs = parts(original);
  const byMap = new Map();
  parts(doc).forEach((low, i) => {
    const material = low.getMaterial();
    const map = material?.getNormalTexture();
    if (!map || trianglesIn(low) === 0) return;
    if (material.getNormalTextureInfo().getTexCoord() !== 0) throw new Error("A normal map reads a second UV set.");
    if (!byMap.has(map)) byMap.set(map, { material, pairs: [] });
    byMap.get(map).pairs.push({ high: highs[i], low });
  });
  for (const [map, { material, pairs }] of byMap) {
    const { data, info } = await sharp(Buffer.from(map.getImage())).raw().toBuffer({ resolveWithObject: true });
    const source = { data, width: info.width, height: info.height, channels: info.channels };
    const side = NORMAL_MAP.side;
    const { pixels, overlap } = bakeNormalMap(pairs, source, material.getNormalScale(), side);
    if (overlap > 0.02) console.warn(`  ${(overlap * 100).toFixed(1)}% of "${material.getName()}"'s UVs overlap: its bake may mix parts.`);
    const jpeg = await sharp(pixels, { raw: { width: side, height: side, channels: 3 } })
      .jpeg({ quality: NORMAL_MAP.quality, chromaSubsampling: "4:4:4" })
      .toBuffer();
    map.setImage(new Uint8Array(jpeg)).setMimeType("image/jpeg");
    material.setNormalScale(1);
  }
}

await mkdir(outDir, { recursive: true });
for (const [id, source] of Object.entries(SOURCES)) {
  if (only.length && !only.includes(id)) continue;
  const doc = await readSource(source);
  for (const ext of doc.getRoot().listExtensionsUsed())
    if (DROPPED_EXTENSIONS.includes(ext.extensionName)) ext.dispose();

  const before = triangles(doc);
  await doc.transform(weld());
  // The original stays whole for baking: a copy with its meshes and parts in the same order.
  const original = cloneDocument(doc);
  await original.transform(...withTangents);
  // Every part keeps the same share of its triangles.
  const ratio = Math.min(1, TRIANGLES / before);
  for (const mesh of doc.getRoot().listMeshes())
    for (const prim of mesh.listPrimitives())
      if (trianglesIn(prim) > 0) simplifyKeepingSurface(prim, { ratio, ...REDUCE });
  await doc.transform(...withTangents);
  await bakeNormalMaps(doc, original);

  await doc.transform(
    resample(),
    ...Object.entries(TEXTURE_SIDE).map(([slot, side]) =>
      textureCompress({
        encoder: sharp,
        targetFormat: "jpeg",
        slots: new RegExp(`^${slot}$`),
        resize: [side, side],
        quality: slot === "baseColorTexture" ? 85 : 90,
      }),
    ),
    dedup(),
    prune(),
  );
  fitToMetre(doc);
  shortIndices(doc);

  const out = join(outDir, `${id}.glb`);
  await writeFile(out, await io.writeBinary(doc));
  const { size } = await stat(out);
  console.log(`${id}.glb  ${before.toLocaleString()} → ${triangles(doc).toLocaleString()} triangles, ${(size / 1024).toFixed(0)} KB`);
}
