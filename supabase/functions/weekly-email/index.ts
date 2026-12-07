// The weekly-email Edge Function: every Monday, each business with a counter card or a
// ladder gets last week's count by email, even when it's all zeros (owners asked for the
// proof, and an empty week is worth knowing too).
//
// The database's daily job calls it on Mondays once private.settings 'weekly_email' is on.
// It sends each week once (private.settings 'weekly_email_week' records the last week sent),
// so an extra call does nothing.
//
// Secrets: RESEND_API_KEY, and WEEKLY_EMAIL_FROM, e.g. "Hololoco <counts@hololoco.com>"
// (a sender on a domain verified in Resend).

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import postgres from "https://deno.land/x/postgresjs@v3.4.5/mod.js";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 2 });
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

type Week = {
  from: string;
  timeZone: string;
  newCustomers: number;
  visit2: number;
  visit3: number;
  visit4: number;
  moreVisits: number;
  referred: number;
  passOnsGiven: number;
  scans: number;
  installs: number;
  customers: number;
  regulars: number;
  chains: string[][];
};
type Report = { business: string; name: string; email: string; week: Week };

const escape = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

function render(r: Report) {
  const w = r.week;
  const back = w.visit2 + w.visit3 + w.visit4 + w.moreVisits;
  const weekOf = new Date(w.from).toLocaleDateString("en-US", { month: "long", day: "numeric", timeZone: w.timeZone });
  const rows: [string, number][] = [
    ["New customers", w.newCustomers],
    ["Came back", back],
    ["Second visits", w.visit2],
    ["Third visits", w.visit3],
    ["Fourth visits", w.visit4],
    ["Friends brought by a friend", w.referred],
    ["Pass-on coupons given", w.passOnsGiven],
    ["Counter card scans", w.scans],
    ["App installs from your card", w.installs],
  ];
  const subject = `${r.name}: ${w.newCustomers} new, ${back} came back (week of ${weekOf})`;
  const text = [
    `Your Hololoco count for the week of ${weekOf}`,
    "",
    ...rows.map(([label, n]) => `${label}: ${n}`),
    "",
    `${w.customers} customers so far through Hololoco, ${w.regulars} of them regulars.`,
    ...(w.chains.length ? ["", "Friends bringing friends:", ...w.chains.map((c) => c.map((n) => `@${n}`).join(" → "))] : []),
    "",
    "See it any time at https://www.hololoco.com/business",
    "Stop these emails from that page.",
  ].join("\n");
  const html = `<!doctype html><html><body style="margin:0;background:#f2f5f7;font-family:Arial,sans-serif;color:#15212c">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="100%" style="max-width:520px;background:#ffffff;border-radius:14px" cellpadding="0" cellspacing="0">
<tr><td style="background:#00788a;color:#ffffff;padding:16px 20px;border-radius:14px 14px 0 0;font-size:20px;font-weight:bold">hololoco</td></tr>
<tr><td style="padding:20px">
<p style="margin:0 0 4px;font-size:13px;color:#5a6875">Week of ${escape(weekOf)}</p>
<h1 style="margin:0 0 16px;font-size:22px">${escape(r.name)}</h1>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0">
${rows.map(([label, n], i) => `<tr><td style="padding:8px 0;border-top:${i ? "1px solid #e1e7ec" : "0"};font-size:15px">${escape(label)}</td><td align="right" style="padding:8px 0;border-top:${i ? "1px solid #e1e7ec" : "0"};font-size:18px;font-weight:bold">${n}</td></tr>`).join("\n")}
</table>
<p style="margin:16px 0 0;font-size:14px;color:#5a6875">${w.customers} customers so far through Hololoco, ${w.regulars} of them regulars (four visits or more).</p>
${w.chains.length ? `<p style="margin:16px 0 4px;font-size:14px;font-weight:bold">Friends bringing friends</p>${w.chains.map((c) => `<p style="margin:0 0 4px;font-size:14px">${escape(c.map((n) => `@${n}`).join(" → "))}</p>`).join("")}` : ""}
<p style="margin:20px 0 0"><a href="https://www.hololoco.com/business" style="display:inline-block;background:#00788a;color:#ffffff;text-decoration:none;padding:12px 18px;border-radius:12px;font-weight:bold">See your business</a></p>
<p style="margin:16px 0 0;font-size:12px;color:#5a6875">You get this every Monday. Turn it off on your business page.</p>
</td></tr></table></td></tr></table></body></html>`;
  return { subject, text, html };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return reply({ error: "post_only" }, 405);
  const key = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("WEEKLY_EMAIL_FROM");
  if (!key || !from) return reply({ skipped: "not_configured" });
  const [on] = await sql`select coalesce((select value from private.settings where name = 'weekly_email'), 'off') as v`;
  if (on.v !== "on") return reply({ skipped: "switched_off" });

  // Claim this week: only the first call each Monday sends.
  const week = new Date();
  week.setUTCHours(0, 0, 0, 0);
  week.setUTCDate(week.getUTCDate() - ((week.getUTCDay() + 6) % 7));
  const weekKey = week.toISOString().slice(0, 10);
  const claimed = await sql`insert into private.settings (name, value) values ('weekly_email_week', ${weekKey})
                            on conflict (name) do update set value = excluded.value
                            where private.settings.value is distinct from excluded.value
                            returning value`;
  if (claimed.length === 0) return reply({ skipped: "already_sent", week: weekKey });

  const reports = (await sql`select r as j from public.weekly_reports() r`).map((row) => row.j as Report);
  let sent = 0;
  // Resend takes up to 100 emails a call.
  for (let i = 0; i < reports.length; i += 100) {
    const batch = reports.slice(i, i + 100).map((r) => ({ from, to: [r.email], ...render(r) }));
    const res = await fetch("https://api.resend.com/emails/batch", {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json", "Idempotency-Key": `weekly-${weekKey}-${i}` },
      body: JSON.stringify(batch),
    });
    if (!res.ok) {
      console.error(`weekly-email batch ${i}: ${res.status} ${await res.text()}`);
      continue;
    }
    sent += batch.length;
  }
  return reply({ week: weekKey, businesses: reports.length, sent });
});
