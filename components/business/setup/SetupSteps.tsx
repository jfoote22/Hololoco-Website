"use client";

// The screens of the business setup. BusinessSetup holds the answers and moves between them.

import Link from "next/link";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { choiceCard, inputClass, labelClass, primaryButton, secondaryButton } from "@/components/ui";
import type { LngLat } from "@/lib/map/engine";
import { metresBetween, WALK_M, walkMinutes } from "@/lib/map/walk";
import type { Place } from "@/lib/map/places";
import {
  businessType,
  businessTypes,
  crowdedSpots,
  dealTitle,
  extraSpots,
  ladderSteps,
  levelIdeas,
  MAX_LEVELS,
  PASS_MAX,
  priceLevels,
  shownIdeas,
  SPREAD_MAX,
  withLevels,
  type SetupDraft,
  type SetupResult,
} from "@/lib/setup";
import { AddressSearch } from "./AddressSearch";
import { SpotMap } from "./SpotMap";

type Update = (change: Partial<SetupDraft>) => void;

const chip = (on: boolean) =>
  `min-h-11 rounded-lg border px-3 py-2 text-left text-sm font-semibold ${
    on ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"
  }`;

const note = "rounded-lg bg-wash px-3 py-2.5 text-sm";

function Svg({ children, size = 20 }: { children: ReactNode; size?: number }) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
      className="shrink-0"
    >
      {children}
    </svg>
  );
}

export const PinIcon = () => (
  <Svg>
    <path d="M12 21s-6-5.3-6-10a6 6 0 0 1 12 0c0 4.7-6 10-6 10Z" />
    <path d="M14 11a2 2 0 1 1-4 0 2 2 0 1 1 4 0" />
  </Svg>
);
const GiftIcon = () => (
  <Svg>
    <path d="M4 10h16v10H4Z" />
    <path d="M3 7h18v3H3Z" />
    <path d="M12 7v13" />
  </Svg>
);
const TicketIcon = () => (
  <Svg>
    <path d="M4 7h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4V7Z" />
  </Svg>
);
/** Two arrows chasing each other round a circle: show another idea. */
export const RefreshIcon = ({ size = 18 }: { size?: number }) => (
  <Svg size={size}>
    <path d="M4.5 12a7.5 7.5 0 0 1 13.4-4.6" />
    <path d="M18.4 3.9v4h-4" />
    <path d="M19.5 12a7.5 7.5 0 0 1-13.4 4.6" />
    <path d="M5.6 20.1v-4h4" />
  </Svg>
);

/** A number with − and + buttons. */
function Stepper({
  label,
  value,
  min,
  max,
  unit,
  onChange,
}: {
  label: string;
  value: number;
  min: number;
  max: number;
  unit: string;
  onChange: (n: number) => void;
}) {
  const button = "flex size-11 items-center justify-center rounded-lg border border-line bg-surface text-xl font-semibold hover:border-accent disabled:opacity-45";
  return (
    <div className="flex flex-wrap items-center gap-3 pl-7">
      <span className="text-sm font-semibold">{label}</span>
      <div className="flex items-center gap-2">
        <button type="button" className={button} aria-label={`One fewer (${label.toLowerCase()})`} disabled={value <= min} onClick={() => onChange(value - 1)}>
          −
        </button>
        <span aria-live="polite" className="min-w-8 text-center text-xl font-semibold tabular-nums">
          {value}
        </span>
        <button type="button" className={button} aria-label={`One more (${label.toLowerCase()})`} disabled={value >= max} onClick={() => onChange(value + 1)}>
          +
        </button>
      </div>
      <span className="text-[13px] text-muted">{unit}</span>
    </div>
  );
}

export function WelcomeScreen({ name, onStart }: { name: string; onStart: () => void }) {
  const row = (icon: ReactNode, title: string, text: string) => (
    <li className="flex items-start gap-3">
      <span className="flex size-11 shrink-0 items-center justify-center rounded-xl bg-accent-wash text-accent">{icon}</span>
      <span className="flex flex-col gap-0.5">
        <b className="font-semibold">{title}</b>
        <span className="text-sm text-muted">{text}</span>
      </span>
    </li>
  );
  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-1">
        <h1 className="text-[24px] font-bold leading-tight">{name ? `Welcome, ${name}` : "Welcome to Hololoco"}</h1>
        <p className="text-base">Hololoco brings new customers in, and brings them back.</p>
      </div>
      <ul className="flex flex-col gap-4 rounded-xl border border-line p-4">
        {row(<PinIcon />, "They come in", "Your welcome deal sits on the map. People exploring nearby find it, collect it and walk in.")}
        {row(<GiftIcon />, "They come back", "Every visit unlocks the next reward, until they're one of your regulars.")}
        {row(<TicketIcon />, "They redeem at your counter", "Customers scan your counter card in the app. You see each one as it happens.")}
      </ul>
      <p className={note}>
        You pay only when someone comes back: $2 a visit, or $20 a month. Founding businesses pay nothing until April.
      </p>
      <div className="flex flex-col items-start gap-1">
        <button type="button" className={primaryButton} onClick={onStart}>
          Set up my business
        </button>
        <span className="text-[13px] text-muted">About 3 minutes. You can change everything later.</span>
      </div>
    </div>
  );
}

export function BusinessStep({
  draft,
  update,
  adultConfirmed,
  near,
  onPickPlace,
}: {
  draft: SetupDraft;
  update: Update;
  adultConfirmed: boolean;
  near: LngLat;
  onPickPlace: (place: Place) => void;
}) {
  return (
    <div className="flex flex-col gap-5">
      <label className={labelClass}>
        Business name
        <input
          className={inputClass}
          value={draft.name}
          maxLength={40}
          autoComplete="organization"
          onChange={(e) => update({ name: e.target.value })}
        />
      </label>
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-medium">What kind of business is it?</legend>
        <div className="flex flex-wrap gap-2">
          {businessTypes.map((t) => (
            <button
              key={t.id}
              type="button"
              aria-pressed={draft.type === t.id}
              className={chip(draft.type === t.id)}
              onClick={() =>
                draft.type !== t.id &&
                update({ type: t.id, offset: 0, pick: 0, dealTitle: null, rung: [0, 0, 0], ladderEdits: [null, null, null] })
              }
            >
              {t.name}
            </button>
          ))}
        </div>
      </fieldset>
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-medium">What does a typical visit cost?</legend>
        <div className="flex flex-wrap gap-2">
          {priceLevels.map((p) => (
            <button
              key={p.id}
              type="button"
              aria-pressed={draft.priceLevel === p.id}
              className={chip(draft.priceLevel === p.id)}
              onClick={() => update({ priceLevel: draft.priceLevel === p.id ? null : p.id })}
            >
              {p.name}
            </button>
          ))}
        </div>
      </fieldset>
      <AddressSearch
        value={draft.address}
        near={near}
        placed={draft.lat !== null}
        onType={(address) => update({ address })}
        onPick={onPickPlace}
      />
      {draft.lat !== null && draft.lng !== null && (
        <div className="flex flex-col gap-2">
          <span className="text-sm font-medium">Is the pin on your door?</span>
          <SpotMap
            door={{ lat: draft.lat, lng: draft.lng }}
            ring={false}
            label="Map of your door. Drag the pin, or tap the map, to move it."
            className="h-64"
            onTap={(at) => update({ lat: at.lat, lng: at.lng })}
            onDoorMove={(at) => update({ lat: at.lat, lng: at.lng })}
          />
          <span className="text-[13px] text-muted">Drag it, or tap the map, to put it right where people walk in.</span>
        </div>
      )}
      <label className={labelClass}>
        What makes you special? (optional)
        <input
          className={inputClass}
          value={draft.about}
          maxLength={200}
          onChange={(e) => update({ about: e.target.value })}
        />
        <span className="text-[13px] font-normal text-muted">One sentence, for the people who find you.</span>
      </label>
      {!adultConfirmed && (
        <label className={choiceCard}>
          <input
            type="checkbox"
            checked={draft.adult}
            onChange={(e) => update({ adult: e.target.checked })}
            className="mt-1 size-4 accent-accent"
          />
          <span className="text-sm">
            <b className="block">I&apos;m 18 or older and allowed to post for this business</b>
          </span>
        </label>
      )}
    </div>
  );
}

/** An extra pin that couldn't go live: its spot already has 20 pins within 100 m. */
export type CrowdedPin = { pin: number; at: LngLat };

export function DealStep({
  draft,
  update,
  name,
  crowded,
}: {
  draft: SetupDraft;
  update: Update;
  name: string;
  crowded: CrowdedPin | null;
}) {
  const type = businessType(draft.type);
  const ideas = shownIdeas(draft);
  const title = dealTitle(draft);
  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-1 rounded-lg bg-accent-wash px-3 py-2.5">
        <b className="font-semibold">Make it count</b>
        <span className="text-sm">
          This deal is what brings someone through your door for the first time, so it has to feel worth the trip.
          Something free, or a saving people notice, works best. A small discount like 10% off rarely gets anyone to
          walk over.
        </span>
      </div>
      <p className="text-sm text-muted">
        Pick one of these ideas for {type.plural} and make it yours. Your welcome deal always keeps its full value: it
        never shrinks over time.
      </p>
      <fieldset className="flex flex-col gap-2">
        <legend className="sr-only">Welcome deal ideas</legend>
        {ideas.map((idea, i) => (
          <label key={`${draft.offset}-${i}`} className={choiceCard}>
            <input
              type="radio"
              name="welcome-idea"
              checked={draft.dealTitle === null && draft.pick === i}
              onChange={() => update({ pick: i, dealTitle: null })}
              className="mt-1 size-4 accent-accent"
            />
            <span className="text-base font-semibold">{idea}</span>
          </label>
        ))}
      </fieldset>
      <button
        type="button"
        className={`${secondaryButton} self-start`}
        onClick={() => update({ offset: (draft.offset + 3) % type.ideas.length, pick: 0, dealTitle: null })}
      >
        <RefreshIcon />
        Show me different ideas
      </button>
      <div className="flex flex-wrap items-start gap-5">
        <div className="flex min-w-0 flex-[1_1_280px] flex-col gap-4">
          <label className={labelClass}>
            What they get
            <input
              className={inputClass}
              value={title}
              maxLength={70}
              onChange={(e) => update({ dealTitle: e.target.value })}
            />
          </label>
          <label className={labelClass}>
            Fine print
            <input
              className={inputClass}
              value={draft.terms}
              maxLength={300}
              onChange={(e) => update({ terms: e.target.value })}
            />
            <span className="text-[13px] font-normal text-muted">What someone needs to know before they walk in.</span>
          </label>
        </div>
        <div className="flex min-w-0 flex-[1_1_240px] flex-col gap-2">
          <span className="text-[13px] font-semibold text-muted">How it looks in the app</span>
          <div className="flex items-center gap-3 rounded-2xl border border-line bg-surface p-4 shadow-sm">
            <span className="flex size-11 shrink-0 items-center justify-center rounded-full border-2 border-line text-muted">
              <TicketIcon />
            </span>
            <span className="flex min-w-0 flex-col gap-0.5">
              <b className="font-semibold break-words">{title || "Your welcome deal"}</b>
              <span className="text-[13px] text-muted">{(name || "Your business") + " · 2 min walk"}</span>
              {draft.terms && <span className="text-[13px] text-muted">{draft.terms}</span>}
            </span>
          </div>
        </div>
      </div>
      <label className={choiceCard}>
        <input
          type="checkbox"
          checked={draft.spread}
          onChange={(e) => update({ spread: e.target.checked })}
          className="mt-1 size-4 accent-accent"
        />
        <span className="text-sm">
          <b className="block">Place more within a 10-minute walk</b>
          <span className="text-muted">
            More people pass them, and each one hands out the same deal. You place each one on the map, somewhere people
            walk past: a corner, a park, a busy sidewalk.
          </span>
        </span>
      </label>
      {draft.spread && (
        <>
          <Stepper
            label="How many more?"
            value={draft.spreadCount}
            min={1}
            max={SPREAD_MAX}
            unit={
              draft.spreadCount === 1 ? "more pin, so 2 on the map in all" : `more pins, so ${draft.spreadCount + 1} on the map in all`
            }
            onChange={(spreadCount) => update({ spreadCount })}
          />
          {draft.lat !== null && draft.lng !== null && (
            <PinPlacer door={{ lat: draft.lat, lng: draft.lng }} draft={draft} update={update} crowded={crowded} />
          )}
        </>
      )}
    </div>
  );
}

const spotKey = (at: LngLat) => `${at.lat},${at.lng}`;

/** The extra welcome pins on a map around the door: tap to place the next one, drag to move. */
function PinPlacer({
  door,
  draft,
  update,
  crowded,
}: {
  door: LngLat;
  draft: SetupDraft;
  update: Update;
  crowded: CrowdedPin | null;
}) {
  const spots = extraSpots(draft);
  const [chosen, setChosen] = useState<number | null>(null);

  // Which spots are busy (20 public pins within 100 m already), asked as pins are placed.
  // Answers are kept by spot, so pins that didn't move keep theirs while a new one is asked.
  const key = JSON.stringify(spots);
  const [busyAt, setBusyAt] = useState<Record<string, boolean>>({});
  useEffect(() => {
    let live = true;
    const placed = JSON.parse(key) as (LngLat | null)[];
    const timer = window.setTimeout(() => {
      void crowdedSpots(placed).then((busy) => {
        if (!live || busy.length !== placed.length) return;
        setBusyAt((known) => {
          const next = { ...known };
          placed.forEach((at, i) => at && (next[spotKey(at)] = busy[i]));
          return next;
        });
      });
    }, 250);
    return () => {
      live = false;
      window.clearTimeout(timer);
    };
  }, [key]);
  // A pin going live found its spot crowded, and it hasn't moved since.
  const stuck = crowded && spots[crowded.pin - 1]?.lat === crowded.at.lat && spots[crowded.pin - 1]?.lng === crowded.at.lng;
  const busy = spots.map((at, i) => (stuck && i === crowded.pin - 1) || (at !== null && busyAt[spotKey(at)] === true));
  const firstBusy = busy.indexOf(true);

  // The pin the next tap places: the one chosen, else the first not placed yet, else a busy one.
  const firstOpen = spots.findIndex((at) => at === null);
  const active =
    chosen !== null && chosen < spots.length ? chosen : firstOpen >= 0 ? firstOpen : firstBusy >= 0 ? firstBusy : null;
  // Back from going live with a busy pin: show the map, with that pin ready to move.
  const panel = useRef<HTMLDivElement>(null);
  const bounced = stuck ? crowded.pin : null;
  useEffect(() => {
    if (bounced === null) return;
    const frame = window.requestAnimationFrame(() => panel.current?.scrollIntoView({ block: "start" }));
    return () => window.cancelAnimationFrame(frame);
  }, [bounced]);

  function place(index: number, at: LngLat) {
    const next = [...spots];
    next[index] = at;
    update({ spots: next });
  }

  const where = (at: LngLat | null) => {
    if (!at) return "Not placed yet";
    const metres = metresBetween(door, at);
    if (metres < 15) return "At your door";
    const minutes = walkMinutes(metres);
    // "an 8-minute walk", "an 11-minute walk", "an 18-minute walk".
    const an = minutes === 11 || minutes === 18 || String(minutes).startsWith("8") ? "an" : "a";
    return metres > WALK_M
      ? `Too far: about ${an} ${minutes}-minute walk. Keep it within 10.`
      : `About ${an} ${minutes}-minute walk from your door`;
  };

  return (
    <div ref={panel} className="flex scroll-mt-4 flex-col gap-3 rounded-xl border border-line p-3">
      <div className="flex flex-col gap-0.5">
        <b className="text-sm font-semibold">Place your pins</b>
        {firstBusy >= 0 && (
          <span role="alert" className="text-sm font-medium text-rejected">
            Pin {firstBusy + 1}&apos;s spot already has 20 or more pins within 100 m, so it can&apos;t go there. Tap the map
            to move it a little further away.
          </span>
        )}
        <span aria-live="polite" className="text-[13px] text-muted">
          {active !== null
            ? `Tap the map where pin ${active + 1} should go. Drag any pin to move it.`
            : "All placed. Drag a pin to move it, or choose one below and tap the map."}
        </span>
      </div>
      <SpotMap
        door={door}
        spots={spots}
        active={active}
        flagged={busy}
        ring
        label="Map of a 10-minute walk around your door. Tap to place a pin, drag a pin to move it."
        className="h-[360px]"
        onTap={(at) => {
          if (active === null) return;
          place(active, at);
          setChosen(null);
        }}
        onSpotMove={(index, at) => place(index, at)}
        onSpotPick={(index) => setChosen(index)}
      />
      <ol className="flex flex-col gap-1.5">
        {spots.map((at, i) => {
          const far = (at !== null && metresBetween(door, at) > WALK_M) || busy[i];
          return (
            <li key={i}>
              <button
                type="button"
                aria-pressed={active === i}
                onClick={() => setChosen(i)}
                className={`flex min-h-11 w-full items-center gap-3 rounded-lg border px-3 py-2 text-left text-sm ${
                  active === i ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"
                }`}
              >
                <span
                  className={`flex size-7 shrink-0 items-center justify-center rounded-full text-[13px] font-bold ${
                    far ? "bg-rejected text-on-rejected" : at ? "bg-accent text-on-accent" : "border-2 border-dashed border-line text-muted"
                  }`}
                >
                  {i + 1}
                </span>
                <span className={far ? "text-rejected" : at ? "" : "text-muted"}>
                  {busy[i] && at && metresBetween(door, at) <= WALK_M ? "Busy spot: 20 or more pins within 100 m" : where(at)}
                </span>
              </button>
            </li>
          );
        })}
      </ol>
      {active !== null && (
        <button
          type="button"
          className={`${secondaryButton} self-start`}
          onClick={() => {
            place(active, door);
            setChosen(null);
          }}
        >
          Put pin {active + 1} at my door
        </button>
      )}
    </div>
  );
}

export function LadderStep({ draft, update }: { draft: SetupDraft; update: Update }) {
  const steps = ladderSteps(draft);
  const last = steps.length - 1;
  return (
    <div className="flex flex-col gap-5">
      <p className="text-sm text-muted">
        Each visit unlocks the next reward, straight into their bag. After visit {draft.levels + 1} they&apos;re one of your
        regulars. This is the part that keeps people coming back.
      </p>
      <label className={choiceCard}>
        <input
          type="checkbox"
          checked={draft.ladderOn}
          onChange={(e) => update({ ladderOn: e.target.checked })}
          className="mt-1 size-4 accent-accent"
        />
        <span className="text-sm">
          <b className="block">Turn on the first-timer ladder</b>
          <span className="text-muted">Recommended. You can change the rewards any time.</span>
        </span>
      </label>
      {draft.ladderOn && (
        <>
          <Stepper
            label="Levels after the welcome deal"
            value={draft.levels}
            min={1}
            max={MAX_LEVELS}
            unit={draft.levels === 1 ? "level, so 2 visits in all" : `levels, so ${draft.levels + 1} visits in all`}
            onChange={(levels) => update(withLevels(draft, levels))}
          />
          <ol className="flex flex-col gap-3">
            <li className="flex items-start gap-3">
              <span className="flex size-8 shrink-0 items-center justify-center rounded-full bg-accent font-bold text-on-accent">1</span>
              <span className="flex flex-col gap-0.5 pt-1">
                <span className="text-[13px] font-semibold text-muted">Visit 1 · found on the map</span>
                <b className="font-semibold">{dealTitle(draft)}</b>
                <span className="text-[13px] text-muted">Your welcome deal, from the last step.</span>
              </span>
            </li>
            {steps.map((value, i) => (
              <li key={i} className="flex items-end gap-3">
                <span className="mb-1.5 flex size-8 shrink-0 items-center justify-center rounded-full border-2 border-accent font-bold text-accent">
                  {i + 2}
                </span>
                <label className={`${labelClass} min-w-0 flex-1`}>
                  Visit {i + 2}
                  <input
                    className={inputClass}
                    value={value}
                    maxLength={70}
                    onChange={(e) => {
                      const ladderEdits = [...draft.ladderEdits];
                      ladderEdits[i] = e.target.value;
                      update({ ladderEdits });
                    }}
                  />
                </label>
                <button
                  type="button"
                  className="flex size-11 shrink-0 items-center justify-center rounded-lg border border-line bg-surface text-accent hover:border-accent hover:bg-accent-wash"
                  aria-label={`Show a different idea for visit ${i + 2}`}
                  title="Different idea"
                  onClick={() => {
                    const rung = [...draft.rung];
                    rung[i] = ((rung[i] ?? 0) + 1) % levelIdeas(draft, i).length;
                    const ladderEdits = [...draft.ladderEdits];
                    ladderEdits[i] = null;
                    update({ rung, ladderEdits });
                  }}
                >
                  <RefreshIcon size={20} />
                </button>
              </li>
            ))}
          </ol>
          <button
            type="button"
            className={`${secondaryButton} self-start`}
            onClick={() =>
              update({
                rung: draft.rung.map((n, i) => (n + 1) % levelIdeas(draft, i).length),
                ladderEdits: draft.ladderEdits.map(() => null),
              })
            }
          >
            <RefreshIcon />
            Show me different ideas
          </button>
          <fieldset className="flex flex-col gap-2 rounded-lg border border-line p-3">
            <legend className="px-1 text-sm font-semibold">The last level (visit {last + 2})</legend>
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={draft.repeatLast}
                onChange={(e) => update({ repeatLast: e.target.checked })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Repeats for regulars</b>
                <span className="text-muted">Each time a regular redeems it, they get it again.</span>
              </span>
            </label>
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={draft.lastDecay}
                onChange={(e) => update({ lastDecay: e.target.checked })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">Loses value over time</b>
                <span className="text-muted">Worth a little less the longer it waits, so regulars come back sooner.</span>
              </span>
            </label>
            {draft.lastDecay && (
              <div className="grid grid-cols-3 gap-2">
                <label className={labelClass}>
                  Worth ($)
                  <input
                    className={inputClass}
                    inputMode="decimal"
                    placeholder="10"
                    value={draft.lastValue}
                    onChange={(e) => update({ lastValue: e.target.value })}
                  />
                </label>
                <label className={labelClass}>
                  Loses (%)
                  <input
                    className={inputClass}
                    type="number"
                    min={1}
                    max={90}
                    value={draft.lastDecayPercent}
                    onChange={(e) => update({ lastDecayPercent: Math.min(90, Math.max(1, Number(e.target.value) || 1)) })}
                  />
                </label>
                <label className={labelClass}>
                  Every (days)
                  <input
                    className={inputClass}
                    type="number"
                    min={1}
                    max={365}
                    value={draft.lastDecayDays}
                    onChange={(e) => update({ lastDecayDays: Math.min(365, Math.max(1, Number(e.target.value) || 1)) })}
                  />
                </label>
              </div>
            )}
          </fieldset>
          <p className={note}>
            Ladder rewards keep their full value unless you choose otherwise for the last level. Each one can be used for
            30 days, at most one a day. After visit {last + 2} they&apos;re a regular, and your weekly count shows them.
          </p>
          <label className={choiceCard}>
            <input
              type="checkbox"
              checked={draft.passOn}
              onChange={(e) => update({ passOn: e.target.checked })}
              className="mt-1 size-4 accent-accent"
            />
            <span className="text-sm">
              <b className="block">Let new customers bring friends</b>
              <span className="text-muted">
                After their first visit, they get your welcome deal to pass on to friends who have never been here. Each
                friend can get only one.
              </span>
            </span>
          </label>
          {draft.passOn && (
            <Stepper
              label="How many friends?"
              value={draft.passCount}
              min={1}
              max={PASS_MAX}
              unit={draft.passCount === 1 ? "welcome deal to give away" : "welcome deals to give away, one per friend"}
              onChange={(passCount) => update({ passCount })}
            />
          )}
        </>
      )}
    </div>
  );
}

export function CounterStep({ name }: { name: string }) {
  return (
    <div className="flex flex-wrap items-start gap-6">
      <div className="flex h-[300px] w-[200px] shrink-0 flex-col items-center justify-between rounded-xl border border-line bg-surface p-4 text-center shadow-sm">
        <span className="flex flex-col gap-1">
          <b className="text-lg leading-tight font-bold">{name || "Your business"}</b>
          <span className="text-[13px] text-muted">Scan with the Hololoco app to redeem your deal</span>
        </span>
        <span className="flex size-[120px] items-center justify-center rounded-lg border-2 border-dashed border-line text-[13px] text-muted">
          Your QR code
        </span>
        <span className="flex items-center gap-1.5 font-bold text-accent">
          <PinIcon />
          hololoco
        </span>
      </div>
      <div className="flex min-w-0 flex-[1_1_240px] flex-col gap-3 text-sm">
        <p className="text-muted">Keep this by the register. It&apos;s how customers redeem, and how you know Hololoco sent them.</p>
        <ol className="flex list-decimal flex-col gap-1.5 pl-5">
          <li>They open their deal in the app and tap Redeem.</li>
          <li>They scan this card.</li>
          <li>Their phone shows Redeemed with a check number, and the visit appears on your business page.</li>
        </ol>
        <p className={note}>You&apos;ll print it as soon as you go live. It fits a 4 × 6 in card holder.</p>
      </div>
    </div>
  );
}

export function LiveSummary({ draft }: { draft: SetupDraft }) {
  const rows: [string, string][] = [
    ["Welcome deal", dealTitle(draft)],
    [
      "On the map",
      draft.spread
        ? `${draft.spreadCount + 1} pins: one at your door, and ${draft.spreadCount === 1 ? "one" : draft.spreadCount} more where you placed ${draft.spreadCount === 1 ? "it" : "them"} within a 10-minute walk`
        : "One pin, at your door",
    ],
    [
      "Ladder",
      draft.ladderOn
        ? `On: ${draft.levels === 1 ? "visit 2 unlocks a reward" : `visits 2 to ${draft.levels + 1} each unlock a reward`}` +
          (draft.repeatLast ? ", the last one repeats for regulars" : "") +
          (draft.lastDecay ? ", the last one loses value over time" : "") +
          (draft.passOn ? `, and new customers can bring ${draft.passCount === 1 ? "a friend" : `${draft.passCount} friends`}` : "")
        : "Off",
    ],
    ["Counter card", "Ready to print once you're live"],
  ];
  return (
    <dl className="grid grid-cols-[minmax(0,8rem)_minmax(0,1fr)] gap-x-4 gap-y-2 text-sm">
      {rows.map(([label, value]) => (
        <div key={label} className="contents">
          <dt className="text-muted">{label}</dt>
          <dd className="font-medium break-words">{value}</dd>
        </div>
      ))}
    </dl>
  );
}

export function DoneScreen({
  result,
  deal,
  onPrint,
  onHome,
}: {
  result: SetupResult;
  deal: string;
  onPrint: (() => void) | null;
  onHome: () => void;
}) {
  const live = result.drops.length > 0 && result.drops.every((d) => d.review === "approved");
  // Extra pins that went on the door too (placed there, or from a setup begun before the pin map).
  const door = result.drops[0];
  const atDoor = result.drops.slice(1).filter((d) => d.lat === door.lat && d.lng === door.lng).length;
  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-2">
        <span
          className={`self-start rounded-full px-2.5 py-1 text-[13px] font-semibold ${live ? "bg-accent-wash text-accent" : "bg-wash text-muted"}`}
        >
          {live ? "Live" : "Waiting for a quick check"}
        </span>
        <h1 className="text-[24px] font-bold leading-tight">
          {live ? "Your welcome deal is on the map" : "Your welcome deal is almost on the map"}
        </h1>
        <p className="text-sm text-muted">
          {live
            ? result.drops.length === 1
              ? "One pin, at your door. You can move or pause it from Your drops."
              : `${result.drops.length} pins: one at your door, and the others where you placed them. Move or pause any of them from Your drops.`
            : "A person looks at new deals from accounts under review. You'll see it go live on your business page."}
        </p>
      </div>
      {atDoor > 0 && (
        <div className="flex flex-col gap-2 rounded-lg bg-accent-wash px-3 py-2.5 text-sm">
          <b className="font-semibold">
            {atDoor === 1 ? "One extra pin is at your door too" : `${atDoor} extra pins are at your door too`}
          </b>
          <span>
            To spread them out, open each one in Your drops and drag it, or tap the map, to a nearby spot people walk
            past: a corner, a park, a busy sidewalk.
          </span>
          <Link href="/" className="self-start font-medium text-accent hover:underline">
            Go to Your drops
          </Link>
        </div>
      )}
      <section className="flex flex-col gap-2 rounded-xl border border-line p-4">
        <h2 className="text-base font-semibold">What happens next</h2>
        <ol className="flex list-decimal flex-col gap-1.5 pl-5 text-sm">
          <li>People nearby see &ldquo;{deal}&rdquo; on their map and walk over to collect it.</li>
          <li>Each redemption shows on your business page as it happens.</li>
          <li>Every Monday you get the week&apos;s count: new customers, and who came back.</li>
        </ol>
      </section>
      <div className="flex flex-wrap gap-2">
        {onPrint && (
          <button type="button" className={primaryButton} onClick={onPrint}>
            Print my counter card
          </button>
        )}
        <button type="button" className={onPrint ? secondaryButton : primaryButton} onClick={onHome}>
          Go to my business page
        </button>
        <Link href="/add" className={secondaryButton}>
          Add another deal
        </Link>
      </div>
    </div>
  );
}
