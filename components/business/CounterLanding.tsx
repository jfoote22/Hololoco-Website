"use client";

// What a counter card opens in a phone's browser: the business, the first-visit deal, and
// the app. The store links carry the card's code, so an install from it is counted for the
// business (Google Play passes it to the app as the install referrer). The scan itself is
// counted here, once a day for each browser.

import { useEffect } from "react";
import { useMap } from "@/components/map/MapProvider";
import { primaryButton, secondaryButton } from "@/components/ui";
import { browserClient } from "@/lib/supabase/browser";

export type CounterPage = {
  code: string;
  counter: string;
  business: string;
  lat: number;
  lng: number;
  firstVisit: { title: string; savings: string } | null;
  offers: { id: string; title: string; savings: string | null; rarity: string }[];
};

const PLAY = process.env.NEXT_PUBLIC_PLAY_STORE_URL ?? "";
const APP_STORE = process.env.NEXT_PUBLIC_APP_STORE_URL ?? "";

/** A random id kept in this browser, so a scan counts once a day per person. */
function visitorId(): string {
  try {
    const saved = localStorage.getItem("hl.visitor");
    if (saved) return saved;
    const made = crypto.randomUUID();
    localStorage.setItem("hl.visitor", made);
    return made;
  } catch {
    return crypto.randomUUID();
  }
}

export function CounterLanding({ code, page }: { code: string; page: CounterPage | null }) {
  const { engine } = useMap();

  useEffect(() => {
    if (!page) return;
    engine?.flyTo({ center: { lat: page.lat, lng: page.lng }, zoom: 17 });
  }, [engine, page]);

  useEffect(() => {
    if (!page) return;
    const client = browserClient();
    // A Supabase call only goes out once something waits for it.
    void client?.rpc("count_counter_visit", { code: page.code, kind: "scan", visitor: visitorId() }).then(() => undefined);
  }, [page]);

  if (!page)
    return (
      <div className="flex flex-col gap-2">
        <h1 className="text-[22px] font-bold">This card isn&apos;t working</h1>
        <p className="text-sm text-muted">
          The code {code} isn&apos;t one Hololoco knows, or the business has replaced the card. Ask at the counter.
        </p>
      </div>
    );

  const referrer = encodeURIComponent(`counter=${page.code}`);
  const playLink = PLAY ? `${PLAY}${PLAY.includes("?") ? "&" : "?"}referrer=${referrer}` : null;

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-col gap-1">
        <p className="text-sm font-semibold text-accent">On Hololoco</p>
        <h1 className="text-[24px] font-bold leading-tight">{page.business}</h1>
        {page.firstVisit && (
          <p className="rounded-lg bg-accent-wash px-3 py-2.5 text-base">
            <b className="font-semibold">{page.firstVisit.savings}</b> on your first visit, and more each time you come back.
          </p>
        )}
      </div>

      <div className="flex flex-col gap-2">
        <h2 className="text-base font-semibold">Get the app to claim it</h2>
        <p className="text-sm text-muted">
          Find deals on the map around you, collect them, and redeem them here by scanning this card in the app.
        </p>
        {playLink && <a href={playLink} className={primaryButton}>Get it on Google Play</a>}
        {APP_STORE && <a href={APP_STORE} className={playLink ? secondaryButton : primaryButton}>Download on the App Store</a>}
        {!playLink && !APP_STORE && (
          <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">The Hololoco app is coming soon to Google Play and the App Store.</p>
        )}
        <a href={`hololoco://c/${page.code}`} className="text-sm font-medium text-accent hover:underline">
          Already have the app? Open it
        </a>
      </div>

      {page.offers.length > 0 && (
        <div className="flex flex-col gap-2">
          <h2 className="text-base font-semibold">On the map now</h2>
          <ul className="flex flex-col divide-y divide-line">
            {page.offers.map((o) => (
              <li key={o.id} className="flex flex-col py-2 text-sm">
                <span className="font-medium">{o.savings ?? o.title}</span>
                {o.savings && <span className="text-[13px] text-muted">{o.title}</span>}
              </li>
            ))}
          </ul>
        </div>
      )}
      <p className="text-[12px] text-muted">Counter card {page.counter} · hololoco.com/c/{page.code}</p>
    </div>
  );
}
