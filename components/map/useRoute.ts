"use client";

// Draws a route through points on the map and fits the map to it: a quest's stages
// or a trail's stops. The route goes when the screen showing it does.

import { useCallback, useEffect } from "react";
import { boundsOf } from "@/lib/quests";
import type { LngLat } from "@/lib/map/engine";
import { useMap } from "./MapProvider";

export function useRoute() {
  const { engine, setSheet } = useMap();

  useEffect(() => () => engine?.setRoute(null), [engine]);

  return useCallback(
    (points: LngLat[] | null) => {
      if (!engine) return;
      if (!points || points.length === 0) return engine.setRoute(null);
      engine.setRoute(points);
      // Lower the phone sheet first: changing the map's padding afterwards would
      // cancel the move, so fit once the new padding is in place.
      setSheet("peek");
      const bounds = boundsOf(points);
      if (bounds) setTimeout(() => engine.fitBounds(bounds, { maxZoom: 16.5 }), 80);
    },
    [engine, setSheet],
  );
}
