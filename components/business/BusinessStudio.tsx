"use client";

// Your business: its saved offers, the weekly count, coupons redeemed at the counter today,
// counter cards, the first-timer ladder, and the weekly email. Needs a plan with offers. A business that
// hasn't put a deal on the map yet starts with the business setup instead.

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { SignIn } from "@/components/auth/SignIn";
import { useSession } from "@/components/auth/session";
import { useMyPlan } from "@/components/plan/useMyPlan";
import { choiceCard, primaryButton, secondaryButton } from "@/components/ui";
import { myLadder, setWeeklyEmail, weeklyEmailOn, type Ladder } from "@/lib/business";
import { allowed } from "@/lib/plans";
import { getProfile } from "@/lib/drops/mine";
import { myBusiness, type MyBusiness } from "@/lib/setup";
import { CounterCards } from "./CounterCards";
import { LadderForm } from "./LadderForm";
import { LiveRedemptions } from "./LiveRedemptions";
import { BlastForm, LyteNumbers, ThanksForm } from "./LyteTools";
import { LYTE } from "@/lib/lyte";
import { SavedOffers } from "./SavedOffers";
import { WeekCount } from "./WeekCount";
import { BusinessSetup } from "./setup/BusinessSetup";

export function BusinessStudio() {
  const session = useSession();
  const userId = session.status === "signed-in" ? session.user.id : null;
  const [planVersion, setPlanVersion] = useState(0);
  const plan = useMyPlan(planVersion);
  const [name, setName] = useState("Your business");
  const [ladder, setLadder] = useState<Ladder | null>(null);
  const [email, setEmail] = useState<boolean | null>(null);
  const [business, setBusiness] = useState<MyBusiness | null | undefined>(undefined);
  const [setupWanted, setSetupWanted] = useState(false);
  const [loaded, setLoaded] = useState(0);
  const [refresh, setRefresh] = useState(0);
  const bump = useCallback(() => setRefresh((r) => r + 1), []);

  useEffect(() => {
    if (!userId) return;
    void getProfile(userId).then((p) => p?.displayName && setName(p.displayName));
    void myLadder().then(setLadder);
    void weeklyEmailOn(userId).then(setEmail);
    void myBusiness().then(setBusiness);
  }, [userId, loaded]);

  const firstVisit = ladder?.active ? (ladder.steps.find((s) => s.step === 1)?.savings ?? null) : null;
  // A business with no deal on the map yet starts with the setup; one with deals can choose it.
  // Until it's known whether this is the setup or the business page, say only that it's loading.
  if (userId && (business === undefined || plan === undefined)) {
    return <p className="text-sm text-muted">Loading…</p>;
  }

  if (userId && business && !business.setupDone && (business.offers === 0 || setupWanted) && plan !== undefined) {
    return (
      <BusinessSetup
        business={business}
        plan={plan}
        onPlanChange={() => setPlanVersion((v) => v + 1)}
        onFinished={() => {
          setSetupWanted(false);
          setLoaded((n) => n + 1);
        }}
      />
    );
  }

  return (
    <>
      <div className="flex flex-col gap-1">
        <h1 className="text-[22px] font-bold">Your business</h1>
        <p className="text-sm text-muted">
          Turn first-timers into regulars: your deals on the map, a counter card to redeem at, a ladder of rewards that
          brings people back, and a count of who came back each week.
        </p>
      </div>

      {userId && plan && allowed(plan).offers && (
        <div className="flex flex-wrap gap-2">
          <Link href="/add" className={primaryButton}>
            <span aria-hidden="true">+</span> Put an offer on the map
          </Link>
          <Link href="/" className={secondaryButton}>
            Your drops
          </Link>
        </div>
      )}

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
          {business && !business.setupDone && (
            <div className="flex flex-col gap-2 rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
              <b className="font-semibold">Set up your welcome deal and first-timer ladder</b>
              <span>
                A few short steps: the deal that brings people in, the rewards that bring them back, and your counter card.
              </span>
              <button type="button" className={`${secondaryButton} self-start`} onClick={() => setSetupWanted(true)}>
                Start the setup
              </button>
            </div>
          )}
          {business?.setupDone && (
            <>
              <SavedOffers type={business.type} businessName={name} />
              <div className="border-t border-line" />
            </>
          )}
          <WeekCount refresh={refresh} />
          <div className="border-t border-line" />
          {LYTE && (
            <>
              <LyteNumbers refresh={refresh} />
              <div className="border-t border-line" />
            </>
          )}
          <LiveRedemptions onNew={bump} />
          <div className="border-t border-line" />
          <CounterCards business={name} firstVisit={firstVisit} />
          <div className="border-t border-line" />
          <section className="flex flex-col gap-3" aria-labelledby="ladder-heading">
            <div className="flex flex-col gap-1">
              <h2 id="ladder-heading" className="text-base font-semibold">First-timer ladder</h2>
              <p className="text-sm text-muted">
                Your welcome deal, then a reward for each visit after it: each one turns into the next when it&apos;s
                redeemed. A first visit also gives pass-on coupons for friends who&apos;ve never been, and you see who
                brought whom.
              </p>
            </div>
            <LadderForm onSaved={setLadder} />
          </section>
          {LYTE && (
            <>
              <div className="border-t border-line" />
              <ThanksForm key={ladder ? "ladder" : "none"} />
              <div className="border-t border-line" />
              <BlastForm onSent={bump} />
            </>
          )}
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
