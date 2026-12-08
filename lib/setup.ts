// Business setup: what a business does the first time it signs in on /business. Five steps
// (the business, its welcome deal, the first-timer ladder, its counter card, going live),
// with ready-made ideas for each type of business. The answers are kept in the database as
// they go, and finish_business_setup does the rest at once (the welcome deal on the map, the
// ladder, the counter card), or nothing.

import { browserClient } from "@/lib/supabase/browser";
import { businessErrorText, MAX_LEVELS } from "@/lib/business";
import type { LngLat } from "@/lib/map/engine";
import { metresBetween, WALK_M } from "@/lib/map/walk";

export type BusinessTypeId = "coffee" | "restaurant" | "bar" | "shop" | "games" | "fitness" | "beauty" | "other";
export type PriceLevel = "low" | "mid" | "high";

export type BusinessType = {
  id: BusinessTypeId;
  name: string;
  /** "Ideas for coffee shops and bakeries". */
  plural: string;
  /** Welcome deals: worth the trip, never 10% off. */
  ideas: string[];
  /** Ideas for visits 2, 3 and 4, a little better each time. */
  rungs: [string[], string[], string[]];
  /** The ready-made object that stands on the map (lib/library/objects.ts). */
  look: string;
};

export const businessTypes: BusinessType[] = [
  {
    id: "coffee", name: "Coffee & bakery", plural: "coffee shops and bakeries", look: "cup",
    ideas: ["A free drink of your choice", "Free pastry with any drink", "Buy one drink, get one free", "$5 off your first order"],
    rungs: [
      ["Free size upgrade", "Free cookie with any drink", "$2 off any drink"],
      ["20% off your order", "Free pastry with any drink", "Buy one drink, get one free"],
      ["A free drink and pastry", "$10 off a bag of coffee", "A free drink of your choice"],
    ],
  },
  {
    id: "restaurant", name: "Restaurant", plural: "restaurants", look: "burger",
    ideas: ["Free appetizer with any entrée", "Buy one entrée, get one free", "$10 off your first meal", "Free dessert for the table"],
    rungs: [
      ["Free drink with any meal", "Free side with any entrée", "$5 off your bill"],
      ["15% off your bill", "A free appetizer", "A free dessert"],
      ["A free entrée", "Buy one entrée, get one free", "$20 off dinner for two"],
    ],
  },
  {
    id: "bar", name: "Bar", plural: "bars", look: "gift",
    ideas: ["Free appetizer with your first order", "Buy one appetizer, get one free", "$10 off your first order of $25 or more", "Free chips and queso with any order"],
    rungs: [
      ["$3 off your order", "Free chips and queso", "A free side with any order"],
      ["A free appetizer", "15% off your tab", "$5 off your order"],
      ["$10 off your tab", "Two free appetizers", "20% off your tab"],
    ],
  },
  {
    id: "shop", name: "Shop", plural: "shops", look: "gift",
    ideas: ["$10 off your first purchase", "Free gift with any purchase", "25% off your first purchase", "$15 off $40 or more"],
    rungs: [
      ["A small free gift", "Free gift wrap", "$5 off $20 or more"],
      ["15% off your purchase", "$10 off $30 or more", "A free gift with any purchase"],
      ["$10 off $40 or more", "20% off your purchase", "$15 off $50 or more"],
    ],
  },
  {
    id: "games", name: "Games & entertainment", plural: "games and entertainment", look: "popcorn",
    ideas: ["Free entry to your first game night", "Free drink and snack with any game rental", "$10 off any game", "Free first hour of open play"],
    rungs: [
      ["Free snack with any game", "Free drink with any game", "$3 off any game rental"],
      ["15% off any purchase", "$5 off any game", "A free hour of open play"],
      ["A free game rental", "Free game night entry for two", "$15 off any game"],
    ],
  },
  {
    id: "fitness", name: "Fitness", plural: "gyms and studios", look: "heart",
    ideas: ["Your first class free", "A free week pass", "A free class for you and a friend", "50% off your first class pack"],
    rungs: [
      ["A free guest pass for a friend", "A free drink after class", "A free extra class"],
      ["20% off a class pack", "A free week for a friend", "$10 off a class pack"],
      ["A free personal training session", "25% off your first month", "A free pack of 3 classes"],
    ],
  },
  {
    id: "beauty", name: "Beauty & services", plural: "salons and services", look: "heart",
    ideas: ["$20 off your first visit", "A free add-on with any service", "25% off your first service", "A free consultation and $10 off"],
    rungs: [
      ["A free add-on", "$5 off any service", "A free sample set"],
      ["20% off a service", "$10 off any service", "A free upgrade to a deluxe service"],
      ["$15 off your next visit", "25% off any service", "A free express service"],
    ],
  },
  {
    id: "other", name: "Other", plural: "local businesses", look: "gift",
    ideas: ["$10 off your first visit", "A free extra with your first order", "25% off your first visit", "Buy one, get one free on your first visit"],
    rungs: [
      ["10% off", "A free extra with your order", "$5 off $25 or more"],
      ["15% off", "$10 off $40 or more", "A free gift"],
      ["20% off", "$15 off $50 or more", "A free item under $15"],
    ],
  },
];

export const priceLevels: { id: PriceLevel; name: string }[] = [
  { id: "low", name: "Under $10" },
  { id: "mid", name: "$10 to $25" },
  { id: "high", name: "Over $25" },
];

export function businessType(id: BusinessTypeId | null): BusinessType {
  return businessTypes.find((t) => t.id === id) ?? businessTypes[businessTypes.length - 1];
}

/** The steps: 0 is the welcome, 1 to 5 the setup, 6 the end. */
export type SetupStep = 0 | 1 | 2 | 3 | 4 | 5 | 6;
export const stepNames = ["", "Your business", "Your welcome deal", "Bring them back", "Your counter card", "Go live"];

/** Everything the setup has asked so far. Kept in the database between visits. */
export type SetupDraft = {
  v: 1;
  step: SetupStep;
  name: string;
  adult: boolean;
  type: BusinessTypeId | null;
  priceLevel: PriceLevel | null;
  address: string;
  lat: number | null;
  lng: number | null;
  about: string;
  /** Which three ideas show: the first is ideas[offset]. */
  offset: number;
  pick: number;
  /** What the business typed over the picked idea, or null for the idea itself. */
  dealTitle: string | null;
  terms: string;
  spread: boolean;
  spreadCount: number;
  /** Where each extra pin goes, placed on the setup's map; null until it's placed. */
  spots: (LngLat | null)[];
  ladderOn: boolean;
  /** Levels after the welcome deal: visits 2, 3, ... */
  levels: number;
  /** Which idea each level shows, and what the business typed over it (null: the idea). */
  rung: number[];
  ladderEdits: (string | null)[];
  passOn: boolean;
  passCount: number;
  /** The last level comes again each time a regular redeems it. */
  repeatLast: boolean;
  /** The last level loses value over time: worth lastValue dollars, less lastDecayPercent every lastDecayDays. */
  lastDecay: boolean;
  lastValue: string;
  lastDecayPercent: number;
  lastDecayDays: number;
};

export const SPREAD_MAX = 10;
export const PASS_MAX = 3;
export { MAX_LEVELS };

export function newDraft(name: string | null): SetupDraft {
  return {
    v: 1,
    step: 0,
    name: name ?? "",
    adult: false,
    type: null,
    priceLevel: null,
    address: "",
    lat: null,
    lng: null,
    about: "",
    offset: 0,
    pick: 0,
    dealTitle: null,
    terms: "First visit only. One per person.",
    spread: false,
    spreadCount: 3,
    spots: [],
    ladderOn: true,
    levels: 3,
    rung: [0, 0, 0],
    ladderEdits: [null, null, null],
    passOn: true,
    passCount: 1,
    repeatLast: false,
    lastDecay: false,
    lastValue: "",
    lastDecayPercent: 10,
    lastDecayDays: 7,
  };
}

/** A draft read back from the database, filled in with today's defaults. */
export function draftFrom(saved: unknown, name: string | null): SetupDraft {
  const base = newDraft(name);
  if (!saved || typeof saved !== "object" || (saved as { v?: number }).v !== 1) return base;
  const draft = { ...base, ...(saved as Partial<SetupDraft>) };
  if (!businessTypes.some((t) => t.id === draft.type)) draft.type = null;
  draft.step = (Math.min(Math.max(Number(draft.step) || 0, 0), 5) as SetupStep);
  draft.spots = Array.isArray(draft.spots) ? draft.spots.map(spotFrom) : [];
  return withLevels(draft, Math.min(Math.max(Number(draft.levels) || 3, 1), MAX_LEVELS));
}

function spotFrom(saved: unknown): LngLat | null {
  const at = saved as Partial<LngLat> | null;
  return at && Number.isFinite(at.lat) && Number.isFinite(at.lng) ? { lat: Number(at.lat), lng: Number(at.lng) } : null;
}

/** One spot for each extra pin, null where it isn't placed yet. */
export function extraSpots(draft: SetupDraft): (LngLat | null)[] {
  return Array.from({ length: draft.spreadCount }, (_, i) => draft.spots[i] ?? null);
}

/** What's wrong with the extra pins' spots, if anything. */
export function spotsProblem(draft: SetupDraft): string | null {
  if (!draft.spread || draft.lat === null || draft.lng === null) return null;
  const door = { lat: draft.lat, lng: draft.lng };
  const spots = extraSpots(draft);
  const open = spots.findIndex((at) => at === null);
  if (open >= 0) return `Place pin ${open + 1} on the map, or choose fewer pins.`;
  const far = spots.findIndex((at) => at !== null && metresBetween(door, at) > WALK_M);
  if (far >= 0) return `Pin ${far + 1} is more than a 10-minute walk from your door. Move it closer.`;
  return null;
}

/** The draft with this many levels: new ones start with their own idea, removed ones go. */
export function withLevels(draft: SetupDraft, levels: number): SetupDraft {
  const rung = Array.from({ length: levels }, (_, i) => draft.rung[i] ?? 0);
  const ladderEdits = Array.from({ length: levels }, (_, i) => draft.ladderEdits[i] ?? null);
  return { ...draft, levels, rung, ladderEdits };
}

/** The ideas for a level: visits 2 and 3 have their own; later levels share the best ones. */
export function levelIdeas(draft: SetupDraft, level: number): string[] {
  const rungs = businessType(draft.type).rungs;
  return rungs[Math.min(level, rungs.length - 1)];
}

/** The last level's value in cents, when it loses value over time. */
export function lastValueCents(draft: SetupDraft): number | null {
  const dollars = Number(draft.lastValue.replace(/[$,\s]/g, ""));
  return draft.lastValue.trim() && Number.isFinite(dollars) && dollars > 0 ? Math.round(dollars * 100) : null;
}

/** The three ideas showing for the welcome deal. */
export function shownIdeas(draft: SetupDraft): string[] {
  const ideas = businessType(draft.type).ideas;
  return [0, 1, 2].map((i) => ideas[(draft.offset + i) % ideas.length]);
}

export function dealTitle(draft: SetupDraft): string {
  return draft.dealTitle ?? shownIdeas(draft)[draft.pick] ?? "";
}

/** What each level gives: visit 2, visit 3, and so on. */
export function ladderSteps(draft: SetupDraft): string[] {
  return Array.from({ length: draft.levels }, (_, i) => {
    const ideas = levelIdeas(draft, i);
    // Levels past the third share the best ideas, each starting on a different one.
    const start = Math.max(0, i - 2);
    return draft.ladderEdits[i] ?? ideas[((draft.rung[i] ?? 0) + start) % ideas.length];
  });
}

export type MyBusiness = {
  name: string | null;
  adultConfirmed: boolean;
  kind: "individual" | "business";
  type: BusinessTypeId | null;
  priceLevel: PriceLevel | null;
  address: string;
  lat: number | null;
  lng: number | null;
  about: string;
  timeZone: string | null;
  draft: unknown;
  setupDone: boolean;
  setupDoneAt: string | null;
  offers: number;
  welcomeOffers: number;
};

export type SetupResult = {
  drops: { id: string; review: "approved" | "pending" | "rejected"; lat: number; lng: number }[];
  counter: { id: string; name: string } | null;
  business: MyBusiness;
};

export function setupErrorText(error: { message?: string; code?: string; details?: string } | null): string {
  const message = error?.message ?? "";
  if (message.includes("spot_crowded")) {
    const pin = crowdedPin(error);
    return `${pin ? `Pin ${pin}'s spot` : "One pin's spot"} already has 20 or more pins within 100 m. Move it a little further away.`;
  }
  if (message.includes("plan_needed")) return "Putting deals on the map comes with the Business plan.";
  if (message.includes("setup_done")) return "This business is already set up. Change your deals and ladder from your business page.";
  if (message.includes("adult_needed")) return "Confirm you're 18 or older and allowed to post for this business.";
  if (message.includes("bad_name")) return "Give your business's name, up to 40 characters.";
  if (message.includes("bad_type")) return "Choose what kind of business it is.";
  if (message.includes("bad_location")) return "Find your address, or tap the map where your door is.";
  if (message.includes("deal_empty")) return "Say what your welcome deal gives, in up to 70 characters.";
  if (message.includes("bad_spread")) return `Place up to ${SPREAD_MAX} more pins, each on the map.`;
  if (message.includes("spot_too_far")) return "Each extra pin has to be within a 10-minute walk of your door.";
  if (message.includes("bad_pass_ons")) return `Each new customer can bring up to ${PASS_MAX} friends.`;
  if (message.includes("draft_too_big")) return "That's more than the setup can keep. Shorten what you've written.";
  return businessErrorText(error);
}

/** Which spots already have 20 public pins within 100 m, so a pin there couldn't go live. */
export async function crowdedSpots(spots: (LngLat | null)[]): Promise<boolean[]> {
  const client = browserClient();
  if (!client) return [];
  const { data, error } = await client.rpc("crowded_spots", { spots });
  return error || !Array.isArray(data) ? [] : (data as boolean[]);
}

/** The extra pin whose spot was too crowded to go live, if that's what went wrong. */
export function crowdedPin(error: { message?: string; details?: string } | null): number | null {
  if (!error?.message?.includes("spot_crowded")) return null;
  const pin = Number(error.details);
  return Number.isInteger(pin) && pin > 0 ? pin : null;
}

export async function myBusiness(): Promise<MyBusiness | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_business");
  if (error || !data) return null;
  return data as MyBusiness;
}

/** Keeps the answers so far. Failing quietly is fine: the next step tries again. */
export async function saveSetupDraft(draft: SetupDraft): Promise<void> {
  const client = browserClient();
  if (!client) return;
  await client.rpc("save_business_draft", { draft });
}

const round7 = (n: number) => Math.round(n * 1e7) / 1e7;

export async function finishSetup(
  draft: SetupDraft,
  timeZone: string,
): Promise<SetupResult | { error: string; crowdedPin?: number | null }> {
  const client = browserClient();
  if (!client) return { error: "The business setup isn't switched on here yet." };
  const steps = ladderSteps(draft).map((s) => s.trim());
  const decay = draft.lastDecay && lastValueCents(draft) !== null;
  const { data, error } = await client.rpc("finish_business_setup", {
    payload: {
      name: draft.name.trim(),
      adult: draft.adult,
      type: draft.type,
      priceLevel: draft.priceLevel,
      address: draft.address.trim(),
      lat: draft.lat,
      lng: draft.lng,
      about: draft.about.trim(),
      timeZone,
      deal: {
        title: dealTitle(draft).trim(),
        terms: draft.terms.trim(),
        spread: draft.spread ? draft.spreadCount : 0,
        spots: draft.spread ? extraSpots(draft).map((at) => at && { lat: round7(at.lat), lng: round7(at.lng) }) : [],
      },
      ladder: {
        on: draft.ladderOn,
        steps,
        passOns: draft.passOn ? draft.passCount : 0,
        repeatLast: draft.repeatLast,
        lastValueCents: decay ? lastValueCents(draft) : null,
        lastDecayPercent: decay ? draft.lastDecayPercent : 0,
        lastDecayDays: draft.lastDecayDays,
      },
    },
  });
  if (error || !data) return { error: setupErrorText(error), crowdedPin: crowdedPin(error) };
  return data as SetupResult;
}
