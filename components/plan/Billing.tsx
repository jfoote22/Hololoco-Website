"use client";

// Paying for the Business plan: $20 a month (a month with no return visits is free, for
// the first three months), or $0 a month plus $2 each time a customer comes back. The first
// 20 businesses from February 1 get a founding spot: free through March 31.

import { useEffect, useState } from "react";
import { primaryButton, secondaryButton } from "@/components/ui";
import {
  claimFoundingSpot, dollars, goToStripe, myBilling, switchPlan, type Billing as BillingState, type BillingChoice,
} from "@/lib/billing";

const day = (iso: string) => new Date(iso).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric" });

export function Billing({ onChange }: { onChange?: () => void }) {
  const [billing, setBilling] = useState<BillingState | null | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    void myBilling().then((b) => live && setBilling(b));
    return () => {
      live = false;
    };
  }, []);

  if (billing === undefined) return null;
  if (billing === null) return null;

  const subscribed = billing.status === "active" || billing.status === "trialing" || billing.status === "past_due";
  const foundingOpen = new Date(billing.foundingOpens) <= new Date() && new Date() < new Date(billing.foundingUntil);

  async function claim() {
    setBusy(true);
    setError(null);
    const result = await claimFoundingSpot();
    setBusy(false);
    if ("error" in result) return setError(result.error);
    setBilling(result);
    onChange?.();
  }

  async function stripe(action: "checkout" | "portal", choice?: BillingChoice) {
    setBusy(true);
    setError(await goToStripe(action, choice));
    setBusy(false);
  }

  async function change(choice: BillingChoice) {
    setBusy(true);
    setError(null);
    const problem = await switchPlan(choice);
    if (problem) setError(problem);
    else setBilling((await myBilling()) ?? billing);
    setBusy(false);
  }

  const plans: { id: BillingChoice; name: string; price: string; lines: string[] }[] = [
    {
      id: "per_return",
      name: "Pay per return",
      price: `$0 a month + ${dollars(billing.returnCents)} per return visit`,
      lines: [
        "New customers are free. You pay only when someone comes back.",
        billing.billReferredFirst
          ? `A friend's first visit through a pass-on coupon is ${dollars(billing.returnCents)} too.`
          : "Friends brought by a pass-on coupon are free on their first visit.",
      ],
    },
    {
      id: "monthly",
      name: "Monthly",
      price: `${dollars(billing.monthlyCents)} a month`,
      lines: [
        "As many return visits as you get.",
        `A month when nobody comes back is free, for your first ${billing.guaranteeMonths} paid months.`,
      ],
    },
  ];

  return (
    <section className="flex flex-col gap-3 rounded-lg border border-line p-3" aria-labelledby="billing-heading">
      <h2 id="billing-heading" className="text-base font-semibold">For businesses: billing</h2>

      {billing.founding ? (
        <p className="rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
          <b className="font-semibold">You have a founding spot.</b> Everything is free until {day(billing.freeUntil ?? billing.foundingUntil)}.
        </p>
      ) : (
        <div className="flex flex-col gap-2 rounded-lg bg-wash px-3 py-2.5 text-sm">
          <b className="font-semibold">Founding spots: free through {day(new Date(new Date(billing.foundingUntil).getTime() - 864e5).toISOString())}</b>
          <span>
            {foundingOpen
              ? `${billing.foundingSpotsLeft} of 20 left for businesses starting now.`
              : new Date() < new Date(billing.foundingOpens)
                ? `20 spots open on ${day(billing.foundingOpens)}.`
                : "The founding offer has ended."}
          </span>
          {foundingOpen && billing.foundingSpotsLeft > 0 && (
            <button type="button" disabled={busy} onClick={() => void claim()} className={`${primaryButton} self-start`}>
              Take a founding spot
            </button>
          )}
        </div>
      )}

      <ul className="flex flex-col gap-2">
        {plans.map((p) => {
          const mine = billing.choice === p.id && subscribed;
          return (
            <li key={p.id} className={`flex flex-col gap-1 rounded-lg border p-3 text-sm ${mine ? "border-accent" : "border-line"}`}>
              <div className="flex flex-wrap items-baseline justify-between gap-x-3">
                <b className="text-base font-semibold">
                  {p.name}
                  {mine && <span className="ml-2 text-[13px] font-medium text-accent">Your billing</span>}
                </b>
                <span className="text-[13px] text-muted">{p.price}</span>
              </div>
              <ul className="flex list-disc flex-col gap-0.5 pl-5 text-[13px] text-muted">
                {p.lines.map((l) => <li key={l}>{l}</li>)}
              </ul>
              {billing.open && !subscribed && (
                <button type="button" disabled={busy} onClick={() => void stripe("checkout", p.id)} className={`${secondaryButton} mt-1 self-start`}>
                  {billing.founding ? `Choose ${p.name} for after the founding period` : `Start ${p.name}`}
                </button>
              )}
              {billing.open && subscribed && !mine && (
                <button type="button" disabled={busy} onClick={() => void change(p.id)} className={`${secondaryButton} mt-1 self-start`}>
                  Switch to {p.name}
                </button>
              )}
            </li>
          );
        })}
      </ul>

      <p className="text-[13px] text-muted">
        This billing period: {billing.returns} return {billing.returns === 1 ? "visit" : "visits"}
        {billing.referredFirstVisits > 0 && `, ${billing.referredFirstVisits} friends brought`}
        {billing.estimateCents !== null && ` · ${dollars(billing.estimateCents)} so far`}.
      </p>
      {billing.open && (
        <p className="text-[13px] text-muted">
          Prices are before sales tax, which is added where it applies. Switching plans takes effect now; the difference shows on your next bill.
        </p>
      )}

      {billing.open && subscribed && (
        <button type="button" disabled={busy} onClick={() => void stripe("portal")} className={`${secondaryButton} self-start`}>
          Manage billing
        </button>
      )}
      {!billing.open && (
        <p className="text-[13px] text-muted">Card payments open before April. Until then there&apos;s nothing to pay.</p>
      )}
      {error && <p role="alert" className="text-sm text-rejected">{error}</p>}
    </section>
  );
}
