"use client";

// What a friend's share link opens in a browser: the deal, highlighted on the map, who sent
// it, and the app (which opens on the same pin). Opening it here counts once per page load.

import { useEffect, useState } from "react";
import { FocusDrop } from "@/components/map/FocusDrop";
import { primaryButton, secondaryButton, textButton } from "@/components/ui";
import type { PublicDrop } from "@/lib/drops/types";
import type { SharedDeal } from "@/lib/share";
import { browserClient } from "@/lib/supabase/browser";

const PLAY = process.env.NEXT_PUBLIC_PLAY_STORE_URL ?? "";
const APP_STORE = process.env.NEXT_PUBLIC_APP_STORE_URL ?? "";

export function ShareLanding({ code }: { code: string }) {
  const [deal, setDeal] = useState<SharedDeal | null | undefined>(undefined);

  useEffect(() => {
    let live = true;
    async function open() {
      const result = await browserClient()?.rpc("lyte_open_share", { code });
      if (live) setDeal(!result || result.error || !result.data ? null : (result.data as SharedDeal));
    }
    void open();
    return () => {
      live = false;
    };
  }, [code]);

  if (deal === undefined) return <p className="text-sm text-muted">Loading…</p>;

  if (!deal || !deal.drop)
    return (
      <div className="flex flex-col gap-2">
        <h1 className="text-[22px] font-bold">This deal isn&apos;t here anymore</h1>
        <p className="text-sm text-muted">The link is wrong, or the business has taken the deal off the map.</p>
      </div>
    );

  const drop = deal.drop;
  const savings = drop.offer?.savings ?? drop.title;
  return (
    <div className="flex flex-col gap-4">
      <FocusDrop drop={drop as unknown as PublicDrop} />
      <div className="flex flex-col gap-1">
        <p className="text-sm font-semibold text-accent">{deal.from} sent you a deal</p>
        <h1 className="text-[24px] font-bold leading-tight">{savings}</h1>
        <p className="text-base">at {drop.owner.name}</p>
        {drop.offer?.savings && drop.title !== drop.offer.savings && <p className="text-sm text-muted">{drop.title}</p>}
        {drop.offer?.terms && <p className="text-[13px] text-muted">Terms: {drop.offer.terms}</p>}
      </div>

      <div className="flex flex-col gap-2">
        <h2 className="text-base font-semibold">Use it in the Hololoco app</h2>
        <p className="text-sm text-muted">
          Save the deal in the app, then redeem it at {drop.owner.name}&apos;s counter. No need to be there to save it.
        </p>
        {PLAY || APP_STORE ? (
          <>
            <a href={`hololoco://s/${deal.code}`} className={primaryButton}>
              Open it in the app
            </a>
            {PLAY && <a href={PLAY} className={secondaryButton}>Get it on Google Play</a>}
            {APP_STORE && <a href={APP_STORE} className={secondaryButton}>Download on the App Store</a>}
          </>
        ) : (
          // Not in the stores yet: most people here have no app for a button to open.
          <>
            <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">The Hololoco app is coming soon to Google Play and the App Store.</p>
            <a href={`hololoco://s/${deal.code}`} className={`${textButton} self-start`}>
              Already have the app? Open this deal
            </a>
          </>
        )}
      </div>
    </div>
  );
}
