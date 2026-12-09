"use client";

// The extra pins around a door on a map of their own: tap to place the next one, drag to
// move, each within a 10-minute walk. Spots already crowded with pins show red as soon as a
// pin lands there. Used by the business setup and when putting an offer on the map.

import { useEffect, useRef, useState } from "react";
import { secondaryButton } from "@/components/ui";
import type { LngLat } from "@/lib/map/engine";
import { metresBetween, WALK_M, walkMinutes } from "@/lib/map/walk";
import { crowdedSpots } from "@/lib/setup";
import { AddressSearch } from "./setup/AddressSearch";
import { SpotMap } from "./setup/SpotMap";

/** An extra pin that couldn't go live: its spot already has 20 pins within 100 m. */
export type CrowdedPin = { pin: number; at: LngLat };

const spotKey = (at: LngLat) => `${at.lat},${at.lng}`;

/**
 * Pins on a map around the door: tap to place the next one, drag to move. The welcome deal's
 * stay within a 10-minute walk; an offer's may go anywhere in the city (`limit`), with a search
 * for places, and the 10-minute ring stays as a guide.
 */
export function PinPlacer({
  door,
  spots,
  onChange,
  crowded,
  limit = WALK_M,
  search = false,
}: {
  door: LngLat;
  /** One spot for each extra pin, null until it's placed. */
  spots: (LngLat | null)[];
  onChange: (spots: (LngLat | null)[]) => void;
  /** A pin that couldn't go live because its spot is crowded, until it moves. */
  crowded: CrowdedPin | null;
  /** How far from the door a pin may go, in metres. */
  limit?: number;
  /** Show a search for places, to put the next pin there. */
  search?: boolean;
}) {
  const [chosen, setChosen] = useState<number | null>(null);
  const [query, setQuery] = useState("");
  const [found, setFound] = useState<LngLat | null>(null);
  const cityWide = limit > WALK_M;

  // Which spots are busy (20 public pins within 100 m already), asked as pins are placed.
  // Answers are kept by spot, so pins that didn't move keep theirs while a new one is asked.
  const key = JSON.stringify(spots);
  const [busyAt, setBusyAt] = useState<Record<string, boolean>>({});
  useEffect(() => {
    let live = true;
    const placed = JSON.parse(key) as (LngLat | null)[];
    const timer = window.setTimeout(() => {
      void crowdedSpots(placed).then((busy) => {
        if (!live || busy.length !== placed.length) return;
        setBusyAt((known) => {
          const next = { ...known };
          placed.forEach((at, i) => at && (next[spotKey(at)] = busy[i]));
          return next;
        });
      });
    }, 250);
    return () => {
      live = false;
      window.clearTimeout(timer);
    };
  }, [key]);
  // A pin going live found its spot crowded, and it hasn't moved since.
  const stuck = crowded && spots[crowded.pin - 1]?.lat === crowded.at.lat && spots[crowded.pin - 1]?.lng === crowded.at.lng;
  const busy = spots.map((at, i) => (stuck && i === crowded.pin - 1) || (at !== null && busyAt[spotKey(at)] === true));
  const firstBusy = busy.indexOf(true);

  // The pin the next tap places: the one chosen, else the first not placed yet, else a busy one.
  const firstOpen = spots.findIndex((at) => at === null);
  const active =
    chosen !== null && chosen < spots.length ? chosen : firstOpen >= 0 ? firstOpen : firstBusy >= 0 ? firstBusy : null;
  // Back from going live with a busy pin: show the map, with that pin ready to move.
  const panel = useRef<HTMLDivElement>(null);
  const bounced = stuck ? crowded.pin : null;
  useEffect(() => {
    if (bounced === null) return;
    const frame = window.requestAnimationFrame(() => panel.current?.scrollIntoView({ block: "start" }));
    return () => window.cancelAnimationFrame(frame);
  }, [bounced]);

  function place(index: number, at: LngLat) {
    const next = [...spots];
    next[index] = at;
    onChange(next);
  }

  const where = (at: LngLat | null) => {
    if (!at) return "Not placed yet";
    const metres = metresBetween(door, at);
    if (metres < 15) return "At your door";
    const minutes = walkMinutes(metres);
    // "an 8-minute walk", "an 11-minute walk", "an 18-minute walk".
    const an = minutes === 11 || minutes === 18 || String(minutes).startsWith("8") ? "an" : "a";
    const km = (metres / 1000).toFixed(metres < 10000 ? 1 : 0);
    if (metres > limit)
      return cityWide
        ? `Too far: ${km} km from your door. Keep it within ${limit / 1000} km.`
        : `Too far: about ${an} ${minutes}-minute walk. Keep it within 10.`;
    if (metres > 3000) return `${km} km from your door, out in the city`;
    if (metres > WALK_M) return `${km} km from your door, about ${minutes} minutes on foot`;
    return `About ${an} ${minutes}-minute walk from your door`;
  };

  return (
    <div ref={panel} className="flex scroll-mt-4 flex-col gap-3 rounded-xl border border-line p-3">
      <div className="flex flex-col gap-0.5">
        <b className="text-sm font-semibold">Place your pins</b>
        {cityWide && (
          <span className="text-[13px] text-muted">
            Anywhere in the city, within {limit / 1000} km of your door. The dashed circle is a 10-minute walk: pins
            inside it bring people to your door fastest, and pins further out reach people across town.
          </span>
        )}
        {firstBusy >= 0 && (
          <span role="alert" className="text-sm font-medium text-rejected">
            Pin {firstBusy + 1}&apos;s spot already has 20 or more pins within 100 m, so it can&apos;t go there. Tap the map
            to move it a little further away.
          </span>
        )}
        <span aria-live="polite" className="text-[13px] text-muted">
          {active !== null
            ? `Tap the map where pin ${active + 1} should go. Drag any pin to move it.`
            : "All placed. Drag a pin to move it, or choose one below and tap the map."}
        </span>
      </div>
      {search && active !== null && (
        <AddressSearch
          label={`Find a place for pin ${active + 1} (optional)`}
          hint="A park, a street corner, a market: pick it from the list and the pin goes there."
          value={query}
          near={door}
          placed={false}
          onType={setQuery}
          onPick={(p) => {
            place(active, p.center);
            setFound(p.center);
            setChosen(null);
            setQuery("");
          }}
        />
      )}
      <SpotMap
        door={door}
        spots={spots}
        active={active}
        flagged={busy}
        ring
        limit={limit}
        reveal={found}
        label={`Map around your door. Tap to place a pin, drag a pin to move it.`}
        className="h-[360px]"
        onTap={(at) => {
          if (active === null) return;
          place(active, at);
          setChosen(null);
        }}
        onSpotMove={(index, at) => place(index, at)}
        onSpotPick={(index) => setChosen(index)}
      />
      <ol className="flex flex-col gap-1.5">
        {spots.map((at, i) => {
          const far = (at !== null && metresBetween(door, at) > limit) || busy[i];
          return (
            <li key={i}>
              <button
                type="button"
                aria-pressed={active === i}
                onClick={() => setChosen(i)}
                className={`flex min-h-11 w-full items-center gap-3 rounded-lg border px-3 py-2 text-left text-sm ${
                  active === i ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"
                }`}
              >
                <span
                  className={`flex size-7 shrink-0 items-center justify-center rounded-full text-[13px] font-bold ${
                    far ? "bg-rejected text-on-rejected" : at ? "bg-accent text-on-accent" : "border-2 border-dashed border-line text-muted"
                  }`}
                >
                  {i + 1}
                </span>
                <span className={far ? "text-rejected" : at ? "" : "text-muted"}>
                  {busy[i] && at && metresBetween(door, at) <= limit ? "Busy spot: 20 or more pins within 100 m" : where(at)}
                </span>
              </button>
            </li>
          );
        })}
      </ol>
      {active !== null && (
        <button
          type="button"
          className={`${secondaryButton} self-start`}
          onClick={() => {
            place(active, door);
            setChosen(null);
          }}
        >
          Put pin {active + 1} at my door
        </button>
      )}
    </div>
  );
}
