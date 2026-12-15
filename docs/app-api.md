# The Hololoco app's back end

The Hololoco app (Unity, Android and iOS) is how the public finds and plays with
what businesses put on the map. It talks to the same Supabase project as the
website and needs no server of its own: everything below is a Postgres function
called through Supabase's REST API, and the database enforces every rule.

- **Calling a function:** `POST {SUPABASE_URL}/rest/v1/rpc/<name>` with a JSON
  body of its arguments, and the headers `apikey: <publishable key>` and, when
  signed in, `Authorization: Bearer <the player's access token>`. Any Supabase
  client library does this for you (`supabase.rpc("capture", {...})`).
- **Signing in:** Supabase Auth, with the same accounts as the website (Google,
  or an email code). Players need no profile name or age check to play; those
  are only for posting drops.
- **Errors:** a refused call comes back as HTTP 400 with a `message` that is one
  of the short codes listed with each function. Show your own words for each.
- **Shapes:** every function returns JSON. A *drop* is the shape of
  `drop_to_json` (the same as the website's `lib/drops/json.ts`): `id`, `type`
  (`offer`, `object` or `message`), `title`, `description`, `objectId` (a
  ready-made look from the website's `public/library/`) or `asset` (an uploaded
  photo or model, with paths in the public `drop-assets` bucket), `offer`,
  `placement` (`lat`, `lng`, `height` above the ground in metres, `size` across in
  metres, `turn` in degrees clockwise from north), `timeZone`, `timing`, `owner`.

## Offers that lose value

An offer can have a value (`offer.valueCents`, US cents) that drops by
`offer.decayPercent` every `offer.decayDays` days after it's posted
(`offer.valueSince`). The database works it out from its own clock:
`offer.valueNowCents` on a drop, `valueNowCents` on an item in the bag (held or
left on the map), and on `confirm_redemption`'s answer for the business. Show the
database's number rather than working it out on the phone.

## Placing drops in AR

`placement` is all a geospatial anchor needs: put a terrain anchor at `lat`,
`lng`, raise the model `height` metres, scale it to `size` metres across, and
turn it `turn` degrees. Models are GLB (load them with glTFast); photos come
framed as a GLB too. Use ARCore Geospatial on Android and iOS.

## What's around the player

### `app_nearby(lat, lng, radius_m = 500)`

Anyone can call it, signed in or not. `radius_m` is clamped to 50 m and to the
player's **sight** (300 m to start, 300 m for visitors; add-ons can raise it), and
`radius` in the answer says what was used. The app's pulsing ring shows it.
Returns:

- `drops`: drops within the radius, nearest first, up to 200. Each is a drop
  plus `distance` (metres), `captured` (this player has one from it, or had one and used it; not if they threw it away),
  `mine` (the player posted it), `friend` (a friend of the player posted it), `quest` (`id`, `name`, `position`,
  `stageCount`, if it's a quest stage) and `events` (`id`, `title`,
  `position` for each live event it's a stop of).
- `far`: what shows on the map from beyond the radius, nearest first, up to 100:
  trails' first stops and collectibles that are on the map from afar, up to
  10 km away, and the player's next stop on each trail they're on, up to 50 km
  away. Each is a drop plus `distance`, `far` (true), `captured` and `mine`
  (both false: neither the player's own drops nor what they've captured come
  here). Show them as pins, but don't offer to capture them until the player
  is in range: they're not in Scan.
- `items`: items other players left on the map nearby (`id`, `kind`, `rarity`,
  `title`, `drop`, `placement`, `distance`, `droppedAt`, `mine`, `forFriends`
  (left for its leaver's friends only), `friend` (a friend left it)).
- `quests`: active quests starting within the radius, each with the player's
  `progress` (`stage` done, `completedAt`).
- `events`: live events with a stop within the radius, with the player's
  `progress` (`found` stop ids, `completedAt`).
- `social`: friend requests waiting (`requests`) and notes unread (`unread`),
  for the Me tab's badge; null signed out.
- `player`: the signed-in player (see `my_player`), or null.

What shows up is decided here, so the app shouldn't filter further:

- Rarer offers show up less often: an uncommon one on about 60% of days for a
  given player, a rare one on about 30%. It's steady for the whole day.
- A quest's later stages show up only once the player has done the stage before.
- A trail's later stops show up (and can be captured) only once the player has
  captured the stop before. Its maker sees them all. A tour's stops all show.
- A friends-only drop (`audience` `friends`) shows up only for its maker and the
  maker's friends, and an item left for friends only for the leaver's friends.
- An event's stops always show up while the event is on.

Errors: `bad_location`.

## Capturing

### `capture(drop_id, lat, lng, accuracy_m = 10, mock = false)`

The player captures a drop where they're standing. Pass the phone's position,
its horizontal accuracy in metres, and `mock`: true when the position comes from
a mock-location app (see Mock locations and testers). It gives a new item when there's one to give
(an offer in stock and under its per-person limit; any other drop once), and
moves the player on in the drop's quest and any event it's a stop of.
Capturing something again still counts for a quest or event. Something the
player threw away can be captured again (no XP the second time); what they still
have from it (held, left on the map, redeemed or traded) counts toward the limit.

Returns `item` (the new item, or null), `xp` and `points` earned by this
capture, `quest` (`id`, `stage`, `stageCount`, `completed`) if it moved on,
`events` (`id`, `found`, `total`, `completed` for each), `rewards` (items given
for finishing an event) and `player`.

XP: a message 5, an object 10, an offer 20 (uncommon 50, rare 150). Each quest
stage 25 more, and finishing a quest 300 and 100 points. Events set their own
XP for each stop and for finishing (up to 100 and 1000), and points (up to 500).
Levels: level 2 at 100 XP, 3 at 300, 4 at 600 (`level_for(xp)`,
`xp_for_level(level)`).

Errors:

| Code | Meaning |
| --- | --- |
| `sign_in_needed` | Not signed in. |
| `bad_location` | No position, or not a real one. |
| `location_unclear` | Accuracy worse than 100 m. Ask them to wait for a better fix. |
| `not_available` | Not on the map now (paused, outside its hours, taken down), or not showing for this player today. |
| `own_drop` | Businesses can't capture their own drops. |
| `too_far` | More than about 40 m away (up to 70 m with poor accuracy). |
| `mock_location` | The position is from a mock-location app (a tester in test mode is let through). |
| `moving_too_fast` | Faster than 250 km/h since their last capture, which counts for an hour (skipped for a tester in test mode). |
| `limit_captures` | 100 captures in a day. |
| `quest_locked` | A later quest stage, before the one before it is done. |
| `sold_out` | The offer has run out. |
| `already_captured` | They have it (or had and used it) as many times as allowed, and nothing new to count. |
| `bag_full` | The bag's spaces for offers are full (10 to start). Redeem one, or drop one on the map, first. |
| `events_full` | The player's events are full (50 to start). |
| `all_collected` | A collectible whose every copy has been captured. |

## The inventory

### `my_inventory()`

The player's items: held, left on the map, and redeemed in the last 30 days.
Each item: `id`, `kind`, `rarity`, `title`, `status` (`held`, `dropped`,
`redeemed`), `source` (`capture`, `trade`, `pick_up`, `reward`), `tradeable`,
`forTrade`, `dropId`, `drop` (what the drop was when captured), `at`,
`redeemedAt`, `redemption` (`code`, `expiresAt` while a code is good),
`onMap` (`lat`, `lng`, `expiresAt` while left on the map), `shelf` and `copy`
and `copies`.

`shelf` is the bag's tab it goes on: `offers`, `objects`, `messages`,
`events` (a found event: a message drop whose `drop.found` is set) or
`collectibles` (a copy of a collection's item, whose `drop.collectible` is set,
or a collection's award, whose `drop.award` is set).

`copy` is its number: every capture of a drop is a numbered copy, #1 for the
first person to capture it, and the drop stays on the map for the next. It
stays with the item through trades and pick-ups; event rewards are numbered
among that reward's copies, and your own drop picked back up has none (null).
`copies` is how many copies of that drop there are so far.

### `discard_item(item_id)`

Throws an item away. An offer goes back in its business's stock.

### `drop_item(item_id, lat, lng, mock = false)`

Leaves an item on the map where the player is, for anyone to pick up. If nobody
does within 7 days it comes back to them. A player can have 20 out at once.
Errors: `item_not_found`, `item_not_available` (not held), `mock_location`,
`not_tradeable`, `limit_dropped`.

### `pick_up_item(item_id, lat, lng, accuracy_m = 10, mock = false)`

Picks up an item left on the map (5 XP, unless it was their own). Errors:
`not_available`, `too_far`, `location_unclear`, `mock_location`.

### `take_back_drop(drop_id, lat, lng, accuracy_m = 10, mock = false)`

Picks the player's own drop (a message or 3D object) back up where it is: it
goes in their bag as an item and off the map. The drop is paused, not deleted,
so it stays in Your drops on the website. Returns `item`, `xp` (0) and `player`.
Errors: `not_available` (not theirs, or not on the map), `own_offer` (offers
are run from the website), `drop_in_use` (a stop in a live quest or event, or on a trail),
`too_far`, `location_unclear`, `mock_location`, `bag_full`.

## Redeeming an offer

1. The player taps Redeem: `start_redemption(item_id)` returns a 6-digit `code`
   good for 10 minutes (`expiresAt`), the `item`, and the `business` name.
   Asking again while it's good returns the same code. Show it large.
2. The business types the code into the website (`/redeem`), which calls
   `confirm_redemption(code)`. Only the business that made the offer can confirm
   its codes, and each works once, so a screenshot of a coupon is worth nothing.
3. Poll `my_inventory()` every few seconds while the code shows; the item's
   `status` turns `redeemed`.

Errors: `item_not_found`, `item_not_available`, `not_an_offer`, `offer_gone`
(the business's account is gone), and the ladder's limits below.

### Scanning the counter card: `redeem_at_counter(item_id, counter_code, lat, lng, accuracy_m = 10, mock = false)`

A business prints counter cards on hololoco.com/business: a QR code holding
`https://www.hololoco.com/c/<8-character code>`. An offer's item has `counters`
(each `{ lat, lng, name }`) when its business has any: turn the Scan button on
within about 150 m of one. Scanning sends the code (or the whole link) with the
player's location; the server checks the card is that business's, the player is
within 150 m (plus up to 50 m of accuracy), and no mock location. It redeems at
once and returns `{ title, savings, terms, business, counter, check, at, visit,
next, passOns, referredBy }`: show it full screen for staff, with `check` (three
digits their /business screen shows too) and a ticking clock. Errors:
`counter_unknown`, `wrong_counter`, `too_far_from_counter`, `mock_location`,
`location_unclear`, plus the ones below.

### The first-timer ladder and pass-ons

Every redemption is a visit (`visit` in the answers: 1 is a new customer). A
business with a ladder on gives visit N+1's coupon when visit N (1 to 3) is
redeemed (`next`, an item with `ladder: { step, of: 4, business }` and
`validUntil`), and on visit 1 also pass-on coupons (`passOns`). An item's
`passOn` is `give` (you earned it: give it to a friend with `send_note`, it
can't be redeemed or dropped) or `use` (a friend gave it to you). Limits:
`too_soon` (one coupon a visit: `wait_hours`, 20, between redemptions there),
`coupon_expired`, `pass_on_for_friend`, `not_first_visit`, `limit_redemptions`
(20 a day); giving: `already_a_customer`, `already_has_pass_on`, `not_tradeable`.

### Other new functions

- `deals_near(lat, lng, since)`: up to 10 offers within 2 km, new or changed
  since `since` (3 days by default). Anyone may call it; the app's closed-app
  alerts send a spot rounded to about a kilometre.
- `count_counter_visit(code, kind, visitor)`: `install` from the Play install
  referrer (`counter=<code>`), once per phone.
- `accept_privacy(version)`, `delete_my_account()`.
- `offer_classes()`: the five classes and which are open (epic and legendary
  closed for now).

## Trading

Players find each other by **handle**: `set_handle(handle)` sets the player's
(3 to 20 lowercase letters, digits or `_`; errors `bad_handle`,
`handle_taken`). Nobody can see another player's inventory, which would show
where they've been: players choose items to put **up for trade** with
`set_for_trade(item_id, true)`, and others see only those.

- `player_shelf(handle)`: another player's name, level and the items they've put
  up for trade. Null if there's no such player.
- `propose_trade(to_handle, give, ask = [])`: offer 1 to 5 of your items
  (`give`, item ids) for up to 5 of theirs that are up for trade (`ask`). An
  empty `ask` is a gift. Errors: `player_not_found`, `trade_with_self`,
  `bad_trade`, `item_not_available`, `limit_trades` (10 open at once).
- `my_trades()`: open trades both ways, and those decided in the last 14 days:
  `id`, `status`, `fromMe`, `other` (`handle`, `name`), `give`, `get`, `at`,
  `expiresAt`, `decidedAt`. Trades expire after 7 days.
- `answer_trade(trade_id, accept)`: the other player accepts or declines.
  Returns `status`: `accepted`, `declined`, or `failed` if an item changed
  hands or was used since (then nothing moves). Error: `trade_not_found`.
- `cancel_trade(trade_id)`: the proposer withdraws it.

A business can make an offer untradeable: then it can't go up for trade, be
offered, or be left on the map (`not_tradeable`). Otherwise whoever holds an
offer can redeem it; the per-person limit counts captures, not trades.

## Quests

Quests are built by the database every 15 minutes from offers whose businesses
opted in: a common offer first, one or two uncommon ones, and a rare one last,
each from a different business, open at the same hours, a short walk apart.
Quests of one kind of business get a theme (`theme`, `themeName`, like "Coffee
crawl").

- `public_quest(quest_id)`, `public_quests_in_bounds(west, south, east, north)`:
  a quest's stages, in order, with each stage's drop.
- `my_quests()`: quests the player has started, unfinished first, with
  `progress`.

## Events

Businesses on the Events plan make events on the website from their own drops:
a **hunt** (find every stop, in any order) or a **trail** (in order), for a set
time. The app needs no special handling: capturing a stop counts. Show events
from `app_nearby`, and open one with `public_event(event_id)`: `title`,
`description`, `format`, `startsAt`, `endsAt`, `live`, `stopXp`, `bonusXp`,
`bonusPoints`, `reward` (the offer given for finishing, while it lasts),
`stops` (`position`, `dropId`, `drop`) and the player's `progress`.

## The player

`my_player()`: `handle`, `name`, `xp`, `points`, `level`, `levelXp` (XP the
level started at), `nextLevelXp`, `captures`, `sightMetres`, `bagSlots`,
`bagUsed`, `questsDone`, `eventsDone`, `tester` and `testMode` (only here: the
`player` other calls return leaves them out).

Only offers use the bag's spaces (since 2026-12-02): `bagSlots` at once (10 to
start), with `bagUsed` in use. They're for coupons worth real goods and services.
Events have their own: `eventSlots` (50 to start), with `eventsHeld`. Objects,
collection items, messages and awards take no space. An award for a hunt or a
community set says which in `award.kind` (`trail` or `tour`). Capturing, picking up, an event reward
and accepting a trade answer `bag_full` or `events_full` when there's no room
(`their_bag_full`, `their_events_full` when the other player has none).

## Collections

Anyone can make collections on the website: sets of collectible objects. An item
is an object drop with `collectible` in its JSON: `collectionId`, `collection`
(its name), `style` (`series`, `tiered`, `limited` or `custom`),
`position` and `count` (3 of 10), `rarity` (`common`, `uncommon`, `rare`,
`ultra_rare` or `legendary`), `copies` (how many will ever exist),
`remaining` and `onMap`. With `onMap` false (the usual) it shows up only within
the player's sight, like any drop, and the website's public map leaves it out;
the app tells the player when one comes into range. With `onMap` true it's on
the map from up to 10 km away (`far` in `app_nearby`). Every item has a cap: up to 10 copies on Free, 100 on Plus, 1,000
on Business and Events. Its rarity can't change, and its edition can't grow,
once a copy is out. When the last copy is captured the drop leaves the map, and
capturing it after that answers `all_collected`.

A copy is an inventory item on the `collectibles` shelf, with the item's
`rarity` and its `copy` number. Collectibles take no bag space. Holding one of
each item at once (captured or traded for) gives the collection's award: an
item with `drop.award` (`collectionId`, `collection`, `number`, `count`),
numbered in the order people finished (`copy`), worth 100 XP, not tradeable.

The website's calls: `my_collections()`, `save_collection(payload)`,
`delete_collection(collection_id)`, `set_collectible(drop_id, collection_id,
rarity, copies, on_map)` and `unset_collectible(drop_id)`.

## Trails and tours

Anyone can make trails and tours on the website: routes through their own drops
(of any kind). A **tour** (`kind` `tour`) is open: every stop is on the map from
afar (up to 10 km, in `far`), to visit in any order, and its stops' order is the
suggested path. Capturing every stop finishes it. A **trail** (`kind` `trail`)
is a scavenger hunt, like this: A stop has `trail` in its JSON: `trailId`,
`trail` (its name), `kind`, `position` and `count` (stop 2 of 8). The first stop is on
the map from afar. Each later stop shows up, and can be captured, only once the
player has captured the stop before (stops they captured earlier, in any order,
count). Then it's in `far` wherever the player is, up to 50 km away, so the app
can draw the walking route to it. Capturing the last stop gives the trail's
award: an item with `drop.award` (`trailId`, `trail`, `number`, `count`),
numbered in the order people finished (`copy`), worth 100 XP, not tradeable, on
the `collectibles` shelf. The maker can't take a stop back off the map.

### `app_trails(lat, lng)`

The trails for the Quests tab: the ones the player is on or has finished,
anywhere, first, then ones starting within 10 km, nearest first, up to 50. Not
the player's own. Each has `id`, `kind`, `title`, `description`, `awardTitle`,
`owner` (`name`, `kind`), `count`, `reached` (a trail's stops done in a row from
the first; a tour's stops done in any order), `award` (`number`, `at`; null until
finished), `stops` (`position`, `title`, `done`, and for a tour `lat` and `lng`;
a trail's `title` is null for stops after the next one) and `next` (the next
stop's drop, with `distance`: a tour's nearest stop not captured yet; null when
finished or when it isn't on the map right now). Errors: `bad_location`.

The website's calls: `my_trails()`, `save_trail(payload)`,
`delete_trail(trail_id)`, `set_trail_stops(trail_id, drop_ids)` and
`add_trail_stop(trail_id, drop_id)`; `save_trail` takes `kind`. Plans allow 1
trail or tour of up to 10 stops on Free, 5 of 25 on Plus, and 25 of 50 on
Business and Events.

## Quests players make

A player builds a quest in the app from coupons that businesses opted into quests:
3 to 6 stops, each from a different business, each within 5 km of the one before,
ending in a rare coupon (the prize). Its maker can share it with friends. Progress
is the stops captured in a row from the first; capturing the last one finishes it
(150 XP). Its stops always show for players who can see it, whatever their rarity,
and can be captured even when they're later stages of one of Hololoco's own quests.

- `quest_options(lat, lng)`: coupons open for quests within 5 km, nearest first.
- `save_player_quest(payload)`: `{id?, title, shared, stops: [drop ids]}`. Errors:
  `quest_title`, `quest_stop_count`, `quest_stop_twice`, `quest_stop_not_open`,
  `quest_same_business`, `quest_last_not_rare`, `quest_stops_too_far`,
  `limit_player_quests` (20), `quest_not_found`.
- `share_player_quest(quest_id, shared)`, `delete_player_quest(quest_id)`.
- `my_player_quests(lat, lng)`: yours and friends' shared ones: `id`, `title`,
  `shared`, `mine`, `owner`, `count`, `reached`, `finished`, `stops` (`position`,
  `dropId`, `title`, `business`, `rarity`, `savings`, `lat`, `lng`, `live`, `done`)
  and `next` (the next stop's drop, with `distance`).

## The Events list

Events (found events' drops, from `app_found_nearby`) aren't captured or shown in
AR: capturing one answers `event_add_instead`. From anywhere, a player adds an
event to their list or marks it interesting, and the app's Events screen shows
what's on around them (`app_found_nearby` with a wide radius) and their list.

- `mark_event(drop_id, status)`: `status` is `added`, `interested`, or null to
  take it off. Errors: `not_an_event`, `bad_status`, `limit_events` (200).
- `my_event_list()`: each event's drop with `mark`, `markedAt`, `over` (it has
  ended) and `live` (still on the map), soonest first.

Events captured before this change moved to the list as `added`.

## Friends

Players become friends by request, by trading name (`handle`), and send each
other notes: text up to 500 characters with no links, and optionally an item
from the bag as a gift (it must be tradeable, and their bag needs room).
Strangers can't send notes. Drops can be for friends only (`audience`
`friends` in `save_drop`), and so can items left on the map (`for_friends`).

- `my_friends()`: `handle` (yours), `friends` (`id`, `handle`, `name`, `since`,
  `unread`, `last`: `body`, `at`, `mine`, `gift`), `incoming` and `outgoing`
  requests (`id`, `handle`, `name`, `at`) and `blocked`.
- `request_friend(handle)`: asking someone who already asked you makes you
  friends. Errors: `player_not_found` (nobody by that name, or they blocked
  you), `own_handle`, `player_blocked` (you blocked them), `already_friends`,
  `limit_requests` (50 waiting).
- `answer_friend(user_id, accept)`, `remove_friend(user_id)` (also takes back a
  request), `block_player(user_id)` (ends the friendship and any requests; they
  can't find you), `unblock_player(user_id)`. Each answers like `my_friends`.
- `send_note(to_id, body, item_id = null)`: answers the note (`id`, `mine`,
  `body`, `item`, `at`, `read`). Errors: `not_friends`, `empty_note`,
  `note_too_long`, `note_links`, `limit_notes` (200 a day), `item_not_found`,
  `item_not_available`, `not_tradeable`, `their_bag_full`, `their_events_full`.
- `my_notes(friend_id)`: `friend` and the last 100 `notes`, oldest first; marks
  theirs read.
- `report_note(note_id, reason)`: hides it from you and keeps it for staff.
- `drop_item(item_id, lat, lng, mock, for_friends = false)`.

## Mock locations and testers

The app checks whether Android's position comes from a mock-location app and
passes `mock` to `capture`, `pick_up_item`, `take_back_drop` and `drop_item`.
With `mock` true they answer `mock_location`, so nobody plays from a place
they aren't.

A tester can. Testers are accounts in `private.testers`, which only the
database owner can add to (in the SQL editor:
`insert into private.testers (user_id) values ('<account id>')`). A tester
turns test mode on and off with `set_test_mode(enabled)`, which returns
`my_player` (`not_tester` for anyone else). With it on, their mock position is
accepted and the 250 km/h check is skipped, and their captures don't move the
place that check measures from. With it off they play exactly like everyone.

## Posting from the app

Players with a profile name and age check can post messages from the app with
the website's `save_drop(payload)` (see `lib/drops/types.ts`, `DropInput`).
Their plan's limits apply, as on the website.

## Explore and scans

The middle button is Explore: a mode for finding deals with scans (migration
`20261209215012_explore_scans`).

- **Scans are bag items** (`kind` `scan`, shelf `scans`, one of the bag's spaces).
  The item has `scan: {kind, sizeM, minutes}` (kind `deal`, `fore`, `secret` or
  `deep`; size 500, 1500 or 4000 m, and only 500 for secret and deep; 5, 15 or 60
  minutes) and `expiresAt` (only today's free scan). Bigger and longer is rarer:
  deep is epic; secret, 4 km or 60 min rare; 1.5 km or 15 min uncommon.
- `app_explore(time_zone)`: hands out today's free scan once a day (common Deal
  500 m 5 min, not giftable, gone at the player's midnight; `dailyWaiting` when the
  bag is full), then returns `scans`, `active`, `eyes`, `eyesLeft`, `owed` (earned
  scans waiting), `streak {days, best, today}` and `player`.
- `claim_scans(owed_ids = null)`: takes waiting scans into the bag while there's
  room (`bagFull` when some had to stay). Streaks, level-ups, finished quests,
  hunts and events, and ladder visits earn scans; they wait here so a reward never
  fills the bag by itself.
- `use_scan(item_id, lat, lng, at_lat, at_lng, accuracy_m, mock)`: `lat`/`lng` is
  the player, `at_*` the ring's middle. Within max(size, sight) of the player it's
  around you and snaps to the player; Secret sight and Deep only work there
  (`around_you_only`); at most 50 km away (`scan_too_far`) and 5 at once
  (`limit_scans`). Returns the scan and counts `deals`, `upcoming`, `secrets`.
- `app_nearby` adds `scans` (running), `scanned` (offers beyond sight inside your
  Deal or Deep scans, and secret ones inside Secret sight), `upcoming` (offers that
  open in the next 24 hours inside Foresight or Deep scans, with `opensAt`) and
  `eyes`. A secret offer within 70 m shows without a scan, and can be captured.
- `app_businesses(west, south, east, north)`: storefronts (set-up businesses) for
  the map, without their deals.
- `place_eye(lat, lng)` / `remove_eye(eye_id)`: Watch eyes, three at a time, a week
  each, private. `open` once a deal appears or opens within 50 m after placing.
- Offers have `secret` (rare and epic only, set from the offer flow). Drops have
  `scanPickup` when collecting them gives a scan (staff set these with
  `set_scan_pickup(drop_id, kind, size_m, minutes)`).
- `player_json` has `streakDays`.

## Lyte (the thin build)

The Lyte app (branch `HOLOLOCO_Lyte`) uses these. docs/lyte-gates.md lists what Lyte switches off.

| Call | Who | What |
|---|---|---|
| `lyte_gift(lat, lng)` | anyone | The nearest welcome deal within 3 km, for a new player's first pin: `{ dropId, title, savings, business, distanceM }`, or null. |
| `lyte_save(drop_id, share?)` | signed in | Saves a deal: no distance, no bag limit; the offer's own rules hold (live, welcome once, per person, stock). Saving again hands back the same item. Errors: `welcome_taken`, `already_saved`, `sold_out`, `not_available`, `own_drop`, `limit_saves`. |
| `lyte_unsave(item_id)` | signed in | Takes it off the list; the stock goes back. |
| `lyte_saved()` | signed in | Every deal you hold (`item_to_json` plus `ladderNow` and `blastEndsAt`), soonest to run out first. |
| `lyte_redeem(drop_id? \| item_id?, counter, lat, lng, accuracy_m, mock, share?)` | signed in | At a counter card, within 150 m. `counter` is the card's link or code (scanned) or its 6-digit backup code (typed). Never raises: `{ ok: false, error }` or `{ ok: true, method, visit, firstVisit, next, ladderNow, check, … }`. Five misses in two minutes means `slow_down`. |
| `lyte_share(drop_id)` | signed in | Your share link's code for a deal (the same each time): `hololoco.com/s/<code>`. |
| `lyte_open_share(code)` | anyone | Counts an open (not the sender's) and returns `{ code, dropId, from, drop }`. |
| `lyte_ladder(business_id)` | signed in | `{ business, visits, steps, level, next }`, or null without an active ladder. |

When a friend redeems a deal through a share link for their first visit there, the sharer gets
the business's thank-you coupon (inventory source `thanks`), once per friend per business.
Blasts arrive as inventory source `blast` with `snapshot.blast.endsAt`.

The business side (website) has `lyte_business_stats(days)`, `lyte_send_blast(payload)`,
`lyte_save_thanks(payload)`, `lyte_thanks()` and `lyte_counter_codes()`.
