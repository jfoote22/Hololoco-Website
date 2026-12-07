// A business's studio: counter cards (a QR code at the counter), the first-timer ladder
// (four coupons that bring a first-timer back three more times, plus pass-ons for friends),
// and the weekly count. The database enforces every rule; these call its functions.

import { browserClient } from "@/lib/supabase/browser";
import { errorText } from "@/lib/drops/mine";

const NOT_SET_UP = "The business studio isn't switched on here yet.";

/** The address printed as each counter card's QR code. */
export const siteOrigin = "https://www.hololoco.com";
export const counterUrl = (code: string) => `${siteOrigin}/c/${code}`;

export type Counter = {
  id: string;
  name: string;
  lat: number;
  lng: number;
  createdAt: string;
  scans: number;
  scansThisWeek: number;
  installs: number;
  redemptions: number;
};

export type LadderStep = {
  /** 1 is the welcome deal (the first visit); 2 to 11 are the levels that bring people back. */
  step: number;
  title: string;
  savings: string;
  terms: string;
  valueCents: number | null;
  look: string;
};

/** The welcome deal and 1 to 10 levels after it. */
export const MAX_LEVELS = 10;

export type Ladder = {
  active: boolean;
  validDays: number;
  waitHours: number;
  passOns: number;
  /** The last level comes again each time a regular redeems it. */
  repeatLast: boolean;
  /** The last level loses this much of its value every lastDecayDays days (0: never). Needs a value. */
  lastDecayPercent: number;
  lastDecayDays: number;
  steps: LadderStep[];
};

export type Week = {
  from: string;
  to: string;
  timeZone: string;
  newCustomers: number;
  visit2: number;
  visit3: number;
  visit4: number;
  moreVisits: number;
  referred: number;
  scanned: number;
  redemptions: number;
  passOnsGiven: number;
  passOnsRedeemed: number;
  scans: number;
  installs: number;
  customers: number;
  regulars: number;
  /** Chains of friends bringing friends, longest first: each a list of names. */
  chains: string[][];
  history: { from: string; newCustomers: number; returns: number }[];
};

type DbError = { message?: string; code?: string } | null;

export function businessErrorText(error: DbError): string {
  const message = error?.message ?? "";
  if (message.includes("plan_needed")) return "Counter cards and ladders come with the Business plan. Ask for it on Your plan.";
  if (message.includes("bad_name")) return "Give the card a name, like Front counter.";
  if (message.includes("bad_location")) return "Choose where the card stands.";
  if (message.includes("limit_counters")) return "That's 10 counter cards, the most there can be. Retire one first.";
  if (message.includes("counter_not_found")) return "That card isn't one of yours, or it's been retired.";
  if (message.includes("ladder_needs_four") || message.includes("ladder_steps"))
    return `A ladder has the welcome deal and 1 to ${MAX_LEVELS} levels after it.`;
  if (message.includes("decay_needs_value"))
    return "To lose value over time, the last level needs a value: say what it's worth in dollars.";
  if (message.includes("ladder_step_empty")) return "Give every visit a title and say what they get.";
  if (message.includes("no_links")) return "Coupons can't have web links in them.";
  if (message.includes("founding_not_open")) return "Founding spots open on February 1.";
  if (message.includes("founding_full")) return "All 20 founding spots are taken.";
  if (message.includes("founding_over")) return "The founding offer has ended.";
  return errorText(error);
}

export async function myCounters(): Promise<Counter[] | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_counters");
  if (error) return null;
  return (data ?? []) as Counter[];
}

export async function saveCounter(input: { id: string | null; name: string; lat: number; lng: number }): Promise<Counter | { error: string }> {
  const client = browserClient();
  if (!client) return { error: NOT_SET_UP };
  const { data, error } = await client.rpc("save_counter", { counter_id: input.id, name: input.name, lat: input.lat, lng: input.lng });
  if (error) return { error: businessErrorText(error) };
  return data as Counter;
}

export async function retireCounter(id: string): Promise<string | null> {
  const client = browserClient();
  if (!client) return NOT_SET_UP;
  const { error } = await client.rpc("retire_counter", { counter_id: id });
  return error ? businessErrorText(error) : null;
}

export async function myLadder(): Promise<Ladder | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_ladder");
  if (error) return null;
  return data as Ladder;
}

export async function saveLadder(ladder: Ladder): Promise<Ladder | { error: string }> {
  const client = browserClient();
  if (!client) return { error: NOT_SET_UP };
  const { data, error } = await client.rpc("save_ladder", { payload: ladder });
  if (error) return { error: businessErrorText(error) };
  return data as Ladder;
}

export async function businessWeek(weeksAgo = 0): Promise<Week | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("business_week", { weeks_ago: weeksAgo });
  if (error) return null;
  return data as Week;
}

export async function weeklyEmailOn(userId: string): Promise<boolean | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.from("profiles").select("weekly_email").eq("id", userId).maybeSingle();
  if (error || !data) return null;
  return data.weekly_email !== false;
}

export async function setWeeklyEmail(enabled: boolean): Promise<string | null> {
  const client = browserClient();
  if (!client) return NOT_SET_UP;
  const { error } = await client.rpc("set_weekly_email", { enabled });
  return error ? businessErrorText(error) : null;
}

/** The four steps a new ladder starts with, for the business to change. */
export const SAMPLE_LADDER: LadderStep[] = [
  { step: 1, title: "Your first visit", savings: "A free cookie with any drink", terms: "", valueCents: null, look: "gift" },
  { step: 2, title: "Come back", savings: "A free drink", terms: "", valueCents: null, look: "cup" },
  { step: 3, title: "Third visit", savings: "Half price on any lunch", terms: "", valueCents: null, look: "pizza" },
  { step: 4, title: "You're a regular", savings: "A free lunch", terms: "", valueCents: null, look: "star" },
];
