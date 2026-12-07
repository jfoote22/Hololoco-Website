// The stripe-webhook Edge Function: what Stripe tells Hololoco about a business's billing.
//
//   checkout.session.completed, customer.subscription.created / updated / deleted
//       Keep public.billing in step (plan choice, status, period end) and the account's
//       Business plan on while the subscription is live. Events can arrive out of order, so
//       the subscription is read fresh from Stripe rather than taken from the event.
//   invoice.created
//       The guarantee: on the monthly plan, a month with no return visits is free, for the
//       first months of a subscription (private.settings 'guarantee_months', 3). It's applied
//       as the guarantee coupon on the draft invoice, once per invoice.
//
// Stripe signs every call; anything without a good signature is refused.
// Secrets: STRIPE_SECRET_KEY, STRIPE_WEBHOOK_SECRET (the endpoint's whsec_… secret).

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import postgres from "https://deno.land/x/postgresjs@v3.4.5/mod.js";
import { GUARANTEE_COUPON, PRICE_MONTHLY, PRICE_PER_RETURN, stripe, verifySignature } from "../_shared/stripe.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

type Sub = {
  id: string;
  customer: string;
  status: string;
  metadata?: Record<string, string>;
  start_date?: number;
  current_period_end?: number;
  items?: { data: { current_period_end?: number; price?: { lookup_key?: string | null } }[] };
};

Deno.serve(async (req) => {
  if (req.method !== "POST") return reply({ error: "post_only" }, 405);
  const secret = Deno.env.get("STRIPE_WEBHOOK_SECRET");
  if (!secret) return reply({ error: "not_configured" }, 503);
  const body = await req.text();
  if (!(await verifySignature(body, req.headers.get("Stripe-Signature"), secret))) return reply({ error: "bad_signature" }, 400);
  const event = JSON.parse(body) as { id: string; type: string; data: { object: Record<string, unknown> } };
  try {
    const obj = event.data.object;
    if (event.type === "checkout.session.completed") await checkoutDone(obj);
    else if (event.type.startsWith("customer.subscription.")) await subscriptionChanged(await latest(obj as unknown as Sub));
    else if (event.type === "invoice.created") await guarantee(obj);
    return reply({ received: true });
  } catch (error) {
    console.error(`stripe-webhook ${event.type} ${event.id} failed: ${error instanceof Error ? error.message : error}`);
    // Stripe tries again later.
    return reply({ error: "failed" }, 500);
  }
});

/** The subscription as Stripe has it now (an older event can arrive after a newer one). */
async function latest(sub: Sub): Promise<Sub> {
  try {
    return await stripe<Sub>("GET", `subscriptions/${sub.id}`);
  } catch {
    return sub;
  }
}

async function checkoutDone(session: Record<string, unknown>) {
  const business = (session.client_reference_id ?? (session.metadata as Record<string, string>)?.business_id) as string | undefined;
  if (!business || typeof session.subscription !== "string") return;
  const sub = await stripe<Sub>("GET", `subscriptions/${session.subscription}`);
  await subscriptionChanged({ ...sub, metadata: { ...sub.metadata, business_id: business } });
}

async function subscriptionChanged(sub: Sub) {
  const [row] = sub.metadata?.business_id
    ? await sql`select business_id from public.billing where business_id = ${sub.metadata.business_id}::uuid`
    : await sql`select business_id from public.billing where stripe_customer = ${sub.customer}`;
  const business = row?.business_id ?? sub.metadata?.business_id;
  if (!business) {
    console.warn(`subscription ${sub.id}: no business for customer ${sub.customer}`);
    return;
  }
  const item = sub.items?.data[0];
  const lookup = item?.price?.lookup_key;
  const choice = lookup === PRICE_MONTHLY ? "monthly" : lookup === PRICE_PER_RETURN ? "per_return" : null;
  const end = item?.current_period_end ?? sub.current_period_end ?? null;
  const known = ["trialing", "active", "past_due", "unpaid", "canceled", "incomplete"];
  const status = known.includes(sub.status) ? sub.status : sub.status === "incomplete_expired" ? "canceled" : "incomplete";
  const live = ["trialing", "active", "past_due"].includes(status);
  await sql.begin(async (tx) => {
    await tx`insert into public.billing (business_id, choice, stripe_customer, stripe_subscription, status, period_end)
             values (${business}, ${choice}, ${sub.customer}, ${sub.id}, ${status}, ${end ? new Date(end * 1000) : null})
             on conflict (business_id) do update set choice = coalesce(excluded.choice, public.billing.choice),
               stripe_customer = excluded.stripe_customer, stripe_subscription = excluded.stripe_subscription,
               status = excluded.status, period_end = excluded.period_end, updated_at = now()`;
    // The Business plan lasts while it's paid for, with a few days' grace for a late card.
    await tx`select set_config('hololoco.system', 'on', true)`;
    if (live && end) {
      await tx`update public.profiles set plan = 'business', plan_until = ${new Date((end + 3 * 86400) * 1000)}
               where id = ${business} and (plan in ('free', 'business') or plan is null)`;
    } else if (status === "canceled") {
      await tx`update public.profiles set plan_until = least(coalesce(plan_until, now()), now() + interval '1 day')
               where id = ${business} and plan = 'business'`;
    }
  });
}

/** The guarantee: a monthly invoice with no return visits that month is made free. */
async function guarantee(invoice: Record<string, unknown>) {
  if (invoice.status !== "draft" || invoice.billing_reason !== "subscription_cycle") return;
  const customer = invoice.customer as string;
  const [b] = await sql`select b.business_id, b.choice, b.guarantee_used,
                               (select value::int from private.settings where name = 'guarantee_months') as months
                        from public.billing b where b.stripe_customer = ${customer}`;
  if (!b || b.choice !== "monthly" || b.guarantee_used >= (b.months ?? 3)) return;
  // Only the first paid months: count the monthly invoices before this one.
  const earlier = await stripe<{ data: { billing_reason?: string; status?: string }[] }>("GET", "invoices", { customer, limit: 24 });
  const cycles = earlier.data.filter((i) => i.billing_reason === "subscription_cycle" && i.status !== "draft").length;
  if (cycles >= (b.months ?? 3)) return;
  const start = Number(invoice.period_start) * 1000;
  const end = Number(invoice.period_end) * 1000;
  const [r] = await sql`select count(*)::int as returns from public.billing_events
                        where business_id = ${b.business_id} and kind = 'return'
                          and at >= ${new Date(start)} and at < ${new Date(end)}`;
  if (r.returns > 0) return;
  // A discount rather than a negative line: an invoice that works out sales tax can't take one.
  await stripe("POST", `invoices/${invoice.id}`, { discounts: [{ coupon: GUARANTEE_COUPON }] }, `guarantee-${invoice.id}`);
  await sql`update public.billing set guarantee_used = guarantee_used + 1, updated_at = now() where business_id = ${b.business_id}`;
}
