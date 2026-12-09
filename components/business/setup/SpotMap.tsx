"use client";

// The setup's own small map, inside the step: the door on the first step (drag it, or tap the
// map), and the extra welcome pins on the second (tap to place, drag to move), with a ring
// showing a 10-minute walk from the door.

import { useEffect, useRef, useState } from "react";
import type { LngLat } from "@/lib/map/engine";
import type { SpotHandlers, SpotPicker } from "@/lib/map/spots";

const token = process.env.NEXT_PUBLIC_MAPBOX_TOKEN;

export function SpotMap({
  door,
  spots = [],
  active = null,
  flagged,
  ring,
  limit,
  reveal = null,
  label,
  className,
  ...handlers
}: {
  door: LngLat;
  spots?: (LngLat | null)[];
  active?: number | null;
  /** Pins to show red: on a busy spot. */
  flagged?: boolean[];
  /** Show the 10-minute walk around the door, and fit it in view. */
  ring: boolean;
  /** How far from the door a pin may stand before it shows red (a 10-minute walk unless set). */
  limit?: number;
  /** A spot to bring into view when it changes, like a place found by search. */
  reveal?: LngLat | null;
  label: string;
  className: string;
} & SpotHandlers) {
  const box = useRef<HTMLDivElement>(null);
  const [picker, setPicker] = useState<SpotPicker | null>(null);
  const [failed, setFailed] = useState(false);
  // The map is made once; it reads the newest handlers and the first door through these.
  const latest = useRef(handlers);
  const firstDoor = useRef(door);
  const doorDrags = Boolean(handlers.onDoorMove);
  useEffect(() => {
    latest.current = handlers;
  });

  useEffect(() => {
    const el = box.current;
    if (!el) return;
    let cancelled = false;
    let made: SpotPicker | null = null;
    (async () => {
      const [{ loadSpotPicker }, { webglAvailable }] = await Promise.all([import("@/lib/map/spots"), import("@/lib/map/mapbox")]);
      if (!token || !webglAvailable()) throw new Error("No map here.");
      const make = await loadSpotPicker();
      // Gone while Mapbox loaded (React mounts twice in development): don't build a map.
      if (cancelled) return;
      made = make(el, token, { door: firstDoor.current, ring, limit }, () => ({
        ...latest.current,
        onDoorMove: doorDrags ? (at: LngLat) => latest.current.onDoorMove?.(at) : undefined,
      }));
      setPicker(made);
    })().catch((error: unknown) => {
      console.warn("The pin map couldn't start:", error);
      if (!cancelled) setFailed(true);
    });
    return () => {
      cancelled = true;
      made?.destroy();
      setPicker(null);
    };
  }, [ring, doorDrags, limit]);

  useEffect(() => {
    picker?.setDoor(door);
  }, [picker, door]);
  useEffect(() => {
    picker?.setSpots(spots, active, flagged);
  }, [picker, spots, active, flagged]);
  useEffect(() => {
    if (reveal) picker?.reveal(reveal);
  }, [picker, reveal]);

  if (failed) {
    return (
      <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">
        The map can&apos;t open in this browser. Pins you can&apos;t place here can go at your door, and you can move
        them later from Your drops.
      </p>
    );
  }
  return <div ref={box} role="region" aria-label={label} className={`overflow-hidden rounded-xl border border-line bg-map ${className}`} />;
}
