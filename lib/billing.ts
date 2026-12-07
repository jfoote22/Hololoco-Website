// Paying for Hololoco: $20 a month, or $0 a month plus $2 each time a customer comes back.
// Founding businesses (the first 20, from February 1) are free through March 31. Payment
// goes through Stripe Checkout, started by the billing Edge Function; until Stripe is set
// up, billing is closed and the page says so.

import { browserClient } from "@/lib/supabase/browser";
import { businessErrorText } from "@/lib/business";

export type BillingChoice = "monthly" | "per_return";

export type Billing = {
  open: boolean;
  choice: BillingChoice | null;
  status: "none" | "trialing" | "active" | "past_due" | "unpaid" | "canceled" | "incomplete";
  periodEnd: string | null;
  founding: boolean;
  freeUntil: string | null;
  foundingOpens: string;
  foundingUntil: string;
  foundingSpotsLeft: number;
  monthlyCents: number;
  returnCents: number;
  billReferredFirst: boolean;
  guaranteeMonths: number;
  guaranteeUsed: number;
  periodStart: string;
  returns: number;
  referredFirstVisits: number;
  estimateCents: number | null;
};

export const dollars = (cents: number) =>
  (cents / 100).toLocaleString("en-US", { style: "currency", currency: "USD", minimumFractionDigits: cents % 100 ? 2 : 0 });

export async function myBilling(): Promise<Billing | null> {
  const client = browserClient();
  if (!client) return null;
  const { data, error } = await client.rpc("my_billing");
  if (error) return null;
  return data as Billing;
}

export async function claimFoundingSpot(): Promise<Billing | { error: string }> {
  const client = browserClient();
  if (!client) return { error: "Billing isn't switched on here yet." };
  const { data, error } = await client.rpc("claim_founding_spot");
  if (error) return { error: businessErrorText(error) };
  return data as Billing;
}

/**
 * Moves a live plan to the other kind, straight away (Stripe's portal can't change a plan
 * that bills by use). Stripe credits or charges the difference on the next bill.
 */
export async function switchPlan(choice: BillingChoice): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Billing isn't switched on here yet.";
  const { data, error } = await client.functions.invoke("billing", { body: { action: "switch", choice } });
  if (error || data?.error) return (data?.error as string) ?? "Couldn't switch your plan. Try again in a moment.";
  return null;
}

/** Opens Stripe: Checkout to start a plan, or the billing portal for card, invoices and cancelling. */
export async function goToStripe(action: "checkout" | "portal", choice?: BillingChoice): Promise<string | null> {
  const client = browserClient();
  if (!client) return "Billing isn't switched on here yet.";
  const { data, error } = await client.functions.invoke("billing", {
    body: { action, choice, returnUrl: `${window.location.origin}/plan` },
  });
  if (error || !data?.url) return (data?.error as string) ?? "Couldn't reach the payment page. Try again in a moment.";
  window.location.assign(data.url as string);
  return null;
}
