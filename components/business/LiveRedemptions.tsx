"use client";

// What staff see: coupons redeemed at the counter, newest first, checked every few seconds.
// A scan shows a three-digit check number; the customer's phone shows the same number, so
// staff can see at a glance that the phone in front of them is the one that just redeemed.

import Link from "next/link";
import { useEffect, useState } from "react";
import { recentRedemptions, type Redemption } from "@/lib/redeem";
import { timeAgo } from "@/lib/review";

export function LiveRedemptions({ onNew }: { onNew?: () => void }) {
  // The list and when it was fetched, so "today" is measured from then.
  const [list, setList] = useState<{ rows: Redemption[]; at: number } | null>(null);

  useEffect(() => {
    let live = true;
    let newest: string | null = null;
    async function load() {
      const rows = await recentRedemptions();
      if (!live) return;
      setList({ rows, at: Date.now() });
      if (newest && rows[0] && rows[0].at !== newest) onNew?.();
      newest = rows[0]?.at ?? newest;
    }
    void load();
    const timer = setInterval(() => document.visibilityState === "visible" && void load(), 8000);
    return () => {
      live = false;
      clearInterval(timer);
    };
  }, [onNew]);

  const today = list?.rows.filter((r) => list.at - new Date(r.at).getTime() < 24 * 3600 * 1000) ?? [];

  return (
    <section className="flex flex-col gap-2" aria-labelledby="live-heading">
      <div className="flex items-baseline justify-between gap-2">
        <h2 id="live-heading" className="text-base font-semibold">At the counter today</h2>
        <Link href="/redeem" className="text-sm font-medium text-accent hover:underline">Type a code</Link>
      </div>
      {list === null && <p className="text-sm text-muted">Loading…</p>}
      {list && today.length === 0 && <p className="text-sm text-muted">Nothing redeemed in the last 24 hours.</p>}
      {today.length > 0 && (
        <ul className="flex flex-col divide-y divide-line" aria-live="polite">
          {today.slice(0, 12).map((r, i) => (
            <li key={`${r.at}-${i}`} className="flex items-center gap-3 py-2 text-sm">
              {r.check ? (
                <span className="rounded-md bg-accent-wash px-2 py-1 font-mono text-base font-bold tabular-nums" title="Check number">
                  {r.check}
                </span>
              ) : (
                <span className="rounded-md bg-wash px-2 py-1 text-[12px] text-muted">Code</span>
              )}
              <span className="flex min-w-0 flex-1 flex-col">
                <span className="truncate font-medium">{r.savings ?? r.title}</span>
                <span className="text-[13px] text-muted">
                  @{r.player} · {r.visit ? `visit ${r.visit}` : "a visit"}
                  {r.passOn ? " · brought by a friend" : ""} · {timeAgo(r.at)}
                </span>
              </span>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
