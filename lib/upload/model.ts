// Turns a GLB or FBX (plus any texture files chosen with it) into a small GLB for
// the map and the app: standard materials, textures capped, 1 m across, centred and
// on the ground, simplified to the triangle budget, with a thumbnail.
//
// A model with an animation keeps it: its skeleton (skin) and its first animation,
// which the app plays on a loop in AR. The website's map (Mapbox) ignores skins and
// animations, so there it stands still in its rest pose, as a model without one does.
// Lights, cameras and morph targets are dropped.
// Runs in the browser; load it with a dynamic import, it's large.

import { Primitive, VertexLayout, WebIO, type Document, type Transform } from "@gltf-transform/core";
import { ALL_EXTENSIONS } from "@gltf-transform/extensions";
import { compactPrimitive, dedup, prune, resample, simplify, weld } from "@gltf-transform/functions";
import { MeshoptSimplifier } from "meshoptimizer";
import * as THREE from "three";
import { GLTFExporter } from "three/addons/exporters/GLTFExporter.js";
import { FBXLoader } from "three/addons/loaders/FBXLoader.js";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { TGALoader } from "three/addons/loaders/TGALoader.js";
import { countDocumentTriangles, largestPrimitive, MAX_VERTICES } from "./count";
import { megabytes, uploadLimits } from "./limits";
import { UploadError, type ProcessedUpload } from "./types";

type Progress = (message: string) => void;

const fmt = (n: number) => n.toLocaleString("en-US");
const baseName = (path: string) => path.split(/[\\/]/).pop()?.toLowerCase() ?? path.toLowerCase();

export async function processModel(files: File[], progress: Progress): Promise<ProcessedUpload> {
  const main = files.find((f) => /\.(glb|fbx)$/i.test(f.name));
  if (!main) throw new UploadError("Choose a .glb or .fbx file. Texture images can come along with it.");
  const total = files.reduce((sum, f) => sum + f.size, 0);
  if (total > uploadLimits.modelSourceBytes)
    throw new UploadError(
      `Those files add up to ${megabytes(total)}. A model and its textures can be up to ${megabytes(uploadLimits.modelSourceBytes)}.`,
    );
  const format = main.name.toLowerCase().endsWith(".fbx") ? "fbx" : "glb";

  progress("Reading the model…");
  const { root, animations, missing } = await load(main, format, files.filter((f) => f !== main), progress);

  progress("Preparing it for the map…");
  const picked = pickAnimation(root, animations);
  prepare(root, picked !== null);
  if (picked) restAtFirstFrame(root, picked);
  const motion = picked && withoutSkinnedMeshTracks(root, picked);
  const holder = normalize(root);
  const originalTriangles = countTriangles(holder);
  if (originalTriangles === 0) throw new UploadError("That file has no shapes in it to show.");
  if (originalTriangles > uploadLimits.modelSourceTriangles)
    throw new UploadError(
      `That model has ${fmt(originalTriangles)} triangles. Models can have up to ${fmt(uploadLimits.modelSourceTriangles)}; most 3D tools can reduce it when exporting.`,
    );

  const exported = new Uint8Array(
    (await new GLTFExporter().parseAsync(holder, {
      binary: true,
      onlyVisible: true,
      maxTextureSize: uploadLimits.textureSide,
      animations: motion ? [motion] : [],
    })) as ArrayBuffer,
  );

  progress(
    originalTriangles > uploadLimits.modelTriangles
      ? `Simplifying ${fmt(originalTriangles)} triangles to ${fmt(uploadLimits.modelTriangles)} or fewer…`
      : "Tidying it up…",
  );
  const { glb, triangles } = await shrink(exported);
  if (glb.byteLength > uploadLimits.modelBytes)
    throw new UploadError(
      `Even simplified, it comes to ${megabytes(glb.byteLength)}, mostly textures. Models can be up to ${megabytes(uploadLimits.modelBytes)}; try fewer or smaller textures.`,
    );

  progress("Making a preview…");
  const thumbnail = await renderThumbnail(glb);

  const notes: string[] = [];
  if (missing.length)
    notes.push(`These textures weren't included, so parts may look plain: ${missing.join(", ")}. Choose them together with the model.`);
  if (motion)
    notes.push(
      `Its animation (${motion.duration.toFixed(1)} s) plays on a loop in the Hololoco app. The map here shows it standing still.` +
        (animations.length > 1 ? ` It has ${animations.length} animations; only the first is kept.` : ""),
    );
  return {
    kind: "model",
    glb: new Blob([glb as Uint8Array<ArrayBuffer>], { type: "model/gltf-binary" }),
    thumbnail,
    triangles,
    originalTriangles,
    sourceName: main.name,
    sourceFormat: format,
    notes,
  };
}

/**
 * The animation to keep: the first one that moves something in the model. Tracks for
 * morph targets (dropped) and for parts that aren't there are left out.
 */
function pickAnimation(root: THREE.Object3D, clips: THREE.AnimationClip[]): THREE.AnimationClip | null {
  for (const clip of clips) {
    const tracks = clip.tracks.filter((track) => {
      const binding = THREE.PropertyBinding.parseTrackName(track.name);
      return binding.propertyName !== "morphTargetInfluences" && THREE.PropertyBinding.findNode(root, binding.nodeName) != null;
    });
    if (tracks.length === 0 || !(clip.duration > 0)) continue;
    const kept = new THREE.AnimationClip(clip.name || "animation", clip.duration, tracks);
    kept.optimize();
    return kept;
  }
  return null;
}

/** Load with three.js. Texture files chosen alongside are matched by file name. */
async function load(main: File, format: "glb" | "fbx", extras: File[], progress: Progress) {
  const byName = new Map(extras.map((f) => [baseName(f.name), URL.createObjectURL(f)]));
  const missing = new Set<string>();
  const manager = new THREE.LoadingManager();
  // FBX files often use TGA textures; the browser can't open those by itself.
  manager.addHandler(/\.tga$/i, new TGALoader(manager));
  manager.setURLModifier((url) => {
    if (url.startsWith("blob:") || url.startsWith("data:")) return url;
    let name = baseName(url);
    try {
      name = baseName(decodeURIComponent(url));
    } catch {
      // Keep the raw name.
    }
    return byName.get(name) ?? url;
  });

  let started = false;
  const settled = new Promise<void>((resolve) => {
    manager.onLoad = () => resolve();
  });
  manager.onStart = () => {
    started = true;
  };
  manager.onError = (url) => {
    if (!url.startsWith("blob:") && !url.startsWith("data:")) missing.add(baseName(url));
  };

  const buffer = await main.arrayBuffer();
  progress(`Opening ${main.name}…`);
  let root: THREE.Object3D;
  let animations: THREE.AnimationClip[];
  try {
    if (format === "glb") {
      const gltf = await new GLTFLoader(manager).parseAsync(buffer, "");
      root = gltf.scene;
      animations = gltf.animations;
    } else {
      root = new FBXLoader(manager).parse(buffer, "");
      animations = root.animations;
    }
  } catch (error) {
    console.warn("Couldn't read the model:", error);
    throw new UploadError(
      format === "fbx"
        ? "Couldn't read that FBX file. Binary and text FBX from 2011 on work best; try exporting it again or as GLB."
        : "Couldn't read that GLB file. Try exporting it again.",
    );
  }

  // Wait for textures (FBX loads them after parsing), but not forever.
  if (started) {
    progress("Loading its textures…");
    await Promise.race([settled, new Promise((r) => setTimeout(r, 20_000))]);
  }
  for (const url of byName.values()) URL.revokeObjectURL(url);
  return { root, animations: animations ?? [], missing: [...missing] };
}

/**
 * Meshes with standard materials only: no lights, cameras or morph targets. With an
 * animation to keep, skinned meshes stay skinned so it can move them; without one,
 * they become plain meshes in their rest pose.
 */
function prepare(root: THREE.Object3D, keepSkins: boolean) {
  const drop: THREE.Object3D[] = [];
  const swaps: [THREE.Object3D, THREE.Mesh][] = [];
  root.traverse((object) => {
    object.animations = [];
    if ((object as THREE.Light).isLight || (object as THREE.Camera).isCamera) drop.push(object);
    else if ((object as THREE.Points).isPoints || (object as THREE.Line).isLine) drop.push(object);
    else if ((object as THREE.Mesh).isMesh) {
      const mesh = object as THREE.Mesh;
      const geometry = mesh.geometry;
      geometry.morphAttributes = {};
      const skinned = (mesh as THREE.SkinnedMesh).isSkinnedMesh === true;
      if (!(skinned && keepSkins)) {
        geometry.deleteAttribute("skinIndex");
        geometry.deleteAttribute("skinWeight");
      }
      const material = Array.isArray(mesh.material) ? mesh.material.map(toStandard) : toStandard(mesh.material);
      if (skinned && !keepSkins) {
        // Keep the shape in its rest pose as a plain mesh.
        const plain = new THREE.Mesh(geometry, material);
        plain.name = mesh.name;
        plain.position.copy(mesh.position);
        plain.quaternion.copy(mesh.quaternion);
        plain.scale.copy(mesh.scale);
        swaps.push([mesh, plain]);
      } else {
        mesh.material = material;
        mesh.morphTargetInfluences = undefined;
        mesh.morphTargetDictionary = undefined;
      }
    }
  });
  for (const object of drop) object.parent?.remove(object);
  for (const [from, to] of swaps) {
    const parent = from.parent;
    if (!parent) continue;
    parent.add(to);
    for (const child of [...from.children]) to.add(child);
    parent.remove(from);
  }
}

type AnyMaterial = THREE.Material & {
  color?: THREE.Color;
  map?: THREE.Texture | null;
  emissive?: THREE.Color;
  emissiveMap?: THREE.Texture | null;
  normalMap?: THREE.Texture | null;
};

function toStandard(material: THREE.Material): THREE.Material {
  const m = material as AnyMaterial;
  const out =
    (material as THREE.MeshStandardMaterial).isMeshStandardMaterial
      ? (material as THREE.MeshStandardMaterial)
      : new THREE.MeshStandardMaterial({
          name: m.name,
          color: m.color ?? new THREE.Color(0xffffff),
          map: m.map ?? null,
          emissive: m.emissive ?? new THREE.Color(0x000000),
          emissiveMap: m.emissiveMap ?? null,
          normalMap: m.normalMap ?? null,
          transparent: m.transparent,
          opacity: m.opacity,
          alphaTest: m.alphaTest,
          side: m.side,
          vertexColors: m.vertexColors,
          roughness: 0.8,
          metalness: 0,
        });
  // Colour textures without see-through parts are much smaller as JPEG.
  const opaque = !out.transparent && out.alphaTest === 0;
  if (out.map && opaque) out.map.userData.mimeType = "image/jpeg";
  if (out.emissiveMap) out.emissiveMap.userData.mimeType = "image/jpeg";
  return out;
}

/**
 * Makes the animation's first frame the model's resting shape. A skeleton's resting pose
 * isn't always the shape the model was made in (some exports lie it on its back until the
 * animation stands it up), and everything that reads the shape without playing the
 * animation sees the resting pose: the size and centring here, the thumbnail, and the
 * website's map, which draws the mesh's own vertices and ignores the skeleton. So each
 * skinned mesh's vertices move to where the first frame puts them, and the skeleton is
 * bound again there; the animation then plays exactly as before.
 */
function restAtFirstFrame(root: THREE.Object3D, clip: THREE.AnimationClip) {
  const mixer = new THREE.AnimationMixer(root);
  mixer.clipAction(clip).play();
  mixer.setTime(0); // the action is left playing: stopping it would put the old pose back
  root.updateMatrixWorld(true);

  // Some exports (Cascadeur's) key a skinned mesh's own transform in the animation instead
  // of giving it in the bind pose: its 100x scale, while the skeleton is at 100x throughout.
  // three.js then binds the skin to a mesh a hundredth the size of its bones, and every
  // joint swings the mesh about a pivot far off, tearing it apart; glTF and Unity ignore a
  // skinned mesh's own transform. Where the animation puts the mesh is where it belongs,
  // so bind it there.
  for (const mesh of skinnedMeshesAnimated(root, clip)) {
    mesh.bindMatrix.copy(mesh.matrixWorld);
    mesh.bindMatrixInverse.copy(mesh.matrixWorld).invert();
  }

  // Where the pose puts each vertex, worked out for every mesh before any is bound again
  // (meshes can share a skeleton).
  const posed: [THREE.SkinnedMesh, Float32Array, Float32Array | null][] = [];
  root.traverse((object) => {
    const mesh = object as THREE.SkinnedMesh;
    if (!mesh.isSkinnedMesh) return;
    const geometry = mesh.geometry;
    const position = geometry.getAttribute("position");
    const normal = geometry.getAttribute("normal");
    const skinIndex = geometry.getAttribute("skinIndex");
    const skinWeight = geometry.getAttribute("skinWeight");
    if (!position || !skinIndex || !skinWeight) return;
    const positions = new Float32Array(position.count * 3);
    const normals = normal ? new Float32Array(normal.count * 3) : null;
    const bones = mesh.skeleton.bones.map((bone, i) =>
      new THREE.Matrix4().multiplyMatrices(mesh.bindMatrixInverse, bone.matrixWorld).multiply(mesh.skeleton.boneInverses[i]).multiply(mesh.bindMatrix),
    );
    const skin = new THREE.Matrix4();
    const term = new THREE.Matrix4();
    const v = new THREE.Vector3();
    const turn = new THREE.Matrix3();
    for (let i = 0; i < position.count; i++) {
      skin.set(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
      let total = 0;
      for (let k = 0; k < 4; k++) {
        const weight = skinWeight.getComponent(i, k);
        const bone = bones[skinIndex.getComponent(i, k)];
        if (!weight || !bone) continue;
        term.copy(bone).multiplyScalar(weight);
        for (let e = 0; e < 16; e++) skin.elements[e] += term.elements[e];
        total += weight;
      }
      if (total === 0) skin.identity();
      v.fromBufferAttribute(position, i).applyMatrix4(skin).toArray(positions, i * 3);
      if (normal && normals) v.fromBufferAttribute(normal, i).applyMatrix3(turn.setFromMatrix4(skin)).normalize().toArray(normals, i * 3);
    }
    posed.push([mesh, positions, normals]);
  });

  for (const [mesh, positions, normals] of posed) {
    const geometry = mesh.geometry;
    geometry.setAttribute("position", new THREE.BufferAttribute(positions, 3));
    if (normals) geometry.setAttribute("normal", new THREE.BufferAttribute(normals, 3));
    geometry.deleteAttribute("tangent");
    geometry.computeBoundingBox();
    geometry.computeBoundingSphere();
  }
  // Bound again in this pose: each bone's inverse is now its place in it.
  for (const [mesh] of posed) {
    mesh.bind(mesh.skeleton);
    mesh.computeBoundingBox();
    mesh.computeBoundingSphere();
  }
}

/** The skinned meshes whose own transform the animation moves. */
function skinnedMeshesAnimated(root: THREE.Object3D, clip: THREE.AnimationClip): THREE.SkinnedMesh[] {
  const found = new Set<THREE.SkinnedMesh>();
  for (const track of clip.tracks) {
    const node = THREE.PropertyBinding.findNode(root, THREE.PropertyBinding.parseTrackName(track.name).nodeName) as THREE.SkinnedMesh | null;
    if (node?.isSkinnedMesh) found.add(node);
  }
  return [...found];
}

/**
 * The animation as it's kept: without tracks on skinned meshes' own transforms, which glTF
 * ignores (their place in the first frame is in the model now).
 */
function withoutSkinnedMeshTracks(root: THREE.Object3D, clip: THREE.AnimationClip): THREE.AnimationClip {
  const meshes = new Set<THREE.Object3D>(skinnedMeshesAnimated(root, clip));
  if (meshes.size === 0) return clip;
  const tracks = clip.tracks.filter(
    (track) =>
      !meshes.has(THREE.PropertyBinding.findNode(root, THREE.PropertyBinding.parseTrackName(track.name).nodeName) as THREE.Object3D),
  );
  return new THREE.AnimationClip(clip.name, clip.duration, tracks);
}

/** 1 m across at its widest, centred, sitting on the ground, like the ready-made objects. */
function normalize(root: THREE.Object3D): THREE.Group {
  root.updateMatrixWorld(true);
  const box = new THREE.Box3().setFromObject(root);
  if (box.isEmpty()) throw new UploadError("That file has no shapes in it to show.");
  const size = box.getSize(new THREE.Vector3());
  const longest = Math.max(size.x, size.y, size.z);
  if (!Number.isFinite(longest) || longest <= 0) throw new UploadError("That model has no size, so it can't be shown.");
  const center = box.getCenter(new THREE.Vector3());

  const inner = new THREE.Group();
  inner.position.set(-center.x, -box.min.y, -center.z);
  inner.add(root);
  const holder = new THREE.Group();
  holder.scale.setScalar(1 / longest);
  holder.add(inner);
  holder.updateMatrixWorld(true);
  return holder;
}

function countTriangles(root: THREE.Object3D): number {
  let total = 0;
  root.traverse((object) => {
    const mesh = object as THREE.Mesh;
    if (!mesh.isMesh) return;
    const g = mesh.geometry;
    total += Math.floor((g.index ? g.index.count : (g.getAttribute("position")?.count ?? 0)) / 3);
  });
  return total;
}

/**
 * Simplifies across texture seams, which the gentle passes can't, while counting
 * texture coordinates and normals in the error so it avoids collapses that would
 * smear the texture. Also drops tiny loose bits.
 */
function simplifyAcrossSeams(ratio: number): Transform {
  return (doc) => {
    for (const mesh of doc.getRoot().listMeshes())
      for (const prim of mesh.listPrimitives()) {
        const position = prim.getAttribute("POSITION");
        const oldIndices = prim.getIndices();
        if (prim.getMode() !== Primitive.Mode.TRIANGLES || !position || !oldIndices) continue;
        const count = position.getCount();
        const uv = prim.getAttribute("TEXCOORD_0")?.getArray();
        const normal = prim.getAttribute("NORMAL")?.getArray();
        const stride = (uv ? 2 : 0) + (normal ? 3 : 0);
        const weights = [...(uv ? [1, 1] : []), ...(normal ? [0.25, 0.25, 0.25] : [])];
        const attributes = new Float32Array(Math.max(1, count * stride));
        for (let v = 0; v < count; v++) {
          let o = v * stride;
          if (uv) for (let k = 0; k < 2; k++) attributes[o++] = uv[v * 2 + k];
          if (normal) for (let k = 0; k < 3; k++) attributes[o++] = normal[v * 3 + k];
        }
        const indices = new Uint32Array(oldIndices.getArray()!);
        const target = Math.floor((ratio * indices.length) / 3) * 3;
        const [kept] = MeshoptSimplifier.simplifyWithAttributes(
          indices,
          new Float32Array(position.getArray()!),
          3,
          attributes,
          Math.max(1, stride),
          weights,
          null,
          target,
          1,
          ["Permissive", "Prune"],
        );
        prim.setIndices(doc.createAccessor().setType("SCALAR").setBuffer(oldIndices.getBuffer()).setArray(kept as Uint32Array<ArrayBuffer>));
        if (oldIndices.listParents().length === 1) oldIndices.dispose();
        compactPrimitive(prim);
      }
  };
}

/** Ignores the surface's structure altogether, so it always reaches the target, but roughly. */
const sloppy: typeof MeshoptSimplifier = {
  ...MeshoptSimplifier,
  simplify: (indices, positions, stride, target, error) =>
    MeshoptSimplifier.simplifySloppy(indices, positions, stride, null, target, error),
};

// From gentlest to roughest; the first that fits the budget wins. Models with lots of
// texture seams (common in scanned and AI-made ones) usually need the seams pass.
const PASSES: { kind: "gentle" | "seams" | "rough"; transform: (ratio: number) => Transform }[] = [
  ...[0.002, 0.01, 0.03, 0.08, 0.2, 0.5].map((error) => ({
    kind: "gentle" as const,
    transform: (ratio: number) => simplify({ simplifier: MeshoptSimplifier, ratio, error }),
  })),
  { kind: "seams", transform: simplifyAcrossSeams },
  { kind: "rough", transform: (ratio) => simplify({ simplifier: sloppy, ratio, error: 1 }) },
];

/** Mapbox reads indices as 16-bit numbers, so store them that way. */
function shortIndices(doc: Document) {
  for (const mesh of doc.getRoot().listMeshes())
    for (const prim of mesh.listPrimitives()) {
      const indices = prim.getIndices();
      const array = indices?.getArray();
      if (indices && array instanceof Uint32Array && (prim.getAttribute("POSITION")?.getCount() ?? 0) <= MAX_VERTICES)
        indices.setArray(new Uint16Array(array));
    }
}

/** Merge duplicates, then simplify with meshoptimizer until it fits the budget. */
async function shrink(bytes: Uint8Array): Promise<{ glb: Uint8Array; triangles: number }> {
  await MeshoptSimplifier.ready;
  // Mapbox's model loader reads each vertex attribute from its own buffer view,
  // so the file must not interleave them.
  const io = new WebIO().registerExtensions(ALL_EXTENSIONS).setVertexLayout(VertexLayout.SEPARATE);
  const budget = uploadLimits.modelTriangles;

  let doc = await io.readBinary(bytes);
  await doc.transform(dedup(), weld());
  let triangles = countDocumentTriangles(doc);

  if (triangles > budget) {
    const start = triangles;
    // Each pass starts again from the merged model, kept as bytes.
    const welded = await io.writeBinary(doc);
    let best: { doc: Document; triangles: number } | null = null;
    const ratio = Math.min(1, (budget / start) * 0.95);
    let previous = start;
    let stuck: string | null = null;
    for (const [pass, { kind, transform }] of PASSES.entries()) {
      // Once allowing more error stops helping, go straight to the next kind of pass.
      if (kind === stuck) continue;
      const attempt = await io.readBinary(welded);
      await attempt.transform(transform(ratio), prune());
      const count = countDocumentTriangles(attempt);
      if (process.env.NODE_ENV === "development")
        console.info(`[upload] pass ${pass + 1} of ${PASSES.length} (${kind}): ${fmt(count)} triangles`);
      if (!best || count < best.triangles) best = { doc: attempt, triangles: count };
      if (count <= budget) break;
      if (count > previous * 0.98) stuck = kind;
      previous = count;
    }
    if (!best || best.triangles > budget)
      throw new UploadError(
        `Couldn't simplify it below ${fmt(budget)} triangles (got to ${fmt(best?.triangles ?? start)}). Try a simpler model.`,
      );
    doc = best.doc;
    triangles = best.triangles;
  }

  // An animation keeps only the keyframes that change its motion.
  await doc.transform(resample(), prune());
  shortIndices(doc);
  if (largestPrimitive(doc) > MAX_VERTICES)
    throw new UploadError("One part of it is still too detailed for the map. Try a simpler model.");
  return { glb: await io.writeBinary(doc), triangles };
}

/** A 256 px picture of the model, lit and framed like the ready-made objects. */
export async function renderThumbnail(glb: Uint8Array): Promise<Blob> {
  const buffer = glb.buffer.slice(glb.byteOffset, glb.byteOffset + glb.byteLength) as ArrayBuffer;
  const gltf = await new GLTFLoader().parseAsync(buffer, "");
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = 256;
  const renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: true, preserveDrawingBuffer: true });
  try {
    renderer.setPixelRatio(1);
    renderer.setSize(256, 256, false);
    renderer.setClearColor(0x000000, 0);
    const scene = new THREE.Scene();
    scene.add(new THREE.HemisphereLight(0xffffff, 0xbfc9cf, 2.6));
    const sun = new THREE.DirectionalLight(0xffffff, 2.2);
    sun.position.set(1, 2, 3);
    scene.add(sun);
    scene.add(gltf.scene);
    const camera = new THREE.PerspectiveCamera(32, 1, 0.1, 10);
    camera.position.set(1.16, 1.17, 2.15);
    camera.lookAt(0, 0.45, 0);
    renderer.render(scene, camera);
    return await new Promise<Blob>((resolve, reject) =>
      canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new UploadError("Couldn't make a preview."))), "image/png"),
    );
  } finally {
    renderer.dispose();
    renderer.forceContextLoss();
  }
}
