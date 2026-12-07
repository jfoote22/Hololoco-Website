// The billing Edge Function: paying for Hololoco through Stripe.
//
//   { action: "checkout", choice: "monthly" | "per_return", returnUrl }  (signed in)
//       Starts Stripe Checkout for the business's plan. A founding business starts with
//       a free trial until its founding spot ends.
//       Sales tax is added once Stripe Tax is set up (see taxReady).
//   { action: "switch", choice }  (signed in)
//       Moves a live subscription to the other plan. Stripe's portal can't change a
//       subscription that bills by use, so this does it. Stripe credits or charges the
//       difference on the next bill.
//   { action: "portal", returnUrl }  (signed in)
//       Stripe's billing portal: card, invoices, address, cancel at the end of the period.
//   { action: "setup" }
//       Makes what Stripe needs if it's missing: the product, the meter, the two prices, the
//       guarantee's coupon and the portal's settings. Anyone may call it: it only ever adds
//       what isn't there, at the prices in private.settings.
//   { action: "sync" }  (the database's daily job)
//       Sends return visits to Stripe's meter for businesses paying per return. Each
//       event goes once (marked sent, and Stripe drops repeats by identifier), so an
//       extra call does nothing.
//
// Secrets: STRIPE_SECRET_KEY. Until it's set, every action answers that billing isn't
// open. SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_DB_URL are every Edge Function's own.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import postgres from "https://deno.land/x/postgresjs@v3.4.5/mod.js";
import {
  GUARANTEE_COUPON, METER_EVENT, PRICE_MONTHLY, PRICE_PER_RETURN, priceByLookup, stripe, stripeKey, StripeError, TAX_CODE, taxReady,
} from "../_shared/stripe.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

/** Where Stripe may send people back to: Hololoco's own sites only. */
function safeReturn(url: unknown): string {
  const fallback = "https://www.hololoco.com/plan";
  if (typeof url !== "string") return fallback;
  try {
    const u = new URL(url);
    const ok = u.hostname === "hololoco.com" || u.hostname.endsWith(".hololoco.com") || u.hostname === "localhost"
      || u.hostname.endsWith(".vercel.app");
    return ok ? u.toString() : fallback;
  } catch {
    return fallback;
  }
}

/** The signed-in person, from their access token. */
async function user(req: Request): Promise<{ id: string; email: string | null } | null> {
  const auth = req.headers.get("Authorization");
  if (!auth?.startsWith("Bearer ")) return null;
  const res = await fetch(`${Deno.env.get("SUPABASE_URL")}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: Deno.env.get("SUPABASE_ANON_KEY")! },
  });
  if (!res.ok) return null;
  const u = await res.json();
  return typeof u?.id === "string" ? { id: u.id, email: u.email ?? null } : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return reply({ error: "post_only" }, 405);
  let body: Record<string, unknown> = {};
  try {
    body = await req.json();
  } catch {
    // Not JSON: answered below.
  }
  try {
    if (body.action === "sync") return reply(await sync());
    if (!stripeKey()) return reply({ error: "Card payments aren't open yet." }, 503);
    if (body.action === "setup") return reply(await setup());
    const me = await user(req);
    if (!me) return reply({ error: "Sign in first." }, 401);
    if (body.action === "checkout") return reply(await checkout(me, body.choice, safeReturn(body.returnUrl)));
    if (body.action === "switch") return reply(await switchPlan(me, body.choice));
    if (body.action === "portal") return reply(await portal(me, safeReturn(body.returnUrl)));
    return reply({ error: "bad_request" }, 400);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`billing ${String(body.action)} failed: ${message}`);
    return reply({ error: error instanceof StripeError && error.status < 500 ? message : "Billing had a problem. Try again in a moment." }, 500);
  }
});

/** The business's Stripe customer, made the first time. */
async function customerFor(me: { id: string; email: string | null }): Promise<string> {
  const [row] = await sql`select b.stripe_customer, p.display_name from public.profiles p
                          left join public.billing b on b.business_id = p.id where p.id = ${me.id}`;
  if (row?.stripe_customer) return row.stripe_customer;
  const customer = await stripe<{ id: string }>("POST", "customers", {
    email: me.email ?? undefined,
    name: row?.display_name ?? undefined,
    metadata: { business_id: me.id },
  }, `customer-${me.id}`);
  await sql`insert into public.billing (business_id, stripe_customer) values (${me.id}, ${customer.id})
            on conflict (business_id) do update set stripe_customer = excluded.stripe_customer, updated_at = now()`;
  return customer.id;
}

const LIVE = ["trialing", "active", "past_due"];

async function checkout(me: { id: string; email: string | null }, choice: unknown, returnUrl: string) {
  if (choice !== "monthly" && choice !== "per_return") return { error: "Choose a plan." };
  const [b] = await sql`select free_until, status, stripe_subscription from public.billing where business_id = ${me.id}`;
  // One subscription per business: a second Checkout would bill twice.
  if (b?.stripe_subscription && LIVE.includes(b.status)) return { error: "You already have a plan. Switch it or use Manage billing." };
  const price = await priceByLookup(choice === "monthly" ? PRICE_MONTHLY : PRICE_PER_RETURN);
  if (!price) return { error: "Billing isn't set up in Stripe yet." };
  const customer = await customerFor(me);
  // A founding business pays nothing until its spot ends (Stripe needs a trial of 2+ days).
  const freeUntil = b?.free_until ? Math.floor(new Date(b.free_until).getTime() / 1000) : 0;
  const trialEnd = freeUntil > Date.now() / 1000 + 2 * 86400 ? freeUntil : undefined;
  const tax = await taxReady();
  const session = await stripe<{ url: string }>("POST", "checkout/sessions", {
    mode: "subscription",
    customer,
    client_reference_id: me.id,
    line_items: [price.recurring?.usage_type === "metered" ? { price: price.id } : { price: price.id, quantity: 1 }],
    subscription_data: { metadata: { business_id: me.id, choice }, trial_end: trialEnd },
    metadata: { business_id: me.id, choice },
    // The business's address goes on its invoices, and is where sales tax is worked out from.
    billing_address_collection: "required",
    customer_update: { address: "auto", name: "auto" },
    automatic_tax: tax ? { enabled: true } : undefined,
    success_url: `${returnUrl}${returnUrl.includes("?") ? "&" : "?"}billing=done`,
    cancel_url: returnUrl,
  });
  return { url: session.url };
}

type Subscription = {
  id: string;
  status: string;
  items: { data: { id: string; price: { id: string; recurring?: { usage_type?: string } | null } }[] };
};

/**
 * Moves a live subscription to the other plan, straight away. The old item goes and the new
 * one comes in (a flat price and a metered price can't share an item). Stripe bills any
 * return visits so far, and credits or charges the rest of the month, on the next bill.
 */
async function switchPlan(me: { id: string }, choice: unknown) {
  if (choice !== "monthly" && choice !== "per_return") return { error: "Choose a plan." };
  const [b] = await sql`select stripe_subscription, status from public.billing where business_id = ${me.id}`;
  if (!b?.stripe_subscription || !LIVE.includes(b.status)) return { error: "Start a plan first." };
  const target = await priceByLookup(choice === "monthly" ? PRICE_MONTHLY : PRICE_PER_RETURN);
  if (!target) return { error: "Billing isn't set up in Stripe yet." };
  const sub = await stripe<Subscription>("GET", `subscriptions/${b.stripe_subscription}`);
  const current = sub.items.data[0];
  if (current?.price.id === target.id) return { choice };
  const metered = target.recurring?.usage_type === "metered";
  await stripe("POST", `subscriptions/${sub.id}`, {
    items: [
      ...(current ? [{ id: current.id, deleted: true }] : []),
      metered ? { price: target.id } : { price: target.id, quantity: 1 },
    ],
    proration_behavior: "create_prorations",
    metadata: { choice },
  }, `switch-${sub.id}-${current?.id ?? "none"}-${target.id}`);
  await sql`update public.billing set choice = ${choice}, updated_at = now() where business_id = ${me.id}`;
  return { choice };
}

/** The portal settings that setup made: card, invoices, address, cancel at the period's end. */
async function portalConfiguration(): Promise<string | undefined> {
  const list = await stripe<{ data: { id: string; metadata?: Record<string, string> }[] }>(
    "GET", "billing_portal/configurations", { active: true, limit: 100 },
  );
  return list.data.find((c) => c.metadata?.hololoco === "portal")?.id;
}

async function portal(me: { id: string; email: string | null }, returnUrl: string) {
  const customer = await customerFor(me);
  const configuration = await portalConfiguration();
  const session = await stripe<{ url: string }>("POST", "billing_portal/sessions", { customer, return_url: returnUrl, configuration });
  return { url: session.url };
}

/** Everything Stripe needs from Hololoco, made if it isn't there yet. */
async function setup() {
  const settings = Object.fromEntries(
    (await sql`select name, value from private.settings where name in ('monthly_cents', 'return_cents')`).map((r) => [r.name, Number(r.value)]),
  );
  const made: string[] = [];
  let monthly = await priceByLookup(PRICE_MONTHLY);
  let perReturn = await priceByLookup(PRICE_PER_RETURN);

  if (!monthly || !perReturn) {
    const products = await stripe<{ data: { id: string }[] }>("GET", "products/search", { query: "metadata['hololoco']:'business'" });
    const product = products.data[0] ?? (await stripe<{ id: string }>("POST", "products", {
      name: "Hololoco Business",
      description: "Offers, counter cards, the first-timer ladder and the weekly count.",
      tax_code: TAX_CODE,
      metadata: { hololoco: "business" },
    }));
    if (!products.data[0]) made.push(`product ${product.id}`);

    // Prices are before tax: Stripe adds sales tax on top where Hololoco is registered.
    if (!monthly) {
      monthly = await stripe("POST", "prices", {
        product: product.id, currency: "usd", unit_amount: settings.monthly_cents ?? 2000, tax_behavior: "exclusive",
        recurring: { interval: "month" }, lookup_key: PRICE_MONTHLY, nickname: "Monthly",
      });
      made.push(`monthly price ${monthly!.id}`);
    }
    if (!perReturn) {
      const meters = await stripe<{ data: { id: string; event_name: string; status: string }[] }>("GET", "billing/meters", { limit: 100 });
      let meter = meters.data.find((m) => m.event_name === METER_EVENT && m.status === "active");
      if (!meter) {
        meter = await stripe("POST", "billing/meters", {
          display_name: "Return visits",
          event_name: METER_EVENT,
          default_aggregation: { formula: "sum" },
          customer_mapping: { event_payload_key: "stripe_customer_id", type: "by_id" },
          value_settings: { event_payload_key: "value" },
        });
        made.push(`meter ${meter!.id}`);
      }
      perReturn = await stripe("POST", "prices", {
        product: product.id, currency: "usd", unit_amount: settings.return_cents ?? 200, tax_behavior: "exclusive",
        recurring: { interval: "month", usage_type: "metered", meter: meter!.id },
        lookup_key: PRICE_PER_RETURN, nickname: "Per return visit",
      });
      made.push(`per-return price ${perReturn!.id}`);
    }
  }

  // The guarantee takes one monthly invoice to zero with this coupon (a discount, because an
  // invoice that works out tax can't take a negative line).
  try {
    await stripe("GET", `coupons/${GUARANTEE_COUPON}`);
  } catch (error) {
    if (!(error instanceof StripeError) || error.status !== 404) throw error;
    await stripe("POST", "coupons", { id: GUARANTEE_COUPON, name: "Guarantee: nobody came back", percent_off: 100, duration: "once" });
    made.push(`coupon ${GUARANTEE_COUPON}`);
  }

  // The portal: no plan changes there (the switch action does those).
  let portalId = await portalConfiguration();
  if (!portalId) {
    portalId = (await stripe<{ id: string }>("POST", "billing_portal/configurations", {
      business_profile: {
        headline: "Hololoco: your card, invoices and plan",
        privacy_policy_url: "https://www.hololoco.com/legal",
        terms_of_service_url: "https://www.hololoco.com/legal",
      },
      default_return_url: "https://www.hololoco.com/plan",
      features: {
        customer_update: { enabled: true, allowed_updates: ["address", "email", "name"] },
        invoice_history: { enabled: true },
        payment_method_update: { enabled: true },
        subscription_cancel: { enabled: true, mode: "at_period_end" },
        subscription_update: { enabled: false },
      },
      metadata: { hololoco: "portal" },
    })).id;
    made.push(`portal settings ${portalId}`);
  }
  return { made, monthly: monthly!.id, perReturn: perReturn!.id, portal: portalId };
}

/**
 * Sends unsent return visits to Stripe's meter, for businesses paying per return with a
 * live subscription, after any free founding time. Everything else is marked as not
 * billed, so it's never sent later.
 */
async function sync() {
  if (!stripeKey()) return { skipped: "not_configured" };
  const [settings] = await sql`select coalesce((select value from private.settings where name = 'billing_open'), 'off') as open,
                                      coalesce((select value from private.settings where name = 'bill_referred_first'), 'off') as referred`;
  if (settings.open !== "on") return { skipped: "billing_closed" };
  const rows = await sql`
    select e.id, e.kind, e.at, b.choice, b.status, b.stripe_customer, b.free_until
    from public.billing_events e
    left join public.billing b on b.business_id = e.business_id
    where e.sent_at is null and e.at > now() - interval '30 days'
    order by e.at
    limit 500`;
  let sent = 0, skipped = 0;
  for (const r of rows) {
    const billable = r.choice === "per_return" && r.stripe_customer
      && ["active", "trialing", "past_due"].includes(r.status)
      && (!r.free_until || new Date(r.at) >= new Date(r.free_until))
      && (r.kind === "return" || (r.kind === "referred_first" && settings.referred === "on"));
    if (!billable) {
      await sql`update public.billing_events set sent_at = now(), stripe_event = 'not_billed' where id = ${r.id}`;
      skipped++;
      continue;
    }
    const identifier = `hololoco-visit-${r.id}`;
    await stripe("POST", "billing/meter_events", {
      event_name: METER_EVENT,
      identifier,
      timestamp: Math.floor(new Date(r.at).getTime() / 1000),
      payload: { stripe_customer_id: r.stripe_customer, value: 1 },
    }, identifier);
    await sql`update public.billing_events set sent_at = now(), stripe_event = ${identifier} where id = ${r.id}`;
    sent++;
  }
  // Anything older than Stripe accepts is left as not billed.
  await sql`update public.billing_events set sent_at = now(), stripe_event = 'too_old'
            where sent_at is null and at <= now() - interval '30 days'`;
  return { sent, skipped };
}
