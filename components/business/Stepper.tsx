// A number with − and + buttons, for counts like how many pins or levels.

/** A number with − and + buttons. */
export function Stepper({
  label,
  value,
  min,
  max,
  unit,
  onChange,
}: {
  label: string;
  value: number;
  min: number;
  max: number;
  unit: string;
  onChange: (n: number) => void;
}) {
  const button = "flex size-11 items-center justify-center rounded-lg border border-line bg-surface text-xl font-semibold hover:border-accent disabled:opacity-45";
  return (
    <div className="flex flex-wrap items-center gap-3 pl-7">
      <span className="text-sm font-semibold">{label}</span>
      <div className="flex items-center gap-2">
        <button type="button" className={button} aria-label={`One fewer (${label.toLowerCase()})`} disabled={value <= min} onClick={() => onChange(value - 1)}>
          −
        </button>
        <span aria-live="polite" className="min-w-8 text-center text-xl font-semibold tabular-nums">
          {value}
        </span>
        <button type="button" className={button} aria-label={`One more (${label.toLowerCase()})`} disabled={value >= max} onClick={() => onChange(value + 1)}>
          +
        </button>
      </div>
      <span className="text-[13px] text-muted">{unit}</span>
    </div>
  );
}
