// The database returns drops as JSON (drop_to_json in the first migration).
// These turn that into the shapes the app uses.

import type {
  AssetFiles,
  Audience,
  Collectible,
  TrailPlace,
  DropCheck,
  DropType,
  Look,
  PhotoCheck,
  PhotoCheckState,
  QuestPlace,
  MyDrop,
  Offer,
  Owner,
  Placement,
  PublicDrop,
  Review,
  Timing,
} from "./types";

type AssetJson = {
  id: string;
  kind: "photo" | "model";
  status: "pending" | "approved" | "rejected";
  model: string | null;
  thumbnail: string | null;
  photo: string | null;
};

export type DropJson = {
  id: string;
  type: DropType;
  title: string;
  description: string;
  objectId: string | null;
  asset: AssetJson | null;
  /** Offers only. */
  offer?: Offer | null;
  placement: Placement;
  timeZone: string;
  timing: Timing;
  audience: Audience;
  owner: Owner;
  review: Review;
  /** Why staff didn't approve it; only on rejected drops. */
  reviewReason?: string | null;
  paused: boolean;
  openNow: boolean;
  createdAt: string;
  /** Only from my_drops: hidden while staff check a report about it. */
  hiddenForReport?: boolean;
  /** Only from my_drops and the review queue: the upload's private files. */
  assetFiles?: AssetFiles | null;
  /** Only from my_drops (what the owner may see) and the review queue (everything). */
  check?: DropCheck | null;
  /** Only from my_drops: the quest this offer is a stage of. */
  quest?: QuestPlace | null;
  /** my_drops: the photo check's state. The review queue: the state and what it found. */
  photoCheck?: PhotoCheckState | PhotoCheck | null;
  /** Only from my_drops: captures and redemptions. */
  stats?: { captures: number; redeemed: number | null } | null;
  /** An object that's an item in a collection. */
  collectible?: Collectible | null;
  /** A stop on a trail. */
  trail?: TrailPlace | null;
};

type NewOfferFields = "kind" | "category" | "tradeable" | "valueCents" | "decayPercent" | "decayDays" | "valueNowCents";

/** Offers from before kinds, trading and values existed read as a tradeable deal with no value. */
function offerFromJson(offer: Partial<Offer> & Omit<Offer, NewOfferFields>): Offer {
  return {
    ...offer,
    kind: offer.kind ?? "deal",
    category: offer.category ?? "other",
    tradeable: offer.tradeable ?? true,
    valueCents: offer.valueCents ?? null,
    decayPercent: offer.decayPercent ?? 0,
    decayDays: offer.decayDays ?? 7,
    valueNowCents: offer.valueNowCents ?? offer.valueCents ?? null,
  };
}

export function dropFromJson(j: DropJson): PublicDrop {
  const status = j.review === "rejected" ? "rejected" : j.review === "pending" ? "in_review" : j.paused ? "paused" : "live";
  return {
    id: j.id,
    type: j.type,
    // Owner ids stay in the database; the public only sees the owner's name.
    ownerId: "",
    title: j.title,
    description: j.description,
    look: lookFromJson(j),
    placement: j.placement,
    timeZone: j.timeZone,
    timing: j.timing,
    audience: j.audience,
    status,
    owner: j.owner,
    ...(j.offer ? { offer: offerFromJson(j.offer) } : {}),
  };
}

export function myDropFromJson(j: DropJson): MyDrop {
  return {
    ...dropFromJson(j),
    review: j.review,
    reviewReason: j.reviewReason ?? null,
    paused: j.paused,
    openNow: j.openNow,
    createdAt: j.createdAt,
    hiddenForReport: j.hiddenForReport === true,
    assetFiles: j.assetFiles ?? null,
    check: j.check ?? null,
    quest: j.quest ?? null,
    photoCheck: typeof j.photoCheck === "string" ? j.photoCheck : (j.photoCheck?.state ?? null),
    stats: j.stats ?? null,
    collectible: j.collectible ? { ...j.collectible, onMap: j.collectible.onMap === true } : null,
    trail: j.trail ?? null,
  };
}

function lookFromJson(j: DropJson): Look {
  if (j.asset) {
    return {
      kind: "upload",
      assetId: j.asset.id,
      assetKind: j.asset.kind,
      status: j.asset.status,
      model: j.asset.model,
      thumbnail: j.asset.thumbnail,
      photo: j.asset.photo,
    };
  }
  return { kind: "library", objectId: j.objectId ?? "gift" };
}
