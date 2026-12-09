"use client";

// Your offers: the business's saved offers. Each can be put on the map whenever it likes, as
// often as it likes, and changed or deleted. New ones start from ideas for its kind of business.

import Link from "next/link";
import { useEffect, useState } from "react";
import { primaryButton, secondaryButton, textButton } from "@/components/ui";
import { deleteSavedOffer, dollars, mySavedOffers, setOfferPaused, valueRunsOutDays, type SavedOffer } from "@/lib/offers";
import type { BusinessTypeId } from "@/lib/setup";
import { ClassBadge, OfferEditor } from "./OfferEditor";

/** "Worth $12, less 10% each week" and the rest, in a few words. */
function offerFacts(offer: SavedOffer): string[] {
  const facts: string[] = [];
  if (offer.dealKind === "repeat")
    facts.push(offer.repeatUses ? `Comes back ${offer.repeatUses} times` : `Comes back for ${offer.repeatDays} days`);
  if (offer.valueCents !== null) {
    const period = offer.decayDays === 1 ? "day" : offer.decayDays === 7 ? "week" : `${offer.decayDays} days`;
    facts.push(
      offer.decayPercent > 0
        ? `Worth ${dollars(offer.valueCents)}, less ${offer.decayPercent}% each ${period}`
        : `Worth ${dollars(offer.valueCents)}`,
    );
  }
  if (offer.dealKind !== "repeat") {
    const runsOut = offer.expiresWithValue ? valueRunsOutDays(offer.decayPercent, offer.decayDays) : null;
    facts.push(runsOut !== null ? "Good until its value runs out" : offer.validDays ? `Good for ${offer.validDays} days` : "No time limit");
  }
  facts.push(offer.perPerson === 1 ? "One per person" : `Up to ${offer.perPerson} per person`);
  if (!offer.tradeable) facts.push("Can't be traded");
  return facts;
}

export function SavedOffers({ type, businessName }: { type: BusinessTypeId | null; businessName: string }) {
  const [offers, setOffers] = useState<SavedOffer[] | null | undefined>(undefined);
  const [editing, setEditing] = useState<string | "new" | null>(null);
  const [deleting, setDeleting] = useState<string | null>(null);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    void mySavedOffers().then((list) => live && setOffers(list));
    return () => {
      live = false;
    };
  }, []);

  function saved(offer: SavedOffer) {
    setOffers((list) => [offer, ...(list ?? []).filter((o) => o.id !== offer.id)]);
    setEditing(null);
  }

  async function toggle(offer: SavedOffer) {
    setProblem(null);
    const off = offer.pins > 0;
    const failed = await setOfferPaused(offer.id, off);
    if (failed) return setProblem(failed);
    setOffers((list) =>
      (list ?? []).map((o) =>
        o.id === offer.id
          ? { ...o, pins: off ? 0 : o.pins + o.pausedPins, pausedPins: off ? o.pins + o.pausedPins : 0 }
          : o,
      ),
    );
  }

  async function remove(id: string) {
    setProblem(null);
    const failed = await deleteSavedOffer(id);
    setDeleting(null);
    if (failed) return setProblem(failed);
    setOffers((list) => (list ?? []).filter((o) => o.id !== id));
  }

  return (
    <section className="flex flex-col gap-3" aria-labelledby="offers-heading">
      <div className="flex flex-col gap-1">
        <h2 id="offers-heading" className="text-base font-semibold">
          Your offers
        </h2>
        <p className="text-sm text-muted">
          The offers you give, saved to use again. Put one on the map whenever you like: at your door and nearby, at the
          times you choose.
        </p>
      </div>

      {editing === "new" ? (
        <OfferEditor
          initial={null}
          type={type}
          businessName={businessName}
          onSaved={saved}
          onCancel={() => setEditing(null)}
        />
      ) : (
        <button type="button" className={`${secondaryButton} self-start`} onClick={() => setEditing("new")}>
          <span aria-hidden="true">+</span> Create an offer
        </button>
      )}

      {offers === undefined && <p className="text-sm text-muted">Loading…</p>}
      {offers === null && <p className="text-sm text-muted">Your offers couldn&apos;t load. Reload the page to try again.</p>}
      {offers && offers.length === 0 && editing !== "new" && (
        <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">
          No saved offers yet. Create one, then put it on the map: a deal for your slow hours, a night you&apos;re
          hosting, or one that&apos;s always on.
        </p>
      )}
      {problem && (
        <p role="alert" className="text-sm text-rejected">
          {problem}
        </p>
      )}

      {offers && offers.length > 0 && (
        <ul className="flex flex-col gap-2">
          {offers.map((offer) =>
            editing === offer.id ? (
              <li key={offer.id}>
                <OfferEditor
                  initial={offer}
                  type={type}
                  businessName={businessName}
                  onSaved={saved}
                  onCancel={() => setEditing(null)}
                />
              </li>
            ) : (
              <li key={offer.id} className="flex flex-col gap-2 rounded-xl border border-line p-3">
                <div className="flex flex-col gap-0.5">
                  <span className="flex flex-wrap items-center gap-2">
                    <b className="font-semibold break-words">{offer.savings}</b>
                    <ClassBadge rarity={offer.rarity} />
                  </span>
                  {offer.terms && <span className="text-[13px] text-muted break-words">{offer.terms}</span>}
                  <span className="text-[13px] text-muted">{offerFacts(offer).join(" · ")}</span>
                  <span className={`text-[13px] font-medium ${offer.pins > 0 ? "text-accent" : "text-muted"}`}>
                    {offer.pins > 0
                      ? offer.pins === 1
                        ? "On the map: 1 pin"
                        : `On the map: ${offer.pins} pins`
                      : offer.pausedPins > 0
                        ? `Off: ${offer.pausedPins === 1 ? "1 pin" : `${offer.pausedPins} pins`} paused`
                        : "Not on the map"}
                  </span>
                </div>
                {deleting === offer.id ? (
                  <div className="flex flex-wrap items-center gap-2 text-sm">
                    <span>
                      Delete this offer?{offer.pins > 0 ? " Its pins stay on the map until you pause or delete them." : ""}
                    </span>
                    <button type="button" className={secondaryButton} onClick={() => void remove(offer.id)}>
                      Delete
                    </button>
                    <button type="button" className={textButton} onClick={() => setDeleting(null)}>
                      Keep it
                    </button>
                  </div>
                ) : (
                  <div className="flex flex-wrap gap-2">
                    <Link href={`/add?offer=${offer.id}`} className={primaryButton}>
                      Put it on the map
                    </Link>
                    {(offer.pins > 0 || offer.pausedPins > 0) && (
                      <button type="button" className={secondaryButton} onClick={() => void toggle(offer)}>
                        {offer.pins > 0 ? "Turn off" : "Turn on"}
                      </button>
                    )}
                    <button type="button" className={secondaryButton} onClick={() => setEditing(offer.id)}>
                      Edit
                    </button>
                    <button type="button" className={textButton} onClick={() => setDeleting(offer.id)}>
                      Delete
                    </button>
                  </div>
                )}
              </li>
            ),
          )}
        </ul>
      )}
    </section>
  );
}
