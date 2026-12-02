// The limit on one run: at most `max` events reach found_events from a single
// found_runs row, however many topics it searched. size.ts sets it per mode: ten in
// test mode, no limit when live.
//
// It's counted at the insert point, so events the database skips or folds into one it
// already has (private.found_save_event returning 'duplicate' or 'skipped: …') cost
// nothing. When a run is full, its other searches are marked done, not failed: there's
// nothing wrong with them, there's just nowhere left to put what they'd find.
//
// placeWithinBudget holds the whole rule and touches no database, so cap.test.ts can
// drive it with made-up outcomes: `deno run cap.test.ts`, or on Node 22
// `node --experimental-strip-types cap.test.ts`.

/** What a run has left to spend. One object is shared by every search in the run. */
export type Budget = { left: number };

/** A run's budget, after what its searches have already inserted; no limit when max is null. */
export function budgetFor(addedInRun: number, max: number | null): Budget {
  if (max === null) return { left: Infinity };
  return { left: Math.max(0, max - Math.max(0, addedInRun)) };
}

export type Counts = { added: number; duplicates: number; skipped: number };

export type Placing = {
  /** How far through the list placing got; events before this index are dealt with. */
  index: number;
  counts: Counts;
  /** Events were left over and the run's budget was gone: the run stops here. */
  capped: boolean;
};

/**
 * Places a search's events, from `from`, while the run has budget and the tick has time.
 * `save` stores one event and returns what private.found_save_event said about it
 * ('added', 'duplicate' or 'skipped: why'); it isn't called once the budget is gone.
 */
export async function placeWithinBudget<T>(
  events: T[],
  from: number,
  budget: Budget,
  hasTime: () => boolean,
  save: (event: T, index: number) => Promise<string>,
): Promise<Placing> {
  const counts: Counts = { added: 0, duplicates: 0, skipped: 0 };
  let index = Math.max(0, from);
  while (index < events.length) {
    // Out of room, with events still in hand: the limit, not the work, ends this run.
    if (budget.left <= 0) return { index, counts, capped: true };
    if (!hasTime()) break;
    const outcome = await save(events[index], index);
    index++;
    if (outcome === "added") {
      counts.added++;
      budget.left--;
    } else if (outcome === "duplicate") {
      counts.duplicates++;
    } else {
      counts.skipped++;
    }
  }
  return { index, counts, capped: false };
}
