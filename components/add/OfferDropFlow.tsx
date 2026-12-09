"use client";

// Putting an offer on the map, for a business. The first time, a short walk-through of how
// Hololoco works (pins out in the city, people collect them and come in, quests, classes);
// after that, a few plain lines. Then: what it's for, which of its saved offers (or a new
// one, from ideas), when, where (at the door and anywhere in the city), quests, and a last
// look. The pins go on the map in one go and count as one offer for each person. The answers
// stay in this browser until it's published, so a reload picks up where it was.

import Image from "next/image";
import Link from "next/link";
import { useEffect, useRef, useState } from "react";
import { ClassBadge, OfferEditor } from "@/components/business/OfferEditor";
import { PinPlacer, type CrowdedPin } from "@/components/business/PinPlacer";
import { Stepper } from "@/components/business/Stepper";
import { useMap } from "@/components/map/MapProvider";
import { SheetHeight } from "@/components/map/SheetHeight";
import { choiceCard, inputClass, labelClass, primaryButton, secondaryButton, textButton } from "@/components/ui";
import { limits } from "@/lib/drops/limits";
import { timingText } from "@/lib/drops/format";
import type { DropInput, Timing } from "@/lib/drops/types";
import type { LngLat } from "@/lib/map/engine";
import { metresBetween } from "@/lib/map/walk";
import {
  businessCategory,
  dollars,
  goals,
  goalTiming,
  mySavedOffers,
  offerClasses,
  offerLook,
  putOfferOnMap,
  type Goal,
  type PlacedPin,
  type SavedOffer,
} from "@/lib/offers";
import { SPREAD_MAX, type MyBusiness } from "@/lib/setup";
import { browserTimeZone, newDraft, problems, type Draft } from "./draft";
import { WhenStep } from "./WhenStep";

type FlowStep = 1 | 2 | 3 | 4 | 5 | 6;
const STEPS = 6;
const STEP_NAMES = ["", "What it's for", "Which offer", "When", "Where", "Quests", "A last look"];
/** How far from the door an offer's pins may go: the business's own city. */
const CITY_M = 25000;
const TOUR_KEY = "hl-offer-tour-seen";

type Flow = {
  v: 2;
  step: FlowStep;
  goal: Goal | null;
  offerId: string | null;
  timing: Timing;
  timeZone: string;
  /** A pin at the door. */
  atDoor: boolean;
  /** How many pins out in the city, and where; null until placed. */
  cityPins: number;
  spots: (LngLat | null)[];
  /** How many people can collect in all, shared between the pins. */
  total: number;
  inQuests: boolean;
  /** Rare and epic offers only: shown only to explorers who scan for secrets. */
  secret?: boolean;
};

const KEY = "hl-offer-flow";

/** A new flow. Times are in the business's own time zone, wherever its owner is. */
function newFlow(offerId: string | null, timeZone: string | null): Flow {
  return {
    v: 2,
    step: 1,
    goal: null,
    offerId,
    timing: { kind: "always" },
    timeZone: timeZone ?? browserTimeZone(),
    atDoor: true,
    cityPins: 0,
    spots: [],
    total: 100,
    inQuests: true,
  };
}

function loadFlow(): Flow | null {
  try {
    const raw = window.localStorage.getItem(KEY);
    const flow = raw ? (JSON.parse(raw) as Flow) : null;
    return flow?.v === 2 ? flow : null;
  } catch {
    return null;
  }
}

function storeFlow(flow: Flow | null) {
  try {
    if (flow) window.localStorage.setItem(KEY, JSON.stringify(flow));
    else window.localStorage.removeItem(KEY);
  } catch {
    // Private windows can refuse storage; the flow still works until the page closes.
  }
}

function tourSeen(): boolean {
  try {
    return window.localStorage.getItem(TOUR_KEY) === "1";
  } catch {
    return false;
  }
}

const citySpots = (flow: Flow) => Array.from({ length: flow.cityPins }, (_, i) => flow.spots[i] ?? null);
const pinCount = (flow: Flow) => (flow.atDoor ? 1 : 0) + flow.cityPins;

function describeTiming(timing: Timing): string {
  return timingText(timing) ?? "All the time, until you pause it";
}

function describeWhere(flow: Flow): string {
  const city = flow.cityPins === 0 ? "" : flow.cityPins === 1 ? "1 pin out in the city" : `${flow.cityPins} pins out in the city`;
  if (flow.atDoor && city) return `One at your door and ${city}`;
  return flow.atDoor ? "One pin, at your door" : city.charAt(0).toUpperCase() + city.slice(1);
}

export function OfferDropFlow({ business, preset }: { business: MyBusiness; preset: string | null }) {
  const { engine, reload } = useMap();
  const door = { lat: business.lat ?? 0, lng: business.lng ?? 0 };
  const name = business.name ?? "Your business";
  const [flow, setFlow] = useState<Flow>(() => {
    const saved = loadFlow();
    if (preset && saved?.offerId !== preset) return newFlow(preset, business.timeZone);
    return saved ?? newFlow(preset, business.timeZone);
  });
  const [tour, setTour] = useState(() => !tourSeen());
  const [offers, setOffers] = useState<SavedOffer[] | null | undefined>(undefined);
  const [creating, setCreating] = useState(false);
  const [tried, setTried] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const [crowded, setCrowded] = useState<CrowdedPin | null>(null);
  const [placed, setPlaced] = useState<PlacedPin[] | null>(null);
  const top = useRef<HTMLDivElement>(null);
  const heading = useRef<HTMLHeadingElement>(null);
  const update = (change: Partial<Flow>) => setFlow((f) => ({ ...f, ...change }));

  useEffect(() => {
    let live = true;
    void mySavedOffers().then((list) => live && setOffers(list));
    return () => {
      live = false;
    };
  }, []);
  useEffect(() => {
    if (!placed) storeFlow(flow);
  }, [flow, placed]);
  // The page's own map looks at the door once.
  const flown = useRef(false);
  useEffect(() => {
    if (!engine || flown.current || business.lat === null || business.lng === null) return;
    flown.current = true;
    engine.flyTo({ center: { lat: business.lat, lng: business.lng }, zoom: Math.max(engine.getZoom(), 16.5) });
  }, [engine, business.lat, business.lng]);

  const offer = offers?.find((o) => o.id === flow.offerId) ?? null;
  const showEditor = creating || (offers !== undefined && (offers?.length ?? 0) === 0);
  // The add flow's draft, for the timing fields it already has.
  const asDraft: Draft = { ...newDraft(), type: "offer", timing: flow.timing, timeZone: flow.timeZone };
  const fromDraft = (change: Partial<Draft>) =>
    update({
      ...(change.timing ? { timing: change.timing } : {}),
      ...(change.timeZone ? { timeZone: change.timeZone } : {}),
    });

  function stepProblems(step: FlowStep): string[] {
    if (step === 1 && !flow.goal) return ["Choose what it's for."];
    if (step === 2 && !offer) return [showEditor ? "Save the offer first." : "Choose one of your offers, or create one."];
    if (step === 3) return problems(asDraft, 3);
    if (step === 4) {
      const found: string[] = [];
      const spots = citySpots(flow);
      const pins = pinCount(flow);
      if (pins === 0) found.push("Put it at your door, out in the city, or both.");
      const open = spots.findIndex((at) => at === null);
      if (open >= 0) found.push(`Place pin ${open + 1} on the map, or choose fewer pins.`);
      const far = spots.findIndex((at) => at !== null && metresBetween(door, at) > CITY_M);
      if (far >= 0) found.push(`Pin ${far + 1} is more than ${CITY_M / 1000} km from your door. Move it closer.`);
      if (!Number.isInteger(flow.total) || flow.total < 1 || flow.total > limits.offerMaxQuantity)
        found.push(`Give out between 1 and ${limits.offerMaxQuantity.toLocaleString("en-US")} in all.`);
      else if (pins > 0 && Math.floor(flow.total / pins) < (offer?.perPerson ?? 1))
        found.push(
          `With ${pins} pins, give out at least ${pins * (offer?.perPerson ?? 1)} in all, so each pin has as many as one person can claim.`,
        );
      return found;
    }
    return [];
  }

  function goTo(step: FlowStep) {
    setTried(false);
    setProblem(null);
    update({ step });
    window.requestAnimationFrame(() => {
      top.current?.scrollIntoView({ block: "start" });
      heading.current?.focus({ preventScroll: true });
    });
  }

  function next() {
    if (stepProblems(flow.step).length) return setTried(true);
    goTo((flow.step + 1) as FlowStep);
  }

  function finishTour() {
    try {
      window.localStorage.setItem(TOUR_KEY, "1");
    } catch {
      // Without storage it shows again next time; that's all.
    }
    setTour(false);
    window.requestAnimationFrame(() => top.current?.scrollIntoView({ block: "start" }));
  }

  async function publish() {
    if (!offer) return goTo(2);
    for (const step of [1, 2, 3, 4] as FlowStep[]) {
      if (stepProblems(step).length) {
        goTo(step);
        return setTried(true);
      }
    }
    setBusy(true);
    setProblem(null);
    const city = citySpots(flow) as LngLat[];
    const quests = flow.inQuests && offer.rarity !== "epic";
    const input: DropInput = {
      type: "offer",
      offer: {
        savings: offer.savings,
        terms: offer.terms,
        quantity: flow.total,
        perPerson: offer.perPerson,
        rarity: offer.rarity,
        inQuests: quests,
        secret: !!flow.secret && (offer.rarity === "rare" || offer.rarity === "epic"),
        kind: "deal",
        category: businessCategory(business.type),
        tradeable: offer.tradeable,
        valueCents: offer.valueCents,
        decayPercent: offer.decayPercent,
        decayDays: offer.decayDays,
      },
      title: offer.savings,
      description: "",
      objectId: offerLook(offer, business.type),
      assetId: null,
      placement: { lat: door.lat, lng: door.lng, height: 0, size: 4, turn: 0 },
      timeZone: flow.timeZone,
      timing: flow.timing,
      audience: "everyone",
    };
    const spots = flow.atDoor ? [door, ...city] : city;
    const out = await putOfferOnMap(input, spots, flow.total, offer.id);
    setBusy(false);
    if ("error" in out) {
      // A city pin on a busy spot: back to the map with it ready to move.
      const index = out.crowdedPin ? out.crowdedPin - 1 - (flow.atDoor ? 1 : 0) : -1;
      if (index >= 0 && city[index]) {
        setCrowded({ pin: index + 1, at: city[index] });
        return goTo(4);
      }
      return setProblem(out.error);
    }
    storeFlow(null);
    setPlaced(out);
    reload();
    window.requestAnimationFrame(() => top.current?.scrollIntoView({ block: "start" }));
  }

  function startAgain() {
    storeFlow(null);
    setPlaced(null);
    setCrowded(null);
    setCreating(false);
    setFlow(newFlow(null, business.timeZone));
    goTo(1);
  }

  if (tour) {
    return (
      <div ref={top} className="flex scroll-mt-4 flex-col gap-5">
        <SheetHeight size="full" />
        <HowItWorks full onDone={finishTour} />
      </div>
    );
  }

  if (placed) {
    const live = placed.every((p) => p.review === "approved");
    return (
      <div ref={top} className="flex scroll-mt-4 flex-col gap-5">
        <SheetHeight size="full" />
        <div className="flex flex-col gap-2">
          <span
            className={`self-start rounded-full px-2.5 py-1 text-[13px] font-semibold ${live ? "bg-accent-wash text-accent" : "bg-wash text-muted"}`}
          >
            {live ? "Live" : "Waiting for a quick check"}
          </span>
          <h1 className="text-[22px] font-bold leading-tight">
            {live ? "Your offer is on the map" : "Your offer is almost on the map"}
          </h1>
          <p className="text-sm text-muted">
            {describeWhere(flow)}. {describeTiming(flow.timing)}. Pause, move or delete any pin from Your drops.
          </p>
          {flow.inQuests && offer && offer.rarity !== "epic" && (
            <p className="text-sm text-muted">
              {offer.rarity === "rare"
                ? "Hololoco can now make it the prize at the end of quests nearby."
                : "Hololoco can now add it to quests nearby, as a stop along the way."}
            </p>
          )}
        </div>
        <div className="flex flex-wrap gap-2">
          <button type="button" className={primaryButton} onClick={startAgain}>
            Put another offer on the map
          </button>
          <Link href="/business" className={secondaryButton}>
            Go to my business page
          </Link>
          <Link href="/" className={secondaryButton}>
            Your drops
          </Link>
        </div>
      </div>
    );
  }

  const step = flow.step;
  const shown = tried ? stepProblems(step) : [];
  return (
    <div ref={top} className="flex scroll-mt-4 flex-col gap-5">
      <SheetHeight size="full" />
      <div className="flex flex-col gap-2">
        <h1 ref={heading} tabIndex={-1} className="text-[22px] font-bold leading-tight outline-none">
          Put an offer on the map
        </h1>
        <div className="flex gap-1.5" aria-hidden="true">
          {Array.from({ length: STEPS }, (_, i) => i + 1).map((n) => (
            <span key={n} className={`h-1 flex-1 rounded-full ${n <= step ? "bg-accent" : "bg-line"}`} />
          ))}
        </div>
        <div className="flex items-center justify-between gap-2">
          <p className="text-[13px] text-muted">
            Step {step} of {STEPS}: {STEP_NAMES[step]}
          </p>
          <button type="button" className={textButton} onClick={startAgain}>
            Start over
          </button>
        </div>
      </div>

      {step === 1 && (
        <>
          <HowItWorks full={false} onDone={() => setTour(true)} />
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-2 text-lg font-semibold">What&apos;s this offer for?</legend>
            {goals.map((g) => (
              <label key={g.id} className={choiceCard}>
                <input
                  type="radio"
                  name="goal"
                  checked={flow.goal === g.id}
                  onChange={() => update({ goal: g.id, timing: goalTiming(g.id) })}
                  className="mt-1 size-4 accent-accent"
                />
                <span className="text-sm">
                  <b className="block text-base">{g.name}</b>
                  <span className="text-muted">{g.line}</span>
                </span>
              </label>
            ))}
          </fieldset>
        </>
      )}

      {step === 2 && (
        <div className="flex flex-col gap-4">
          <h2 className="text-lg font-semibold">Which offer?</h2>
          {offers === undefined && <p className="text-sm text-muted">Loading your offers…</p>}
          {offers === null && <p className="text-sm text-muted">Your offers couldn&apos;t load. Reload the page to try again.</p>}
          {offers && offers.length > 0 && !creating && (
            <>
              <label className={labelClass}>
                Choose one of your offers
                <select
                  className={inputClass}
                  value={flow.offerId ?? ""}
                  onChange={(e) => (e.target.value === "new" ? setCreating(true) : update({ offerId: e.target.value }))}
                >
                  <option value="" disabled>
                    Choose an offer…
                  </option>
                  {offers.map((o) => (
                    <option key={o.id} value={o.id}>
                      {o.savings} ({offerClasses[o.rarity].name})
                    </option>
                  ))}
                  <option value="new">+ Create a new offer</option>
                </select>
              </label>
              {offer && <OfferCard offer={offer} business={business} />}
              <button type="button" className={`${textButton} self-start`} onClick={() => setCreating(true)}>
                + Create a new offer
              </button>
            </>
          )}
          {offers && showEditor && (
            <>
              <p className="text-sm text-muted">
                {offers.length === 0
                  ? "You don't have a saved offer yet. Make one here: it's saved to Your offers, to use again any time."
                  : "It's saved to Your offers, to use again any time."}
              </p>
              <OfferEditor
                initial={null}
                type={business.type}
                businessName={name}
                goal={flow.goal}
                saveLabel="Save and use this offer"
                onSaved={(saved) => {
                  setOffers((list) => [saved, ...(list ?? [])]);
                  update({ offerId: saved.id });
                  setCreating(false);
                }}
                onCancel={offers.length > 0 ? () => setCreating(false) : null}
              />
            </>
          )}
        </div>
      )}

      {step === 3 && (
        <div className="flex flex-col gap-4">
          {offer && (offer.rarity === "rare" || offer.rarity === "epic") && flow.timing.kind !== "popup" && (
            <div className="flex flex-col gap-2 rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
              <span>
                <b>{offer.rarity === "rare" ? "Rare" : "Epic"} offers make the best pop-ups.</b> On the map for minutes at a
                time, they feel like a find, and people come looking.
              </span>
              <button
                type="button"
                className={`${secondaryButton} self-start`}
                onClick={() =>
                  update({
                    timing:
                      offer.rarity === "rare"
                        ? { kind: "popup", minutes: 30, count: 3, times: null, blocks: [{ days: [0, 1, 2, 3, 4, 5, 6], start: "11:00", end: "19:00" }] }
                        : { kind: "popup", minutes: 10, count: 1, times: null, blocks: [{ days: [0, 1, 2, 3, 4, 5, 6], start: "11:00", end: "19:00" }] },
                  })
                }
              >
                Make it a pop-up
              </button>
            </div>
          )}
          <WhenStep draft={asDraft} update={fromDraft} timingOnly />
        </div>
      )}

      {step === 4 && (
        <div className="flex flex-col gap-4">
          <h2 className="text-lg font-semibold">Where does it go?</h2>
          <p className="text-sm">
            People find offers while they explore. A pin at your door catches people passing by; pins out in the city
            reach people across town, and bring them to you.
          </p>
          <label className={choiceCard}>
            <input
              type="checkbox"
              checked={flow.atDoor}
              onChange={(e) => update({ atDoor: e.target.checked })}
              className="mt-1 size-4 accent-accent"
            />
            <span className="text-sm">
              <b className="block">One at your door</b>
              <span className="text-muted">Right where people redeem it.</span>
            </span>
          </label>
          <label className={choiceCard}>
            <input
              type="checkbox"
              checked={flow.cityPins > 0}
              onChange={(e) => update({ cityPins: e.target.checked ? Math.max(1, flow.cityPins) : 0 })}
              className="mt-1 size-4 accent-accent"
            />
            <span className="text-sm">
              <b className="block">Pins out in the city</b>
              <span className="text-muted">
                Anywhere within {CITY_M / 1000} km: a park, a busy corner, a place people gather. Each person can still
                claim it only as often as the offer allows, at any of its pins.
              </span>
            </span>
          </label>
          {flow.cityPins > 0 && (
            <>
              <Stepper
                label="How many?"
                value={flow.cityPins}
                min={1}
                max={SPREAD_MAX}
                unit={flow.cityPins === 1 ? "pin in the city" : "pins in the city"}
                onChange={(cityPins) => update({ cityPins })}
              />
              <PinPlacer
                door={door}
                spots={citySpots(flow)}
                onChange={(spots) => update({ spots })}
                crowded={crowded}
                limit={CITY_M}
                search
              />
            </>
          )}
          <label className={labelClass}>
            How many can people collect in all?
            <input
              type="number"
              inputMode="numeric"
              min={1}
              max={limits.offerMaxQuantity}
              value={flow.total || ""}
              onChange={(e) => update({ total: e.target.value === "" ? 0 : Math.floor(Number(e.target.value)) })}
              className={`${inputClass} max-w-40`}
            />
            <span className="text-[13px] font-normal text-muted">
              {pinCount(flow) > 1 ? "Shared between the pins. " : ""}When they&apos;re all collected, the offer leaves the map.
            </span>
          </label>
        </div>
      )}

      {step === 5 && offer && (
        <div className="flex flex-col gap-4">
          <h2 className="text-lg font-semibold">Quests</h2>
          <p className="text-sm">
            A quest links offers from businesses near each other into a route: people collect one stop after another,
            and the last stop holds the prize. Quests send people who are already out exploring from one business to
            the next.
          </p>
          <div className="flex items-start gap-3 rounded-lg bg-wash px-3 py-2.5 text-sm">
            <ClassBadge rarity={offer.rarity} />
            <span>
              {offerClasses[offer.rarity].found} {offerClasses[offer.rarity].quests}
            </span>
          </div>
          {offer.rarity === "epic" ? (
            <p className="text-sm text-muted">
              Epic offers aren&apos;t part of quests yet.
            </p>
          ) : (
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={flow.inQuests}
                onChange={(e) => update({ inQuests: e.target.checked })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Let Hololoco use it in quests</b>
                <span className="text-muted">
                  {offer.rarity === "rare"
                    ? "As a prize: people who finish a quest nearby end at your door. "
                    : "As a stop: people on a quest nearby come by to collect it on their way. "}
                  You can take it out at any time.
                </span>
              </span>
            </label>
          )}
          {(offer.rarity === "rare" || offer.rarity === "epic") && (
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={!!flow.secret}
                onChange={(e) => update({ secret: e.target.checked })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Keep it secret</b>
                <span className="text-muted">
                  It won&apos;t show on the map. Explorers find it with a Secret sight or Deep scan, or by standing right
                  at it{offer.rarity === "rare" ? ", and people on a quest see it once they reach it as the prize" : ""}.
                  It stays off the website&apos;s map and deal alerts.
                </span>
              </span>
            </label>
          )}
        </div>
      )}

      {step === 6 && offer && (
        <div className="flex flex-col gap-4">
          <h2 className="text-lg font-semibold">A last look</h2>
          <OfferCard offer={offer} business={business} />
          <dl className="grid grid-cols-[minmax(0,8rem)_minmax(0,1fr)] gap-x-4 gap-y-2 text-sm">
            {(
              [
                ["For", goals.find((g) => g.id === flow.goal)?.name ?? ""],
                ["Class", `${offerClasses[offer.rarity].name}: ${offerClasses[offer.rarity].found}`],
                ["When", describeTiming(flow.timing)],
                ["Where", describeWhere(flow)],
                [
                  "How many",
                  `${flow.total.toLocaleString("en-US")} in all, ${offer.perPerson === 1 ? "one per person" : `up to ${offer.perPerson} per person`}`,
                ],
                [
                  "Quests",
                  offer.rarity === "epic"
                    ? "Not yet, for epic offers"
                    : flow.inQuests
                      ? offer.rarity === "rare"
                        ? "Yes, as a prize"
                        : "Yes, as a stop"
                      : "No",
                ],
                ...(offer.rarity === "rare" || offer.rarity === "epic"
                  ? [["Secret", flow.secret ? "Yes: only explorers who scan for it, or stand at it" : "No, it shows on the map"]]
                  : []),
              ] as [string, string][]
            ).map(([label, value]) => (
              <div key={label} className="contents">
                <dt className="text-muted">{label}</dt>
                <dd className="font-medium break-words">{value}</dd>
              </div>
            ))}
          </dl>
        </div>
      )}

      {shown.length > 0 && (
        <ul role="alert" className="flex flex-col gap-1 rounded-lg bg-wash px-3 py-2 text-sm text-rejected">
          {shown.map((p) => (
            <li key={p}>{p}</li>
          ))}
        </ul>
      )}
      {problem && (
        <p role="alert" className="text-sm text-rejected">
          {problem}
        </p>
      )}

      <div className="flex flex-wrap justify-between gap-2">
        {step > 1 ? (
          <button type="button" className={secondaryButton} onClick={() => goTo((step - 1) as FlowStep)} disabled={busy}>
            Back
          </button>
        ) : (
          <Link href="/business" className={secondaryButton}>
            Back to my business
          </Link>
        )}
        {step < STEPS && !(step === 2 && showEditor) && (
          <button type="button" className={primaryButton} onClick={next}>
            Continue
          </button>
        )}
        {step === STEPS && (
          <button type="button" className={primaryButton} onClick={() => void publish()} disabled={busy}>
            {busy ? "Putting it on the map…" : "Put it on the map"}
          </button>
        )}
      </div>
    </div>
  );
}

/**
 * How Hololoco works, for a business. In full the first time (a walk-through), then as a few
 * plain lines with a link back to the walk-through.
 */
function HowItWorks({ full, onDone }: { full: boolean; onDone: () => void }) {
  if (!full) {
    return (
      <div className="flex flex-col gap-1 rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
        <b className="font-semibold">How it works</b>
        <span>Pins go on the map. People collect them and come to you. Better deals are rarer finds.</span>
        <button type="button" className={`${textButton} -ml-1 self-start`} onClick={onDone}>
          Show the walk-through
        </button>
      </div>
    );
  }
  const steps: [string, string][] = [
    ["Drop pins", "Your offer goes on the map: at your door and anywhere in town."],
    ["People collect them", "Players exploring nearby pick up your offer in the app."],
    ["They come to you", "They redeem it at your counter by scanning your card."],
    ["Quests connect you", "Hololoco links nearby offers into routes. The last stop holds the prize."],
  ];
  const classes: { rarity: "common" | "uncommon" | "rare" | "epic"; rule: string; examples: string; note: string }[] = [
    { rarity: "common", rule: "Under half off", examples: "$2 off a latte · 20% off a meal · $5 off $30", note: "Seen often." },
    { rarity: "uncommon", rule: "Half off or better", examples: "Buy one, get one · half-price drinks · second class free", note: "Seen less often." },
    { rarity: "rare", rule: "Something free", examples: "A free pastry · free entry · a free class", note: "Hard to find. Quest prizes." },
    { rarity: "epic", rule: "Again and again", examples: "Free coffee for a month · 10% off every visit · a weekly free class", note: "Very hard to find. Makes regulars." },
  ];
  return (
    <div className="flex flex-col gap-5">
      <h1 className="text-[22px] font-bold leading-tight">How Hololoco works</h1>
      <ol className="flex flex-col gap-3">
        {steps.map(([title, text], i) => (
          <li key={title} className="flex items-start gap-3">
            <span className="flex size-7 shrink-0 items-center justify-center rounded-full bg-accent text-[13px] font-bold text-on-accent">
              {i + 1}
            </span>
            <span className="text-sm">
              <b className="font-semibold">{title}.</b> {text}
            </span>
          </li>
        ))}
      </ol>
      <div className="flex flex-col gap-2">
        <h2 className="text-base font-semibold">The deal sets the class</h2>
        <ul className="flex flex-col gap-2.5">
          {classes.map((c) => (
            <li key={c.rarity} className="flex items-start gap-3 text-sm">
              <span className="w-20 shrink-0">
                <ClassBadge rarity={c.rarity} />
              </span>
              <span className="flex flex-col">
                <b className="font-semibold">
                  {c.rule}. <span className="font-normal text-muted">{c.note}</span>
                </b>
                <span className="text-muted">{c.examples}</span>
              </span>
            </li>
          ))}
          <li className="flex items-start gap-3 text-sm text-muted">
            <span className="w-20 shrink-0 text-[12px] font-semibold">Legendary</span>
            <span>Big prizes, like a trip. Coming later.</span>
          </li>
        </ul>
      </div>
      <button type="button" className={`${primaryButton} self-start`} onClick={onDone}>
        Make an offer
      </button>
    </div>
  );
}

/** A saved offer as people see it in the app, with its class and main facts. */
function OfferCard({ offer, business }: { offer: SavedOffer; business: MyBusiness }) {
  return (
    <div className="flex items-center gap-3 rounded-2xl border border-line bg-surface p-4 shadow-sm">
      <Image
        src={`/library/${offerLook(offer, business.type)}.png`}
        alt=""
        width={88}
        height={88}
        className="size-11 shrink-0 object-contain"
      />
      <span className="flex min-w-0 flex-1 flex-col gap-0.5">
        <span className="flex flex-wrap items-center gap-2">
          <b className="font-semibold break-words">{offer.savings}</b>
          <ClassBadge rarity={offer.rarity} />
        </span>
        <span className="text-[13px] text-muted">{(business.name ?? "Your business") + " · 2 min walk"}</span>
        {offer.terms && <span className="text-[13px] text-muted break-words">{offer.terms}</span>}
        {offer.dealKind === "repeat" && (
          <span className="text-[13px] text-muted">
            {offer.repeatUses ? `Comes back ${offer.repeatUses} times` : `Comes back for ${offer.repeatDays} days`}, once a day
          </span>
        )}
        {offer.valueCents !== null && (
          <span className="text-[13px] text-muted">
            Worth {dollars(offer.valueCents)}
            {offer.decayPercent > 0 ? `, less ${offer.decayPercent}% each ${offer.decayDays === 1 ? "day" : "week"}` : ""}
          </span>
        )}
      </span>
    </div>
  );
}
