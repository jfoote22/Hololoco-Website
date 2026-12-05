// Carries a detailed model's look over to its reduced mesh, for import-models.mjs.
//
// Reducing a mesh drops vertices, and each vertex that stays keeps its own normal, so
// big new triangles shade from normals that no longer describe the surface they span.
// Two steps keep the look:
//
//   1. simplifyKeepingSurface() weighs normals and UVs as well as shape when choosing
//      what to merge, so the vertices that stay still describe the surface around them.
//   2. bakeNormalMap() rebuilds the normal map for the reduced mesh. The reduced mesh
//      keeps a subset of the original's vertices with their UVs, so a texel means the
//      same spot on both. At every texel it takes the original's final surface
//      direction (its smooth normal bent by its own normal map) and writes it in the
//      reduced mesh's tangent space, so the reduced mesh shades like the original.
//
// Both meshes need MikkTSpace tangents (gltf-transform's tangents(), with "mikktspace")
// before baking. The reduced mesh keeps its tangents in the file, so the app, the map
// and the thumbnails all read the baked map in the same frame it was baked in.

import { compactPrimitive } from "@gltf-transform/functions";
import { MeshoptSimplifier } from "meshoptimizer";

/**
 * Reduces a triangle primitive toward `ratio` of its triangles, weighing its normals and
 * first UV set alongside its shape. Stops early rather than exceed `error`.
 */
export function simplifyKeepingSurface(prim, { ratio, error, normalWeight, uvWeight }) {
  const positions = prim.getAttribute("POSITION").getArray();
  const normals = prim.getAttribute("NORMAL")?.getArray();
  const uvs = prim.getAttribute("TEXCOORD_0")?.getArray();
  const count = positions.length / 3;
  const weights = [];
  if (normals) weights.push(normalWeight, normalWeight, normalWeight);
  if (uvs) weights.push(uvWeight, uvWeight);
  const stride = weights.length;
  const attributes = new Float32Array(count * Math.max(stride, 1));
  for (let v = 0; v < count; v++) {
    let k = v * stride;
    if (normals) for (let c = 0; c < 3; c++) attributes[k++] = normals[3 * v + c];
    if (uvs) for (let c = 0; c < 2; c++) attributes[k++] = uvs[2 * v + c];
  }
  const indices = new Uint32Array(prim.getIndices().getArray());
  const target = Math.floor((indices.length / 3) * ratio) * 3;
  const [kept] = stride
    ? MeshoptSimplifier.simplifyWithAttributes(indices, new Float32Array(positions), 3, attributes, stride, weights, null, target, error)
    : MeshoptSimplifier.simplify(indices, new Float32Array(positions), 3, target, error);
  prim.getIndices().setArray(kept);
  compactPrimitive(prim);
}

/** A primitive's arrays, for the baker. */
function arraysOf(prim) {
  const get = (semantic) => prim.getAttribute(semantic)?.getArray();
  const tangents = get("TANGENT");
  if (!tangents) throw new Error("bakeNormalMap: generate tangents first.");
  return { indices: prim.getIndices().getArray(), normals: get("NORMAL"), tangents, uvs: get("TEXCOORD_0") };
}

/**
 * Calls `visit(texel, w0, w1, w2)` for every texel of a `size`-square map whose centre lies
 * in the triangle with these UV corners (in the image's own orientation: v grows down).
 */
function eachTexel(uvs, i0, i1, i2, size, visit) {
  const ax = uvs[2 * i0] * size, ay = uvs[2 * i0 + 1] * size;
  const bx = uvs[2 * i1] * size, by = uvs[2 * i1 + 1] * size;
  const cx = uvs[2 * i2] * size, cy = uvs[2 * i2 + 1] * size;
  const area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
  if (Math.abs(area) < 1e-12) return;
  const x0 = Math.max(0, Math.floor(Math.min(ax, bx, cx))), x1 = Math.min(size - 1, Math.ceil(Math.max(ax, bx, cx)));
  const y0 = Math.max(0, Math.floor(Math.min(ay, by, cy))), y1 = Math.min(size - 1, Math.ceil(Math.max(ay, by, cy)));
  const eps = -1e-6;
  for (let y = y0; y <= y1; y++) {
    const py = y + 0.5;
    for (let x = x0; x <= x1; x++) {
      const px = x + 0.5;
      const w0 = ((bx - px) * (cy - py) - (by - py) * (cx - px)) / area;
      const w1 = ((cx - px) * (ay - py) - (cy - py) * (ax - px)) / area;
      const w2 = 1 - w0 - w1;
      if (w0 >= eps && w1 >= eps && w2 >= eps) visit(y * size + x, w0, w1, w2);
    }
  }
}

/**
 * The interpolated tangent frame at a point of a triangle, as three.js and Unity build it:
 * tangent, bitangent (cross(normal, tangent) × sign, per vertex) and normal, each interpolated
 * across the triangle and normalized. Writes nine numbers into `frame`: T, then B, then N.
 */
function frameAt(mesh, i0, i1, i2, w0, w1, w2, frame) {
  const { normals: n, tangents: t } = mesh;
  for (let k = 0; k < 9; k++) frame[k] = 0;
  for (const [i, w] of [[i0, w0], [i1, w1], [i2, w2]]) {
    const nx = n[3 * i], ny = n[3 * i + 1], nz = n[3 * i + 2];
    const tx = t[4 * i], ty = t[4 * i + 1], tz = t[4 * i + 2], s = t[4 * i + 3] < 0 ? -1 : 1;
    frame[0] += w * tx; frame[1] += w * ty; frame[2] += w * tz;
    frame[3] += w * s * (ny * tz - nz * ty); frame[4] += w * s * (nz * tx - nx * tz); frame[5] += w * s * (nx * ty - ny * tx);
    frame[6] += w * nx; frame[7] += w * ny; frame[8] += w * nz;
  }
  for (let k = 0; k < 9; k += 3) {
    const l = Math.hypot(frame[k], frame[k + 1], frame[k + 2]) || 1;
    frame[k] /= l; frame[k + 1] /= l; frame[k + 2] /= l;
  }
}

/** Reads a tangent-space normal from an RGB(A) image, box-filtered over `reach` source texels. */
function sampler({ data, width, height, channels }, scale) {
  const at = (x, y, c) => data[(((y + height) % height) * width + ((x + width) % width)) * channels + c] / 127.5 - 1;
  return (u, v, reach, out) => {
    const steps = Math.max(1, Math.round(reach));
    out[0] = out[1] = out[2] = 0;
    for (let sy = 0; sy < steps; sy++)
      for (let sx = 0; sx < steps; sx++) {
        // bilinear sample at the centre of each sub-cell of the footprint
        const fx = u * width + ((sx + 0.5) / steps - 0.5) * reach - 0.5;
        const fy = v * height + ((sy + 0.5) / steps - 0.5) * reach - 0.5;
        const x = Math.floor(fx), y = Math.floor(fy), ax = fx - x, ay = fy - y;
        for (let c = 0; c < 3; c++)
          out[c] += (at(x, y, c) * (1 - ax) + at(x + 1, y, c) * ax) * (1 - ay) + (at(x, y + 1, c) * (1 - ax) + at(x + 1, y + 1, c) * ax) * ay;
      }
    out[0] *= scale; out[1] *= scale;
  };
}

/** Spreads covered texels into their uncovered neighbours, `rounds` texels deep (for filtering and mipmaps). */
function dilate(values, covered, size, rounds) {
  for (let r = 0; r < rounds; r++) {
    const grown = [];
    for (let y = 0; y < size; y++)
      for (let x = 0; x < size; x++) {
        const i = y * size + x;
        if (covered[i]) continue;
        let sx = 0, sy = 0, sz = 0, n = 0;
        for (let dy = -1; dy <= 1; dy++)
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx, ny = y + dy;
            if (nx < 0 || ny < 0 || nx >= size || ny >= size) continue;
            const j = ny * size + nx;
            if (covered[j] !== 1) continue;
            sx += values[3 * j]; sy += values[3 * j + 1]; sz += values[3 * j + 2]; n++;
          }
        if (n) grown.push(i, sx / n, sy / n, sz / n);
      }
    if (!grown.length) break;
    // Filled only after the whole round, so each round grows exactly one texel.
    for (let k = 0; k < grown.length; k += 4) {
      const i = grown[k];
      values[3 * i] = grown[k + 1]; values[3 * i + 1] = grown[k + 2]; values[3 * i + 2] = grown[k + 3];
      covered[i] = 1;
    }
  }
}

/**
 * Bakes a tangent-space normal map for reduced primitives from their originals.
 *
 * @param pairs     [{ high, low }]: each original primitive and its reduced copy. All share
 *                  one material's normal map, and every one carries TANGENT.
 * @param source    The original normal map as raw pixels ({ data, width, height, channels }),
 *                  or null when the original has none (its smooth normals alone carry over).
 * @param scale     The original material's normal scale.
 * @param size      The baked map's side, in texels.
 * @returns         RGB pixels (Uint8Array, size × size × 3), and how much of the map was
 *                  drawn over twice by the original (non-zero means its UVs overlap).
 */
export function bakeNormalMap(pairs, source, scale, size) {
  const texels = size * size;
  // 1. The original's final surface direction at each texel, in the mesh's own space.
  const surface = new Float32Array(texels * 3);
  const covered = new Uint8Array(texels);
  const sample = source && sampler(source, scale);
  const reach = source ? source.width / size : 1;
  const frame = new Float32Array(9), ts = new Float32Array(3);
  let drawn = 0, redrawn = 0;
  for (const { high } of pairs) {
    const mesh = arraysOf(high);
    const { indices, uvs } = mesh;
    for (let t = 0; t < indices.length; t += 3) {
      const i0 = indices[t], i1 = indices[t + 1], i2 = indices[t + 2];
      eachTexel(uvs, i0, i1, i2, size, (texel, w0, w1, w2) => {
        frameAt(mesh, i0, i1, i2, w0, w1, w2, frame);
        let x = frame[6], y = frame[7], z = frame[8];
        if (sample) {
          sample(w0 * uvs[2 * i0] + w1 * uvs[2 * i1] + w2 * uvs[2 * i2], w0 * uvs[2 * i0 + 1] + w1 * uvs[2 * i1 + 1] + w2 * uvs[2 * i2 + 1], reach, ts);
          x = ts[0] * frame[0] + ts[1] * frame[3] + ts[2] * frame[6];
          y = ts[0] * frame[1] + ts[1] * frame[4] + ts[2] * frame[7];
          z = ts[0] * frame[2] + ts[1] * frame[5] + ts[2] * frame[8];
        }
        const l = Math.hypot(x, y, z) || 1;
        surface[3 * texel] = x / l; surface[3 * texel + 1] = y / l; surface[3 * texel + 2] = z / l;
        if (covered[texel]) redrawn++;
        else drawn++;
        covered[texel] = 1;
      });
    }
  }
  // The reduced mesh's charts can reach a texel or two past the original's.
  dilate(surface, covered, size, 4);

  // 2. That direction in the reduced mesh's tangent space.
  const out = new Float32Array(texels * 3);
  const done = new Uint8Array(texels);
  for (const { low } of pairs) {
    const mesh = arraysOf(low);
    const { indices, uvs } = mesh;
    for (let t = 0; t < indices.length; t += 3) {
      const i0 = indices[t], i1 = indices[t + 1], i2 = indices[t + 2];
      eachTexel(uvs, i0, i1, i2, size, (texel, w0, w1, w2) => {
        frameAt(mesh, i0, i1, i2, w0, w1, w2, frame);
        let x = 0, y = 0, z = 1;
        if (covered[texel]) {
          // Solve T·x + B·y + N·z = surface for (x, y, z): the inverse of the frame's matrix.
          const [tx, ty, tz, bx, by, bz, nx, ny, nz] = frame;
          const sx = surface[3 * texel], sy = surface[3 * texel + 1], sz = surface[3 * texel + 2];
          const det = tx * (by * nz - bz * ny) - ty * (bx * nz - bz * nx) + tz * (bx * ny - by * nx);
          if (Math.abs(det) > 1e-6) {
            x = (sx * (by * nz - bz * ny) - sy * (bx * nz - bz * nx) + sz * (bx * ny - by * nx)) / det;
            y = (tx * (sy * nz - sz * ny) - ty * (sx * nz - sz * nx) + tz * (sx * ny - sy * nx)) / det;
            z = (tx * (by * sz - bz * sy) - ty * (bx * sz - bz * sx) + tz * (bx * sy - by * sx)) / det;
          }
        }
        // A map can't point a texel behind its own surface: keep it just above.
        if (z < 0.05) z = 0.05;
        const l = Math.hypot(x, y, z);
        out[3 * texel] = x / l; out[3 * texel + 1] = y / l; out[3 * texel + 2] = z / l;
        done[texel] = 1;
      });
    }
  }
  dilate(out, done, size, 16);

  const pixels = new Uint8Array(texels * 3);
  for (let i = 0; i < texels; i++) {
    const flat = !done[i];
    for (let c = 0; c < 3; c++) {
      const v = flat ? (c === 2 ? 1 : 0) : out[3 * i + c];
      pixels[3 * i + c] = Math.max(0, Math.min(255, Math.round((v * 0.5 + 0.5) * 255)));
    }
  }
  return { pixels, overlap: redrawn / Math.max(1, drawn) };
}
