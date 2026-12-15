"use client";

// Counter cards: a QR code to stand by the till. Scanned with a phone's camera it opens the
// business's page here (each scan counted, and the app's install links); scanned in the
// Hololoco app it redeems a coupon, as long as the customer is standing near the card. Each
// card has its own place, so a business with two shops prints a card for each.

import { useEffect, useMemo, useState } from "react";
import { SearchBox } from "@/components/SearchBox";
import { useMap } from "@/components/map/MapProvider";
import { inputClass, labelClass, primaryButton, secondaryButton, textButton } from "@/components/ui";
import { counterUrl, myCounters, retireCounter, saveCounter, type Counter } from "@/lib/business";
import type { MapPin } from "@/lib/map/engine";
import { counterCardSvg, downloadCard, printCard } from "./CounterCardArt";
import { counterCodes, spacedCode } from "@/lib/lyte";

type Spot = { lat: number; lng: number };

export function CounterCards({ business, firstVisit }: { business: string; firstVisit: string | null }) {
  const { engine, setOverlay } = useMap();
  const [cards, setCards] = useState<Counter[] | null | undefined>(undefined);
  const [adding, setAdding] = useState(false);
  const [name, setName] = useState("Front counter");
  const [spot, setSpot] = useState<Spot | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [version, setVersion] = useState(0);
  // Each card's 6-digit backup code, printed under its QR code.
  const [codes, setCodes] = useState<Record<string, string>>({});

  useEffect(() => {
    let live = true;
    void myCounters().then((c) => live && setCards(c));
    void counterCodes().then((c) => live && setCodes(c));
    return () => {
      live = false;
    };
  }, [version]);

  // The cards (and the one being placed) as pins on the map behind the panel.
  const pins = useMemo<MapPin[]>(() => {
    const pin = (id: string, at: Spot, title: string): MapPin => ({
      id,
      type: "offer",
      title,
      placement: { lat: at.lat, lng: at.lng, height: 0, size: 2, turn: 0 },
    });
    return [
      ...(cards ?? []).map((c) => pin(`counter-${c.id}`, c, c.name)),
      ...(spot ? [pin("counter-new", spot, name)] : []),
    ];
  }, [cards, spot, name]);
  useEffect(() => {
    setOverlay(pins.length ? pins : null);
    return () => setOverlay(null);
  }, [pins, setOverlay]);

  function useHere() {
    setError(null);
    if (!navigator.geolocation) return setError("This browser can't tell where you are. Search for the place instead.");
    navigator.geolocation.getCurrentPosition(
      (p) => {
        const here = { lat: p.coords.latitude, lng: p.coords.longitude };
        setSpot(here);
        engine?.flyTo({ center: here, zoom: 18 });
      },
      () => setError("Couldn't get your location. Search for the place, or move the map and use its middle."),
      { enableHighAccuracy: true, timeout: 15000 },
    );
  }

  async function add() {
    if (!spot) return setError("Choose where the card stands.");
    setBusy(true);
    setError(null);
    const result = await saveCounter({ id: null, name, lat: spot.lat, lng: spot.lng });
    setBusy(false);
    if ("error" in result) return setError(result.error);
    setAdding(false);
    setSpot(null);
    setVersion((v) => v + 1);
  }

  async function retire(card: Counter) {
    if (!window.confirm(`Retire ${card.name}? Its code stops working, so take the card down. You can print a new one.`)) return;
    const failed = await retireCounter(card.id);
    if (failed) setError(failed);
    setVersion((v) => v + 1);
  }

  return (
    <section className="flex flex-col gap-3" aria-labelledby="cards-heading">
      <div className="flex flex-col gap-1">
        <h2 id="cards-heading" className="text-base font-semibold">Counter cards</h2>
        <p className="text-sm text-muted">
          A QR code for your counter. Customers scan it in the Hololoco app to redeem, and it only works when
          they&apos;re standing by it: nobody types a code. Scanned with a phone&apos;s camera, it opens your page and
          the app download, and each scan is counted.
        </p>
      </div>

      {cards === undefined && <p className="text-sm text-muted">Loading…</p>}
      {cards === null && <p className="text-sm text-muted">Counter cards aren&apos;t available right now.</p>}
      {cards && cards.length > 0 && (
        <ul className="flex flex-col gap-3">
          {cards.map((card) => {
            const svg = counterCardSvg({ code: card.id, business, counter: card.name, firstVisit, backupCode: codes[card.id] ?? null });
            return (
              <li key={card.id} className="flex gap-3 rounded-lg border border-line p-3">
                <div
                  className="w-24 shrink-0 overflow-hidden rounded-md border border-line [&>svg]:h-auto [&>svg]:w-full"
                  dangerouslySetInnerHTML={{ __html: svg }}
                />
                <div className="flex min-w-0 flex-1 flex-col gap-1 text-sm">
                  <b className="font-semibold">{card.name}</b>
                  <span className="break-all text-[13px] text-muted">{counterUrl(card.id).replace("https://www.", "")}</span>
                  {codes[card.id] && (
                    <span className="text-[13px] text-muted">
                      Backup code <b className="font-semibold text-ink tabular-nums">{spacedCode(codes[card.id])}</b>: people type it in the
                      app if the camera won&apos;t scan. Reprint older cards to get it on them.
                    </span>
                  )}
                  <span className="text-[13px] text-muted">
                    {card.scans} scans ({card.scansThisWeek} this week) · {card.installs} app installs · {card.redemptions} redeemed here
                  </span>
                  <div className="flex flex-wrap gap-x-3">
                    <button type="button" className={textButton}
                      onClick={() => !printCard(svg, `${business} counter card`) && setError("Allow pop-ups to print the card.")}>
                      Print
                    </button>
                    <button type="button" className={textButton} onClick={() => downloadCard(svg, `hololoco-card-${card.id}.svg`)}>
                      Download
                    </button>
                    <button type="button" className={textButton} onClick={() => engine?.flyTo({ center: card, zoom: 18 })}>
                      Show on map
                    </button>
                    <button type="button" className={`${textButton} text-rejected`} onClick={() => void retire(card)}>
                      Retire
                    </button>
                  </div>
                </div>
              </li>
            );
          })}
        </ul>
      )}

      {cards && !adding && (
        <button type="button" onClick={() => setAdding(true)} className={`${secondaryButton} self-start`}>
          {cards.length ? "Add another card" : "Make a counter card"}
        </button>
      )}

      {adding && (
        <form
          className="flex flex-col gap-3 rounded-lg border border-line p-3"
          onSubmit={(event) => {
            event.preventDefault();
            void add();
          }}
        >
          <label className={labelClass}>
            Name
            <input value={name} maxLength={60} onChange={(e) => setName(e.target.value)} className={inputClass} />
          </label>
          <div className="flex flex-col gap-2">
            <span className="text-sm font-medium">Where it stands</span>
            <SearchBox onPlace={(place) => {
              setSpot(place.center);
              engine?.flyTo({ center: place.center, zoom: 18 });
            }} />
            <div className="flex flex-wrap gap-x-3">
              <button type="button" onClick={useHere} className={textButton}>Use where I am</button>
              <button type="button" onClick={() => engine && setSpot(engine.getCenter())} className={textButton}>
                Use the middle of the map
              </button>
            </div>
            <p className="text-[13px] text-muted">
              {spot
                ? `At ${spot.lat.toFixed(5)}, ${spot.lng.toFixed(5)}. Customers need to be within about 150 m of it to redeem.`
                : "Search for your shop, or stand at the counter and use where you are."}
            </p>
          </div>
          {error && <p role="alert" className="text-sm text-rejected">{error}</p>}
          <div className="flex gap-2">
            <button type="submit" disabled={busy || !spot || !name.trim()} className={`${primaryButton} flex-1`}>
              {busy ? "Saving…" : "Make the card"}
            </button>
            <button type="button" onClick={() => { setAdding(false); setSpot(null); }} className={textButton}>
              Cancel
            </button>
          </div>
        </form>
      )}
      {!adding && error && <p role="alert" className="text-sm text-rejected">{error}</p>}
    </section>
  );
}
