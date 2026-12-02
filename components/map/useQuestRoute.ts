"use client";

// Draws one quest's route on the map and fits the map to it. The route goes when
// the screen showing it does.

import { useCallback } from "react";
import { routeOf, type Quest } from "@/lib/quests";
import { useRoute } from "./useRoute";

export function useQuestRoute() {
  const show = useRoute();
  return useCallback((quest: Quest | null) => show(quest ? routeOf(quest) : null), [show]);
}
