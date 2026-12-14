# The M0 adapter contract

What `game/act1.lua` does around `lib/combat` and `lib/neural_combat`, written down so
that `game/pilot.lua` and `scripts/pilot/adapter.lua` can be built from it without
rereading the incumbent. It serves DESIGN.md sections 1, 6, 8 and 10. Line numbers
are `game/act1.lua` as of 2026-11-23 unless another file is named (`combat.lua:N`
is `scripts/lib/combat.lua`, and so on). Nothing here proposes a change: where the
incumbent does something odd, the adapter does it too, and section 1.2 says so.

## 0. The scope

**In (from the third slice, 2026-11-23):** everything the `level12` build plays on the way to
level 12, from a fresh character: the opening (the players count, the portal by the Den, the
Blood Moor, the Cold Plains waypoint), the Den with its reward and credit, levelling and its
restarts, the quest record refresh and the waypoint read, town services, waypoints fetched on
the way, gear changes in the field and in town (`gear`, `identify`, `bot.swap_gear`), the hire
at level 8 and the Rogue (`hire`, `revive`, `rogue_shop`), recovery (potions, the dry/hurt
reset, the portal trip, the chicken, save and exit, death to a new game and the corpse), and
the next game. Every state of act1 is ported but five.

**Out by default:** Andariel, the Countess, Blood Raven as a quest, the respec, and progression past
level 12 (the `respec`, `raven`, `raven_reward`, `countess` and `andariel` states, Andariel's
boss supply staging, and the objective's progression branches).

**Act I completion:** `act1.build = 'level12+andyfinish'` enables Andariel in the pilot.
The existing objective and farm route lead to Catacombs Level 4. Supply staging after
an urgent portal still requires `bench.boss_supply_recovery`.
The pilot and incumbent share the fight state in `lib/andariel.lua`. When the pilot sees
her die, it refreshes the quest record and publishes `act1.finished = 'done'` once the
client records the reward as pending or collected.

**Preconditions for a run:** `act1.build` names the variant (the harness's `-Build`;
`level12` is the default of the level-12 work); the character is on the build order
(`combat:off_build`). The run ends at the finish latch (section 8.3).

**The stop rule** (`pilot/scope.lua`). Where the incumbent would act on an intent outside the
scope, the pilot refuses it at the branch, before the branch's first side effect, wherever it
is decided: `SCOPE.refuse(intent, reason)` logs `pilot: OUT OF SCOPE <intent> (<reason>)`,
publishes a typed terminal result, and unwinds the tick (a Lua error carrying `SCOPE.STOP`;
`game/pilot.lua` catches it and nothing else). The refusals:

| intent | where | act1 |
|---|---|---|
| `andariel` | Without `andyfinish`: `decide` on Catacombs Level 4 (the machine's `go`); the objective's progression branch and its next-act switch, before `set_flag('progress')` | 3250, 3301, 2496, 2604 |
| `raven` | `decide`, `RAVEN.due` (before `trip:to` or a waypoint is chosen) | 3229 |
| `countess` | `decide`'s Countess goal; `go('countess')` | 3339, 3333 |
| `boss_supply_stage` | Without `andyfinish`: `decide`'s staging branch; `PORTAL.stage_boss_supplies` before it writes the stage | 3216, 2209 |
| `respec`, `raven_reward` | the machine's `go`, before the old state's `exit` (nothing leads to either for `level12`) | |

The result, in the store: `pilot.out_of_scope` (the intent; the harness's key), and
`pilot.out_of_scope.reason`, `.state`, `.game` (`charon.game_id()`), `.frame`, `.level`,
`.area`, `.xp`. After the unwind the pipeline enters the guarded `save_exit` (escape menu
receipt included) with the reason `out of scope: <intent> (<reason>)`; the machine refuses
every transition after it but `save_exit` and `failed`. The pilot's `save_exit` is the only
owner of the leave: the harness writes its result and lets the script leave (section 8.3). A
run that stops this way is censored, and a registered parity segment that should have
exercised the refused branch counts it as a coverage failure, never a success.

## 1. The frame pipeline

The host calls the global `tick(frame, ms)` once a game frame. act1 defines it twice:
the control tick (5842-6227) is saved as `bot.control_tick` (6289), and the wrapper
(6290-6325) replaces the global.

### 1.1 Steps in order

Wrapper, before the control tick (6290-6300):

| # | lines | what |
|---|---|---|
| W1 | 6292-6293 | `deadline = charon.wall() + 8` (wall time; under `CHARON_DETERMINISTIC` it is the script clock) |
| W2 | 6294 | While farming for boss supplies or with `bench.explore_frame`, share a fresh per-frame planning context across exploration, point routes and door approaches when both native jobs are available. Otherwise `bench.async_explore` sets a numeric deadline for exploration alone. |
| W3 | 6295-6296 | `neural.deferred_forecast, neural.forecast_deadline = true, deadline`; `neural.pending_forecast = nil` |
| W4 | 6299-6300 | `bot.travel_deadline = deadline`; `trip.mover.route_deadline = deadline` |
| W5 | 6301 | remember `explorer` and `bot.state` |

Control tick (5842-6227). "Sends" names what can put a request on the wire in that step.

| # | lines | reads | writes | sends | returns early |
|---|---|---|---|---|---|
| C1 | 5843-5847 | `game.ready()` | `bot.data.recovery_encounter = nil`; `trip:discard_leg_resume()` | – | yes, when not ready |
| C2 | 5848-5850 | `game.me()` | farm-attempt trace (`lib/farm_attempt`, opt-in); `trip:observe_leg(me, frame, ms)` (leg timing bank) | – | – |
| C3 | 5851 | `bot.data.recovery_encounter` | may clear it (`bot.check_recovery_encounter`, 5767) | – | – |
| C4 | 5852-5853 | `trip.mover.route_plan.area` | `trip:release_plan()` when the plan's area is not hers | – | – |
| C5 | 5854 | store `gear_request*` | clears them on a new game id; **raises a Lua error** if a gear request is retained in this game without its ledger (1618-1627) | – | (error) |
| C6 | 5855 | supply records | `stock.upkeep(me)`: steps every durable potion request (`supplies.lua:251`) | lift, handoff and return phases of an owned potion request | – |
| C7 | 5856 | | `leveling.observe` (measured rates) | – | – |
| C8 | 5857 | | | the `save_exit` state's tick | yes, in `save_exit` |
| C9 | 5858-5859 | `MOVEMENT.pending(bot)` | `owner`, `protected` (= an owner other than `portal_read`/`portal_out`) | – | – |
| C10 | 5860 | `bot.data.panel_close`, `bot.data.reward` | | the state's tick (panel close or reward) | yes, when either is set and no owner |
| C11 | 5861 | | | | yes, in `done` or `failed` |
| C12 | 5862-5868 | gear/respec/hire/revive/rogue_shop/portal revive requests | | the state's tick | yes (all out of scope but the portal revive, 5866) |
| C13 | 5874-5889 | `bot.repeated` (set by `lib/fsm` on the 12th identical transition in 30 s) | clears it; store `act1.repeated` | `act.key(27)` if the waypoint panel is open and not protected | yes, after going to `save_exit` or aborting |
| C14 | 5890-5893 | `me.alive` | `go('dead')` | the `dead` state's tick | yes, when dead |
| C15 | 5894-5896 | quest 6 after a sync | `go('done')` | | yes |
| C16 | 5897 | area | flag `deep` once in the Catacombs | – | – |
| C17 | 5899-5903 | | room trail log (`bot.note_room`, `bot.rooms_summary`) | – | – |
| C18 | 5904 | | `bot.swap_gear` (out of scope: the pilot stops here instead) | gear | yes, when a change starts |
| C19 | 5906 | | `travel_players` (only in `travel`) | `act.players` (no-op for `players_by_gold` builds: 761-762) | – |
| C20 | 5907 | | `keep_players` when not protected (1362-1400) | `act.players` | – (raises on an unacknowledged count) |
| C21 | 5908 | | `explorer:observe(me, combat:monsters())` | – | – |
| C22 | 5911-5920 | `me.can_act` | `stall.frozen_since` | – | yes: `save_exit` after `FROZEN_MS` 5000 |
| C23 | 5923-5951 | position mark (area, x/3, y/3, experience) | `stall.mark/since/count/last`; logs | – | yes: `decide` after 60 s without a mark change, no owner and no urgent portal; `save_exit` on the third such stall (the count resets when the mark next changes more than 120 s after the last stall) |
| C24 | 5954-5964 | experience, gold+stash, `combat.kills`, areas seen, `combat.target_life/5` | `stall.gain/gain_at` | – | yes: `save_exit` after `NO_GAIN_MS` 240 s out of town |
| C25 | 5965 | **last tick's** `elite_reserve`, `hold_mana`, `reserve_open`, `boss_at`, `heal_first`, `mana_need` | `combat:upkeep(me)` (`combat.lua:626`): supplies upkeep, `observe_life`, disengage in town, `observe_missiles`, `spend_points`, `drink`, `refill_belt` when nothing threatens within 12 | stat/skill points, potions (hers and the Rogue's), a belt transfer | – |
| C26 | 5966 | | `stamina.upkeep(me)` | a stamina potion | – |
| C27 | 5969-6019 | gold, area, players count, scrolls, state | the campaign flags, in this order: `combat.elite_reserve` (5999), `combat.hold_mana` (6009), `combat.spend_at` (6010, only when `spend`), `combat.melee_ok` (6016, logged when it changes), `combat.save_mana` (6019) | – | – |
| C28 | 6020-6040 | life, healing count, state, `combat:stuck()`, `combat:dry(me)` (with this tick's flags), `combat:out_of_mana()`, `combat:threat(me, 24)` | `hurt`, `dry`, `stuck`, `in_transit` | – | – |
| C29 | 6043-6063 | life samples over `BURST_MS` 2 s | `stall.life`; `close` (hostiles in 5), `near` (in 8; 1 with ground fire, a missile lane, or a ranged hostile in 24) | – | – |
| C30 | 6064-6099 | | chicken: `go('save_exit')` with `farm_left`, `px_setback`, `progress_failed` | – | no (falls through) |
| C31 | 6102-6126 | `bot.town_heals` | emergency portal: `go('portal_heal')` or `go('save_exit')` on the third from one place (`emergency_again`, 2813); `combat.resting = false` | – | only on the third-emergency exit |
| C32 | 6127-6133 | | boss slow loss (out of scope) | – | – |
| C33 | 6134-6180 | `hurt`, `dry`, `stuck` | levelling reset to `save_exit`, `portal_heal`, `retreat`, `collect`, `bot.dead_end` | – | no |
| C34 | 6182-6192 | `portal_urgent_at`, `retreat_started` | `save_exit` on `PORTAL_ESCAPE_MS` 4 s (urgent portal) or `RETREAT_MS` 60 s | – | no |
| C35 | 6193-6195 | `MOVEMENT.pending(bot)` (fresh), portal_heal out of town before the visit | | the state's tick | yes |
| C36 | 6196-6199 | `activate_waypoint` past its budget | | the state's tick | yes |
| C37 | 6200-6202 | `sync_quests` past 10 s | | the state's tick | yes |
| C38 | 6204 | | `loot:grab(me)` | a pickup within grab range | – |
| C39 | 6205-6221 | `travel`: target kept or `combat:threat(me, 12, travel_filter(me))`, else `passage_heading`; `farm` with no target: `passage_heading` | `combat.sight[target.id] = nil` | – | – |
| C40 | 6222 | | `combat:dodge(me, target, passage, retain)`, `retain` = state is `clear`/`farm`/`countess`/`andariel` | a dodge move or cast | yes, when it dodged |
| C41 | 6223 | | `combat:buff(me)` | a buff cast or skill swap | yes, when it cast |
| C42 | 6226 | | `bot:tick()` (the state machine step) | whatever the state asks | – |

Wrapper, after the control tick (6302-6325):

| # | lines | what |
|---|---|---|
| W6 | 6303 | `bot.watch_idle(frame)`: a stand of 25 frames out of town is logged once with every owner's state |
| W7 | 6304-6307 | `bot.explore_deadline = nil`; a pending exploration choice of the previous explorer is cancelled when the explorer or the state changed |
| W8 | 6308 | `trip.mover.route_deadline, bot.travel_deadline = nil, nil` |
| W9 | 6309, 6230-6258 | `bot.advance_route_jobs(neural, deadline)`: cancels the deferred detour and escape in `portal_heal`/`save_exit`/not ready; drops a detour whose target changed or whose fight did not run this frame (`combat.fight_frame ~= charon.frame()`); drops an escape after death, town or area change; then, with time left, advances the detour (after `trip:release_plan()` and releasing the state's route job) or the escape. Native work only, no requests |
| W10 | 6310-6318 | `neural.pending_forecast`: discarded in `portal_heal`/`save_exit`/not ready, else `neural:resolve_forecast()` (shadow; native work only) |
| W11 | 6319-6323 | `combat_forecast.report_admission` of `neural.forecast_admission`, then cleared |
| W12 | 6324 | `bot.farm_attempt_trace.flush(bot)` |

### 1.2 Order the adapter must reproduce, accidental or not

(Corrected and completed by section 8.2 item 3, from the review m0-sol-1; where the two
disagree, 8.2 and the code are right.)

1. **Upkeep reads last tick's flags.** C25 (`combat:upkeep` → `drink`, `spare_mana`)
   runs before C27 writes `elite_reserve`, `hold_mana` and `spend_at`; C28's
   `combat:dry` then reads this tick's. On the first tick of a game or after a reload
   `elite_reserve` is nil, and `spare_mana` (`combat.lua:51-57`) keeps the last two
   mana potions back whatever her gold (it tests `== false`), while `hold_mana` nil
   holds nothing. DESIGN.md section 10's note; reproduce exactly, nil included.
2. **A transition in the emergency block runs the new state's tick in the same
   frame.** C30-C33 call `bot:go` and fall through. A chicken's `save_exit.enter`
   runs at once (it may send Escape to close the escape menu, 5527-5542), C38-C41
   are skipped because the state is `save_exit`, and C42 runs `save_exit.tick`,
   which sends `act.leave_game()` in the same frame. A `portal_heal` entry returns
   through C35 (`portal_heal` out of town before the visit) into its first tick,
   which can read the scroll or click the portal in the same frame.
3. **`portal_urgent_at` is written after the entry that clears it.** C31 calls
   `go('portal_heal')`, whose `enter` sets `portal_urgent_at = nil` (4934-4953), and
   then sets `bot.data.portal_urgent_at = bot.data.portal_urgent_at or t` (6126).
   The 4-second urgent clock (C34) depends on that order.
4. **Death is seen late behind a pending panel close.** C10 returns into the state's
   tick while `panel_close` or `reward` is set and nothing owns movement, before C14
   looks at `me.alive`. A death during a waypoint panel close therefore reaches
   `dead` only after `RAVEN.close` settles; an unanswered close fails the run
   (`'failed'`, 2901). The same holds for C12's reconciliations.
5. **Owner checks are taken twice.** C9's `owner` is computed before anything in the
   tick and governs C18, C20 and the stall watchdog (C23); C35 asks
   `MOVEMENT.pending` again after the emergency block, so a receipt retired by an
   emergency transition in C30-C33 no longer holds dispatch at C35.
6. **`players(m, 1)` on state entry does nothing for this build.** `warm`, `farm`,
   `activate_waypoint`, `take_waypoint` and the other recovery states call `players(m, 1)` (3065, 4594, 3572, 3766, 4936, 5217, 5485, 5514,
   5528, 5561); with `players_by_gold` (the sorceress, and `level12`) and no `kept`
   it returns at once (762). The count changes only in C20 (`keep_players`, out of
   town, with no hostile within 12 and `act.ready()`) and in the opening (1866). A
   new game does not reset it to one. `travel_players` (C19) likewise does nothing
   for this build except log state in `px_from/px_to`.
7. **`supplies.upkeep` runs three times a tick** (C6, inside C25, inside `drink`),
   which is harmless only because a record is stepped once per frame
   (`supplies.lua:154`, `polled_at`/`polled_frame`). An adapter that polls supplies
   in another order must keep that guard on the same frame number.
8. **`reflexes` reconfigures the shared loot object.** Each call sets
   `loot.radius` and `loot.valuable_radius` from its sight (826-827); C38's
   `loot:grab` then runs with whatever the last state tick left there.
9. **Two waypoint refusal records.** `take_waypoint` refuses a destination in the
   chunk-level table `wp_refused` (885, 3774-3778), which dies with the Lua state, so
   with the game; `activate_waypoint` writes `m.data.wp_refused = area` (3598, 3656),
   which also dies with the game but holds one area only. Both are read in
   `known_waypoints` (886-893) and `select_waypoint` (1923-1955).
10. **The route deadline exists only inside the control tick.** `bot.travel_deadline`
    (W4) is what `activate_waypoint.enter` reads as `m.travel_deadline` (3577) to
    decide on asynchronous routes, and what the waypoint mover is given each tick
    (3736). A state entered outside the control tick would get synchronous routes.
11. **The stall watchdog sends `decide` with the reason `'stalled'`**, and
    `decide.exit` discards the trip's leg resume (3090) unless going to `farm`. The
    repeat watch (C13) counts `x>decide:stalled` like any other transition.

### 1.3 Game start, area change, game end, reload

- **Game start.** The host creates a new Lua state and runs the chunk
  (`features/Scripting.cpp:556-571`): build, combat, loot hooks, `visit`, the
  machine in `warm` (3062-3087; it records `m.data.spawn` for the corpse), and
  `GEAR.check(me0)` (1652) raises if a gear request of this game survives. The
  first tick follows in the same frame. `warm` fights within 10 out of town and
  generates one level's exits per tick (BFS) before `decide`.
- **Area change.** No hook. C4 releases a trip plan for another area; `combat`
  keys missiles and monsters per area and frame (`combat.lua:754-760, 926-983`);
  W9 drops an escape job for another area; `farm` reads `me.area ~= farm_area` and
  keeps the explorer of the farm area; `bot.rooms_summary` logs the left area.
- **Game end.** `on_game_end` (5816-5830) runs only on a normal world teardown:
  clears `recovery_encounter`, tears down the farm-attempt trace,
  `trip:release_plan('game_teardown')`, cancels the explorer's choice job and the
  neural detour and escape jobs, `leveling.end_game()`, finishes a pending
  save-and-exit request as done (it is proved only here), reports the action tally,
  the forecast report and the stance audit. Then the state is closed.
- **Reload** (`/lua reload`, a changed file): Unload and Load without
  `on_game_end`. Everything in Lua is new (machine in `warm`, `m.data`, combat and
  neural state, receipts, `wp_refused`, `avoided`, `stall`); the store survives
  (section 4): durable potion requests continue (`supplies.lua:20`), point
  allocations continue (`combat.lua:168-222`), a gear request blocks commands.
  Native jobs left open are released with their handles.

## 2. What the combat modules need from their surroundings

### 2.1 Construction (once per Lua state)

| what | where |
|---|---|
| `build = builds.for_class(me0.class, store.get('act1.build'))`; a variant name that does not exist raises | 286; `builds.lua:390-407` |
| `combat = combat_lib.new(build)` builds `neural = neural_combat.new()`, which applies store `train.residual` (`lib/residual`) and builds the stance with store `train.stance` | 288; `combat.lua:92-103`; `neural_combat.lua:288-294`; `stance.lua:27` |
| `combat.neural.deferred_detours = map.begin_path ~= nil and charon.frame ~= nil and charon.wall ~= nil` | 289 |
| `loot = loot_lib.new()`; `loot.can_walk = function(me) return not combat:holds_checked_leg(me) end` (the loot mover's guard while combat holds a leg) | 292, 295 |
| `gather = loot_lib.new(30)` (collect); `containers = require('lib.containers').new(12)` | 296-297 |
| `trip = travel.new({ avoid = solid_zones, async_routes = true, observe_legs = true })` | 354 |
| `visit = new_visit()`: `services.new(wanted, POTION_ORDER)` with `wanted` = `POTIONS` or `DEEP_POTIONS` (flag `deep`), `yps` 0 unless progressing, `isc` = unread finds; `POTION_ORDER` mana first for `mana_first` builds | 357, 379-396, 355 |

**Hooks act1 installs on shared modules** (they change what the libraries do, so
the adapter installs the same ones, in the same chunk order): `loot_lib.min_sale`,
`loot_lib.gold_per_cell` (293-294); `services.liquid = RAVEN.liquid` (1271: gold above
a restock and the staff fund); `services.upgrade` (1710: the staff purchase at
Akara); `loot_lib.candidate` (1779), `loot_lib.surplus` (1801), `loot_lib.wear`
(1810); `loot_lib.SUPPLIES.yps` on every `new_visit` (391). DESIGN.md section 6 does
not list these; without them a town visit buys and sells differently.

### 2.2 Retained across frames

One `combat` and one `neural` per Lua state; nothing in the driver recreates them.
Their state lives in their own fields (target, plan, escape progress, pinned, misses,
potion timers, missile samples, `stuck_since`, `outlast`, the neural's detour,
escape and forecast jobs, aim and kite memory). Durable across reload, in the store:
potion requests (`supplies.potion.*`) and point allocation (`combat.allocation.*`).

### 2.3 Fields the driver writes on `combat`, in order

Per tick, C27, after `combat:upkeep` (C25):

1. `combat.elite_reserve = not stocked_up`, `stocked_up` = gold+stash >= (SUPPLY_OK+2)×60 = 480 (5991, 5999)
2. `combat.hold_mana = me.area == 2 and not spend` (6009)
3. `combat.spend_at = charon.now()` only when `spend` = `build.spend_players` and the configured count >= it (6007-6010; nil for `level12`)
4. `combat.melee_ok = easy and (not stocked_up or not town_near or den_retreat) or broke_dry or broke_mode or not town_near` (5969-5998, 6016), where `easy` = Blood Moor, the Den or monster level <= 2; `funded` = gold >= 120 or (easy and sellable loot); `broke_dry` = not funded and no sellable loot; `broke_mode` = `bot.data.poor` (set by `objective`, 2484); `town_near` = `spare_scrolls() > 0`
5. `combat.save_mana = not spend and state == 'clear' and area == Den and not den_pack.gone or false` (6019; false in the slice)

Elsewhere: `combat.resting = false` before every emergency transition (6110, 6130,
6141, 6170); `combat.target_id, combat.plan, combat.resting = nil, nil, false` when a
dry traveller or a shooter-zone crossing releases the fight (842, 852);
`combat.sight[target.id] = nil` before travel re-checks its kept target (6209);
`combat.boss_last`, `combat.boss_at`, and `combat.spend_at` from the opening (5296,
5380, 5411, 1444) are out of the slice and stay nil.

### 2.4 Methods the driver calls, with their arguments

| call | from | arguments |
|---|---|---|
| `combat:upkeep(me)` | C25 | |
| `combat:dodge(me, target, passage, retain)` | C40 | `target`: in `travel`, the kept `combat.target_id` if usable, within 12, accepted by `travel_filter(me)` and `value.priority >= 0` or within 4, else `combat:threat(me, 12, travel_filter(me))`; nil elsewhere. `passage`: the function `passage_heading` (729-734: `trip:dodge_heading(me)` or the explorer mover's `heading(me)` in its level) in `travel` with no target and in `farm` with no `combat.target_id`; nil elsewhere. `retain`: true in `clear`, `farm`, `countess`, `andariel`. Also `combat:dodge(me)` alone from `portal_heal` while its crossing is pending (5148, 5162, 5198) |
| `combat:buff(me)` | C41 | |
| `combat:threat(me, radius, accept)` then `combat:fight(me, radius, accept)` | `reflexes` (846, 857) | `radius` = the state's sight: `farm` 24 (`CLEAR_SIGHT`) in its area and 12 (`TRAVEL_SIGHT`) elsewhere, `travel` 12 (`opening_sight` is 12 after the Den), `corpse` 12 on the way and 24 in its area; `accept` = `travel_filter(me)` when travelling (sight 12), `worth_filter(me)` when `worth` is set (`farm`), nil for `corpse`. No focus in the slice (4353, 5297, 5412 are boss states) |
| `combat:threat(me, 10)`, `combat:fight(me, 10)` | `warm` out of town (3073) | |
| `combat:threat(me, 6)`, `combat:fight(me, 6)` | `retreat` (5246-5247) | |
| `combat:disengage(game.unit('monster', combat.target_id))` | `reflexes` when an accept filter rejects every threat and a target is held (861) | |
| `combat:dry(me)`, `combat:stuck()`, `combat:out_of_mana()`, `combat:threat(me, 24)` | C28 | |
| `combat:hostiles(me, r)` | C29 (5, 8, 24), `keep_players` (12), `travel_filter` (8), `AVOID.blocked` (9), `note_packs` (30), `crowd` (24), `leave_reach` (5), portal decisions (7, 12), `reflexes` travelling (sight) | |
| `combat:observe_missiles(me)`, `combat:ground_clear(me)` | C29; portal departure (5172-5173) | |
| `combat:winning(0.4)` | C30, C31 | |
| `combat:projected_health_percent(me, life)` | C33 (6138) | |
| `combat:pack_lethality(me, unit)` | `note_packs` (606), `travel_filter` (717) | |
| `combat:is_pinned(me)` | `worth_filter` (587), `travel_filter` (692) | |
| `combat:holds_checked_leg(me)` | `loot.can_walk` (295) | |
| `combat:loot_safe(me, item)` | `reflexes` → `loot:approach` (828) | |
| `combat:usable(unit)`, `combat:monsters()`, `combat:known_skills()`, `combat:off_build()` | 6211, 5908, objective/leveling, decide (3109) | |
| `neural.cast_power(known)`, `neural.blows(unit)`, `neural.power_at` | `observe_leveling`, `objective`, `farm.enter`; `note_packs` (624); gear | |
| `neural:cancel_detour()`, `neural:cancel_escape()`, `neural:advance_detour(me, target, deadline)`, `neural:advance_escape(me, deadline)`, `neural:resolve_forecast()` | W9, W10, `on_game_end` | |

### 2.5 Fields the driver reads back

`combat.kills` (C24, the room trail), `combat.target_id` (C39, `travel_filter` 701,
`reflexes`, W9, logs), `combat.target_life` (C24), `combat.resting` (logs),
`combat.missile_lanes` (C29, `travel_restock`), `combat.sight` (C39),
`combat.build` (C27), `combat.plan` (W6), `combat.fight_frame` (W9),
`neural.detour_request`, `neural.escape_request`, `neural.escape_job`,
`neural.deferred_detours`, `neural.deferred_escape`, `neural.pending_forecast`,
`neural.forecast_admission` (W9-W11, `on_game_end`), `neural.last_pick` (W6),
`neural.version`, `neural.stance` (`on_game_end`).

### 2.6 Calls that send by themselves

`combat:upkeep` (points, potions, the Rogue's potions, a belt transfer, a durable
request's next phase); `combat:fight` and `neural:execute` behind it (a cast, a
skill swap, an attack, a move or an interaction with a blocker), returning
`'fighting'`/`'resting'`/`'clear'` and no receipt: ownership of the tick is consumed
when `reflexes` returns true after `fight` (857-858), and the state returns. `combat:dodge`
(a move along a tactical leg, a defensive Frost Nova or cast, breaking a blocker in
a stalled escape, `combat.lua:848-889`); `combat:buff` (a skill swap or a cast).
`loot:grab` and `loot:approach` (a pickup, a short move). `stamina.upkeep` (a drink).
None of the W steps send.

## 3. States in the slice

Common to all: a state's `tick(m)` returns nothing to stay or `(next, reason)`;
`lib/fsm` runs `exit` of the old and `enter` of the new on the same call
(`fsm.lua:41-66`) and counts `(from, to, reason)` for the repeat watch. `m.data` is
`bot.data`. `flag(x)` is store `act1.<name>.<x>`.

| state | functions (lines) | library calls | store / `m.data` | clocks |
|---|---|---|---|---|
| `warm` | 3062-3087 | `map.exits` (pcall) per level; `combat:threat/fight(me, 10)` out of town | `data.warm_queue`, `warm_seen`, `spawn` | one level a tick |
| `decide` | 3089-3360; in the slice the path is: cursor → `town` (3093-3097); flag `corpse_area` in town → `corpse` (3100); `sync_quests` unless `quests_synced` (3102); off build → `bot.abort` (3116-3123); `sync_waypoints` once a session (3159-3165); quest 6 → `done`; leaving town clears `town_done` (3168); `visit:needs` → `town` (3193); a corpse unit in sight sets the flag → `corpse` (3204-3208); then for `follow_pay` after the Den: Catacombs 4 → `andariel` (3250, out); `objective(m, me, nil, true)` (2480-2640), `cash_in` (2643-2673) → `portal_heal`/`retreat`/`save_exit`; no goal → `save_exit`; `goal.refresh` → `save_exit`; route-time trial (opt-in) adjusts the goal; → `farm` | `stock.cursor_owned`, `combat:off_build`, `travel.route`, `leveling.*`, `travel.leg_time_snapshot`, `lib/progression` | flags `corpse_area`, `waypoints_read`, `progress`, `farm_left`; `data.quests_synced`, `waypoints_synced`, `build_checked`, `town_done`, `objective`, `poor`, `cash_left`, `portal_town_only/passage/sell`, `spent` | none |
| `sync_quests` | 3362-3368; `RAVEN.start_sync` 2907, `RAVEN.sync` 2911-2958 (`act.request_quest_refresh`, proof = `game.quest_revision()` changed since the first send; no panel), `RAVEN.close` 2855 for the panel variant | | `data.quest_sync`, `quests_synced` | `QUEST_SYNC_MS` 10 s → `save_exit`; retry after `QUEST_RETRY_MS` 1 s, three sends at most; C37 ticks it past 10 s from anywhere |
| `sync_waypoints` | 3446-3504; `WAYPOINT.click` 131 (proof: panel open; `tries` 2; `limit` by distance), `move.beside`, `RAVEN.close(..., 'waypoint')` | `lib/move` (`sync_wp_mover`), `lib/action` | flags `wp.<level>`, `waypoints_read`; `data.wp_click`, `wp_spot`, `waypoints_synced` | action frames 10; walk by mover |
| `town` | 3506-3523: `visit:tick(me)` to `'done'`, then `visit = new_visit()`, `town_done`; a stale reward-pending Den record → `sync_quests` | `lib/services` (whole visit: heal, sell, buy, belt, repair, stash) | `data.cursor_wait`, `town_done` | `services` `VISIT_TIMEOUT` 90 s; `TRADE_MS` 240; gold settle 30 frames |
| `take_waypoint` | 3763-3832: `WAYPOINT.click`, `WAYPOINT.ride` 157 (ready: panel open and the panel's list has `to`; proof: `area == to`), `off` (3774-3778: strikes flag `wp.<to>`, `wp_refused[to] = true`, closes the panel), `RAVEN.close` | `lib/move` (`ride_mover`), `move.beside(…, 3)` | `data.waypoint_to`, `wp_click`, `wp_ride`, `wp_spot`, `panel_close` | action frames 10; click `limit` = distance / 9.4 × 25 + 10 frames |
| `activate_waypoint` | 3569-3761: budget `wp_timeout` (`ANCHOR_WAYPOINT_MS` 90 s, recovery 45 s, `OPTIONAL_WAYPOINT_MS` 30 s, the farm's via 150 s); click as above; the unfilled room (`lib/roomsetup`, 3666-3688); absent 2 s within 8 → `no_wp`; ring of spots (3735-3750) | `lib/move` (`wp_mover`, async with the route deadline), `lib/roomsetup`, `lib/netlog` | flags `wp.<area>`, `no_wp.<area>`; `data.wp_*`, `no_wp`, `wp_refused`, `wp_resume` | above; C36 forces its tick past the budget |
| `travel` | 3525-3567: `travel_players`, `replan_around`, `reflexes(me, 12, true)`, `select_waypoint` → `activate_waypoint`, `travel_restock` → `portal_heal`, `AVOID.tick_trip` | `lib/travel` (`trip:tick`, `to`, `replan`), `map.invalidate` | flags `travel_resets`, `travel_reset_target`; `data.failures` | more than three failures → `save_exit`; more than three such resets toward one target → `failed` |
| `farm` | 4587-4932; `enter` (4593-4751) takes the objective, `farm_via`, `farm_commit`, `farm_wp_walk`, `trip:to(area, goal)`; `tick` (4752-4931): Catacombs 4 → `decide`; `select_waypoint`; objective changed → `decide`; `cash_in`; `recovery_restock` (gold farm only); explorer made in the area (`explore.new(area, nil, solid_zones, avoid_zones)`, `forward = true`, `accept = worth`); `replan_around`/`note_packs`; `reflexes(me, 24 or 12, true)`; the way there by waypoint (`take_waypoint`, `activate_waypoint`, a portal to town for a waypoint, `trip:to`); `explorer:tick(me, bot.explore_deadline)`; exhausted → `spent`, `decide` | `lib/explore`, `lib/travel`, `lib/leveling`, `lib/farm_attempt` | `data.farm_area`, `farm_via`, `farm_commit`, `farm_wp_walk`, `farm_portal_tried`, `spent`, `objective`, `portal_town_only/passage` | `FARM_DRY_MS` 90 s (gold farm only; the sorceress has `gold_farm = false`) |
| `portal_heal` | 4934-5212: `enter` resets the trip (`from_area`, `visit_done`, receipts); out: `PORTAL.read` (916; proof: a portal of hers that was not there) or `PORTAL.through(portal, TOWN)` (945; proof: in town; `broken` on another area); in town: the visit, `town_portal`, then `PORTAL.through(portal, from_area)` and `PORTAL.reconcile_back` (1022); unsafe return → `decide` via waypoint; `exit` → `MOVEMENT.retire` (1009) | `lib/services`, `lib/move` (`portal_mover`) | flags `portal_x/y`, `gold_farm`; `data.portal_read/out/back`, `visit_done`, `from_area`, `portal_urgent_at`, `portal_return_unsafe`, `portal_town_only/passage/sell`, `town_portal` | crossing/read: 10 frames, `tries` 2, click limit by distance; urgent `PORTAL_ESCAPE_MS` 4 s (C34) |
| `retreat` | 5214-5260: walk home by `trip:to(TOWN)`; recovered 0.8 life / 0.5 mana → `decide`; `combat:threat/fight(me, 6)`; one replan on failure | `lib/travel` | `data.retreat_started`, `retreat_den`, `retreat_replanned` | `RETREAT_MS` 60 s |
| `collect` | 5513-5524: `gather:tick` until nothing nearby, 30 s, or a hostile within 5, then `data.after` | `lib/loot` | `data.after`, `after_why` | 30 s |
| `dead` | 5483-5507: `enter` sets flags `corpse_area`, `deaths`; alive again → `save_exit`; Escape every 2 s from 1.5 s while in death mode 17 | | flags | 1.5 s, 2 s |
| `save_exit` | 5526-5557: `enter` closes the escape menu (`action`), resets `boss_supply_stage`, counts `corpse_exits` from `corpse`/`dead`, reports the tally; `tick` sends `act.leave_game()` once (`done` never true: `on_game_end` proves it) | `lib/action` | flag `corpse_exits`; `data.exit_close`, `exit_request` | action frames 10 for the escape menu |
| `corpse` | 5559-5649: from the spawn point (`data.spawn`) in town; not there after 2 s → `save_exit` (three games); else walk to `corpse_area`, search it with an explorer, `act.interact(corpse)` proved by the corpse unit's disappearance | `lib/move` (`corpse_mover`), `lib/explore`, `lib/travel`, `lib/action` | flags `corpse_area`, `corpse_exits`; `data.corpse_request`, `corpse_looked` | 15 s to the spawn, 2 s looking, 120 s search; pickup limit by distance |

**Recovery transitions, from the tick (C30-C34) in the slice:** chicken →
`save_exit` (life < 0.25 with two within 5; < 0.15 with one near; a two-second loss
as large as what is left, unless `combat:winning(0.4)`); the emergency portal only
where `bot.town_heals` (5757: progression, a boss fight, before the Den) or the
state is already `portal_heal` (6104), which is not the case in the slice: there `hurt` (life < 0.5, no
healing) is a levelling reset to `save_exit` unless the projected health is >= 50
(6136-6145); `dry` → `portal_heal` with a spare scroll, `retreat` when hurt and
within a screen of town, `collect` first when loot is near, or `bot.dead_end`
(5799: `save_exit`, four at one level → `bot.abort`); a broke dry sorceress fights on
(`combat.resting = false`). Death → `dead` → `save_exit` → next game → `decide` →
`corpse`.

## 4. Shared and persistent state

Store keys the slice touches (process-wide; survive reload and new games unless
the owner clears them):

| key | owner | read by | lifetime |
|---|---|---|---|
| `act1.build` | harness | chunk (286) | run |
| `act1.abort`, `act1.finished`, `act1.repeated` | `bot.abort`, `done`/`failed`, C13 | harness; C13 | run |
| `act1.<name>.corpse_area`, `corpse_exits`, `deaths` | `dead`, `save_exit`, `corpse` | `decide`, `corpse` | until the corpse is recovered |
| `act1.<name>.dead_end.level`, `dead_end.count` | `bot.dead_end` | itself | run |
| `act1.<name>.deep` | C16 | `new_visit` | run |
| `act1.<name>.farm_left` | chicken in the farm area (6092) | `objective` | until the level changes |
| `act1.<name>.wp.<level>`, `waypoints_read` | `sync_waypoints`, `activate_waypoint`; struck by `take_waypoint.off` | `known_waypoints`, `decide` | run |
| `act1.<name>.no_wp.<level>` | `activate_waypoint` | `select_waypoint`, `farm` | until the waypoint is seen |
| `act1.<name>.portal_x/y` | `portal_heal` | `den_return` (out) | run |
| `act1.<name>.progress`, `progress_fails.<level>`, `px_down.<level>.<mlvl>` | `objective`, chicken | `objective`, `keep_players` | run |
| `act1.<name>.travel_resets`, `travel_reset_target` | `travel` | `travel` | until arrival |
| `act1.<name>.gear_request`, `gear_request_game`, `gear_request_player` | `GEAR.record` (gear) | C5, `GEAR.check` | until settled; a different game clears them |
| `act1.<name>.objective` | `PROGRESS.show` (a label, not the objective table) | the harness overlay | run |
| `act1.<name>.gold_farm`, `farm_dry` | decide, farm, `portal_heal` | decide | until her supplies recover |
| `act1.<name>.tower_px_cap` | the chicken in the Tower | the players count | run |
| `act1.<name>.raven_hires` | `hire` (a cold Rogue tried) | decide | until a cold Rogue is hired |
| `pilot.out_of_scope`, `pilot.out_of_scope.*` | `SCOPE.refuse` (pilot only) | the harness | run |
| `supplies.potion.*` | `lib/supplies` | itself | across reload; purged on a new game id |
| `combat.allocation.*` | `lib/combat` points | itself | across reload |
| `travel.leg_totals.v1` | `lib/travel` | `objective` | run |
| `leveling.v2.*` | `lib/leveling` | `objective`, `farm` | run |
| `value.lands.<class>` | `lib/value` | `lib/value` | run |
| `services.antidote.<game>.*` | `lib/services`, `lib/combat` | same | game |
| `train.residual`, `train.stance`, `train.progression` | harness | construction, `lib/progression` | run |
| `bench.*` (`async_explore`, `farm_route_time`, `recovery_encounter`, `farm_attempt_trace`, `forecast_*`) | harness | W2, `objective`, C3, farm-attempt, neural | run |

Chunk-level state of act1 (lost on reload and on every new game, since each game
is a new Lua state): `build`, `combat`, `loot`, `gather`, `containers`, `trip`,
`visit`, `explorer`, `stall`, `avoided`/`avoid_checked`, `leaving_solid`/`leaving_pass`,
`crossing`, `replanned`, `wp_refused`, `level_pay`, `tower_px_exposure`, `cash`,
`outfit`/`outfit_seen`, `candidates`, `surplus_seen`, `level_gate`, `AVOID.held`,
`GEAR.swapped`, and the machine with `m.data`. Library module state with the same
lifetime: `lib/stamina` (`walking`, `retry_at`), `lib/loot` (`last_pickup`,
`retry_after`), `lib/action` (`tally`), `lib/supplies` (count caches).

What must survive: a reload keeps the store (pending potion requests and
allocations continue; the quest record is refreshed again because `quests_synced`
is in `m.data`; the waypoint read is not repeated because of `waypoints_read`). A new
game keeps the store and nothing else; the corpse flag makes the corpse its first
work.

## 5. Build list for the next slice

In dependency order. Each module is done when its check passes; none changes a
frozen file.

1. **`scripts/pilot/state.lua`**: the slice's decision state as one table per Lua
   state: the `m.data` fields of section 3, the chunk-level tables of section 4,
   and accessors for the act1 flags under the same store keys (`act1.<name>.<flag>`,
   so that a pilot run and an incumbent run read each other's records). Check: a
   host test round-trips every store key of section 4 and shows the chunk-level
   tables reset on a new Lua state.
2. **`scripts/pilot/capture.lua`**: typed capture of each tick (game id, area,
   player, frame, client inputs read, every request with its owner and receipt,
   clock samples, native job replies at publication) and replay injection.
   Check: a replay of a recorded tick reproduces the same request list; capture
   stays bounded at normal pacing.
3. **`scripts/pilot/adapter.lua`**: section 2: construction and hooks (2.1) in
   chunk order; the per-tick flag writes (2.3) after upkeep; the filters
   (`worth_filter`, `travel_filter`, `reflexes`, `passage_heading`, `AVOID`
   and `note_packs`) and the calls of 2.4 with their arguments; W1-W12. Check: the
   fixtures of section 6 for facts 5-8 run unchanged against the adapter's movers
   and upkeep; a unit test drives one tick and asserts the order upkeep → flags →
   dry/stuck → emergency → loot → dodge → buff → state, with the first-tick nil
   `elite_reserve`.
4. **`scripts/pilot/supervisor.lua`**: C13, C14, C22-C24, C29-C34 and the dry/hurt
   block, with `bot.dead_end`, `bot.abort`, the stop rule of section 0, and the
   death → corpse invariant. Check: host fixtures for the chicken (each of the three
   rules), the levelling reset, the urgent-portal clock (with the order of 1.2 item
   3), the frozen, stall and no-gain watchdogs, and the repeat watch's two-game abort.
5. **`scripts/pilot/upkeep.lua`** (only as the incumbent orders it): C6, C25, C26
   and C38, with `supplies`' once-a-frame guard. Check: facts 8 and 9's fixtures;
   the three-polls-a-tick case yields one step.
6. **The states of section 3** (in `adapter.lua` or `scripts/pilot/states.lua`):
   `warm`, the slice's `decide`, `sync_quests`, `sync_waypoints`, `town`,
   `take_waypoint`, `activate_waypoint`, `travel`, `farm`, `portal_heal`, `retreat`,
   `collect`, `dead`, `save_exit`, `corpse`, each with its `MOVEMENT` keys
   (975-992) and `exit` retirement. Check: the fixtures of facts 1-4 and 10 pass
   with the pilot's states in place of act1's (the harness in
   `tests/script_pilot_fixtures.lua` loads a driver file; point it at the pilot).
7. **`scripts/game/pilot.lua`**: the pipeline only (W1-W12, C1-C42) calling the
   modules above. Check: DESIGN.md section 6's gate: the two short targeted traces
   replay with the same command kind, target, count, ownership and effect as the
   incumbent on the same replies; whole-tick timing at normal pacing reported for
   both.

## 6. The ten fixtures

(The third slice moved facts 1, 2, 4 and 10 to both real dispatchers and named each
mutant's assertion anew: section 8.4. The table below is the second slice's.)

New cases are in `tests/script_pilot_fixtures.lua`, run first in a Lua state of
their own by `tests/script_host.cpp`. Planted faults were run from a copy of the
tree (`work/m0-mutants/mutate.py`), never in place; the host test's `require` and
relative `dofile` resolve against its working directory.

| fact | existing coverage | cases added | planted bug | failing assertion |
|---|---|---|---|---|
| 1 portal | `script_campaign.lua` 813-902 (positive, late, refused), 1417-1435 and 1532-1555 (pending crossing owns dispatch), 1579-1599 (chicken retires read and crossing), 1600-1673 (return owns dispatch; wrong area; limit; `save_exit`/`dead` preemption) | stale: a crossing retired by `save_exit` stays failed when she then arrives in town, the tally is unchanged, and a new trip asks afresh; a return retired by death is not credited when she stands in its area, nor by a new trip | `MOVEMENT.retire` no longer finishes a pending receipt | `fact 1: preemption retires the crossing locally, once` |
| 2 quest refresh | `script_campaign.lua` 136-236 (revision proof, unchanged bits, no panel, record before the send, late reply, timeouts), 281-291 (town → `sync_quests`), 380-390 and 772-797 (bits alone prove nothing) | a banked skill point and a stat allocation (with changed bits) do not settle the refresh in 20 frames; a stale pending record after services still routes to `sync_quests` with the point banked | `RAVEN.sync` takes a banked point as the fresh record | `fact 2: a banked point, an allocation or changed bits do not settle the refresh` |
| 3 unfilled room | `script_libraries.lua` 528-604 (classification; out, shown, back, objects; filled on the way out; back and empty after 10 frames; no fresh room; arrived with nothing new) | stale: rooms already shown before the trip are no news, and objects reported while the room is not near prove no fill; preempted and late: the fill seen after sixty frames of combat proves the trip with no further step | the proof drops `state.near` | `fact 3: objects in a room not shown to her prove no fill` |
| 4 waypoint ride | `script_campaign.lua` 1975-2061 (not activated, no answer, arrival, two clicks, late panel), 2062-2160 (preemption), 427-438 (delayed close sent once) | a refusal sends no ride and closes once; a delayed close keeps ownership for five frames with no second request; the refused destination stays excluded this game when the list later shows it; a new game does not re-admit it from the struck record, and does from a fresh list | `take_waypoint` forgets `wp_refused` | `fact 4: a refused destination is not hers again this game, whatever the list says now` |
| 5 movement admission | `script_move.lua` 28-53 (active path is no progress; mismatched goal), 101-120 and 185-197 (refused, not ready), 199-226 (first dispatch after combat arms the clock; a resend keeps it), 238-275 (exact cell, arrival radius) | late: a first displacement just inside the window is progress, and the exact cell ends the request from one send with nothing resent after; stale: a motion snapshot from an earlier frame does not retain the leg | `issued_motion` accepts an earlier frame | `fact 5: a snapshot from an earlier frame is no evidence: the leg is asked again` |
| 6 doors and breakables | `script_move.lua` 122-162, 347-457 (mode proof, refusal, deferred intent, disappearance is not proof, area and death, preemption), 459-617 (doors, containers): all five kinds | none | `move:interact` takes an unloaded object for proof | `script_move.lua:402: unobserved disappearance is never destruction proof` |
| 7 duplicate window (Lua) | `tests/frame_wait.cpp` 90-124 (the game-paced clock); `script_service_actions.lua` 429-431 (same shelf item spaced), 222; `script_action.lua` 29-39 (late effect prevents a resend) | distinct trades: the second goes on the frame the first is proved; `lib/move`: an idle admitted leg is not resent within 240 ms and is resent once at 280 | `purchase` holds every trade for the window; and (b) `move` resends after 150 ms | `fact 7: a different item is bought on the frame the first is proved, with no sender delay`; (b) `fact 7: the same coordinate request is not repeated within the sender window` |
| 8 belt (Lua) | `script_host.cpp` 3808-3833 (`BeltSlots::Find`, slide and drink guards); `script_service_actions.lua` 230-252 (ineligible, effect proves, native refusal not resent); `script_supplies.lua` 445-488 and 590-640 (receipts, late receipt, exclusivity, new game) | `combat:refill_belt`: no slot, no request; a native refusal leaves no request or reservation and is retried after 200 ms, not at once; another potion in the belt does not prove this one, the exact item does; death retires a pending transfer and a late placement is not credited | `owned` matches any potion of the code; and (b) `refill_belt` retries at once | `fact 8: another potion arriving in the belt is not this one`; (b) `fact 8: the refused transfer is not asked again at once` |
| 9 trade proof | `script_service_actions.lua` 403-450 (answer proves, answered gold prices the next, refusal fails, ledger expires, sale), 254-313 (effect then gold; no effect; bounded), 194-227 (unrelated arrival, tome); `script_supplies.lua` 326-380 | a refusal leaves `funds` at the stats; an unrelated arrival proves nothing and grants nothing; answers older than the request neither refuse nor prove it; the late answer's gold stands until the stat agrees | `trade_answer` reads answers older than the request | `fact 9: answers older than the request neither refuse nor prove it, and move no money` |
| 10 players count | `script_campaign.lua` 3242-3460 (P1/P8 by hop, wrapped revision, unsupported game, unacknowledged and rejected requests), 5540-5570 (not in a fight); `tests/player_count_abi.cpp` 141-173 | the opening's count is acknowledged before its first `trip:to`; unacknowledged, nothing moves; after the Den, a resident cohort within 12 and not-ready hold the change, one proved assignment follows, none is resent, none in town, the right count under an unchanged revision is no proof | `keep_players` drops the hostiles check; and (b) the opening walks before it sets the count | `fact 10: monsters already about keep the life they spawned with`; (b) `fact 10: the count is set and acknowledged before the first step toward where it spawns` |

Gaps the fixtures could not close without changing a library (left as they are):

- **Fact 8, the slot.** A belt receipt proves the exact item id and `location ==
  'belt'` (`supplies.lua:160`), not the slot `game.belt_slot` predicted when it
  was sent. The C++ guard (`ActToBelt`, `framework/script_actions.cpp:396-419`)
  is what keeps the slot right.
- **Fact 10, cohorts.** No code models eligible spawns or cohorts; the incumbent's
  only protection for resident monsters is "no change with a hostile within 12",
  and it does not set the count before a waypoint ride, only on the first quiet tick
  out of town (C20). Unsupported remote games are rejected by `supported` alone.
- **Fact 7, the 50 ms window.** No Lua code paces skills and attacks against it;
  `combat`'s `ACTION_MS` (80) is longer and covers it.
- **Fact 2, the banked point.** No code reads skill points as credit; the case
  guards against an adapter that would.

## 7. The implementation (2026-11-23)

Built in the order of section 5. `game/pilot.lua` is the pipeline (C1-C42 and W1-W12, one
call a row); everything else is in `scripts/pilot/`. The decision code is act1's own, cut
from `game/act1.lua` by line range and otherwise unchanged: every name that was a chunk-level
local of act1 is a field of one state table (`pilot/state.lua`), which each module takes as its
environment, so the ported code reads and writes the same names with the same lifetimes. The
modules are installed in act1's chunk order wherever loading has an effect (the first
`new_visit()` before `unread` exists; the hooks on `lib/services` and `lib/loot`; `GEAR.check(me0)`
before the machine). Each file names the act1 lines it holds.

| module | holds |
|---|---|
| `rules.lua` | the constants |
| `state.lua` | the state table, the chunk-level tables of section 4, the flag accessors |
| `adapter.lua` | construction (2.1), the filters and reflexes, the players count, the opening's restriction; and the adapter's steps in the frame (W1-W12, C1-C4, C16-C21, C27, C39-C41, `on_game_end`) |
| `requests.lua` | waypoint click and ride, portal read and crossings, `MOVEMENT`, panel closing, the quest refresh |
| `hooks.lua` | the gear and money hooks (`services.liquid`, `services.upgrade`, `loot_lib.candidate/surplus/wear`), the gear evaluation decide asks, `swap_gear` |
| `objective.lua` | the objective, waypoint and restock rules, farm candidates, `PROGRESS` |
| `machine.lua` | the slice's states under `lib/fsm` and the stop rule |
| `supervisor.lua` | C9-C15, C22-C24, C28-C37, the abort, the dead end, town heals, repeated emergencies |
| `upkeep.lua` | C6, C7, C25, C26, C38 |
| `trail.lua` | the room trail, idle stands, the deferred route jobs |
| `capture.lua` | the typed capture and replay |
| `scope.lua` | the stop rule (section 0; added in the third slice) |
| `states/*.lua` | the fifteen states of section 3, with `done` and `failed` (and from the third slice every state but five: section 8) |

### Discrepancies between this contract and `game/act1.lua`

The code was taken as ground truth; none of these changed the port.

- Section 0 and 3 (`decide`): the hire condition is `RAVEN.liquid(me) >= HIRE_MIN_GOLD`, and
  `RAVEN.liquid` is gold and stash less a restock (820 gold for `level12`) less the staff fund
  (3,500 until she wields a weapon adding two levels to her attack). A level-8 character goes to
  `hire` only with 4,620 gold or more, or with the staff.
- Section 4 leaves out three per-character flags the slice writes: `objective` (`PROGRESS.show`,
  2148; the harness reads it), `farm_dry` (decide, 3316) and `gold_farm` (decide, farm,
  `portal_heal` 5071); and `tower_px_cap` (the chicken, 6086, Tower only).
- Section 1.2 item 5: C9's `protected` also governs C13 (Escape on an open waypoint panel), and
  C9's `owner` governs C10.
- Section 0's out-of-scope entries also come through `bot.swap_gear` as `identify` (5682), not
  only `gear`.
- `WAYPOINT.ride` ends at line 173; `HIRE_MIN_GOLD` is line 174 (section 1 cites neither).

### Deviations

- The machine is named `pilot`: its transitions log as `pilot: a -> b` and the harness counts
  them with `-GameScript pilot` (which sets `-Fsm pilot`). The ported log lines keep their text,
  `act1:` prefixes included, so the harness's tools read both drivers alike.
- (Superseded by section 0 in the third slice: the stop is now refused at the branch, and
  hire, gear and the opening are in scope.) The stop rule is on the machine's `go`: any transition into a state outside the slice (from
  decide, from `swap_gear`, from anywhere) is the stop. The incumbent's states outside the slice
  and the code only they use are not ported: `DEN_PACK`, the gear change ledger
  (`GEAR.descriptor` to `GEAR.record`, except `GEAR.check` and `GEAR.clear`), `boss_restock`,
  `RAVEN.reset`. Their predicates that decide reads (the hire, the Rogue's gear, the staff) are.
- `pilot/capture.lua` wraps the `act` and `town` request functions of the Lua state with
  pass-through recorders (arguments and returns unchanged). Under the harness, the template's
  command recorder is installed after the script and so sits outside the pilot's: it takes and
  clears the `lib/intent` label first, and the pilot's own record has no purposes there.
- Section 5 item 3's check that facts 5-8 "run unchanged against the adapter's movers and
  upkeep": those facts live in the libraries, which the pilot uses as they are. The fixture file
  runs every case twice, the second time after loading the pilot (`PILOT_FIXTURE_DRIVER`), and
  facts 1-4 and 10 then run through the pilot's states.

## 8. The third slice: the whole run to level 12 (2026-11-23)

### 8.1 The port, and the end of the generator

The rest of act1 was cut by the same method as section 7 (the old code moved, run against the
shared state table, names and order unchanged): the states `hire`, `den_marker`,
`opening_clear`, `identify`, `gear`, `opening_moor`, `den_return`, `rogue_shop`, `revive`,
`den_reward` and `clear` (`pilot/states/`), and the code left out before because it was out of
scope: `DEN_PACK` (act1 1463-1536, in `adapter.lua`), the gear change ledger (`GEAR.identity`
to `GEAR.record`, 1543-1651, in `hooks.lua`), `boss_restock` (1964-1987, `objective.lua`) and
`RAVEN.reset`/`RAVEN.reward` (2959-3012, `requests.lua`). `machine.lua` lists every state in
act1's order; `scope.lua` is new (section 0).

**`work/pilot-port/gen.py` was a one-time port.** Its last run, with these ranges, is the
pilot as of this slice; from now on the modules under `scripts/pilot/` are the source and are
edited by hand, and `game/act1.lua` is only the reference. Each module keeps its header naming
the act1 lines it came from. Hand edits since the generator: the stop rule's refusals in
`states/decide.lua` and `objective.lua`, each marked `-- pilot: the stop rule`; `machine.lua`,
`scope.lua`, `state.lua`, `capture.lua`, `upkeep.lua` and `game/pilot.lua`, which were never
generated.

### 8.2 The review's corrections (work/yarb/council/m0-sol-1.md)

In its order. "Applied" means in code and tests; "contract" means corrected here, with the
code as ground truth; "open" is in 8.5.

1. **Opening replay and terminal outcomes.** Applied: the opening, the Den and every other
   state `level12` reaches are ported; `failed` and `done` are kept as act1 has them
   (`act1.finished`); the finish is a distinct latch (8.3).
2. **Stop at the excluded decision, one owner for the exit.** Applied: section 0; the harness
   reads the typed result and leaves the leave to the script (8.3). The hire, the revive, the
   Rogue's shop and fitting, the tome and the gear changes are now in scope, so the review's
   cases of them (a Fire Arrow Rogue, an empty slot, the revive in `portal_heal`, the tome in
   the service visit) run as act1 runs them.
3. **Frame schedule.** Contract: section 1.2 is corrected by these, each checked against the
   port. C9's owner is sampled after readiness, route cleanup, the gear guard, durable supply
   settlement and the levelling observation; any sampled owner defers C10 and blocks the
   60-second stall; `protected` (an owner other than `portal_read`/`portal_out`) gates the gear
   swap (C18), `keep_players` (C20) and the repeat watch's Escape (C13). The owner is asked
   again at C35. A pending panel close gets its state tick before `me.alive` is read when
   nothing owns movement; an unanswered close goes to `failed`. Upkeep (C25) reads last tick's
   flags; on a fresh `combat.new` `elite_reserve` and `hold_mana` are nil, and `spare_mana`
   keeps two back unless the elite/boss window or `reserve_open` overrides it or
   `elite_reserve == false`. `fsm:go` runs `exit` and `enter` inline: a transition in C30-C34
   can tick the new state in the same frame (subject to C35-C41); the third same-place
   emergency and the repeat, frozen, stall and gain branches end the tick without it. The
   burst chicken needs `near >= 1` and is the branch `winning(0.4)` qualifies; the two
   low-life chickens do not consult it. The hurt reset runs when dry, or when the projected
   health (nil read as zero) is under 50%. `combat.resting = false` is written on the portal,
   dry and hurt branches named in C31-C33, the branch that continues included, and is not a
   reset before every transition. `reflexes` sets the loot radii to 6/12 travelling and 12/nil
   otherwise and runs safe loot approach, the leave-reach mover, the composed filters, the dry
   and shooter-zone releases, `fight`, `disengage`, then containers; it returns true after
   `fight` whatever the send count. `dodge` returns true on a hold in fire or an unresolved
   escape. The retained travel target's immune exception is `< 4`.
4. **Fixtures through the real dispatchers; mutants attributed.** Applied (8.4).
5. **Fixture oracles.** Applied for facts 1, 2, 4, 7 (native), 8 (attempt and admission
   apart, the slot) and 10, partly for 6; open for the rest (8.5).
6. **Evidence gaps.** Belt slot: stated as today's behaviour, an open gap (8.5). Spawn
   cohorts: the opening's fence is tested (the count proved before the first step; refused,
   unacknowledged and stale answers move nothing); post-Den `keep_players` keeps its quiet
   check; no cohort model. The 50 ms window: a native fixture (8.4).
7. **Constructor, transition and persistence tables.** Contract, in part: section 4 gains the
   per-character keys `objective`, `gold_farm`, `farm_dry`, `tower_px_cap`, `raven_hires`,
   `gear_request`, `gear_request_game` and `gear_request_player`, and the run keys
   `pilot.out_of_scope*`. The rest of the review's section 7 is the code's own behaviour,
   carried by the port unchanged; it is not restated here.
8. **A reproducible parity comparison.** Applied as full-run paired replays (8.3, 8.6): the
   whole request stream of both drivers under the deterministic clock, per seed. The short
   preregistered traces of DESIGN section 6 are subsumed by it for M0.

### 8.3 The harness (work/yarb)

- **The finish latch** (`game.template.lua`): the first observation with the client's level 12
  or more, the Den's quest record `completed` and not `reward_pending`, and the quest record
  revision moved since the game's first tick (a fresh record). It is split `l12` ("Level 12
  credited"), written with its time and experience (`latch_s`, `latch_xp` in `result.txt` and
  the train table), and `-Until level.12` ends on it, for either script. A banked point, the
  Den's clear split or the level alone is not it.
- **One owner of the leave.** For the outcomes a script makes itself (`act1.abort`,
  `pilot.out_of_scope`) the harness writes the result once and lets the script's own
  `save_exit` leave; it leaves itself only if the script has not within 10 s of game time. For
  its own outcomes (the latch, the deadline, a stop file, an error) the harness leaves.
- **The command recorder** wraps every binding that can send (the players count, the quest
  refresh, keys and panels, item moves, points, and the town's trades and hirelings, besides
  the original ten), pass-through.
- **The players count at launch.** `act.players` persists in the settings, and a worker's
  folder kept what its last episode left: one seed's two arms began a fresh character at P1
  and at P8. `run.ps1` now starts a fresh character on a worker at P1 (`StartPlayers` in
  `launch-state.json`).
- `plan.py` takes an arm `name=build:script` and `--seeds N`; `compare.py` reads either
  machine's transition lines.

### 8.4 Tests

- `tests/script_pilot_dispatch.lua` (new): facts 1, 2, 4 and 10 through both real dispatchers
  (the world of `tests/pilot_world.lua`; the real tick, machine, receipt library and
  `on_game_end`), each assertion made of each driver's own run and naming its fact and
  driver, and the two runs compared request for request. It replaces the direct-handler cases
  that loaded act1 with a stub machine.
- `tests/script_pilot_fixtures.lua`: the library facts (3, 5, 7, 8, 9), fact 6 by the shared
  suite `tests/script_move.lua` run inside the block, the belt slot case, then the dispatcher
  cases.
- `tests/script_pilot_diff.lua`: new scenarios for the opening's first steps (the count before
  the trip and the first step), a Den clear ending in credit, a change of gear in town, the
  hire at level 8 (a Rogue who shoots cold, a new game), and the stop rule on Andariel's level
  (the same streams up to it, nothing after but the save and exit, the typed result).
- `tests/frame_wait.cpp`: the sender's duplicate windows (`NET_D2GS_CLIENT_Send`, 0x478350:
  opcodes 0x05-0x11 but 0x0B within 49 ms, others within 199 ms, 0x3A never, identity against
  the last packet of any opcode) on `FrameWait::SenderClock`: a skill dropped at one frame and
  sent at two, a general request dropped for four frames and sent at the fifth, a distinct one
  at once, a stall of wall time still one frame, and real time in menus.
- `work/m0-mutants/mutate.py`: a clean control first; each of 20 mutants (the 13 before, the
  same faults planted at the pilot's seams for facts 1, 2, 4 and 10, and the activation fence:
  the right count under an unchanged revision taken as acknowledged, in both drivers) must
  fail its named assertion, from the named driver, inside the pilot fixture block; caught,
  wrong, survived and preflight are reported apart and the exit code is 0 only when all are
  caught.

### 8.5 Open gaps

- **Belt slot.** A belt receipt proves the exact item in the belt, in any slot; the fixture
  states it (`fact 8 (open gap)`). Proving the slot needs the admission's predicted slot in
  the durable record (`lib/supplies`), a change to a frozen library.
- **The unstarted cast.** That an admitted cast with `started=false` consumes the tick's
  opportunity is not fixtured (it lives in `lib/neural_combat`'s `execute`).
- **Fact 3, 5, 6 and 9 through the driver.** Their cases drive the libraries; the review's
  adapter-path cases (the room fill inside `activate_waypoint`, the travel owner's paused
  first dispatch, a parent-owned blocker across a combat hold, the trade cases on separate
  ticks and a retired visit) are not written.
- **Fact 2's late old-epoch reply.** The quest revision is a process-wide count: a reply to an
  earlier game's refresh that lands after the new game's request cannot be told from its own.
- **Fresh Lua state per case.** The dispatcher cases reload every module and global per run
  inside one Lua state of the host test, not a new `lua_State` per case.
- **The sender model.** The windows are modelled from the disassembly in the test; a change to
  the game's own thresholds is not something the test could see.

### 8.6 Full-run parity (live, deterministic, headless)

`plan-m0full.csv`: twelve fresh seeds of the discovery bank (blocks D05 and D06), arm `base`
(`level12`, act1) and arm `pilot` (`level12:pilot`), `until level.12` (the latch), twelve
workers. Each seed's two command tables (`observed-command.csv`, every request and return
with name, arguments, state and purpose, the caller left out) compared row by row by
`work/pilot-port/parity.py`.

| seed | J act1 (s) | J pilot (s) | rows | stream |
|---|---|---|---|---|
| 147114 | 1992.8 | 1992.8 | 11,896 | identical |
| 152879 | 1909.4 | 1909.4 | 12,648 | identical |
| 163655 | 2408.4 | 2408.4 | 16,572 | identical |
| 305421 | 2077.8 | 2077.8 | 13,512 | identical |
| 346702 | 2478.8 | 2478.8 | 13,358 | identical |
| 385377 | 2023.2 | 2023.2 | 12,530 | identical |
| 594017 | 2217.1 | 2217.1 | 14,182 | identical on the rerun (`plan-m0full2.csv`) |
| 692704 | 2144.8 | 2144.8 | 13,684 | identical |
| 893792 | 1927.1 | 1927.1 | 12,468 | identical |
| 894843 | 2315.0 | 2315.0 | 15,102 | identical |
| 962272 | 1904.7 | 1904.7 | 11,644 | identical |
| 968764 | 2198.2 | 2198.2 | 13,458 | identical |

Seed 594017 parted first at row 13 (frame 102): act1 sent `act.players(8)` before the
opening's first step and the pilot did not, because the pilot's worker had kept P8 from its
previous episode (`p=8` on her first frame) and act1's had P1. A harness fault, not the
adapter's: fixed in `run.ps1` (8.3), and the rerun of the pair is identical. All twelve
pairs reached the latch with the same chickens, deaths, games, gold and experience; no run
stopped out of scope. The pilot's runs entered every ported state but `identify`,
`opening_moor` (`moor_first` is off), `den_reward`, `retreat`, `done` and `failed`.

The experience at the latch was 88,969 to 90,684, under level 12's 90,180 in nine runs of
twelve: on the frame the client's level reads 12, its experience can still read the old
value. The level and the experience arrive apart; a measure on "the first frame with 90,180
experience" and one on "client level 12" can differ by a few frames.

### 8.7 Timing at normal pacing

`work/pilot-port/timing-runs.ps1`: four episodes of each script at the stock 25 frames a
second, headless, no `-Deterministic`, ten game minutes each, all eight at once on eight
workers: from `pk8-806799` and `pk8-942883` and fresh on seeds 147114 and 152879. Whole
harness tick (`observed-profile.csv` `total_ms`; the script's own tick, `policy_ms`, in
brackets). `first` is the first 5 s of each game.

| script | where | ticks | median ms | p99 ms | max ms | over 16 ms |
|---|---|---|---|---|---|---|
| act1 | first | 1,500 | 1.04 (0.51) | 6.87 (6.26) | 10.67 | 0 |
| act1 | town | 5,811 | 1.02 (0.48) | 2.79 (2.01) | 8.42 | 0 |
| act1 | field | 52,343 | 1.52 (0.91) | 10.33 (9.63) | 23.67 | 29 |
| act1 | all | 59,654 | 1.46 (0.86) | 10.07 (9.40) | 23.67 | 29 |
| pilot | first | 1,500 | 1.03 (0.50) | 6.69 (6.09) | 9.59 | 0 |
| pilot | town | 3,833 | 1.05 (0.51) | 3.24 (2.31) | 11.68 | 0 |
| pilot | field | 54,312 | 1.53 (0.91) | 10.78 (10.06) | 24.11 | 40 |
| pilot | all | 59,645 | 1.49 (0.88) | 10.58 (9.86) | 24.11 | 40 |

Both meet the p99 of 12 ms and neither meets the 16 ms ceiling. The slowest ticks of both are
in the field, nearly all script time: the Blood Moor's exploration patch choice during
`opening_clear` (`explore: Blood Moor patch ... (16.4 ms)`, a synchronous search over 79,000
cells) and fights in the Tower's cellars (a cast with a deferred detour). Runs at wall-clock
pace part after a few frames, so these are two samples of the same code, not paired ticks.

### 8.8 The two registered windows (m0-sol-3 condition 2; written before any capture was compared)

The window capture (`work/yarb/capture.lua`, `run.ps1 -Capture`, off by default) is installed by
the harness around either script from outside its decision code, and records the same events for
both: lib/action receipts (made, asked, proved or cancelled, reset), every `act` and `town`
request (binding, arguments, return, machine state, lib/intent label, and the chain of shared
library frames between the binding and the driver), the creation of every native job (route,
level route, explore, safe spot, arrival field, retreat) and every call of its methods (step,
result, observation, sample, info, project, close), numbered by creation order within the game,
the machine's transitions, the trade wire (`game.trade_trace`), the players count and its
acknowledgement, and one row for every tick inside a window, empty or not (area, town, state
before and after, the pending receipts held in the machine's data, the combat target and plan,
the players count). The windows are chosen by rule while the run plays:

- **W1, the opening crossing and its first pack.** From the first tick in the Blood Moor to the
  tick on which every monster of the first pack is dead or gone. The first pack is every live
  hostile within 20 subtiles of her at the first attack request (`act.cast`, `act.cast_at`)
  inside the window. At least 10 and at most 30 game seconds.
- **W2, a recovery after the Den through a reset into the next game.** From the tick of the
  first machine transition into `save_exit` or `dead` after the client's Den record first reads
  completed and not reward-pending, to the first tick of a later game outside town. At least 10
  and at most 30 game seconds. When it closes the run ends (`captured`).

`work/yarb/capture-parity.py` compares the two drivers' windows row for row and reports
identical or the first difference. The one normalisation: a mover's `owner` label is its
creation site, so a site in the driver reads `owner=driver`. It also checks that the players
count was acknowledged before each game's first field movement request and lists W2's leave
requests with who sent them. Sends after the client's duplicate suppression are observed only
for trades (`wire` rows); for other requests the sender's window (0x478350) is modelled.

### 8.9 The remaining M0 conditions (m0-sol-3, m0-neon-1; 2026-11-23)

**Driver-path fixtures** (`tests/script_pilot_paths.lua`, run inside the pilot fixture block after
the dispatcher cases; both drivers, compared request for request and transition for transition):

| case | the path | planted fault (`work/m0-mutants/mutate.py`) |
|---|---|---|
| fact 3 room fill | `activate_waypoint` with the real `lib/roomsetup`: one step out, a newly shown room turns her back, the click only once the client holds the waypoint | the state takes a pending fill for a finished one (`fact3d`, `fact3dp`) |
| fact 5 stall clock | `travel` with a real `lib/move` trip: no trip request while the fight holds the tick, the first admitted request after it arms the clock, unchanged resends, the stall exactly 1,500 ms after that first request | the trip is ticked before the fight (`fact5d`, `fact5dp`) |
| fact 6 combat hold / route replaced | the trip's break request carried across a fight and proved by the barrel's mode; a replaced route retires it and the late break is not credited | the state drops the object request when a fight takes the tick (`fact6d`, `fact6dp`) |
| fact 9 separate ticks / retired visit | the `town` state ticking the real `lib/services` visit: the item alone moves no money, the answer and the item prove it, the answered gold stands until the stat agrees, the same shelf item waits out the window; in the next game an answer to the retired visit's request neither funds nor proves the new purchase | the state retires a visit with a purchase outstanding (`fact9d`, `fact9dp`) |
| fact 2 old-epoch reply | a reply applied in the new game before its request is no proof; the reply to the request is | the baseline is taken when the script loads (`fact2r`, `fact2rp`) |
| teardown, area change | the trip's pending route job is released by C4 on her first tick in the new area, never stepped or read again, and the new area's search is followed | C4 removed (`teardown`, `teardownp`) |
| reset, retired crossing | a crossing retired by the chicken is not credited when, in the next game, she stands where it would have taken her | none: no code carries a receipt across the Lua state |

`tests/script_host.cpp` (after the `on_game_end` case): a native explore job left pending through
`ScriptHost::Load`: the reload closes the old state, its handle is collected and its capture
released, and the new state finds no handle and the one-job gate free. Not planted (the fault
would be in `framework/script_host.cpp`, which is frozen).

Fact 2's late reply across a reset: the revision cannot tell a reply that lands after the new
game's request from the request's own. The case above covers the order that can be driven (the
old reply applied before the new request); the order after it is not established impossible here.

**Harness** (`work/yarb`): the command recorder now wraps every sending binding of `act` (all of
`script_actions.cpp` but `ready` and `equip_action`; `interact_now` added) and of `town` (every
binding of `script_town.cpp` that sends; `mercenary_unequip` added). Neither addition is called by
either script. `observed-profile.csv` has a row for every call of the wrapper (`path`: `script`,
`harness`, `not_ready`, `leaving`), `total_ms` from the wrapper's first statement and `tail_ms` for
what the previous row cost to write. Every worker start is pinned: a fresh character at P1, a
checkpoint at the count its capture ended with (`players.txt`, from `result.txt` `players`), and
`launch-state.json` records the save hash, seed, build, script, until, pacing, capture and the
pinned count. `start.txt` holds the store keys the harness set in the new process and, for each
game's first tick, the character and the players count in force. `train-pool.ps1 -TargetFPS 25`
plays a plan at normal pacing.

**Results (2026-11-23).** Capture (`train-m0c.csv`, `capold`/`cappilot`, seeds 147114, 163655,
894843, 385377): both windows identical row for row on all four seeds. W1 had 494–751 ticks (W1
on 894843 closed at its 30 s cap), W2 238–424, with 1 leave request (the driver's `save_exit`) and
the count acknowledged in its own frame before each game's first field move. Corrected-harness
parity (`train-m0c.csv`, `old1`/`old2`/`pilot`, the 12 seeds, all at P1): every table identical,
old1 against old2 and old1 against pilot, but for player mode 7/8 frame rows. old1 against old2: 26
rows on 346702 (games 6, 9) and 32 on 968764 (game 8). old1 against pilot: 1,391 on 346702 (games
3–6, 9, 11) and 32 on 968764. No other column differed on those frames or later. Clone check
(`train-m0clone.csv`): see `work/yarb/clone-check.py`. Timing (`train-m0time2.csv`): see
`work/yarb/timing.py`.
