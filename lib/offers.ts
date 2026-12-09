// A business's saved offers (its bank of offers) and putting one on the map.
//
// A saved offer is what people get, the fine print and a few choices (worth, trading, how
// many each person can claim, look). It's made on the business page, with ideas for the
// kind of business, and put on the map as often as wanted: each time at one or more pins,
// at chosen times. The pins of one go count as one offer for each person.

import { errorText } from "@/lib/drops/mine";
import type { DropInput, Review, Timing } from "@/lib/drops/types";
import type { LngLat } from "@/lib/map/engine";
import { type BusinessTypeId, businessType } from "@/lib/setup";
import { browserClient } from "@/lib/supabase/browser";

/**
 * What kind of deal an offer is. It sets how rare the offer is, with no room for
 * interpretation: less than half off is common, half off or better uncommon, something free
 * rare, and free or off again and again epic. Legendary (mega prizes) isn't open.
 */
export type DealKind = "discount" | "half" | "free" | "repeat";
export type OfferClass = "common" | "uncommon" | "rare" | "epic";
export type Idea = { text: string; kind: DealKind };

export const dealKinds: { id: DealKind; name: string; example: string; rarity: OfferClass }[] = [
  { id: "discount", name: "Under half off", example: "$2 off a latte, 20% off a meal, $5 off $30", rarity: "common" },
  { id: "half", name: "Half off or better", example: "Buy one, get one; half-price drinks; second class free", rarity: "uncommon" },
  { id: "free", name: "Something free", example: "A free pastry, free entry, a free class", rarity: "rare" },
  { id: "repeat", name: "Again and again", example: "Free coffee for a month, 10% off every visit, a weekly free class", rarity: "epic" },
];

/** What each class means for the people who find it, and for quests. */
export const offerClasses: Record<OfferClass, { name: string; found: string; quests: string }> = {
  common: {
    name: "Common",
    found: "Seen often: most people nearby find it.",
    quests: "In quests, a first stop: where a quest starts.",
  },
  uncommon: {
    name: "Uncommon",
    found: "Seen less often, and it looks more special.",
    quests: "In quests, a stop along the way.",
  },
  rare: {
    name: "Rare",
    found: "Hard to find, and worth the trip.",
    quests: "In quests, the prize: the last stop, waiting for people who finish.",
  },
  epic: {
    name: "Epic",
    found: "Very hard to find. It comes back after each use, so whoever finds it becomes a regular.",
    quests: "Not in quests yet: people find it on their own.",
  },
};

export function dealClass(kind: DealKind): OfferClass {
  return dealKinds.find((k) => k.id === kind)?.rarity ?? "common";
}

export type SavedOffer = {
  id: string;
  savings: string;
  terms: string;
  valueCents: number | null;
  decayPercent: number;
  decayDays: number;
  perPerson: number;
  tradeable: boolean;
  objectId: string | null;
  dealKind: DealKind;
  rarity: OfferClass;
  /** Again and again: how many uses, or for how many days from collecting it. */
  repeatUses: number | null;
  repeatDays: number | null;
  /** A collected coupon is good for this many days, or until its value is almost gone. */
  validDays: number | null;
  expiresWithValue: boolean;
  updatedAt: string;
  /** Its pins on the map now (not paused), and its paused ones. */
  pins: number;
  pausedPins: number;
};

export type SavedOfferInput = Omit<SavedOffer, "id" | "updatedAt" | "pins" | "pausedPins" | "rarity"> & { id: string | null };

export const NEW_OFFER: SavedOfferInput = {
  id: null,
  savings: "",
  terms: "",
  valueCents: null,
  decayPercent: 0,
  decayDays: 7,
  perPerson: 1,
  tradeable: true,
  objectId: null,
  dealKind: "discount",
  repeatUses: null,
  repeatDays: null,
  validDays: 30,
  expiresWithValue: false,
};

/**
 * How many days until a value losing `percent` of its ORIGINAL value every `days` reaches $0:
 * $20 losing 25% a day is gone in 4 days.
 */
export function valueRunsOutDays(percent: number, days: number): number | null {
  if (percent <= 0 || percent > 100) return null;
  return days * Math.ceil(100 / percent);
}

/** What an offer is for: it sets when it's on the map, and the ideas shown. */
export type Goal = "slow" | "event" | "everyday";

export const goals: { id: Goal; name: string; line: string }[] = [
  {
    id: "slow",
    name: "Fill a slow time",
    line: "For the hours or days you'd like busier. It's on the map only then, so people come when you have room.",
  },
  {
    id: "event",
    name: "An event or one day",
    line: "A night, a sale or a special day. It's on the map from the start to the end.",
  },
  {
    id: "everyday",
    name: "An everyday deal",
    line: "On the map all the time, until you pause it.",
  },
];

/** When an offer for this goal is on the map, to start with. */
export function goalTiming(goal: Goal): Timing {
  if (goal === "everyday") return { kind: "always" };
  if (goal === "slow") return { kind: "weekly", blocks: [{ days: [1, 2, 3, 4], start: "14:00", end: "17:00" }] };
  // An event: this coming Saturday evening.
  const day = new Date();
  day.setDate(day.getDate() + ((6 - day.getDay() + 7) % 7 || 7));
  const date = `${day.getFullYear()}-${String(day.getMonth() + 1).padStart(2, "0")}-${String(day.getDate()).padStart(2, "0")}`;
  return { kind: "once", start: `${date}T18:00`, end: `${date}T21:00` };
}

/** Ideas for each kind of business and goal, each with its kind of deal. Each fits in 60 characters. */
const IDEAS: Record<BusinessTypeId, Record<Goal, Idea[]>> = {
  coffee: {
    slow: [{ text: "$1 off any drink, 2 to 5 pm", kind: "discount" }, { text: "Buy one drink, get one free on weekday afternoons", kind: "half" }, { text: "A free pastry with any drink, 2 to 5 pm", kind: "free" }, { text: "Half-price lattes after 2 pm", kind: "half" }],
    event: [{ text: "A free coffee at our open mic night", kind: "free" }, { text: "Half off any drink at our latte art night", kind: "half" }, { text: "A free cookie at our event", kind: "free" }],
    everyday: [{ text: "Buy one coffee, get one free", kind: "half" }, { text: "A free pastry with any drink", kind: "free" }, { text: "$1 off any drink", kind: "discount" }, { text: "A free coffee every day for a month", kind: "repeat" }],
  },
  restaurant: {
    slow: [{ text: "$5 off lunch, Monday to Thursday", kind: "discount" }, { text: "Half-price appetizers, 2 to 5 pm", kind: "half" }, { text: "A free dessert with any entrée, 2 to 5 pm", kind: "free" }],
    event: [{ text: "A free dessert at our tasting night", kind: "free" }, { text: "Half-price appetizers during the game", kind: "half" }, { text: "$5 off at our live music night", kind: "discount" }],
    everyday: [{ text: "A free appetizer with two entrées", kind: "free" }, { text: "Buy one entrée, get one free", kind: "half" }, { text: "$5 off a $25 order", kind: "discount" }, { text: "10% off every visit for a month", kind: "repeat" }],
  },
  bar: {
    slow: [{ text: "Two-for-one drinks, 4 to 6 pm", kind: "half" }, { text: "$2 off any drink before 7 pm", kind: "discount" }, { text: "A free snack with any drink on weeknights", kind: "free" }],
    event: [{ text: "A free drink at trivia night", kind: "free" }, { text: "Half off your first round at our show", kind: "half" }, { text: "$3 off during the game", kind: "discount" }],
    everyday: [{ text: "A free drink with any appetizer", kind: "free" }, { text: "Buy one drink, get one free", kind: "half" }, { text: "$3 off your first round", kind: "discount" }, { text: "A free drink every Friday for a month", kind: "repeat" }],
  },
  shop: {
    slow: [{ text: "15% off on weekday mornings", kind: "discount" }, { text: "Buy one, get one free, Monday to Thursday", kind: "half" }, { text: "A free gift with any purchase on weekdays", kind: "free" }],
    event: [{ text: "A free gift at our in-store event", kind: "free" }, { text: "Half off one item at our sale night", kind: "half" }, { text: "20% off at our launch party", kind: "discount" }],
    everyday: [{ text: "$10 off $50", kind: "discount" }, { text: "Buy one, get one free", kind: "half" }, { text: "A free gift with any purchase", kind: "free" }, { text: "10% off every visit for three months", kind: "repeat" }],
  },
  games: {
    slow: [{ text: "Half-price entry before 5 pm", kind: "half" }, { text: "A free game rental on weekday afternoons", kind: "free" }, { text: "$3 off entry, Monday to Thursday", kind: "discount" }],
    event: [{ text: "Free entry to game night", kind: "free" }, { text: "Two-for-one entry at our tournament", kind: "half" }, { text: "$5 off at our launch night", kind: "discount" }],
    everyday: [{ text: "Two-for-one entry", kind: "half" }, { text: "A free game rental with any drink", kind: "free" }, { text: "$5 off any game", kind: "discount" }, { text: "Free entry every week for a month", kind: "repeat" }],
  },
  fitness: {
    slow: [{ text: "A free midday class", kind: "free" }, { text: "Half off a day pass on weekday afternoons", kind: "half" }, { text: "$5 off midday classes", kind: "discount" }],
    event: [{ text: "A free class at our open house", kind: "free" }, { text: "Bring a friend free to our community workout", kind: "half" }, { text: "20% off sign-ups at our event", kind: "discount" }],
    everyday: [{ text: "Your first class free", kind: "free" }, { text: "Bring a friend free", kind: "half" }, { text: "$10 off a class pack", kind: "discount" }, { text: "A month of classes free", kind: "repeat" }],
  },
  beauty: {
    slow: [{ text: "$10 off weekday appointments", kind: "discount" }, { text: "Half off an add-on, Tuesday and Wednesday", kind: "half" }, { text: "A free hand massage with any midday service", kind: "free" }],
    event: [{ text: "A free mini treatment at our open house", kind: "free" }, { text: "Half off a service at our pop-up", kind: "half" }, { text: "20% off at our event", kind: "discount" }],
    everyday: [{ text: "A free add-on with any service", kind: "free" }, { text: "Half off your second service", kind: "half" }, { text: "$10 off any service", kind: "discount" }, { text: "10% off every visit for three months", kind: "repeat" }],
  },
  other: {
    slow: [{ text: "$5 off on weekday afternoons", kind: "discount" }, { text: "Two-for-one on weekday mornings", kind: "half" }, { text: "A free extra on our slow days", kind: "free" }],
    event: [{ text: "A free treat at our event", kind: "free" }, { text: "Free entry to our open house", kind: "free" }, { text: "Half off at our event", kind: "half" }],
    everyday: [{ text: "$5 off any order", kind: "discount" }, { text: "Buy one, get one free", kind: "half" }, { text: "A free extra with any order", kind: "free" }, { text: "10% off every visit for a month", kind: "repeat" }],
  },
};

/** Three ideas, starting at `offset`; without a goal, a mix of all three. */
export function offerIdeas(type: BusinessTypeId | null, goal: Goal | null, offset: number): Idea[] {
  const byGoal = IDEAS[type ?? "other"];
  const pool = goal
    ? byGoal[goal]
    : [0, 1, 2, 3].flatMap((i) => [byGoal.everyday[i], byGoal.slow[i], byGoal.event[i]]).filter(Boolean);
  return [0, 1, 2].map((i) => pool[(offset + i) % pool.length]);
}

export function ideaCount(type: BusinessTypeId | null, goal: Goal | null): number {
  const byGoal = IDEAS[type ?? "other"];
  return goal ? byGoal[goal].length : byGoal.everyday.length + byGoal.slow.length + byGoal.event.length;
}

/** The offer category and look that go with a kind of business (as the setup uses). */
export function businessCategory(type: BusinessTypeId | null): string {
  const map: Record<BusinessTypeId, string> = {
    coffee: "coffee",
    restaurant: "food",
    bar: "drinks",
    shop: "shopping",
    games: "fun",
    fitness: "fitness",
    beauty: "beauty",
    other: "other",
  };
  return map[type ?? "other"];
}

export function offerLook(offer: { objectId: string | null }, type: BusinessTypeId | null): string {
  return offer.objectId ?? businessType(type).look;
}

/** "$12", or "$12.50". */
export function dollars(cents: number): string {
  return `$${(cents / 100).toFixed(2).replace(/\.00$/, "")}`;
}

export function offerErrorText(error: { message?: string; code?: string; details?: string } | null): string {
  const message = error?.message ?? "";
  if (message.includes("plan_needed")) return "Saving offers comes with the Business plan. Ask for it on Your plan.";
  if (message.includes("limit_saved_offers")) return "That's 100 saved offers, the most there can be. Delete one first.";
  if (message.includes("offer_incomplete")) return "Say what people get, in up to 60 characters.";
  if (message.includes("not_found")) return "That offer isn't one of yours anymore. Reload the page.";
  if (message.includes("expiry_needs_decay")) return "To run out with its value, say what it's worth and how fast it loses value.";
  if (message.includes("popup_incomplete")) return "Say how long each pop-up lasts and how many times a day.";
  if (message.includes("repeat_needs_limit")) return "Say how many times it comes back, or for how many days.";
  if (message.includes("spot_too_far")) return "Pins go within 25 km of your door, in your own city.";
  if (message.includes("spot_crowded")) {
    const pin = Number(error?.details);
    return `${Number.isInteger(pin) && pin > 0 ? `Pin ${pin}'s spot` : "One pin's spot"} already has 20 or more pins within 100 m. Move it a little further away.`;
  }
  return errorText(error);
}

export async function mySavedOffers(): Promise<SavedOffer[] | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_saved_offers");
  return error || !Array.isArray(data) ? null : (data as SavedOffer[]);
}

export async function saveOffer(offer: SavedOfferInput): Promise<SavedOffer | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Saving offers isn't switched on here yet." };
  const decay = offer.valueCents !== null ? offer.decayPercent : 0;
  const { data, error } = await client.rpc("save_offer", {
    offer: { ...offer, savings: offer.savings.trim(), terms: offer.terms.trim(), decayPercent: decay },
  });
  if (error || !data) return { error: offerErrorText(error) };
  return data as SavedOffer;
}

/** All of a saved offer's pins off, or back on. */
export async function setOfferPaused(id: string, paused: boolean): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Saving offers isn't switched on here yet.";
  const { error } = await client.rpc("set_offer_paused", { saved_offer: id, paused });
  return error ? offerErrorText(error) : null;
}

export async function deleteSavedOffer(id: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Saving offers isn't switched on here yet.";
  const { error } = await client.rpc("delete_saved_offer", { offer_id: id });
  return error ? offerErrorText(error) : null;
}

export type PlacedPin = { id: string; review: Review; lat: number; lng: number };

/**
 * Puts an offer on the map at each spot in one go, sharing out `total` between them (the
 * first pins get any left over). A crowded spot comes back as its number.
 */
export async function putOfferOnMap(
  drop: DropInput,
  spots: LngLat[],
  total: number,
  savedOffer: string | null,
): Promise<PlacedPin[] | { error: string; crowdedPin: number | null }> {
  const client = browserClient();
  if (!client) return { error: "Adding to the map isn't switched on here yet.", crowdedPin: null };
  const each = Math.floor(total / spots.length);
  const extra = total % spots.length;
  const round = (n: number) => Math.round(n * 1e7) / 1e7;
  const { data, error } = await client.rpc("save_offer_pins", {
    drop,
    spots: spots.map((at, i) => ({ lat: round(at.lat), lng: round(at.lng), quantity: each + (i < extra ? 1 : 0) })),
    saved_offer: savedOffer,
  });
  if (error || !Array.isArray(data)) {
    const pin = error?.message?.includes("spot_crowded") ? Number(error.details) : NaN;
    return { error: offerErrorText(error), crowdedPin: Number.isInteger(pin) && pin > 0 ? pin : null };
  }
  return data as PlacedPin[];
}
