// HOLOLOCO Lyte: the thin build. The player side is the app's map, Saved list, Redeem and
// Share; the website keeps the business tools and drops the player-only pages (see
// docs/lyte-gates.md). These call the lyte_* database functions.

import { browserClient } from "@/lib/supabase/browser";
import { businessErrorText } from "@/lib/business";

/** The thin build. False brings back the website's player pages (Collections, Hunts, looks). */
export const LYTE = true;

export type LyteStats = {
  days: number;
  total: number;
  new: number;
  returning: number;
  byScan: number;
  byCode: number;
  fromShares: number;
  fromBlasts: number;
  saves: number;
  offers: { title: string; total: number; new: number; returning: number }[];
  timeline: { day: string; new: number; returning: number }[];
  blasts: Blast[];
  nextBlastAt: string | null;
  shares: { links: number; opens: number; friendsCame: number; thanksGiven: number };
};

export type Blast = {
  id: number;
  title: string;
  savings: string;
  hours: 24 | 48 | 72;
  audience: "redeemed" | "saved";
  sent: number;
  createdAt: string;
  endsAt: string;
  redeemed: number;
};

export type Thanks = {
  hasLadder: boolean;
  on: boolean;
  title: string | null;
  savings: string | null;
  terms: string | null;
  valueCents: number | null;
};

export type SharedDeal = {
  code: string;
  dropId: string;
  from: string;
  drop: {
    id: string;
    title: string;
    description?: string;
    placement: { lat: number; lng: number };
    owner: { name: string };
    offer?: { savings?: string | null; terms?: string | null } | null;
  } | null;
};

const NOT_SET_UP = "Hololoco isn't switched on here yet.";

const blastWords: Record<string, string> = {
  blast_too_soon: "One blast every three days. You can send the next one later.",
  blast_bad: "A blast lasts 24, 48 or 72 hours.",
  blast_savings: "Say what people get.",
  thanks_savings: "Say what the thank-you coupon gives.",
  ladder_needed: "Set up your first-timer ladder first.",
};

function words(error: { message?: string }): string {
  const code = (error.message ?? "").trim();
  return blastWords[code] ?? businessErrorText(error as never);
}

export async function businessStats(days = 30): Promise<LyteStats | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("lyte_business_stats", { days });
  if (error || !data) return null;
  return data as LyteStats;
}

export async function sendBlast(input: {
  title: string;
  savings: string;
  terms: string;
  valueCents: number | null;
  hours: 24 | 48 | 72;
  audience: "redeemed" | "saved";
}): Promise<{ sent: number; endsAt: string } | { error: string }> {
  const client = browserClient();
  if (!client) return { error: NOT_SET_UP };
  const { data, error } = await client.rpc("lyte_send_blast", { payload: input });
  if (error) return { error: words(error) };
  return data as { sent: number; endsAt: string };
}

export async function myThanks(): Promise<Thanks | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("lyte_thanks");
  if (error || !data) return null;
  return data as Thanks;
}

export async function saveThanks(input: {
  on: boolean;
  title: string;
  savings: string;
  terms: string;
  valueCents: number | null;
}): Promise<{ error: string } | null> {
  const client = browserClient();
  if (!client) return { error: NOT_SET_UP };
  const { error } = await client.rpc("lyte_save_thanks", { payload: input });
  return error ? { error: words(error) } : null;
}

/** Each counter card's 6-digit backup code, by card id. */
export async function counterCodes(): Promise<Record<string, string>> {
  const client = browserClient();
  if (!client) return {};
  const { data, error } = await client.rpc("lyte_counter_codes");
  if (error || !data) return {};
  return data as Record<string, string>;
}

/** "123 456": easier to read off a card. */
export const spacedCode = (code: string) => `${code.slice(0, 3)} ${code.slice(3)}`;
