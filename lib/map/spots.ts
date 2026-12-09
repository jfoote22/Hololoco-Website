// A small map of its own for the business setup: the business's door, and the extra welcome
// pins it places within a 10-minute walk. Seen from straight above, so a pin lands exactly
// where it's dropped. It's separate from the map behind the page, so it shows on a phone too.
// Nothing outside lib/map imports Mapbox.

import type { GeoJSONSource, Map as MapboxMap, Marker } from "mapbox-gl";
import { currentSkin } from "@/lib/skin";
import type { LngLat } from "./engine";
import { metresBetween, ringAround, WALK_M } from "./walk";

export type SpotPicker = {
  /** Moves the door. The map follows when it's out of sight (a new address). */
  setDoor(at: LngLat): void;
  /**
   * The extra pins; null ones aren't placed yet. `active` is the one the next tap places, and
   * `flagged` ones show red (a busy spot), like ones too far from the door.
   */
  setSpots(spots: (LngLat | null)[], active: number | null, flagged?: boolean[]): void;
  /** Brings a spot into view, if it isn't already (a place found by search). */
  reveal(at: LngLat): void;
  destroy(): void;
};

export type SpotHandlers = {
  /** A tap on the map, away from the pins. */
  onTap: (at: LngLat) => void;
  /** The door was dragged. Without it, the door stays put. */
  onDoorMove?: (at: LngLat) => void;
  onSpotMove?: (index: number, at: LngLat) => void;
  /** A pin was tapped (not dragged): it becomes the one the next tap moves. */
  onSpotPick?: (index: number) => void;
};

const WALK_SOURCE = "hl-walk";

/** A pin's shape: a drop with its point at the bottom, so the point is the spot. */
function pinSvg(inner: string): string {
  return (
    '<svg width="30" height="40" viewBox="0 0 30 40" aria-hidden="true">' +
    '<path class="hl-spot-body" d="M15 38.5S2.5 24.6 2.5 15a12.5 12.5 0 0 1 25 0c0 9.6-12.5 23.5-12.5 23.5Z"/>' +
    inner +
    "</svg>"
  );
}

const DOOR_GLYPH =
  '<path class="hl-spot-glyph" d="M9 21.5h12M10 21.5v-7M20 21.5v-7M8.5 14.5l1.5-4.5h10l1.5 4.5Z" fill="none" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>';

export type MakeSpotPicker = (
  container: HTMLElement,
  accessToken: string,
  start: { door: LngLat; ring: boolean; limit?: number },
  handlers: () => SpotHandlers,
) => SpotPicker;

/**
 * Loads Mapbox, then hands back a maker that builds the map at once. The caller checks it
 * still wants the map between the two, so two maps never share one box.
 */
export async function loadSpotPicker(): Promise<MakeSpotPicker> {
  const gl = (await import("mapbox-gl")).default;
  return (container, accessToken, start, handlers) => makeSpotPicker(gl, container, accessToken, start, handlers);
}

function makeSpotPicker(
  gl: typeof import("mapbox-gl").default,
  container: HTMLElement,
  accessToken: string,
  start: { door: LngLat; ring: boolean; limit?: number },
  handlers: () => SpotHandlers,
): SpotPicker {
  let door = start.door;
  const map: MapboxMap = new gl.Map({
    accessToken,
    container,
    style: "mapbox://styles/mapbox/standard",
    config: {
      basemap: {
        lightPreset: currentSkin() === "soft-night" ? "night" : "day",
        theme: "faded",
        // Place names help pick a spot: a park, a corner, a shop people pass.
        showPointOfInterestLabels: true,
        showTransitLabels: false,
        show3dObjects: false,
      },
    },
    center: [door.lng, door.lat],
    zoom: start.ring ? 14.6 : 17.4,
    pitch: 0,
    bearing: 0,
    maxPitch: 0,
    dragRotate: false,
    pitchWithRotate: false,
    touchPitch: false,
    attributionControl: false,
  });
  map.touchZoomRotate.disableRotation();
  map.addControl(new gl.AttributionControl({ compact: true }), "bottom-right");
  map.addControl(new gl.NavigationControl({ showCompass: false }), "top-right");
  map.on("error", (event) => console.warn("Pin map:", event.error?.message ?? event.error));

  const walkData = () => ({
    type: "Feature" as const,
    properties: {},
    geometry: { type: "Polygon" as const, coordinates: [ringAround(door, WALK_M)] },
  });
  const frame = () => {
    if (!start.ring) return;
    const ring = ringAround(door, WALK_M, 8);
    const lngs = ring.map((p) => p[0]);
    const lats = ring.map((p) => p[1]);
    map.fitBounds(
      [
        [Math.min(...lngs), Math.min(...lats)],
        [Math.max(...lngs), Math.max(...lats)],
      ],
      { padding: 20, animate: false },
    );
  };
  frame();
  map.on("load", () => {
    if (!start.ring) return;
    const accent = getComputedStyle(document.documentElement).getPropertyValue("--color-accent").trim() || "#00788a";
    map.addSource(WALK_SOURCE, { type: "geojson", data: walkData() });
    map.addLayer({ id: "hl-walk-fill", type: "fill", source: WALK_SOURCE, paint: { "fill-color": accent, "fill-opacity": 0.07 } });
    map.addLayer({
      id: "hl-walk-line",
      type: "line",
      source: WALK_SOURCE,
      paint: { "line-color": accent, "line-width": 2, "line-dasharray": [2, 1.5] },
    });
  });
  const resize = new ResizeObserver(() => map.resize());
  resize.observe(container);

  map.on("click", (event) => handlers().onTap({ lng: event.lngLat.lng, lat: event.lngLat.lat }));

  // The door.
  const doorDrags = Boolean(handlers().onDoorMove);
  const doorEl = document.createElement("div");
  doorEl.className = "hl-spot hl-spot-door";
  doorEl.setAttribute("role", "img");
  doorEl.setAttribute("aria-label", doorDrags ? "Your door. Drag it to move it." : "Your door");
  doorEl.innerHTML = pinSvg(DOOR_GLYPH) + '<span class="hl-spot-label" aria-hidden="true">Your door</span>';
  doorEl.addEventListener("click", (event) => event.stopPropagation());
  const doorMarker = new gl.Marker({ element: doorEl, anchor: "bottom", draggable: doorDrags }).setLngLat([door.lng, door.lat]).addTo(map);
  doorMarker.on("dragend", () => {
    const { lng, lat } = doorMarker.getLngLat();
    door = { lng, lat };
    (map.getSource(WALK_SOURCE) as GeoJSONSource | undefined)?.setData(walkData());
    handlers().onDoorMove?.({ lng, lat });
  });

  // The extra pins, by number.
  const pins: { marker: Marker; el: HTMLButtonElement; dragged: boolean }[] = [];
  function pinAt(index: number, at: LngLat) {
    const el = document.createElement("button");
    el.type = "button";
    el.className = "hl-spot";
    el.innerHTML = pinSvg(`<text class="hl-spot-number" x="15" y="15.5">${index + 1}</text>`);
    const marker = new gl.Marker({ element: el, anchor: "bottom", draggable: true }).setLngLat([at.lng, at.lat]).addTo(map);
    const entry = { marker, el, dragged: false };
    marker.on("dragstart", () => {
      entry.dragged = true;
    });
    marker.on("dragend", () => {
      const { lng, lat } = marker.getLngLat();
      handlers().onSpotMove?.(index, { lng, lat });
      // The click that ends a drag isn't a tap on the pin.
      window.setTimeout(() => (entry.dragged = false), 0);
    });
    el.addEventListener("click", (event) => {
      event.stopPropagation();
      if (!entry.dragged) handlers().onSpotPick?.(index);
    });
    return entry;
  }

  return {
    setDoor(at) {
      if (metresBetween(at, door) < 0.5) return;
      door = at;
      doorMarker.setLngLat([at.lng, at.lat]);
      (map.getSource(WALK_SOURCE) as GeoJSONSource | undefined)?.setData(walkData());
      if (start.ring) frame();
      else if (!map.getBounds()?.contains([at.lng, at.lat])) map.jumpTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), 17) });
    },
    setSpots(spots, active, flagged = []) {
      spots.forEach((at, i) => {
        if (!at) {
          pins[i]?.marker.remove();
          delete pins[i];
          return;
        }
        const entry = (pins[i] ??= pinAt(i, at));
        entry.marker.setLngLat([at.lng, at.lat]);
        const far = metresBetween(door, at) > (start.limit ?? WALK_M);
        const problem = far ? ", too far from your door" : flagged[i] ? ", on a busy spot" : "";
        entry.el.classList.toggle("hl-spot-active", active === i);
        entry.el.classList.toggle("hl-spot-far", Boolean(problem));
        entry.el.setAttribute("aria-label", `Pin ${i + 1}${problem}. Drag it to move it, or select it and tap the map.`);
        entry.el.setAttribute("aria-pressed", String(active === i));
      });
      for (let i = spots.length; i < pins.length; i++) {
        pins[i]?.marker.remove();
        delete pins[i];
      }
      pins.length = Math.min(pins.length, spots.length);
    },
    reveal(at) {
      if (!map.getBounds()?.contains([at.lng, at.lat])) map.flyTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), 15) });
    },
    destroy() {
      resize.disconnect();
      map.remove();
    },
  };
}
