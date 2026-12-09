// The add flow's draft. It's saved in this browser as it changes, so it survives
// signing in (including a sign-in link that reloads the page) and an accidental
// tap away. Only the person's own browser ever holds it until they publish.

import type { CollectibleRarity } from "@/lib/collections";
import { limits } from "@/lib/drops/limits";
import type { Audience, DropInput, DropType, MyDrop, OfferInput, OfferKind, Placement, Rarity, Timing, WeeklyBlock } from "@/lib/drops/types";
import { library } from "@/lib/library/objects";

export type Step = 1 | 2 | 3;

/** A photo or model chosen for the drop instead of a ready-made object. */
export type DraftUpload = {
  kind: "photo" | "model";
  /** Processed and waiting in this browser (lib/upload/store) until Publish. */
  localId: string | null;
  /** Uploaded already: after Publish, or a drop being edited. */
  assetId: string | null;
  /** Private file paths of an uploaded one, to preview it. */
  files: { model: string; thumbnail: string } | null;
  name: string;
  triangles: number;
  originalTriangles: number;
  notes: string[];
};

/** An offer's details, kept even while another type is chosen so switching back loses nothing. */
export type DraftOffer = {
  savings: string;
  terms: string;
  quantity: number;
  perPerson: number;
  rarity: Rarity;
  inQuests: boolean;
  kind: OfferKind;
  category: string;
  tradeable: boolean;
  /** Dollars, as typed. Empty: no value. */
  value: string;
  /** 0: keeps its value. */
  decayPercent: number;
  decayDays: number;
  /** Kept as they are when an offer is edited here (saved offers set them). */
  validDays?: number | null;
  expiresWithValue?: boolean;
};

/** An object as an item in one of the person's collections (lib/collections.ts). */
export type DraftCollectible = {
  on: boolean;
  collectionId: string | null;
  rarity: CollectibleRarity;
  copies: number;
  /** On the map from afar, or hidden until a player is in range. */
  onMap: boolean;
  /** Editing: it was a collectible when it loaded, and this many copies were out. */
  wasCollectible: boolean;
  collected: number;
};

export const COLLECTIBLE_DEFAULTS: DraftCollectible = {
  on: false,
  collectionId: null,
  rarity: "common",
  copies: 10,
  onMap: false,
  wasCollectible: false,
  collected: 0,
};

export type Draft = {
  version: 1;
  /** The drop being edited, or null for a new one. */
  editing: string | null;
  step: Step;
  type: DropType;
  title: string;
  description: string;
  objectId: string;
  /** The kind of look chosen. A photo or model has to be ready before moving on. */
  look: "library" | "photo" | "model";
  /** Set when the drop uses a photo or model instead of objectId. */
  upload: DraftUpload | null;
  offer: DraftOffer;
  /** Objects only. */
  collectible: DraftCollectible;
  /** "Add a new stop" on Trails: the trail it joins, at the end, once published. */
  trailId?: string | null;
  placement: Placement | null;
  timeZone: string;
  timing: Timing;
  audience: Audience;
};

const KEY = "hl-draft";

export const PLACEMENT_DEFAULTS = { height: 0, size: 4, turn: 0 };

/** Quests are opt-in: the business ticks the box. */
export const OFFER_DEFAULTS: DraftOffer = {
  savings: "",
  terms: "",
  quantity: 100,
  perPerson: 1,
  rarity: "common",
  inQuests: false,
  kind: "deal",
  category: "other",
  tradeable: true,
  value: "",
  decayPercent: 0,
  decayDays: 7,
};

export function browserTimeZone(): string {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || "UTC";
  } catch {
    return "UTC";
  }
}

export function newDraft(): Draft {
  return {
    version: 1,
    editing: null,
    step: 1,
    // The website is for businesses, so an offer comes first.
    type: "offer",
    title: "",
    description: "",
    objectId: library[0]?.id ?? "gift",
    look: "library",
    upload: null,
    offer: OFFER_DEFAULTS,
    collectible: COLLECTIBLE_DEFAULTS,
    placement: null,
    timeZone: browserTimeZone(),
    timing: { kind: "always" },
    audience: "everyone",
  };
}

export function loadDraft(): Draft | null {
  try {
    const raw = window.localStorage.getItem(KEY);
    if (!raw) return null;
    const draft = JSON.parse(raw) as Draft;
    if (draft?.version !== 1) return null;
    // Drafts saved before `look` or offers existed: go by what they hold.
    return {
      ...draft,
      upload: draft.upload ?? null,
      look: draft.look ?? draft.upload?.kind ?? "library",
      offer: { ...OFFER_DEFAULTS, ...draft.offer },
      collectible: { ...COLLECTIBLE_DEFAULTS, ...draft.collectible },
    };
  } catch {
    return null;
  }
}

export function storeDraft(draft: Draft) {
  try {
    window.localStorage.setItem(KEY, JSON.stringify(draft));
  } catch {
    // Private windows can refuse storage. The draft still works until the page closes.
  }
}

export function clearDraft() {
  try {
    window.localStorage.removeItem(KEY);
  } catch {
    // Nothing to clear.
  }
}

export function draftFromDrop(drop: MyDrop): Draft {
  return {
    version: 1,
    editing: drop.id,
    step: 1,
    type: drop.type,
    title: drop.title,
    description: drop.description,
    objectId: drop.look.kind === "library" ? drop.look.objectId : (library[0]?.id ?? "gift"),
    look: drop.look.kind === "upload" ? drop.look.assetKind : "library",
    upload:
      drop.look.kind === "upload"
        ? {
            kind: drop.look.assetKind,
            localId: null,
            assetId: drop.look.assetId,
            files: drop.assetFiles ? { model: drop.assetFiles.model, thumbnail: drop.assetFiles.thumbnail } : null,
            name: drop.assetFiles?.sourceName ?? (drop.look.assetKind === "photo" ? "Your photo" : "Your model"),
            triangles: drop.assetFiles?.triangles ?? 0,
            originalTriangles: drop.assetFiles?.triangles ?? 0,
            notes: [],
          }
        : null,
    offer: drop.offer
      ? {
          savings: drop.offer.savings,
          terms: drop.offer.terms,
          quantity: drop.offer.quantity,
          perPerson: drop.offer.perPersonLimit,
          rarity: drop.offer.rarity,
          inQuests: drop.offer.inQuests,
          kind: drop.offer.kind,
          category: drop.offer.category,
          tradeable: drop.offer.tradeable,
          value: drop.offer.valueCents === null ? "" : (drop.offer.valueCents / 100).toFixed(2).replace(/\.00$/, ""),
          decayPercent: drop.offer.decayPercent,
          decayDays: drop.offer.decayDays,
          validDays: drop.offer.validDays ?? null,
          expiresWithValue: drop.offer.expiresWithValue ?? false,
        }
      : OFFER_DEFAULTS,
    collectible: drop.collectible
      ? {
          on: true,
          collectionId: drop.collectible.collectionId,
          rarity: drop.collectible.rarity,
          copies: drop.collectible.copies,
          onMap: drop.collectible.onMap,
          wasCollectible: true,
          collected: drop.collectible.copies - drop.collectible.remaining,
        }
      : COLLECTIBLE_DEFAULTS,
    placement: drop.placement,
    timeZone: drop.timeZone,
    timing: drop.timing,
    audience: drop.audience,
  };
}

/** What to save. An upload must already have its assetId (PublishBox uploads it first). */
export function draftToInput(draft: Draft): DropInput | null {
  if (!draft.placement) return null;
  if (draft.upload && !draft.upload.assetId) return null;
  const round = (n: number) => Math.round(n * 1e7) / 1e7;
  return {
    ...(draft.editing ? { id: draft.editing } : {}),
    type: draft.type,
    ...(draft.type === "offer" ? { offer: offerInput(draft.offer) } : {}),
    title: draft.title.trim(),
    description: draft.description.trim(),
    objectId: draft.upload ? null : draft.objectId,
    assetId: draft.upload?.assetId ?? null,
    placement: { ...draft.placement, lat: round(draft.placement.lat), lng: round(draft.placement.lng) },
    timeZone: draft.timeZone,
    timing: draft.timing,
    audience: draft.audience,
  };
}

/** The offer as save_drop takes it: dollars typed become cents. */
function offerInput(offer: DraftOffer): OfferInput {
  const { value, ...rest } = offer;
  const dollars = Number(value.replace(/[$,\s]/g, ""));
  const valueCents = value.trim() && Number.isFinite(dollars) && dollars > 0 ? Math.round(dollars * 100) : null;
  return {
    ...rest,
    savings: offer.savings.trim(),
    terms: offer.terms.trim(),
    valueCents,
    decayPercent: valueCents === null ? 0 : offer.decayPercent,
  };
}

const pad = (n: number) => String(n).padStart(2, "0");

/** "2026-11-21T08:00" for a date in this browser's clock. */
function localStamp(date: Date): string {
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

/** Now as "2026-11-21T08:00" in a given time zone. */
function nowIn(timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat("en-CA", {
      timeZone,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    }).formatToParts(new Date());
    const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "00";
    return `${get("year")}-${get("month")}-${get("day")}T${get("hour")}:${get("minute")}`;
  } catch {
    return localStamp(new Date());
  }
}

export function defaultTiming(kind: Timing["kind"]): Timing {
  if (kind === "always") return { kind };
  if (kind === "weekly") return { kind, blocks: [{ days: [1, 2, 3, 4, 5], start: "09:00", end: "17:00" }] };
  if (kind === "popup")
    return { kind, minutes: 20, count: 3, times: null, blocks: [{ days: [0, 1, 2, 3, 4, 5, 6], start: "11:00", end: "19:00" }] };
  const start = new Date();
  start.setMinutes(0, 0, 0);
  start.setHours(start.getHours() + 1);
  const end = new Date(start.getTime() + 3 * 60 * 60 * 1000);
  return { kind, start: localStamp(start), end: localStamp(end) };
}

function minutesBetween(start: string, end: string): number {
  const [h1, m1] = start.split(":").map(Number);
  const [h2, m2] = end.split(":").map(Number);
  return h2 * 60 + m2 - (h1 * 60 + m1) + (end >= "23:59" ? 1 : 0);
}

function blockProblem(block: WeeklyBlock): string | null {
  if (block.days.length === 0) return "Pick at least one day for each set of hours.";
  if (!block.start || !block.end || block.end <= block.start)
    return "Hours have to end after they start, on the same day.";
  return null;
}

/** What still needs fixing before a step is done, in plain words. */
export function problems(draft: Draft, step: Step): string[] {
  const found: string[] = [];
  if (step === 1) {
    const title = draft.title.trim();
    if (!title) found.push("Give it a title.");
    if (title.length > limits.titleMaxChars) found.push(`Keep the title to ${limits.titleMaxChars} characters.`);
    if (draft.description.trim().length > limits.descriptionMaxChars)
      found.push(`Keep the description to ${limits.descriptionMaxChars} characters.`);
    if (draft.type === "offer") found.push(...offerProblems(draft.offer));
    if (draft.type === "object" && draft.collectible.on) {
      if (!draft.collectible.collectionId) found.push("Choose the collection it's in, or make one on Collections first.");
      if (!Number.isInteger(draft.collectible.copies) || draft.collectible.copies < 1)
        found.push("Choose how many copies there will be: at least 1.");
      else if (draft.collectible.copies < draft.collectible.collected)
        found.push(`${draft.collectible.collected} copies have been collected already, so there can't be fewer.`);
    }
    // Never fall back to a ready-made object the person didn't choose.
    if (draft.look !== "library" && draft.upload?.kind !== draft.look)
      found.push(
        `Choose ${draft.look === "photo" ? "a photo" : "a 3D model"} and wait until it's ready, or pick a ready-made object.`,
      );
    if (draft.look === "library" && draft.upload) found.push("Pick a ready-made object.");
  }
  if (step === 2) {
    if (!draft.placement) found.push("Place it on the map.");
  }
  if (step === 3) {
    const t = draft.timing;
    if (t.kind === "once") {
      if (!t.start || !t.end) found.push("Choose when it starts and ends.");
      else if (t.end <= t.start) found.push("It has to end after it starts.");
      else if (t.end <= nowIn(draft.timeZone)) found.push("It has to end in the future.");
    }
    if (t.kind === "popup") {
      if (t.blocks.length === 0) found.push("Pick the days it pops up.");
      const first = t.times ? null : t.blocks.map(blockProblem).find(Boolean);
      if (first) found.push(first);
      if (t.blocks.some((b) => b.days.length === 0)) found.push("Pick at least one day.");
      if (t.times && t.times.length === 0) found.push("Add at least one time, or choose random times.");
      if (!t.times && t.blocks.some((b) => minutesBetween(b.start, b.end) < t.minutes))
        found.push("Its hours have to be longer than one pop-up.");
    }
    if (t.kind === "weekly") {
      if (t.blocks.length === 0) found.push("Add at least one set of hours, or choose Always.");
      const first = t.blocks.map(blockProblem).find(Boolean);
      if (first) found.push(first);
    }
  }
  return found;
}

function offerProblems(offer: DraftOffer): string[] {
  const found: string[] = [];
  const savings = offer.savings.trim();
  if (!savings) found.push("Say what people get, like \"Buy one coffee, get one free\".");
  if (savings.length > limits.offerSavingsMaxChars)
    found.push(`Keep what people get to ${limits.offerSavingsMaxChars} characters.`);
  if (offer.terms.trim().length > limits.offerTermsMaxChars)
    found.push(`Keep the terms to ${limits.offerTermsMaxChars} characters.`);
  if (!Number.isInteger(offer.quantity) || offer.quantity < 1 || offer.quantity > limits.offerMaxQuantity)
    found.push(`Offer between 1 and ${limits.offerMaxQuantity.toLocaleString("en-US")} in all.`);
  if (!Number.isInteger(offer.perPerson) || offer.perPerson < 1 || offer.perPerson > limits.offerMaxPerPerson)
    found.push(`Each person can claim between 1 and ${limits.offerMaxPerPerson}.`);
  else if (offer.perPerson > offer.quantity) found.push("Each person can't claim more than there are in all.");
  return found;
}

export function allProblems(draft: Draft): { step: Step; message: string }[] {
  return ([1, 2, 3] as Step[]).flatMap((step) => problems(draft, step).map((message) => ({ step, message })));
}
