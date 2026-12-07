"use client";

// The first-timer ladder: the welcome deal, then 1 to 10 levels that turn a first-timer into a
// regular. Whatever brings someone in the first time (a coupon from the map, a quest, or a
// friend's pass-on), redeeming it gives them the next level's coupon, and so on to the last.
// The first visit also gives pass-on coupons (the welcome deal) for friends who've never been.
// The last level can repeat for regulars and can lose value over time; both start off.

import { useEffect, useState } from "react";
import { choiceCard, inputClass, labelClass, primaryButton } from "@/components/ui";
import { MAX_LEVELS, myLadder, SAMPLE_LADDER, saveLadder, type Ladder, type LadderStep } from "@/lib/business";
import { library } from "@/lib/library/objects";

const stepper =
  "flex size-11 items-center justify-center rounded-lg border border-line bg-surface text-xl font-semibold hover:border-accent disabled:opacity-45";

const dollars = (cents: number | null) => (cents === null ? "" : (cents / 100).toFixed(2).replace(/\.00$/, ""));

export function LadderForm({ onSaved }: { onSaved?: (ladder: Ladder) => void }) {
  const [ladder, setLadder] = useState<Ladder | null | undefined>(undefined);
  const [value, setValue] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null);

  useEffect(() => {
    let live = true;
    void myLadder().then((l) => {
      if (!live) return;
      const loaded = l && l.steps.length >= 2 ? l : l ? { ...l, steps: SAMPLE_LADDER } : null;
      setLadder(loaded);
      if (loaded) setValue(dollars(loaded.steps[loaded.steps.length - 1].valueCents));
    });
    return () => {
      live = false;
    };
  }, []);

  if (ladder === undefined) return <p className="text-sm text-muted">Loading…</p>;
  if (ladder === null) return <p className="text-sm text-muted">The ladder isn&apos;t available right now.</p>;

  const levels = ladder.steps.length - 1;
  const last = ladder.steps.length - 1;
  const decaying = ladder.lastDecayPercent > 0;

  const setStep = (index: number, change: Partial<LadderStep>) =>
    setLadder({ ...ladder, steps: ladder.steps.map((s, i) => (i === index ? { ...s, ...change } : s)) });

  function setLevels(count: number) {
    if (!ladder) return;
    const steps = ladder.steps.slice(0, count + 1);
    while (steps.length < count + 1) {
      const n = steps.length + 1;
      steps.push({ step: n, title: `Visit ${n}`, savings: "", terms: "", valueCents: null, look: "star" });
    }
    setLadder({ ...ladder, steps });
    setValue(dollars(steps[steps.length - 1].valueCents));
  }

  async function save() {
    if (!ladder) return;
    const typed = Number(value.replace(/[$,\s]/g, ""));
    const cents = value.trim() && Number.isFinite(typed) && typed > 0 ? Math.round(typed * 100) : null;
    const steps = ladder.steps.map((s, i) => (i === last ? { ...s, valueCents: cents } : s));
    setBusy(true);
    setMessage(null);
    const result = await saveLadder({ ...ladder, steps });
    setBusy(false);
    if ("error" in result) return setMessage({ ok: false, text: result.error });
    setLadder(result);
    onSaved?.(result);
    setMessage({ ok: true, text: result.active ? "Saved. Your ladder is on." : "Saved. Switch it on when you're ready." });
  }

  return (
    <form
      className="flex flex-col gap-3"
      onSubmit={(event) => {
        event.preventDefault();
        void save();
      }}
    >
      <div className="flex flex-wrap items-center gap-3">
        <span className="text-sm font-semibold">Levels after the welcome deal</span>
        <div className="flex items-center gap-2">
          <button type="button" className={stepper} aria-label="One level fewer" disabled={levels <= 1} onClick={() => setLevels(levels - 1)}>
            −
          </button>
          <span aria-live="polite" className="min-w-8 text-center text-xl font-semibold tabular-nums">
            {levels}
          </span>
          <button type="button" className={stepper} aria-label="One more level" disabled={levels >= MAX_LEVELS} onClick={() => setLevels(levels + 1)}>
            +
          </button>
        </div>
      </div>

      {ladder.steps.map((step, i) => (
        <fieldset key={step.step} className="flex flex-col gap-2 rounded-lg border border-line p-3">
          <legend className="px-1 text-sm font-semibold">
            {i === 0 ? "Visit 1: your welcome deal (and pass-ons for friends)" : `Visit ${i + 1}${i === last ? ": the last level" : ""}`}
          </legend>
          <label className={labelClass}>
            What they get
            <input value={step.savings} maxLength={80} required onChange={(e) => setStep(i, { savings: e.target.value })} className={inputClass} />
          </label>
          <label className={labelClass}>
            Title
            <input value={step.title} maxLength={70} required onChange={(e) => setStep(i, { title: e.target.value })} className={inputClass} />
          </label>
          <label className={labelClass}>
            Terms (optional)
            <input value={step.terms} maxLength={300} placeholder="Dine in only" onChange={(e) => setStep(i, { terms: e.target.value })} className={inputClass} />
          </label>
          <label className={labelClass}>
            How it looks in the app
            <select value={step.look} onChange={(e) => setStep(i, { look: e.target.value })} className={inputClass}>
              {library.map((o) => (
                <option key={o.id} value={o.id}>{o.name}</option>
              ))}
            </select>
          </label>

          {i === last && (
            <>
              <label className={choiceCard}>
                <input
                  type="checkbox"
                  checked={ladder.repeatLast}
                  onChange={(e) => setLadder({ ...ladder, repeatLast: e.target.checked })}
                  className="mt-1 size-4 accent-accent"
                />
                <span className="text-sm">
                  <b className="block">Repeats for regulars</b>
                  <span className="text-muted">Each time a regular redeems it, they get it again.</span>
                </span>
              </label>
              <label className={choiceCard}>
                <input
                  type="checkbox"
                  checked={decaying}
                  onChange={(e) => setLadder({ ...ladder, lastDecayPercent: e.target.checked ? 10 : 0 })}
                  className="mt-1 size-4 accent-accent"
                />
                <span className="text-sm">
                  <b className="block">Loses value over time</b>
                  <span className="text-muted">
                    Worth a little less the longer it waits, so regulars come back sooner. Every other level keeps its full
                    value.
                  </span>
                </span>
              </label>
              {decaying && (
                <div className="grid grid-cols-3 gap-2">
                  <label className={labelClass}>
                    Worth ($)
                    <input inputMode="decimal" value={value} placeholder="10" required onChange={(e) => setValue(e.target.value)} className={inputClass} />
                  </label>
                  <label className={labelClass}>
                    Loses (%)
                    <input
                      type="number"
                      min={1}
                      max={90}
                      value={ladder.lastDecayPercent}
                      onChange={(e) => setLadder({ ...ladder, lastDecayPercent: Math.min(90, Math.max(1, Number(e.target.value) || 1)) })}
                      className={inputClass}
                    />
                  </label>
                  <label className={labelClass}>
                    Every (days)
                    <input
                      type="number"
                      min={1}
                      max={365}
                      value={ladder.lastDecayDays}
                      onChange={(e) => setLadder({ ...ladder, lastDecayDays: Math.min(365, Math.max(1, Number(e.target.value) || 1)) })}
                      className={inputClass}
                    />
                  </label>
                </div>
              )}
            </>
          )}
        </fieldset>
      ))}

      <div className="grid grid-cols-3 gap-2">
        <label className={labelClass}>
          Pass-ons
          <select value={ladder.passOns} onChange={(e) => setLadder({ ...ladder, passOns: Number(e.target.value) })} className={inputClass}>
            {[0, 1, 2, 3].map((n) => <option key={n} value={n}>{n}</option>)}
          </select>
        </label>
        <label className={labelClass}>
          Lasts (days)
          <input type="number" min={7} max={180} value={ladder.validDays}
            onChange={(e) => setLadder({ ...ladder, validDays: Number(e.target.value) })} className={inputClass} />
        </label>
        <label className={labelClass}>
          Gap (hours)
          <input type="number" min={0} max={168} value={ladder.waitHours}
            onChange={(e) => setLadder({ ...ladder, waitHours: Number(e.target.value) })} className={inputClass} />
        </label>
      </div>
      <p className="text-[13px] text-muted">
        Pass-ons: coupons each first-timer gets to give friends who&apos;ve never been. Lasts: how long each coupon
        stays good. Gap: the least time between two coupons here, so each one is a new visit.
      </p>

      <label className={choiceCard}>
        <input type="checkbox" checked={ladder.active} onChange={(e) => setLadder({ ...ladder, active: e.target.checked })}
          className="mt-1 size-4 accent-accent" />
        <span className="text-sm">
          <b className="block">Ladder on</b>
          <span className="text-muted">Every first-timer from now on starts climbing it.</span>
        </span>
      </label>

      {message && (
        <p role={message.ok ? "status" : "alert"} className={`text-sm ${message.ok ? "text-good" : "text-rejected"}`}>
          {message.text}
        </p>
      )}
      <button type="submit" disabled={busy} className={primaryButton}>
        {busy ? "Saving…" : "Save the ladder"}
      </button>
    </form>
  );
}
