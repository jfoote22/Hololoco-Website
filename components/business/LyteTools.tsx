"use client";

// Lyte's business tools: the numbers (new and returning customers, each offer, a daily
// timeline, shares and blasts), blasts to people who've been, and the thank-you coupon for
// people who send a friend. The database does the counting and enforces the limits.

import { useEffect, useState } from "react";
import { choiceCard, inputClass, labelClass, primaryButton, secondaryButton } from "@/components/ui";
import { businessStats, myThanks, saveThanks, sendBlast, type LyteStats, type Thanks } from "@/lib/lyte";

function Stat({ value, label, strong = false }: { value: number; label: string; strong?: boolean }) {
  return (
    <div className={`flex flex-col rounded-lg px-3 py-2 ${strong ? "bg-accent-wash" : "bg-wash"}`}>
      <span className="text-[22px] font-bold leading-tight tabular-nums">{value.toLocaleString("en-US")}</span>
      <span className="text-[13px] text-muted">{label}</span>
    </div>
  );
}

const dollars = (text: string): number | null => {
  const n = Number.parseFloat(text.replace(/[$,\s]/g, ""));
  return Number.isFinite(n) && n > 0 ? Math.round(n * 100) : null;
};

const when = (iso: string) =>
  new Date(iso).toLocaleString("en-US", { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });

export function LyteNumbers({ refresh }: { refresh: number }) {
  const [days, setDays] = useState(30);
  const [stats, setStats] = useState<LyteStats | null | undefined>(undefined);

  useEffect(() => {
    let live = true;
    void businessStats(days).then((s) => live && setStats(s));
    return () => {
      live = false;
    };
  }, [days, refresh]);

  const most = stats ? Math.max(1, ...stats.timeline.map((t) => t.new + t.returning)) : 1;

  return (
    <section className="flex flex-col gap-3" aria-labelledby="numbers-heading">
      <div className="flex items-center justify-between gap-2">
        <h2 id="numbers-heading" className="text-base font-semibold">Redemptions</h2>
        <select
          value={days}
          onChange={(e) => setDays(Number(e.target.value))}
          className="min-h-9 rounded-lg border border-line bg-page px-2 text-sm"
          aria-label="How far back"
        >
          <option value={7}>Last 7 days</option>
          <option value={30}>Last 30 days</option>
          <option value={90}>Last 90 days</option>
        </select>
      </div>
      {stats === undefined && <p className="text-sm text-muted">Loading…</p>}
      {stats === null && <p className="text-sm text-muted">The numbers aren&apos;t available right now.</p>}
      {stats && (
        <>
          <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
            <Stat value={stats.new} label="new customers" strong />
            <Stat value={stats.returning} label="return visits" strong />
            <Stat value={stats.saves} label="deals saved" />
            <Stat value={stats.byScan} label="by scanning the card" />
            <Stat value={stats.byCode} label="by the backup code" />
            <Stat value={stats.fromShares} label="from a friend's link" />
          </div>
          {stats.timeline.length > 0 && (
            <div className="flex flex-col gap-1">
              <div className="flex h-24 items-end gap-1" aria-label="Redemptions each day">
                {stats.timeline.map((t) => (
                  <div key={t.day} className="flex min-w-1.5 flex-1 flex-col justify-end" title={`${t.day}: ${t.new} new, ${t.returning} returning`}>
                    <div className="bg-accent/50" style={{ height: `${(t.returning / most) * 88}px` }} />
                    <div className="bg-accent" style={{ height: `${(t.new / most) * 88}px` }} />
                  </div>
                ))}
              </div>
              <p className="text-[12px] text-muted">Each day: new customers (dark) and return visits (light).</p>
            </div>
          )}
          {stats.offers.length > 0 && (
            <ul className="flex flex-col divide-y divide-line text-sm">
              {stats.offers.map((o) => (
                <li key={o.title} className="flex items-center justify-between gap-3 py-2">
                  <span className="min-w-0 truncate">{o.title}</span>
                  <span className="shrink-0 tabular-nums text-muted">
                    {o.total} · {o.new} new · {o.returning} back
                  </span>
                </li>
              ))}
            </ul>
          )}
          {stats.total === 0 && <p className="text-sm text-muted">No redemptions yet in this time.</p>}
          <p className="text-[13px] text-muted">
            Shared links: {stats.shares.links} made, opened {stats.shares.opens} times, {stats.shares.friendsCame} friends came,{" "}
            {stats.shares.thanksGiven} thank-you coupons given.
          </p>
        </>
      )}
    </section>
  );
}

export function BlastForm({ onSent }: { onSent: () => void }) {
  const [stats, setStats] = useState<LyteStats | null>(null);
  const [title, setTitle] = useState("");
  const [savings, setSavings] = useState("");
  const [terms, setTerms] = useState("");
  const [value, setValue] = useState("");
  const [hours, setHours] = useState<24 | 48 | 72>(48);
  const [audience, setAudience] = useState<"redeemed" | "saved">("redeemed");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [version, setVersion] = useState(0);

  useEffect(() => {
    void businessStats(90).then(setStats);
  }, [version]);

  const waitUntil = stats?.nextBlastAt && new Date(stats.nextBlastAt) > new Date() ? stats.nextBlastAt : null;

  async function send() {
    setError(null);
    setMessage(null);
    if (!savings.trim()) {
      setError("Say what people get.");
      return;
    }
    const who = audience === "redeemed" ? "everyone who has redeemed here" : "everyone who has redeemed or saved your deals";
    if (!window.confirm(`Send "${savings.trim()}" to ${who}? It ends in ${hours} hours. You can send one blast every three days.`)) return;
    setBusy(true);
    const result = await sendBlast({ title: title.trim(), savings: savings.trim(), terms: terms.trim(), valueCents: dollars(value), hours, audience });
    setBusy(false);
    if ("error" in result) {
      setError(result.error);
      return;
    }
    setMessage(result.sent === 0 ? "Sent, but nobody has been here yet, so nobody got it." : `Sent to ${result.sent} ${result.sent === 1 ? "person" : "people"}. It ends ${when(result.endsAt)}.`);
    setTitle("");
    setSavings("");
    setTerms("");
    setValue("");
    setVersion((v) => v + 1);
    onSent();
  }

  return (
    <section className="flex flex-col gap-3" aria-labelledby="blast-heading">
      <div className="flex flex-col gap-1">
        <h2 id="blast-heading" className="text-base font-semibold">Send a blast</h2>
        <p className="text-sm text-muted">
          A short-lived deal for people who&apos;ve been here. It shows up in their Saved list with a countdown, loses value
          each day, and ends when the time&apos;s up. One blast every three days.
        </p>
      </div>
      {waitUntil ? (
        <p className="rounded-lg bg-wash px-3 py-2.5 text-sm">You can send the next blast {when(waitUntil)}.</p>
      ) : (
        <div className="flex flex-col gap-3">
          <label className={labelClass}>
            What people get
            <input className={inputClass} value={savings} maxLength={80} onChange={(e) => setSavings(e.target.value)} placeholder="Half off any soup" />
          </label>
          <label className={labelClass}>
            Name (optional)
            <input className={inputClass} value={title} maxLength={80} onChange={(e) => setTitle(e.target.value)} placeholder="Rainy day deal" />
          </label>
          <label className={labelClass}>
            Terms (optional)
            <input className={inputClass} value={terms} maxLength={300} onChange={(e) => setTerms(e.target.value)} placeholder="One per person. Dine in." />
          </label>
          <label className={labelClass}>
            What it&apos;s worth, in dollars (optional)
            <input className={inputClass} value={value} inputMode="decimal" onChange={(e) => setValue(e.target.value)} placeholder="8" />
          </label>
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-1 text-sm font-medium">How long it lasts</legend>
            <div className="flex flex-wrap gap-2">
              {([24, 48, 72] as const).map((h) => (
                <button
                  key={h}
                  type="button"
                  onClick={() => setHours(h)}
                  aria-pressed={hours === h}
                  className={hours === h ? primaryButton : secondaryButton}
                >
                  {h} hours
                </button>
              ))}
            </div>
            <span className="text-[13px] text-muted">
              {hours === 24 ? "It ends after a day." : `Its value drops by ${hours === 48 ? "half" : "a third"} each day, then it ends.`}
            </span>
          </fieldset>
          <fieldset className="flex flex-col gap-2">
            <legend className="mb-1 text-sm font-medium">Who gets it</legend>
            <label className={choiceCard}>
              <input type="radio" name="blast-audience" checked={audience === "redeemed"} onChange={() => setAudience("redeemed")} className="mt-1 size-4 accent-accent" />
              <span className="text-sm">
                <b className="block">People who have redeemed here</b>
                <span className="text-muted">Your customers.</span>
              </span>
            </label>
            <label className={choiceCard}>
              <input type="radio" name="blast-audience" checked={audience === "saved"} onChange={() => setAudience("saved")} className="mt-1 size-4 accent-accent" />
              <span className="text-sm">
                <b className="block">Them, and people who saved your deals</b>
                <span className="text-muted">Including people who haven&apos;t been yet.</span>
              </span>
            </label>
          </fieldset>
          <button type="button" className={`${primaryButton} self-start`} disabled={busy} onClick={() => void send()}>
            {busy ? "Sending…" : "Send the blast"}
          </button>
        </div>
      )}
      {message && <p role="status" className="rounded-lg bg-accent-wash px-3 py-2.5 text-sm">{message}</p>}
      {error && <p role="alert" className="text-sm text-rejected">{error}</p>}
      {stats && stats.blasts.length > 0 && (
        <ul className="flex flex-col divide-y divide-line text-sm">
          {stats.blasts.map((b) => (
            <li key={b.id} className="flex flex-col py-2">
              <span className="font-medium">{b.savings}</span>
              <span className="text-[13px] text-muted">
                {when(b.createdAt)} · sent to {b.sent} · redeemed {b.redeemed} · {new Date(b.endsAt) > new Date() ? `ends ${when(b.endsAt)}` : "ended"}
              </span>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

export function ThanksForm() {
  const [thanks, setThanks] = useState<Thanks | null | undefined>(undefined);
  const [on, setOn] = useState(false);
  const [title, setTitle] = useState("");
  const [savings, setSavings] = useState("");
  const [terms, setTerms] = useState("");
  const [value, setValue] = useState("");
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    void myThanks().then((t) => {
      setThanks(t);
      if (!t) return;
      setOn(t.on);
      setTitle(t.title ?? "");
      setSavings(t.savings ?? "");
      setTerms(t.terms ?? "");
      setValue(t.valueCents ? String(t.valueCents / 100) : "");
    });
  }, []);

  async function save() {
    setError(null);
    setNote(null);
    setBusy(true);
    const result = await saveThanks({ on, title: title.trim(), savings: savings.trim(), terms: terms.trim(), valueCents: dollars(value) });
    setBusy(false);
    if (result) setError(result.error);
    else setNote(on ? "Saved. People who send a friend get it after the friend's first visit." : "Saved. The thank-you coupon is off.");
  }

  return (
    <section className="flex flex-col gap-3" aria-labelledby="thanks-heading">
      <div className="flex flex-col gap-1">
        <h2 id="thanks-heading" className="text-base font-semibold">Thank-you coupon</h2>
        <p className="text-sm text-muted">
          People share your deals with a link. When a friend who came through it redeems here for the first time, the person who
          shared it gets this coupon.
        </p>
      </div>
      {thanks === undefined && <p className="text-sm text-muted">Loading…</p>}
      {thanks && !thanks.hasLadder && <p className="text-sm text-muted">Save your first-timer ladder first, above.</p>}
      {thanks?.hasLadder && (
        <div className="flex flex-col gap-3">
          <label className={choiceCard}>
            <input type="checkbox" checked={on} onChange={(e) => setOn(e.target.checked)} className="mt-1 size-4 accent-accent" />
            <span className="text-sm">
              <b className="block">Give a thank-you coupon</b>
              <span className="text-muted">Off until you turn it on.</span>
            </span>
          </label>
          <label className={labelClass}>
            What they get
            <input className={inputClass} value={savings} maxLength={80} onChange={(e) => setSavings(e.target.value)} placeholder="A free cookie" />
          </label>
          <label className={labelClass}>
            Name (optional)
            <input className={inputClass} value={title} maxLength={80} onChange={(e) => setTitle(e.target.value)} placeholder="Thanks for the friend" />
          </label>
          <label className={labelClass}>
            Terms (optional)
            <input className={inputClass} value={terms} maxLength={300} onChange={(e) => setTerms(e.target.value)} />
          </label>
          <label className={labelClass}>
            What it&apos;s worth, in dollars (optional)
            <input className={inputClass} value={value} inputMode="decimal" onChange={(e) => setValue(e.target.value)} />
          </label>
          <button type="button" className={`${secondaryButton} self-start`} disabled={busy} onClick={() => void save()}>
            {busy ? "Saving…" : "Save the thank-you coupon"}
          </button>
          {note && <p role="status" className="rounded-lg bg-accent-wash px-3 py-2.5 text-sm">{note}</p>}
          {error && <p role="alert" className="text-sm text-rejected">{error}</p>}
        </div>
      )}
    </section>
  );
}
