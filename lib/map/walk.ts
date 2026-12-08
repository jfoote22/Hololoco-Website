// How far a business's extra welcome pins may stand from its door: a 10-minute walk.
// The database allows a little more (850 m) for rounding.

import type { LngLat } from "./engine";

/** Walking pace, in metres a minute. */
const PACE = 80;

/** A 10-minute walk. */
export const WALK_M = 800;

/** The distance between two points along the ground, in metres. */
export function metresBetween(a: LngLat, b: LngLat): number {
  const rad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * rad;
  const dLng = (b.lng - a.lng) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLng / 2) ** 2;
  return 2 * 6371000 * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Minutes on foot, at least one. */
export function walkMinutes(metres: number): number {
  return Math.max(1, Math.round(metres / PACE));
}

/** A ring of points this many metres around a centre, closed, as [lng, lat]. */
export function ringAround(center: LngLat, metres: number, steps = 72): [number, number][] {
  const dLat = metres / 111320;
  const dLng = metres / (111320 * Math.cos((center.lat * Math.PI) / 180));
  const ring: [number, number][] = [];
  for (let i = 0; i <= steps; i++) {
    const a = (i / steps) * 2 * Math.PI;
    ring.push([center.lng + dLng * Math.cos(a), center.lat + dLat * Math.sin(a)]);
  }
  return ring;
}
