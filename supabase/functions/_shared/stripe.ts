// A small Stripe client for the billing and stripe-webhook Edge Functions: form-encoded
// requests to Stripe's REST API, and checking a webhook's signature. No SDK, so nothing
// to keep up to date beyond the API version below.
//
// Secret: STRIPE_SECRET_KEY (sk_test_… while testing, sk_live_… for real payments).

export const STRIPE_VERSION = "2025-09-30.clover";

/** The lookup keys of Hololoco's two prices, and the meter that counts return visits. */
export const PRICE_MONTHLY = "hololoco_monthly";
export const PRICE_PER_RETURN = "hololoco_per_return";
export const METER_EVENT = "hololoco_return";

/** The guarantee's coupon (100% off one invoice), made by the billing function's setup. */
export const GUARANTEE_COUPON = "hololoco_guarantee";

/**
 * The product's tax category: software as a service for businesses. Whether Texas taxes
 * Hololoco this way is the accountant's call; it can be changed on the product in Stripe.
 */
export const TAX_CODE = "txcd_10103001";

export class StripeError extends Error {
  constructor(message: string, readonly status: number, readonly code?: string) {
    super(message);
  }
}

export function stripeKey(): string | null {
  return Deno.env.get("STRIPE_SECRET_KEY") || null;
}

/** Stripe's form encoding: nested objects as a[b][c]=v, arrays as a[0]=v. */
export function encode(params: Record<string, unknown>, prefix = ""): string[] {
  const out: string[] = [];
  for (const [key, value] of Object.entries(params)) {
    if (value === undefined || value === null) continue;
    const name = prefix ? `${prefix}[${key}]` : key;
    if (Array.isArray(value)) {
      value.forEach((item, i) => {
        if (item !== null && typeof item === "object") out.push(...encode(item as Record<string, unknown>, `${name}[${i}]`));
        else out.push(`${encodeURIComponent(`${name}[${i}]`)}=${encodeURIComponent(String(item))}`);
      });
    } else if (typeof value === "object") {
      out.push(...encode(value as Record<string, unknown>, name));
    } else {
      out.push(`${encodeURIComponent(name)}=${encodeURIComponent(String(value))}`);
    }
  }
  return out;
}

export async function stripe<T = Record<string, unknown>>(
  method: "GET" | "POST" | "DELETE",
  path: string,
  params: Record<string, unknown> = {},
  idempotencyKey?: string,
): Promise<T> {
  const key = stripeKey();
  if (!key) throw new StripeError("Stripe isn't set up (STRIPE_SECRET_KEY).", 503, "not_configured");
  const body = encode(params).join("&");
  const url = `https://api.stripe.com/v1/${path}${method === "GET" && body ? `?${body}` : ""}`;
  const headers: Record<string, string> = {
    Authorization: `Bearer ${key}`,
    "Stripe-Version": STRIPE_VERSION,
  };
  if (method !== "GET") headers["Content-Type"] = "application/x-www-form-urlencoded";
  if (idempotencyKey) headers["Idempotency-Key"] = idempotencyKey;
  const res = await fetch(url, { method, headers, body: method === "GET" ? undefined : body });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) {
    const error = (json as { error?: { message?: string; code?: string } }).error;
    throw new StripeError(error?.message ?? `Stripe answered ${res.status}`, res.status, error?.code);
  }
  return json as T;
}

/** The price with this lookup key, or null when it hasn't been made yet. */
export async function priceByLookup(lookupKey: string): Promise<{ id: string; recurring?: { usage_type?: string } } | null> {
  const list = await stripe<{ data: { id: string; recurring?: { usage_type?: string } }[] }>("GET", "prices", {
    lookup_keys: [lookupKey],
    active: true,
    limit: 1,
  });
  return list.data[0] ?? null;
}

/**
 * Whether Stripe Tax can work out tax yet: it needs the head office address (Stripe → Tax →
 * Settings). Tax is only collected where there's a registration, and costs nothing until then.
 */
export async function taxReady(): Promise<boolean> {
  try {
    const settings = await stripe<{ status?: string }>("GET", "tax/settings");
    return settings.status === "active";
  } catch {
    return false;
  }
}

const hex = (bytes: ArrayBuffer) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

/**
 * Checks a webhook's Stripe-Signature header (t=…,v1=…) against the raw body with the
 * endpoint's signing secret, and that it isn't more than five minutes old.
 */
export async function verifySignature(body: string, header: string | null, secret: string): Promise<boolean> {
  if (!header) return false;
  const parts = Object.fromEntries(header.split(",").map((p) => p.split("=", 2) as [string, string]));
  const timestamp = Number(parts.t);
  const signatures = header.split(",").filter((p) => p.startsWith("v1=")).map((p) => p.slice(3));
  if (!timestamp || signatures.length === 0) return false;
  if (Math.abs(Date.now() / 1000 - timestamp) > 300) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const expected = hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${timestamp}.${body}`)));
  // Constant-time comparison.
  return signatures.some((s) => s.length === expected.length && [...s].reduce((d, c, i) => d | (c.charCodeAt(0) ^ expected.charCodeAt(i)), 0) === 0);
}
