# HOLOLOCO Stages: what this version is for and how it flows

Branch `HOLOLOCO_Stages` in both repos, made from `HOLOLOCO_Lyte` on 2026-12-14. Nothing on this branch is built yet.

## Why it exists
HOLOLOCO has three versions:
- **`main`** is the full game: deals, events, Explore, quests, collections, friends, AR, and drops. It's too much for a new player to take in.
- **`HOLOLOCO_Lyte`** is the thinnest version: a map of deals, Saved, redeem, and share. It tests one question: does someone open the app a second time without being asked?
- **`HOLOLOCO_Stages`** starts as Lyte and opens up the full game one step at a time, as the player earns each stage by redeeming deals at real businesses.

## The core loop (never changes)
1. Find a deal on the map.
2. Save it, from anywhere. You don't have to be near the pin.
3. Use it at the business, by scanning the counter card or typing its 6-digit code. You must be there to redeem.

## The rules
- **Only redemptions count toward stages.** XP and levels can show progress, but they don't unlock anything. That way, every unlock comes from a real visit to a business.
- **Each stage opens one thing.** Each unlock gets a "New: …" card with one line on how to use it.
- **Locked features stay visible.** They show what it takes to open them, for example "2 more visits to unlock Friends."
- **Businesses can't move a player ahead.**

## The stages

| # | Stage | Redemptions (placeholders) | What it opens |
|---|---|---|---|
| 1 | Newcomer | 0 | Business deal pins, the gift deal at your feet, Mine, Saved, redeem, directions |
| 2 | First redemption | 1 | No new feature. It shows "You're on level 2 at this business," what the next visit gets you, and why returning pays |
| 3 | Deal Finder | 3 | Everything to do with friends and sharing: friends, notes, gifts, share links, thank-you coupons, pass-ons, friends-only pins |
| 4 | Deal Enthusiast | 6 | Events |
| 5 | Deal Maniac | 10 | Explore: Pulse, Foresight, secret pins, rarity on the map |
| 6 | Collector | 15 | Collections, the full bag (it replaces Saved), AR, the monkey, looks |
| 7 | Quester | 20 | Quests, community sets, hunts |
| 8 | Dropper | 30 | The + button (messages and objects), and making hunts and community sets |

Always off: picking up within 40 m. Deals are saved from anywhere.

## How to build it
- **Database:** a read-only `my_stage()` function that counts the player's redemptions and returns their stage and what the next stage needs. It adds no timers and no writes. Functions that belong to later stages (scans, quests, drops) refuse to run before their stage.
- **App:** the fixed switches in `Assets/Hololoco/Scripts/Features.cs` become checks against the player's stage. The screen layout rebuilds when a stage is reached. A tester's Test mode lets them pick a stage.
- **Website:** the switch in `lib/lyte.ts` becomes the same stage checks for the player pages (Collections, Hunts).
- `docs/lyte-gates.md` lists every place a switch is checked. Each of those places becomes a stage check.

## Still to decide
- The redemption count for each stage. The numbers above are placeholders.
- Whether existing accounts start at the stage their past redemptions have earned, or at Newcomer.
