"use client";

// The weekly count: what owners asked to see. New customers, who came back for visits 2, 3
// and 4, friends brought by pass-on coupons (and the chains of friends bringing friends),
// and how often the counter card was scanned. Weeks start on Monday.

import { useEffect, useState } from "react";
import { businessWeek, type Week } from "@/lib/business";

function weekLabel(week: Week, weeksAgo: number): string {
  if (weeksAgo === 0) return "This week";
  if (weeksAgo === 1) return "Last week";
  const from = new Date(week.from);
  return `Week of ${from.toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: week.timeZone })}`;
}

function Stat({ value, label, strong = false }: { value: number; label: string; strong?: boolean }) {
  return (
    <div className={`flex flex-col rounded-lg px-3 py-2 ${strong ? "bg-accent-wash" : "bg-wash"}`}>
      <span className="text-[22px] font-bold leading-tight tabular-nums">{value.toLocaleString("en-US")}</span>
      <span className="text-[13px] text-muted">{label}</span>
    </div>
  );
}

export function WeekCount({ refresh }: { refresh: number }) {
  const [weeksAgo, setWeeksAgo] = useState(0);
  const [week, setWeek] = useState<Week | null | undefined>(undefined);

  useEffect(() => {
    let live = true;
    void businessWeek(weeksAgo).then((w) => live && setWeek(w));
    return () => {
      live = false;
    };
  }, [weeksAgo, refresh]);

  const most = week ? Math.max(1, ...week.history.map((h) => h.newCustomers + h.returns)) : 1;

  return (
    <section className="flex flex-col gap-3" aria-labelledby="week-heading">
      <div className="flex items-center justify-between gap-2">
        <h2 id="week-heading" className="text-base font-semibold">
          {week ? weekLabel(week, weeksAgo) : "This week"}
        </h2>
        <div className="flex gap-1">
          <button
            type="button"
            aria-label="The week before"
            disabled={weeksAgo >= 52}
            onClick={() => setWeeksAgo((w) => w + 1)}
            className="min-h-9 rounded-lg border border-line px-3 text-sm hover:bg-wash disabled:opacity-50"
          >
            ‹
          </button>
          <button
            type="button"
            aria-label="The week after"
            disabled={weeksAgo === 0}
            onClick={() => setWeeksAgo((w) => Math.max(0, w - 1))}
            className="min-h-9 rounded-lg border border-line px-3 text-sm hover:bg-wash disabled:opacity-50"
          >
            ›
          </button>
        </div>
      </div>

      {week === undefined && <p className="text-sm text-muted">Loading…</p>}
      {week === null && <p className="text-sm text-muted">The weekly count isn&apos;t available right now.</p>}
      {week && (
        <>
          <div className="grid grid-cols-2 gap-2">
            <Stat value={week.newCustomers} label="New customers" strong />
            <Stat value={week.visit2 + week.visit3 + week.visit4 + week.moreVisits} label="Came back" strong />
            <Stat value={week.visit2} label="Second visits" />
            <Stat value={week.visit3} label="Third visits" />
            <Stat value={week.visit4} label="Fourth visits" />
            <Stat value={week.referred} label="Friends brought by a friend" />
            <Stat value={week.passOnsGiven} label="Pass-on coupons given" />
            <Stat value={week.scans} label="Counter card scans" />
          </div>
          <p className="text-[13px] text-muted">
            {week.customers.toLocaleString("en-US")} customers so far through Hololoco,{" "}
            {week.regulars.toLocaleString("en-US")} of them regulars (four visits or more).
            {week.redemptions > 0 && ` ${week.scanned} of this week's ${week.redemptions} redemptions were scanned at the counter.`}
          </p>

          <div className="flex flex-col gap-1">
            <h3 className="text-sm font-semibold">The eight weeks before</h3>
            <div className="flex h-20 items-end gap-1" role="img"
              aria-label={week.history.map((h) => `${h.newCustomers} new, ${h.returns} back`).join("; ")}>
              {week.history.map((h) => (
                <div key={h.from} className="flex flex-1 flex-col justify-end" title={`${h.newCustomers} new, ${h.returns} back`}>
                  <div className="rounded-t bg-accent" style={{ height: `${(h.returns / most) * 72}px` }} />
                  <div className="bg-accent-wash" style={{ height: `${(h.newCustomers / most) * 72}px` }} />
                </div>
              ))}
            </div>
            <p className="text-[12px] text-muted">Light: new customers. Dark: people who came back.</p>
          </div>

          {week.chains.length > 0 && (
            <div className="flex flex-col gap-1">
              <h3 className="text-sm font-semibold">Friends bringing friends</h3>
              <ul className="flex flex-col gap-1 text-sm">
                {week.chains.map((chain, i) => (
                  <li key={i} className="rounded-lg bg-wash px-3 py-1.5">
                    {chain.map((name) => `@${name}`).join(" → ")}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}
    </section>
  );
}
