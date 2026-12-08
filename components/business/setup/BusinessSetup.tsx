"use client";

// Business setup: the first time a business signs in on /business. A welcome, five steps
// (the business, its welcome deal, the first-timer ladder, its counter card, going live) and
// the end. The answers are saved at every step, so it can be finished later or elsewhere.
// While it's open, the business's pin stands on the map at its door: drag it, or tap the map
// on the first step, to move it. The steps also have a small map of their own (SpotMap), so
// they work on a phone too: the door on the first, the extra welcome pins on the second.

import Link from "next/link";
import { useCallback, useEffect, useRef, useState } from "react";
import { browserTimeZone } from "@/components/add/draft";
import { counterCardSvg, printCard } from "@/components/business/CounterCardArt";
import { useMap } from "@/components/map/MapProvider";
import { primaryButton, secondaryButton } from "@/components/ui";
import { claimFoundingSpot, myBilling } from "@/lib/billing";
import { libraryObject } from "@/lib/library/objects";
import type { Place } from "@/lib/map/places";
import { allowed, planNames, requestPlan, type MyPlan } from "@/lib/plans";
import {
  businessType,
  dealTitle,
  draftFrom,
  extraSpots,
  finishSetup,
  ladderSteps,
  lastValueCents,
  saveSetupDraft,
  spotsProblem,
  stepNames,
  type MyBusiness,
  type SetupDraft,
  type SetupResult,
  type SetupStep,
} from "@/lib/setup";
import {
  BusinessStep,
  CounterStep,
  DealStep,
  DoneScreen,
  LadderStep,
  LiveSummary,
  WelcomeScreen,
  type CrowdedPin,
} from "./SetupSteps";

const AUSTIN = { lat: 30.2672, lng: -97.7431 };
const note = "rounded-lg bg-wash px-3 py-2.5 text-sm";

export function BusinessSetup({
  business,
  plan,
  onPlanChange,
  onFinished,
}: {
  business: MyBusiness;
  plan: MyPlan | null;
  onPlanChange: () => void;
  onFinished: () => void;
}) {
  const { engine, setDraft: setPin } = useMap();
  const [draft, setDraft] = useState<SetupDraft>(() => draftFrom(business.draft, business.name));
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<SetupResult | null>(null);
  const [founding, setFounding] = useState<{ open: boolean; left: number; until: string } | null>(null);
  const [asked, setAsked] = useState(false);
  const [crowded, setCrowded] = useState<CrowdedPin | null>(null);
  // The step's heading (or the end screen), focused after each move so screen readers follow.
  const heading = useRef<HTMLElement | null>(null);
  const focusHere = useCallback((el: HTMLElement | null) => {
    heading.current = el;
  }, []);
  const top = useRef<HTMLDivElement>(null);
  /** After a move: back to the top of the setup, and the new step's heading focused. */
  const settle = useCallback(() => {
    window.requestAnimationFrame(() => {
      (top.current ?? heading.current)?.scrollIntoView({ block: "start" });
      heading.current?.focus({ preventScroll: true });
    });
  }, []);
  const update = useCallback((change: Partial<SetupDraft>) => setDraft((d) => ({ ...d, ...change })), []);

  const canPublish = allowed(plan).offers;
  const requestOpen = asked || (plan?.request?.status === "open" && plan.request.plan !== "plus");
  const name = draft.name.trim();

  // The business's pin at its door, while the steps are open.
  useEffect(() => {
    if (draft.lat === null || draft.lng === null || draft.step < 1 || draft.step > 5) return setPin(null);
    const object = libraryObject(businessType(draft.type).look);
    setPin({
      id: "business-setup",
      type: "offer",
      title: name || "Your business",
      placement: { lat: draft.lat, lng: draft.lng, height: 0, size: 4, turn: 0 },
      thumbnail: object?.thumbnail,
      modelUrl: object?.model,
    });
  }, [draft.lat, draft.lng, draft.step, draft.type, name, setPin]);
  useEffect(() => () => setPin(null), [setPin]);

  // Dragging the pin moves the door; on the first step, so does tapping the map.
  useEffect(() => {
    if (!engine) return;
    return engine.onDraftMove((at) => setDraft((d) => ({ ...d, lat: at.lat, lng: at.lng })));
  }, [engine]);
  useEffect(() => {
    if (!engine || draft.step !== 1) return;
    return engine.onMapTap((at) => setDraft((d) => ({ ...d, lat: at.lat, lng: at.lng })));
  }, [engine, draft.step]);

  // Founding spots, for a business that isn't on the Business plan yet.
  useEffect(() => {
    if (draft.step !== 5 || canPublish) return;
    let live = true;
    void myBilling().then((b) => {
      if (!live || !b) return;
      const now = Date.now();
      const open = !b.founding && new Date(b.foundingOpens).getTime() <= now && now < new Date(b.foundingUntil).getTime();
      setFounding({ open: open && b.foundingSpotsLeft > 0, left: b.foundingSpotsLeft, until: b.foundingUntil });
    });
    return () => {
      live = false;
    };
  }, [draft.step, canPublish]);

  function problemWith(step: SetupStep): string | null {
    if (step === 1) {
      if (!name) return "Give your business's name.";
      if (!draft.type) return "Choose what kind of business it is.";
      if (draft.lat === null) return "Find your address, or tap the map where your door is.";
      if (!business.adultConfirmed && !draft.adult) return "Confirm you're 18 or older and allowed to post for this business.";
    }
    if (step === 2 && !dealTitle(draft).trim()) return "Say what your welcome deal gives.";
    if (step === 2) return spotsProblem(draft);
    if (step === 3 && draft.ladderOn && ladderSteps(draft).some((s) => !s.trim()))
      return "Give every visit a reward, or turn the ladder off.";
    if (step === 3 && draft.ladderOn && draft.lastDecay && lastValueCents(draft) === null)
      return "Say what the last level is worth in dollars, or turn off losing value.";
    return null;
  }

  function goTo(step: SetupStep) {
    setProblem(null);
    const next = { ...draft, step };
    setDraft(next);
    void saveSetupDraft(next);
    if (step === 1 && engine && draft.lat !== null && draft.lng !== null) {
      engine.flyTo({ center: { lat: draft.lat, lng: draft.lng }, zoom: Math.max(engine.getZoom(), 16.5) });
    }
    settle();
  }

  function next() {
    const found = problemWith(draft.step);
    if (found) return setProblem(found);
    goTo((draft.step + 1) as SetupStep);
  }

  function pickPlace(place: Place) {
    update({ address: place.detail ? `${place.name}, ${place.detail}` : place.name, lat: place.center.lat, lng: place.center.lng });
    engine?.flyTo({ center: place.center, zoom: 17.2 });
  }

  async function goLive() {
    // A setup begun before the pin map can come here with extra pins not placed yet.
    const unplaced = spotsProblem(draft);
    if (unplaced) {
      goTo(2);
      return setProblem(unplaced);
    }
    setBusy(true);
    setProblem(null);
    const out = await finishSetup(draft, browserTimeZone());
    setBusy(false);
    if ("error" in out) {
      // An extra pin on a crowded spot: back to the pin map, with that pin ready to move.
      const at = out.crowdedPin ? extraSpots(draft)[out.crowdedPin - 1] : null;
      if (out.crowdedPin && at) {
        setCrowded({ pin: out.crowdedPin, at });
        return goTo(2);
      }
      return setProblem(out.error);
    }
    setResult(out);
    setDraft((d) => ({ ...d, step: 6 }));
    settle();
  }

  async function takeFoundingSpot() {
    setBusy(true);
    setProblem(null);
    const claimed = await claimFoundingSpot();
    if ("error" in claimed) {
      setBusy(false);
      return setProblem(claimed.error);
    }
    onPlanChange();
    await goLive();
  }

  async function askForPlan() {
    setBusy(true);
    setProblem(null);
    const where = draft.address.trim() ? `, ${draft.address.trim()}` : "";
    const failed = await requestPlan("business", `Business setup: ${name} (${businessType(draft.type).name})${where}`);
    setBusy(false);
    if (failed) return setProblem(failed);
    setAsked(true);
    void saveSetupDraft(draft);
    onPlanChange();
  }

  function printCounterCard() {
    if (!result?.counter) return;
    const svg = counterCardSvg({ code: result.counter.id, business: name, counter: result.counter.name, firstVisit: dealTitle(draft) });
    printCard(svg, `${name} counter card`);
  }

  if (draft.step === 6 && result) {
    return (
      <div ref={focusHere} tabIndex={-1} className="outline-none">
        <DoneScreen result={result} deal={dealTitle(draft)} onPrint={result.counter ? printCounterCard : null} onHome={onFinished} />
      </div>
    );
  }

  if (draft.step === 0) {
    return <WelcomeScreen name={business.name ?? ""} onStart={() => goTo(1)} />;
  }

  const step = draft.step;
  return (
    <div ref={top} className="flex scroll-mt-4 flex-col gap-5">
      <div className="flex flex-col gap-2">
        <h1 className="text-[22px] font-bold leading-tight">{name ? `Set up ${name}` : "Set up your business"}</h1>
        <div className="flex gap-1.5" aria-hidden="true">
          {[1, 2, 3, 4, 5].map((n) => (
            <span key={n} className={`h-1 flex-1 rounded-full ${n <= step ? "bg-accent" : "bg-line"}`} />
          ))}
        </div>
        <p className="text-[13px] text-muted">
          Step {step} of 5: {stepNames[step]}
        </p>
      </div>

      <section className="flex flex-col gap-4" aria-labelledby="setup-step">
        <h2 id="setup-step" ref={focusHere} tabIndex={-1} className="text-lg font-semibold outline-none">
          {stepNames[step]}
        </h2>
        {step === 1 && (
          <BusinessStep
            draft={draft}
            update={update}
            adultConfirmed={business.adultConfirmed}
            near={engine?.getCenter() ?? (draft.lat !== null && draft.lng !== null ? { lat: draft.lat, lng: draft.lng } : AUSTIN)}
            onPickPlace={pickPlace}
          />
        )}
        {step === 2 && <DealStep draft={draft} update={update} name={name} crowded={crowded} />}
        {step === 3 && <LadderStep draft={draft} update={update} />}
        {step === 4 && <CounterStep name={name} />}
        {step === 5 && (
          <div className="flex flex-col gap-4">
            <LiveSummary draft={draft} />
            {canPublish ? (
              <p className={note}>
                You&apos;re on the {planNames[plan?.plan ?? "business"]} plan, so your deal can go on the map now. Nothing is
                charged today. Billing and founding spots are on{" "}
                <Link href="/plan" className="font-medium text-accent hover:underline">Your plan</Link>.
              </p>
            ) : founding?.open ? (
              <p className={note}>
                Take one of the {founding.left} founding spots left: everything is free until{" "}
                {new Date(new Date(founding.until).getTime() - 864e5).toLocaleDateString("en-US", { month: "long", day: "numeric" })}.
                Nothing is charged today.
              </p>
            ) : requestOpen ? (
              <p className={note}>
                Your request for the Business plan is in, and your setup is saved. Once the plan is on, come back here and
                put your deal on the map.
              </p>
            ) : (
              <p className={note}>
                Putting deals on the map comes with the Business plan: $20 a month, or $2 per return visit, and founding
                businesses pay nothing until April. Card payments open soon. Until then, ask for the plan here; nothing is
                charged.
              </p>
            )}
          </div>
        )}
      </section>

      {problem && (
        <p role="alert" className="text-sm text-rejected">
          {problem}
        </p>
      )}

      <div className="flex flex-wrap justify-between gap-2">
        <button type="button" className={secondaryButton} onClick={() => goTo((step - 1) as SetupStep)} disabled={busy}>
          Back
        </button>
        {step < 5 && (
          <button type="button" className={primaryButton} onClick={next}>
            Continue
          </button>
        )}
        {step === 5 && canPublish && (
          <button type="button" className={primaryButton} onClick={() => void goLive()} disabled={busy}>
            {busy ? "Putting it on the map…" : "Put my deal on the map"}
          </button>
        )}
        {step === 5 && !canPublish && founding?.open && (
          <button type="button" className={primaryButton} onClick={() => void takeFoundingSpot()} disabled={busy}>
            {busy ? "Going live…" : "Take a founding spot and go live"}
          </button>
        )}
        {step === 5 && !canPublish && !founding?.open && !requestOpen && (
          <button type="button" className={primaryButton} onClick={() => void askForPlan()} disabled={busy}>
            Ask for the Business plan
          </button>
        )}
      </div>
    </div>
  );
}
