# HOLOLOCO Lyte: what's switched off, and how to turn it back on

Lyte is the thinnest version of Hololoco (branch `HOLOLOCO_Lyte` in both repos). It tests one
thing: does someone open the app a second time without being asked?

Nothing was deleted. Every table, database function and screen of the full game is still there.
The player can't reach the cut systems because their entry points are switched off.

To bring a system back, set its switch to `true` (app: `Assets/Hololoco/Scripts/Features.cs`;
website: `lib/lyte.ts`), build, and check the places listed for it. Bring them back one at a time
and measure each.

## The switches

| App switch (`Features.cs`) | What it turns back on |
|---|---|
| `Lyte = false` | Everything below at once (the full game). |
| `Explore` | The Explore button, scans, the running-scan pill, watchers, secret pins. |
| `Quests` | The Quests button; quest, community-set and hunt pages; the Quests filter; quest and hunt lines on a pin's card. |
| `Collections` | The Collections filter; collectible lines on a pin's card; the bag's Collectibles and Awards tabs (with `Bag`). |
| `Friends` | Friends, notes, gifts and trades on Me; pass-on coupons after a redemption. |
| `Ar` | Open in AR, View in AR, the monkey companion. |
| `Looks` | Me > Look (visual themes). Back on in Lyte since 2026-12-31. |
| `ClosedAlerts` | Alerts while the app is closed (`Alerts.Resume`, the Me switch). |
| `Events` | The Events list (first bottom button), the All and Events filters, events around town. |
| `Bag` | The full bag (Lyte's Saved list stands in). Bottom bar goes back to Map/Quests/Explore/Bag/Me. |
| `Capture` | Picking up within 40 m before keeping (Lyte saves from anywhere). |
| `Drops` | The + button (leave a message or object). |
| `Levels` | The level pill, XP, points and streak on screen (they keep counting underneath). |

| Website switch (`lib/lyte.ts`) | What it turns back on |
|---|---|
| `LYTE = false` | Collections and Hunts pages and links, the look picker, "Add to the map" for everyone. |

## Every gated place

### App (`Assets/Hololoco/Scripts`)

| Where | Gate | Lyte shows instead |
|---|---|---|
| `App.cs` `Start` | `Features.Lyte`, `Features.ClosedAlerts` | Map first: no privacy screen or sign-in at launch (they come with the first Redeem or Share, in `LyteSignIn`; before that, saved deals are kept on the phone and move to the account at sign-in). No closed-app alerts. |
| `App.cs` `Filters` | `Features.Lyte` | Business and Mine only. |
| `App.cs` `Passes` ("business") | `Features.Lyte` | Deals only (no collectibles or quest objects). |
| `App.cs` `BuildChrome` level pill | `Features.Levels` | Hidden. |
| `App.cs` `BuildChrome` + button | `Features.Drops` | Hidden. |
| `App.cs` `BuildChrome` bottom bar | `Features.Lyte` | Map, Saved, Me. |
| `App.cs` `NavTapped` "map" | `Features.Events` | Always back to the map, on you (no Events list). |
| `App.cs` `UpdateMapToggle` | `Features.Events` | The first button always says Map. |
| `App.cs` `UpdateChrome` scan pill | `Features.Explore` | Hidden. |
| `App.cs` `Update` events around town | `Features.Events` | Not loaded. |
| `App.cs` `RenderCardDistance` | `Features.Lyte` | `LyteCardButtons`: Save, Redeem, Share, the way there. No pick-up step, no AR. |
| `App.cs` `BoxWords` | `Features.Quests`, `Features.Collections` | No quest, hunt or collectible lines. |
| `App.cs` `Chip`, `Drops.cs` `WithCollectibleRarity` | `Features.Lyte` | "Deal", no rarity; every deal's pin looks the same. |
| `App.cs` `ShowRedeemed` | `Features.Bag`, `Features.Friends` | "On your Saved list", the ladder line, no pass-on button. |
| `App.cs` `RenderMe` | `Features.Levels`, `Friends`, `Looks`, `ClosedAlerts`, `Lyte` | Name, map settings, sign out, delete account, a link for businesses. |
| `App.cs` `Arrival.CounterOpened` | `Features.Bag` | Opens Saved. |
| `Drops.cs` `Words.For` | `Features.Bag` | Deal wording. |

What Lyte adds, all in `AppLyte.cs`: the Saved list, Save, Redeem (scan or 6-digit code),
Share (`Share.Text`), share links opening the app (`Arrival.ShareOpened`), the gift pin and its
tutorial (`hl.lyte.tutorial`), and blast notices.

### Website

| Where | Gate | Lyte shows instead |
|---|---|---|
| `app/collections/page.tsx` | `LYTE` | `LyteOff` notice. |
| `app/trails/page.tsx` | `LYTE` | `LyteOff` notice. |
| `components/mine/YourDrops.tsx` links | `LYTE` | No Collections or Hunts and tours links. |
| `components/mine/YourDrops.tsx` add button | `LYTE` | "Put a deal on the map", for businesses and staff only. |
| `components/mine/YourDrops.tsx` look picker | `LYTE` | Hidden. |
| `components/business/BusinessStudio.tsx` | `LYTE` | Adds Redemptions numbers, Thank-you coupon and Send a blast. |

What Lyte adds: `/s/[code]` (a friend's share link), each counter card's backup code
(`CounterCards`, printed by `CounterCardArt`), and `components/business/LyteTools.tsx`.

### Database

Nothing is switched off. Lyte adds the `lyte_*` functions (migrations `20261210230638_lyte_core`
and `20261210231712_lyte_thanks_read`). The full game's functions still work, so a build with
`Lyte = false` runs as before on the same data.

One shared change: a saved deal (inventory source `save`) counts as holding it in
`private.welcome_taken` and `private.pins_claimed`, the same as a captured one.
