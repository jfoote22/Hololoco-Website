// How big one run of the finder is. The database picks the mode (private.finder_mode()
// in the SQL editor) and copies it onto each found_runs row when it queues the run:
//
//   test  While Hololoco isn't live. The whole pipeline runs every morning, from the
//         search through the review page to the app, but small: one topic a run (each
//         takes its turn), a few searches and pages, and at most ten events. A run
//         costs cents, not dollars. It looks as far ahead as a live search: the near
//         weeks are usually found already, so a shorter window comes back empty.
//   live  The full search: every topic that's due, as many events as Claude can confirm.
//
// "off" never reaches the Edge Function: the database queues no runs while it's off.

export type Mode = "test" | "live";

export type Size = {
  /** Topics one run searches, the longest unsearched first; null for every topic that's due. */
  topicsPerRun: number | null;
  /** The most events one run may add (see cap.ts); null for no limit. */
  maxEvents: number | null;
  /** How many events to ask Claude for, in words. */
  howMany: string;
  /** Web searches and page reads one request may make, and how much of a page it reads. */
  searches: number;
  fetches: number;
  pageTokens: number;
};

export const SIZES: Record<Mode, Size> = {
  test: {
    topicsPerRun: 1,
    maxEvents: 10,
    // Not "the best-known": those are usually on the already-found list, and asking only
    // for them sent back empty lists.
    howMany:
      "5 to 8 new ones. Skip everything already found; when the big events are already found, lesser-known ones are welcome. Stop searching once you have them.",
    searches: 8,
    fetches: 6,
    pageTokens: 30_000,
  },
  live: {
    topicsPerRun: null,
    maxEvents: null,
    howMany: "as many as you can confirm; aim for 30 to 60 when the topic is busy.",
    searches: 15,
    fetches: 15,
    pageTokens: 40_000,
  },
};

/** A run's size. A mode this code doesn't know gets the test size: the cheaper mistake. */
export function sizeOf(mode: string): Size {
  return mode === "live" ? SIZES.live : SIZES.test;
}
