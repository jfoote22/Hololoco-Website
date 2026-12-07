"use client";

// Your business: the weekly count, coupons redeemed at the counter today, counter cards,
// the first-timer ladder, and the weekly email. Needs a plan with offers.

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { SignIn } from "@/components/auth/SignIn";
import { useSession } from "@/components/auth/session";
import { useMyPlan } from "@/components/plan/useMyPlan";
import { choiceCard } from "@/components/ui";
import { myLadder, setWeeklyEmail, weeklyEmailOn, type Ladder } from "@/lib/business";
import { allowed } from "@/lib/plans";
import { getProfile } from "@/lib/drops/mine";
import { CounterCards } from "./CounterCards";
import { LadderForm } from "./LadderForm";
import { LiveRedemptions } from "./LiveRedemptions";
import { WeekCount } from "./WeekCount";

export function BusinessStudio() {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const plan = useMyPlan();
  const [name, setName] = useState("Your business");
  const [ladder, setLadder] = useState<Ladder | null>(null);
  const [email, setEmail] = useState<boolean | null>(null);
  const [refresh, setRefresh] = useState(0);
  const bump = useCallback(() => setRefresh((r) => r + 1), []);

  useEffect(() => {
    if (!userId) return;
    void getProfile(userId).then((p) => p?.displayName && setName(p.displayName));
    void myLadder().then(setLadder);
    void weeklyEmailOn(userId).then(setEmail);
  }, [userId]);

  const firstVisit = ladder?.active ? (ladder.steps.find((s) => s.step === 1)?.savings ?? null) : null;

  return (
    <>
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Your business</h1>
        <p className="text-sm text-muted">
          Turn first-timers into regulars: a counter card to redeem at, four coupons that bring people back, and a
          count of who came back each week.
        </p>
      </div>

      {session.status === "loading" && <p className="text-sm text-muted">Loading…</p>}
      {session.status === "signed-out" && <SignIn next="/business" lead="Sign in to see your business." />}
      {userId && plan === undefined && <p className="text-sm text-muted">Loading…</p>}
      {userId && plan && !allowed(plan).offers && (
        <div className="flex flex-col gap-1 rounded-lg bg-wash px-3 py-2.5 text-sm">
          <b className="font-semibold">This needs the Business plan</b>
          <span>
            Counter cards, the first-timer ladder and the weekly count come with offers.{" "}
            <Link href="/plan" className="font-medium text-accent hover:underline">See Your plan</Link>.
          </span>
        </div>
      )}

      {userId && plan && allowed(plan).offers && (
        <>
          <WeekCount refresh={refresh} />
          <div className="border-t border-line" />
          <LiveRedemptions onNew={bump} />
          <div className="border-t border-line" />
          <CounterCards business={name} firstVisit={firstVisit} />
          <div className="border-t border-line" />
          <section className="flex flex-col gap-3" aria-labelledby="ladder-heading">
            <div className="flex flex-col gap-1">
              <h2 id="ladder-heading" className="text-base font-semibold">First-timer ladder</h2>
              <p className="text-sm text-muted">
                Four coupons, one for each of someone&apos;s first four visits. Each one turns into the next when it&apos;s
                redeemed. A first visit also gives a pass-on coupon for a friend who&apos;s never been, and you see who
                brought whom.
              </p>
            </div>
            <LadderForm onSaved={setLadder} />
          </section>
          <div className="border-t border-line" />
          <section className="flex flex-col gap-2" aria-labelledby="email-heading">
            <h2 id="email-heading" className="text-base font-semibold">Weekly email</h2>
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={email ?? true}
                disabled={email === null}
                onChange={async (e) => {
                  const on = e.target.checked;
                  setEmail(on);
                  if (await setWeeklyEmail(on)) setEmail(!on);
                }}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Email me the count every Monday</b>
                <span className="text-muted">New customers, return visits and friends brought, even when it&apos;s all zeros.</span>
              </span>
            </label>
          </section>
          <p className="text-[13px] text-muted">
            Billing and founding spots are on <Link href="/plan" className="font-medium text-accent hover:underline">Your plan</Link>.
          </p>
        </>
      )}
    </>
  );
}
