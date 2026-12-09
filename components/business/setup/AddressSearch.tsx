"use client";

// The business's address: type it, pick it from the suggestions, and the pin goes there.
// Search runs through Mapbox with the map's centre as the hint, never the person's location.

import { useEffect, useId, useRef, useState } from "react";
import { inputClass, labelClass } from "@/components/ui";
import type { LngLat } from "@/lib/map/engine";
import { searchPlaces, type Place } from "@/lib/map/places";

const token = process.env.NEXT_PUBLIC_MAPBOX_TOKEN;

export function AddressSearch({
  value,
  near,
  placed,
  onType,
  onPick,
  label = "Address",
  hint,
}: {
  value: string;
  near: LngLat;
  /** Whether the pin has a spot yet. */
  placed: boolean;
  onType: (text: string) => void;
  onPick: (place: Place) => void;
  label?: string;
  /** Replaces the hint under the box (it's about the business's door otherwise). */
  hint?: string;
}) {
  const id = useId();
  const [results, setResults] = useState<Place[]>([]);
  const [open, setOpen] = useState(false);
  const [searched, setSearched] = useState(false);
  const typed = useRef(false);
  // The map's centre only steers the search; moving the map doesn't search again.
  const nearRef = useRef(near);
  useEffect(() => {
    nearRef.current = near;
  }, [near]);

  useEffect(() => {
    const query = value.trim();
    if (!typed.current || !token || query.length < 3) return;
    const controller = new AbortController();
    const timer = window.setTimeout(async () => {
      const found = await searchPlaces(query, nearRef.current, token, controller.signal).catch(() => null);
      if (controller.signal.aborted) return;
      setResults(found ?? []);
      setSearched(true);
      setOpen(true);
    }, 300);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [value]);

  function pick(place: Place) {
    typed.current = false;
    setOpen(false);
    setResults([]);
    onPick(place);
  }

  return (
    <div className="relative flex flex-col gap-1">
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      <input
        id={id}
        className={inputClass}
        value={value}
        autoComplete="street-address"
        role="combobox"
        aria-expanded={open && results.length > 0}
        aria-controls={`${id}-list`}
        aria-describedby={`${id}-hint`}
        onChange={(e) => {
          typed.current = true;
          onType(e.target.value);
        }}
        onKeyDown={(e) => {
          if (e.key === "Enter" && results[0]) {
            e.preventDefault();
            pick(results[0]);
          }
          if (e.key === "Escape") setOpen(false);
        }}
      />
      {open && results.length > 0 && (
        <ul id={`${id}-list`} role="listbox" className="flex flex-col overflow-hidden rounded-lg border border-line bg-surface">
          {results.map((place) => (
            <li key={place.id} role="option" aria-selected={false}>
              <button
                type="button"
                onClick={() => pick(place)}
                className="flex min-h-11 w-full flex-col px-3 py-2 text-left text-sm hover:bg-wash"
              >
                <span className="font-medium">{place.name}</span>
                {place.detail && <span className="text-[13px] text-muted">{place.detail}</span>}
              </button>
            </li>
          ))}
        </ul>
      )}
      {open && searched && results.length === 0 && (
        <p className="text-[13px] text-muted">No matches. Try the street and number, or tap the map where your door is.</p>
      )}
      <p id={`${id}-hint`} className="text-[13px] text-muted">
        {hint ??
          (placed
          ? "Your welcome deal goes here, at your door. Drag the pin or tap the map to move it."
          : "Pick your address from the list, or tap the map where your door is.")}
      </p>
    </div>
  );
}
