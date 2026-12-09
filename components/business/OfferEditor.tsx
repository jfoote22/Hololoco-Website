"use client";

// Making or changing a saved offer: ideas for the kind of business (three at a time), what
// people get, the fine print and how it looks in the app. Worth, losing value, trading, how
// many each person can claim and the look wait under More options.

import Image from "next/image";
import { useState } from "react";
import { inputClass, labelClass, primaryButton, secondaryButton, textButton, choiceCard } from "@/components/ui";
import { limits } from "@/lib/drops/limits";
import { library } from "@/lib/library/objects";
import {
  dealClass,
  dealKinds,
  dollars,
  ideaCount,
  offerClasses,
  NEW_OFFER,
  offerIdeas,
  offerLook,
  saveOffer,
  valueRunsOutDays,
  type Goal,
  type OfferClass,
  type SavedOffer,
  type SavedOfferInput,
} from "@/lib/offers";
import { businessType, type BusinessTypeId } from "@/lib/setup";
import { RefreshIcon } from "./setup/SetupSteps";
import { Stepper } from "./Stepper";

const BADGE: Record<OfferClass, string> = {
  common: "bg-common-wash text-common-ink",
  uncommon: "bg-uncommon-wash text-uncommon-ink",
  rare: "bg-rare-wash text-rare-ink",
  epic: "bg-epic text-on-accent",
};

/** An offer's class, as a small badge. */
export function ClassBadge({ rarity }: { rarity: OfferClass }) {
  return (
    <span className={`inline-flex shrink-0 items-center rounded-full px-2 py-0.5 text-[12px] font-semibold ${BADGE[rarity]}`}>
      {offerClasses[rarity].name}
    </span>
  );
}

const DECAY: { value: string; name: string }[] = [
  { value: "none", name: "No, it keeps its value" },
  { value: "10/7", name: "10% every week" },
  { value: "20/7", name: "20% every week" },
  { value: "10/1", name: "10% every day" },
  { value: "25/1", name: "25% every day" },
];

export function OfferEditor({
  initial,
  type,
  businessName,
  goal = null,
  saveLabel = "Save offer",
  onSaved,
  onCancel,
}: {
  /** The offer being changed, or null for a new one. */
  initial: SavedOffer | null;
  type: BusinessTypeId | null;
  businessName: string;
  /** What it's for, when it's made while putting an offer on the map: the ideas follow it. */
  goal?: Goal | null;
  saveLabel?: string;
  onSaved: (offer: SavedOffer) => void;
  onCancel: (() => void) | null;
}) {
  const [offer, setOffer] = useState<SavedOfferInput>(() => (initial ? { ...initial } : NEW_OFFER));
  const [worth, setWorth] = useState(() => (initial?.valueCents ? dollars(initial.valueCents).slice(1) : ""));
  const [offset, setOffset] = useState(0);
  const [more, setMore] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const update = (change: Partial<SavedOfferInput>) => setOffer((o) => ({ ...o, ...change }));

  const kind = businessType(type);
  const ideas = offerIdeas(type, goal, offset);
  const savingsLeft = limits.offerSavingsMaxChars - offer.savings.length;
  const look = offerLook(offer, type);

  function valueCents(): number | null {
    const amount = Number(worth.replace(/[$,\s]/g, ""));
    return worth.trim() && Number.isFinite(amount) && amount > 0 ? Math.round(amount * 100) : null;
  }

  async function save() {
    if (!offer.savings.trim()) return setProblem("Say what people get, like \"Buy one coffee, get one free\".");
    if (worth.trim() && valueCents() === null) return setProblem("Say what it's worth as an amount in dollars, like 12.");
    setBusy(true);
    setProblem(null);
    const cents = valueCents();
    const out = await saveOffer({ ...offer, valueCents: cents, decayPercent: cents === null ? 0 : offer.decayPercent });
    setBusy(false);
    if ("error" in out) return setProblem(out.error);
    onSaved(out);
  }

  return (
    <div className="flex flex-col gap-4 rounded-xl border border-line p-3">
      {!initial && (
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1 text-sm font-semibold">Ideas for {kind.plural}</legend>
          {ideas.map((idea) => (
            <label key={idea.text} className={choiceCard}>
              <input
                type="radio"
                name="offer-idea"
                checked={offer.savings === idea.text}
                onChange={() => update({ savings: idea.text, dealKind: idea.kind })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="flex flex-1 flex-wrap items-center justify-between gap-2 text-sm font-semibold">
                {idea.text}
                <ClassBadge rarity={dealClass(idea.kind)} />
              </span>
            </label>
          ))}
          {ideaCount(type, goal) > 3 && (
            <button type="button" className={`${secondaryButton} self-start`} onClick={() => setOffset((o) => o + 3)}>
              <RefreshIcon />
              Show me different ideas
            </button>
          )}
        </fieldset>
      )}

      <div className="flex flex-wrap items-start gap-4">
        <div className="flex min-w-0 flex-[1_1_260px] flex-col gap-4">
          <label className={labelClass}>
            What people get
            <input
              className={inputClass}
              value={offer.savings}
              maxLength={limits.offerSavingsMaxChars}
              placeholder="Buy one coffee, get one free"
              onChange={(e) => update({ savings: e.target.value })}
            />
            <span className="text-[13px] font-normal text-muted">
              {initial ? `${savingsLeft} characters left` : `Pick an idea above and change it, or write your own. ${savingsLeft} characters left.`}
            </span>
          </label>
          <label className={labelClass}>
            Fine print (optional)
            <input
              className={inputClass}
              value={offer.terms}
              maxLength={limits.offerTermsMaxChars}
              placeholder="Dine-in only. Not with other offers."
              onChange={(e) => update({ terms: e.target.value })}
            />
          </label>
        </div>
        <div className="flex min-w-0 flex-[1_1_220px] flex-col gap-2">
          <span className="text-[13px] font-semibold text-muted">How it looks in the app</span>
          <div className="flex items-center gap-3 rounded-2xl border border-line bg-surface p-4 shadow-sm">
            <Image src={`/library/${look}.png`} alt="" width={88} height={88} className="size-11 shrink-0 object-contain" />
            <span className="flex min-w-0 flex-col gap-0.5">
              <b className="font-semibold break-words">{offer.savings.trim() || "Your offer"}</b>
              <span className="text-[13px] text-muted">{(businessName || "Your business") + " · 2 min walk"}</span>
              {offer.terms.trim() && <span className="text-[13px] text-muted break-words">{offer.terms.trim()}</span>}
            </span>
          </div>
        </div>
      </div>

      <fieldset className="flex flex-col gap-2">
        <legend className="mb-1 text-sm font-semibold">What kind of deal is it?</legend>
        <p className="mb-1 text-[13px] text-muted">
          This sets its class: how rare it is in the app, and its place in quests. Pick the one that matches what people
          get.
        </p>
        {dealKinds.map((k) => (
          <label key={k.id} className={choiceCard}>
            <input
              type="radio"
              name="deal-kind"
              checked={offer.dealKind === k.id}
              onChange={() =>
                update({
                  dealKind: k.id,
                  ...(k.id === "repeat" && offer.repeatUses === null && offer.repeatDays === null ? { repeatDays: 30 } : {}),
                })
              }
              className="mt-1 size-4 accent-accent"
            />
            <span className="flex flex-1 flex-col gap-0.5 text-sm">
              <span className="flex flex-wrap items-center justify-between gap-2">
                <b>{k.name}</b>
                <ClassBadge rarity={k.rarity} />
              </span>
              <span className="text-muted">Like: {k.example}</span>
            </span>
          </label>
        ))}
        <p className="rounded-lg bg-wash px-3 py-2 text-[13px]">
          <b>{offerClasses[dealClass(offer.dealKind)].name}:</b> {offerClasses[dealClass(offer.dealKind)].found}{" "}
          {offerClasses[dealClass(offer.dealKind)].quests}
        </p>
        {offer.dealKind === "repeat" && (
          <div className="flex flex-col gap-2 rounded-lg border border-line p-3">
            <span className="text-sm font-semibold">How long does it keep coming back?</span>
            <span className="text-[13px] text-muted">
              Each time it&apos;s redeemed, the holder gets it again for the next day, until this runs out. It can&apos;t
              be traded.
            </span>
            <div className="flex flex-wrap gap-2">
              {(
                [
                  ["For 30 days", { repeatDays: 30, repeatUses: null }],
                  ["For 90 days", { repeatDays: 90, repeatUses: null }],
                  ["10 times", { repeatUses: 10, repeatDays: null }],
                  ["30 times", { repeatUses: 30, repeatDays: null }],
                ] as [string, Partial<SavedOfferInput>][]
              ).map(([name, change]) => {
                const on = offer.repeatDays === (change.repeatDays ?? null) && offer.repeatUses === (change.repeatUses ?? null);
                return (
                  <button
                    key={name}
                    type="button"
                    aria-pressed={on}
                    onClick={() => update(change)}
                    className={`min-h-11 rounded-lg border px-3 text-sm font-semibold ${on ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"}`}
                  >
                    {name}
                  </button>
                );
              })}
            </div>
          </div>
        )}
      </fieldset>

      {offer.dealKind !== "repeat" && (
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1 text-sm font-semibold">Once collected, it&apos;s good for</legend>
          <div className="flex flex-wrap gap-2">
            {[7, 14, 30, 90].map((d) => {
              const on = !offer.expiresWithValue && offer.validDays === d;
              return (
                <button
                  key={d}
                  type="button"
                  aria-pressed={on}
                  onClick={() => update({ validDays: d, expiresWithValue: false })}
                  className={`min-h-11 rounded-lg border px-3 text-sm font-semibold ${on ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"}`}
                >
                  {d} days
                </button>
              );
            })}
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <input
                type="number"
                inputMode="numeric"
                min={1}
                max={365}
                aria-label="Other number of days"
                placeholder="Other"
                value={!offer.expiresWithValue && offer.validDays && ![7, 14, 30, 90].includes(offer.validDays) ? offer.validDays : ""}
                onChange={(e) => {
                  const d = Math.floor(Number(e.target.value));
                  if (d >= 1 && d <= 365) update({ validDays: d, expiresWithValue: false });
                }}
                className={`${inputClass} w-24`}
              />
              days
            </label>
          </div>
          {(() => {
            const cents = valueCents();
            const runsOut = cents !== null ? valueRunsOutDays(offer.decayPercent, offer.decayDays) : null;
            return (
              <label className={`${choiceCard} ${runsOut === null ? "cursor-not-allowed opacity-60" : ""}`}>
                <input
                  type="checkbox"
                  disabled={runsOut === null}
                  checked={offer.expiresWithValue && runsOut !== null}
                  onChange={(e) => update({ expiresWithValue: e.target.checked })}
                  className="mt-1 size-4 accent-accent"
                />
                <span className="text-sm">
                  <b className="block">Until its value runs out</b>
                  <span className="text-muted">
                    {runsOut === null
                      ? "Set what it's worth and how fast it loses value (More options) to use this."
                      : `It ends when it's worth $0: ${runsOut % 7 === 0 ? `${runsOut / 7} weeks` : `${runsOut} days`} after you post it.`}
                  </span>
                </span>
              </label>
            );
          })()}
        </fieldset>
      )}

      <button type="button" className={`${textButton} self-start`} aria-expanded={more} onClick={() => setMore((m) => !m)}>
        {more ? "Fewer options" : "More options"}
      </button>
      {more && (
        <div className="flex flex-col gap-4 border-l-2 border-line pl-3">
          <div className="grid grid-cols-1 gap-3 min-[420px]:grid-cols-2">
            <label className={labelClass}>
              What it&apos;s worth (optional)
              <input
                inputMode="decimal"
                placeholder="$10"
                value={worth}
                onChange={(e) => setWorth(e.target.value)}
                className={inputClass}
              />
            </label>
            <label className={labelClass}>
              Loses value over time
              <select
                value={offer.decayPercent === 0 ? "none" : `${offer.decayPercent}/${offer.decayDays}`}
                disabled={!worth.trim()}
                onChange={(e) => {
                  const [percent, days] = e.target.value === "none" ? [0, 7] : e.target.value.split("/").map(Number);
                  update({ decayPercent: percent, decayDays: days });
                }}
                className={inputClass}
              >
                {DECAY.map((d) => (
                  <option key={d.value} value={d.value}>
                    {d.name}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <div className="-ml-7">
            <Stepper
              label="Each person can claim"
              value={offer.perPerson}
              min={1}
              max={limits.offerMaxPerPerson}
              unit={offer.perPerson === 1 ? "one, at any of its pins" : "at most, across all its pins"}
              onChange={(perPerson) => update({ perPerson })}
            />
          </div>
          {offer.dealKind !== "repeat" && (
            <label className={choiceCard}>
              <input
                type="checkbox"
                checked={offer.tradeable}
                onChange={(e) => update({ tradeable: e.target.checked })}
                className="mt-1 size-4 accent-accent"
              />
              <span className="text-sm">
                <b className="block">People can trade it</b>
                <span className="text-muted">
                  They can swap it, give it to a friend or leave it on the map, and whoever holds it can redeem it. Turn
                  this off for big giveaways: then only the person who picks it up can use it.
                </span>
              </span>
            </label>
          )}
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-1 text-sm font-semibold">How it looks on the map</legend>
            <div className="flex flex-wrap gap-2">
              {library
                .filter((o) => o.id !== "note")
                .map((o) => (
                  <button
                    key={o.id}
                    type="button"
                    aria-pressed={look === o.id}
                    aria-label={o.name}
                    title={o.name}
                    onClick={() => update({ objectId: o.id })}
                    className={`flex size-14 items-center justify-center rounded-lg border ${
                      look === o.id ? "border-accent bg-accent-wash" : "border-line bg-surface hover:border-accent"
                    }`}
                  >
                    <Image src={o.thumbnail} alt="" width={80} height={80} className="size-10 object-contain" />
                  </button>
                ))}
            </div>
          </fieldset>
        </div>
      )}

      {initial && initial.pins > 0 && (
        <p className="rounded-lg bg-wash px-3 py-2 text-[13px]">
          Changes apply the next time you put it on the map. Its {initial.pins === 1 ? "pin" : `${initial.pins} pins`} out now
          keep what they say.
        </p>
      )}
      {problem && (
        <p role="alert" className="text-sm text-rejected">
          {problem}
        </p>
      )}
      <div className="flex flex-wrap gap-2">
        <button type="button" className={primaryButton} onClick={() => void save()} disabled={busy}>
          {busy ? "Saving…" : saveLabel}
        </button>
        {onCancel && (
          <button type="button" className={secondaryButton} onClick={onCancel} disabled={busy}>
            Cancel
          </button>
        )}
      </div>
    </div>
  );
}
