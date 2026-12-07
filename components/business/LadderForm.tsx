"use client";

// The first-timer ladder: four coupons that turn a first-timer into a regular. Whatever
// brings someone in the first time (a coupon from the map, a quest, or a friend's pass-on),
// redeeming it gives them the second visit's coupon; that one gives the third, and the
// third gives the fourth. The first visit also gives pass-on coupons (the first visit's
// deal) to give to friends who've never been.

import { useEffect, useState } from "react";
import { choiceCard, inputClass, labelClass, primaryButton } from "@/components/ui";
import { myLadder, SAMPLE_LADDER, saveLadder, type Ladder, type LadderStep } from "@/lib/business";
import { library } from "@/lib/library/objects";

const STEP_NAMES = ["First visit (and pass-ons for friends)", "Second visit", "Third visit", "Fourth visit"];

export function LadderForm({ onSaved }: { onSaved?: (ladder: Ladder) => void }) {
  const [ladder, setLadder] = useState<Ladder | null | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null);

  useEffect(() => {
    let live = true;
    void myLadder().then((l) => {
      if (!live) return;
      setLadder(l && l.steps.length === 4 ? l : l ? { ...l, steps: SAMPLE_LADDER } : null);
    });
    return () => {
      live = false;
    };
  }, []);

  if (ladder === undefined) return <p className="text-sm text-muted">Loading…</p>;
  if (ladder === null) return <p className="text-sm text-muted">The ladder isn&apos;t available right now.</p>;

  const setStep = (index: number, change: Partial<LadderStep>) =>
    setLadder({ ...ladder, steps: ladder.steps.map((s, i) => (i === index ? { ...s, ...change } : s)) });

  async function save() {
    if (!ladder) return;
    setBusy(true);
    setMessage(null);
    const result = await saveLadder(ladder);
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
      {ladder.steps.map((step, i) => (
        <fieldset key={step.step} className="flex flex-col gap-2 rounded-lg border border-line p-3">
          <legend className="px-1 text-sm font-semibold">{STEP_NAMES[i]}</legend>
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
