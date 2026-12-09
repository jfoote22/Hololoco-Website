"use client";

// When: Always is the default, so most people just publish. Weekly hours show
// all seven days in every block, and each block must end after it starts.
// Offers also say how rare they are and whether they can be part of quests.

import { useMemo, useState } from "react";
import { choiceCard, inputClass, labelClass, textButton } from "@/components/ui";
import type { Rarity, Timing, Weekday, WeeklyBlock } from "@/lib/drops/types";
import { defaultTiming, type Draft } from "./draft";

const RARITIES: { rarity: Rarity; name: string; line: string }[] = [
  {
    rarity: "common",
    name: "Common",
    line: "An everyday deal, like a dollar off a coffee. People come across it often.",
  },
  {
    rarity: "uncommon",
    name: "Uncommon",
    line: "A better deal, like a free drink with a meal. It shows up less often and looks more special.",
  },
  {
    rarity: "rare",
    name: "Rare",
    line: "Something worth hunting for, like a free meal or merchandise. Hard to find, and saved for the end of a quest.",
  },
  {
    rarity: "epic",
    name: "Epic",
    line: "A big prize, like a gift card or a night out. Very hard to find.",
  },
  {
    rarity: "legendary",
    name: "Legendary",
    line: "The best you give away. Almost never seen.",
  },
];

/** Epic and legendary prizes wait until the rules for big giveaways are settled. */
const CLOSED: Rarity[] = ["epic", "legendary"];

const DAYS: { day: Weekday; short: string; name: string }[] = [
  { day: 1, short: "M", name: "Monday" },
  { day: 2, short: "T", name: "Tuesday" },
  { day: 3, short: "W", name: "Wednesday" },
  { day: 4, short: "T", name: "Thursday" },
  { day: 5, short: "F", name: "Friday" },
  { day: 6, short: "S", name: "Saturday" },
  { day: 0, short: "S", name: "Sunday" },
];

const MAX_BLOCKS = 7;

type Props = { draft: Draft; update: (change: Partial<Draft>) => void };

/**
 * `timingOnly`: just when it's on the map (the business offer flow asks who sees it and how
 * rare it is elsewhere, or not at all).
 */
export function WhenStep({ draft, update, timingOnly = false }: Props & { timingOnly?: boolean }) {
  const timing = draft.timing;
  const setTiming = (next: Timing) => update({ timing: next });

  return (
    <div className="flex flex-col gap-5">
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-semibold">When is it on the map?</legend>
        {(
          [
            ["always", "Always", "Until you pause or delete it."],
            ["once", "One time", "From a start to an end, like an event."],
            ["weekly", "Every week", "On certain days and hours."],
            ["popup", "Pop-up", "A few minutes at a time, a few times a day. Hard to catch, so it feels like a find."],
          ] as const
        ).map(([kind, name, line]) => (
          <label key={kind} className={choiceCard}>
            <input
              type="radio"
              name="timing"
              checked={timing.kind === kind}
              onChange={() => setTiming(defaultTiming(kind))}
              className="mt-1 accent-accent"
            />
            <span className="text-sm">
              <b className="block">{name}</b>
              <span className="text-muted">{line}</span>
            </span>
          </label>
        ))}
      </fieldset>

      {!timingOnly && (
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-2 text-sm font-semibold">Who sees it?</legend>
          {(
            [
              ["everyone", "Everyone", "Anyone who comes by in the app."],
              ["friends", "Only my friends", "Your friends in the app see it and can collect it. It's left off the public map."],
              ...(draft.audience === "link" ? ([["link", "Only people with its link", "It isn't on the map."]] as const) : []),
            ] as const
          ).map(([audience, name, line]) => (
            <label key={audience} className={choiceCard}>
              <input
                type="radio"
                name="audience"
                checked={draft.audience === audience}
                onChange={() => update({ audience })}
                className="mt-1 accent-accent"
              />
              <span className="text-sm">
                <b className="block">{name}</b>
                <span className="text-muted">{line}</span>
              </span>
            </label>
          ))}
        </fieldset>
      )}

      {timing.kind === "once" && (
        <div className="grid grid-cols-1 gap-3 min-[420px]:grid-cols-2">
          <label className={labelClass}>
            Starts
            <input
              type="datetime-local"
              value={timing.start}
              onChange={(event) => setTiming({ ...timing, start: event.target.value })}
              className={inputClass}
            />
          </label>
          <label className={labelClass}>
            Ends
            <input
              type="datetime-local"
              value={timing.end}
              min={timing.start}
              onChange={(event) => setTiming({ ...timing, end: event.target.value })}
              className={inputClass}
            />
          </label>
        </div>
      )}

      {timing.kind === "weekly" && (
        <div className="flex flex-col gap-3">
          {timing.blocks.map((block, i) => (
            <HoursBlock
              key={i}
              index={i}
              block={block}
              canRemove={timing.blocks.length > 1}
              onChange={(next) => setTiming({ ...timing, blocks: timing.blocks.map((b, j) => (j === i ? next : b)) })}
              onRemove={() => setTiming({ ...timing, blocks: timing.blocks.filter((_, j) => j !== i) })}
            />
          ))}
          {timing.blocks.length < MAX_BLOCKS && (
            <button
              type="button"
              onClick={() =>
                setTiming({ ...timing, blocks: [...timing.blocks, { days: [6, 0], start: "10:00", end: "16:00" }] })
              }
              className={`${textButton} self-start`}
            >
              Add more hours
            </button>
          )}
        </div>
      )}

      {timing.kind === "popup" && <PopupFields timing={timing} onChange={setTiming} />}

      {timing.kind !== "always" && <TimeZone value={draft.timeZone} onChange={(timeZone) => update({ timeZone })} />}

      {draft.type === "offer" && !timingOnly && <OfferClassFields draft={draft} update={update} />}
    </div>
  );
}

/** How rare an offer is, and whether it can be part of quests. */
export function OfferClassFields({ draft, update }: Props) {
  return (
    <>
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-1 text-sm font-semibold">How rare is it?</legend>
        <p className="mb-1 text-[13px] text-muted">
          Rarer offers are harder to find in the app and look more special.
        </p>
        {RARITIES.map(({ rarity, name, line }) => {
          const closed = CLOSED.includes(rarity);
          return (
            <label key={rarity} className={`${choiceCard} ${closed ? "cursor-not-allowed opacity-60" : ""}`}>
              <input
                type="radio"
                name="rarity"
                disabled={closed}
                checked={draft.offer.rarity === rarity}
                onChange={() => update({ offer: { ...draft.offer, rarity } })}
                className="mt-1 accent-accent"
              />
              <span className="text-sm">
                <b className="flex items-center gap-2">
                  <RarityGem rarity={rarity} />
                  {name}
                  {closed && <span className="text-[12px] font-medium text-muted">Opens later</span>}
                </b>
                <span className="text-muted">{line}</span>
              </span>
            </label>
          );
        })}
      </fieldset>

      <label className={choiceCard}>
        <input
          type="checkbox"
          checked={draft.offer.inQuests}
          onChange={(event) => update({ offer: { ...draft.offer, inQuests: event.target.checked } })}
          className="mt-1 size-4 accent-accent"
        />
        <span className="text-sm">
          <b className="block">Let it be part of quests</b>
          <span className="text-muted">
            Hololoco can link your offer with other businesses nearby into a quest, where people collect one stage
            after another. Common offers fit the first stages; rare ones the last. You can leave at any time.
          </span>
        </span>
      </label>
    </>
  );
}

type Popup = Extract<Timing, { kind: "popup" }>;

/** A pop-up: how long each time, and when: random times between hours, or set times. */
function PopupFields({ timing, onChange }: { timing: Popup; onChange: (next: Timing) => void }) {
  const chip = (on: boolean) =>
    `min-h-11 rounded-lg border px-3 text-sm font-semibold ${on ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"}`;
  const set = timing.times !== null;
  const days = timing.blocks[0]?.days ?? [];
  const setDays = (next: Weekday[]) => onChange({ ...timing, blocks: timing.blocks.map((b) => ({ ...b, days: next })) });
  return (
    <div className="flex flex-col gap-4">
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-semibold">How long each time?</legend>
        <div className="flex flex-wrap gap-2">
          {[10, 20, 30, 60].map((m) => (
            <button key={m} type="button" aria-pressed={timing.minutes === m} onClick={() => onChange({ ...timing, minutes: m })} className={chip(timing.minutes === m)}>
              {m} min
            </button>
          ))}
        </div>
      </fieldset>
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-semibold">When does it pop up?</legend>
        <label className={choiceCard}>
          <input
            type="radio"
            name="popup-mode"
            checked={!set}
            onChange={() => onChange({ ...timing, times: null, blocks: [{ days, start: "11:00", end: "19:00" }] })}
            className="mt-1 accent-accent"
          />
          <span className="text-sm">
            <b className="block">At random times</b>
            <span className="text-muted">New times every day, between the hours you pick. Nobody can wait for it.</span>
          </span>
        </label>
        <label className={choiceCard}>
          <input
            type="radio"
            name="popup-mode"
            checked={set}
            onChange={() => onChange({ ...timing, times: ["12:00"], blocks: [{ days, start: "00:00", end: "23:59" }] })}
            className="mt-1 accent-accent"
          />
          <span className="text-sm">
            <b className="block">At set times</b>
            <span className="text-muted">The same times each day, so you can announce them: &ldquo;free pastry at 3&rdquo;.</span>
          </span>
        </label>
      </fieldset>
      {!set ? (
        <>
          <label className={labelClass}>
            How many times a day?
            <select
              value={timing.count}
              onChange={(e) => onChange({ ...timing, count: Number(e.target.value) })}
              className={`${inputClass} max-w-40`}
            >
              {[1, 2, 3, 4, 5, 6, 8, 10, 12].map((n) => (
                <option key={n} value={n}>
                  {n === 1 ? "Once" : `${n} times`}
                </option>
              ))}
            </select>
          </label>
          {timing.blocks.map((block, i) => (
            <HoursBlock
              key={i}
              index={i}
              block={block}
              canRemove={timing.blocks.length > 1}
              onChange={(next) => onChange({ ...timing, blocks: timing.blocks.map((b, j) => (j === i ? next : b)) })}
              onRemove={() => onChange({ ...timing, blocks: timing.blocks.filter((_, j) => j !== i) })}
            />
          ))}
        </>
      ) : (
        <div className="flex flex-col gap-3 rounded-lg border border-line p-3">
          <div className="flex justify-between gap-1" role="group" aria-label="Days">
            {DAYS.map(({ day, short, name }) => (
              <button
                key={day}
                type="button"
                aria-pressed={days.includes(day)}
                aria-label={name}
                title={name}
                onClick={() => setDays(days.includes(day) ? days.filter((d) => d !== day) : [...days, day])}
                className="size-11 rounded-full border border-line text-sm font-semibold aria-pressed:border-accent aria-pressed:bg-accent aria-pressed:text-on-accent"
              >
                {short}
              </button>
            ))}
          </div>
          {(timing.times ?? []).map((t, i) => (
            <div key={i} className="flex items-end gap-2">
              <label className={`${labelClass} flex-1`}>
                {`Time ${i + 1}`}
                <input
                  type="time"
                  value={t}
                  onChange={(e) => onChange({ ...timing, times: (timing.times ?? []).map((x, j) => (j === i ? e.target.value : x)) })}
                  className={inputClass}
                />
              </label>
              {(timing.times ?? []).length > 1 && (
                <button
                  type="button"
                  className={textButton}
                  onClick={() => onChange({ ...timing, times: (timing.times ?? []).filter((_, j) => j !== i) })}
                >
                  Remove
                </button>
              )}
            </div>
          ))}
          {(timing.times ?? []).length < 12 && (
            <button
              type="button"
              className={`${textButton} self-start`}
              onClick={() => onChange({ ...timing, times: [...(timing.times ?? []), "15:00"] })}
            >
              Add a time
            </button>
          )}
        </div>
      )}
    </div>
  );
}

function HoursBlock({
  index,
  block,
  canRemove,
  onChange,
  onRemove,
}: {
  index: number;
  block: WeeklyBlock;
  canRemove: boolean;
  onChange: (block: WeeklyBlock) => void;
  onRemove: () => void;
}) {
  const toggle = (day: Weekday) =>
    onChange({ ...block, days: block.days.includes(day) ? block.days.filter((d) => d !== day) : [...block.days, day] });

  return (
    <fieldset className="flex flex-col gap-3 rounded-lg border border-line p-3">
      <legend className="sr-only">Hours, set {index + 1}</legend>
      <div className="flex justify-between gap-1" role="group" aria-label="Days">
        {DAYS.map(({ day, short, name }) => (
          <button
            key={day}
            type="button"
            aria-pressed={block.days.includes(day)}
            aria-label={name}
            title={name}
            onClick={() => toggle(day)}
            className="size-11 rounded-full border border-line text-sm font-semibold aria-pressed:border-accent aria-pressed:bg-accent aria-pressed:text-on-accent"
          >
            {short}
          </button>
        ))}
      </div>
      <div className="grid grid-cols-2 gap-3">
        <label className={labelClass}>
          From
          <input
            type="time"
            value={block.start}
            onChange={(event) => onChange({ ...block, start: event.target.value })}
            className={inputClass}
          />
        </label>
        <label className={labelClass}>
          To
          <input
            type="time"
            value={block.end}
            max="23:59"
            onChange={(event) => onChange({ ...block, end: event.target.value })}
            className={inputClass}
          />
        </label>
      </div>
      {canRemove && (
        <button type="button" onClick={onRemove} className={`${textButton} self-start text-muted`}>
          Remove these hours
        </button>
      )}
    </fieldset>
  );
}

function TimeZone({ value, onChange }: { value: string; onChange: (zone: string) => void }) {
  const [changing, setChanging] = useState(false);
  const zones = useMemo(() => {
    try {
      const all = Intl.supportedValuesOf("timeZone");
      return all.includes(value) ? all : [value, ...all];
    } catch {
      return [value];
    }
  }, [value]);

  if (!changing) {
    return (
      <p className="flex flex-wrap items-center gap-x-2 text-sm text-muted">
        Times are in the {value.replace(/_/g, " ")} time zone.
        <button type="button" onClick={() => setChanging(true)} className={textButton}>
          Change
        </button>
      </p>
    );
  }
  return (
    <label className={labelClass}>
      Time zone where the drop is
      <select value={value} onChange={(event) => onChange(event.target.value)} className={inputClass}>
        {zones.map((zone) => (
          <option key={zone} value={zone}>
            {zone.replace(/_/g, " ")}
          </option>
        ))}
      </select>
    </label>
  );
}

/** The rarity mark: an outline, half-filled or filled gem in the tier's colour. */
function RarityGem({ rarity }: { rarity: Rarity }) {
  const colour =
    rarity === "legendary" ? "text-legendary" : rarity === "epic" ? "text-epic"
    : rarity === "rare" ? "text-rare" : rarity === "uncommon" ? "text-uncommon" : "text-common";
  return (
    <svg viewBox="0 0 12 12" className={`size-3.5 ${colour}`} aria-hidden="true">
      <path d="M6 .9 11.1 6 6 11.1.9 6Z" fill={rarity === "rare" || rarity === "epic" || rarity === "legendary" ? "currentColor" : "none"} stroke="currentColor" strokeWidth="1.4" strokeLinejoin="round" />
      {rarity === "uncommon" && <path d="M.9 6h10.2L6 11.1Z" fill="currentColor" />}
    </svg>
  );
}
