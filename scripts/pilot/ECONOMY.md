# The economy: specification

Track E's first slice (2026-11-23). This text is the specification of `scripts/pilot/economy.lua`
and of macro network v0 (`scripts/pilot/macro.lua`, `scripts/pilot/macro_weights.lua`), written
so that later slices need not open the harness notes. It brings Sol's phase 1 design
(`work/yarb/council/phase1-design.md`, "Common contract", "Economy API and price of gold", trials
T1 to T5) into this folder, as DESIGN.md section 3.2 said it would, under Neon's binding rules
for track E (`m0-neon-1.md` section 2). Where the source leaves a choice open the choice made is
in section 10; where this text departs from it, section 11.

Nothing in this slice is wired into the running bot. The module is an isolated, host-tested
unit; section 9 says what it will replace and section 12 what wiring it needs.

## 1. Purpose and scope

One owner for stock, cash and the funded departure. It answers, from one read-only snapshot:

- how much settled gold she has, apart from what is pending (3.1);
- what physical stock she holds by kind, each unit usable or reserved (3.2);
- the obligation of the next leg and its fallback, and x, her signed distance above it (3.5);
- one stock target that the shop and ground pickup both read (3.6);
- her honest means (3.7) and where an item would fit in the pack (3.8);
- two hard conditions: the funded-departure certificate and the optional-spend guard (4);
- three comparisons scored in seconds: a pickup, a basket, a departure with the bootstrap (5).

Every decision returns a typed record with the alternatives weighed and their predicted outcome
(6). The module sends nothing and calls nothing in the game except in `observe` (2.2). It is a
plain Lua module (no `setfenv`), and every number in a decision comes from the snapshot (a game
table, the shelf, the incumbent's quantities passed in), from the measured calibration in
`macro_weights.lua`, or from a network weight.

Out of scope here (DESIGN.md section 1's scope lock, and the slice's brief): hirelings, the tome
of identify as a new behaviour, swapping items out of a full pack (it needs a new verified cursor
drop binding), container opening, the players count, combat and route behaviour.

## 2. The snapshot

### 2.1 Fields

A snapshot is a plain table, `version = 'economy-snapshot-v0'`. It is read, never written, by
the decision functions; `economy.validate` refuses a malformed one whole (an item outside the grid
or overlapping another, fractional gold, an unknown band or state, a requirement outside hp, mp
and tsc, a space table that is not descending) and the decision functions raise on one.

| field | units | meaning and provenance |
|---|---|---|
| `key.game`, `key.frame`, `key.player` | ids | the frame the snapshot was taken on (`charon.game_id`, `charon.frame`, `game.me().id`) |
| `band` | name | `pre_credit` (the Den's reward not yet credited), `credit_to_8`, `from_8`: the macro context |
| `experience` | points | `game.me().experience` |
| `cash.carried`, `cash.stash` | gold | the client's stats (`game.me()`) |
| `cash.state` | | `settled` (no trade outstanding and the stats agree with the last answer), `answered` (the vendor answered and the stats lag it: SUNITNPC_BuyItem 0x577830 / SellItem 0x579510 answer with 0x2A in their frame; vitals sync shows the gold up to 20 frames later, 0x52D980), `stale` (a trade went out with no answer yet, or the answer and the stats disagree after the sync window) |
| `cash.answered` | gold | `{ carried, stash }` from the vendor's last answer (lib/services' ledger) |
| `pending` | | outstanding trades: `{ op = 'buy', code, cost }` (cost as sent, trade-wire op 50) or `{ op = 'sell', id, quote }` |
| `items[]` | | every unit she holds: `id`, `code`, `location` (`belt`, `pack`, `cursor`), for the pack `x, y, w, h` (grid cell of the top-left corner and size: `grid_x, grid_y, width, height` of `game.items()`), `quantity`/`max_stack` for stacks and tomes, `reserved` (not `lib/supplies.available`: a drink, transfer or hireling hand-off owns it), `protected` (kept: gear she will wear, a rune, a find to read), `sell` (eligible for sale), `sale` (`town.sell_value` at the actual quantity, whole gold) |
| `pack.cols`, `pack.rows` | cells | the inventory page, 10 x 4 |
| `belt.free.{hp,mp,rv}` | slots | belt slots a potion of the kind would take now |
| `prices.{hp,mp,tsc,...}` | gold | `{ code, gold }` per kind: the cheapest grade of the kind on the latest proved Akara shelf (`town.price(item, npc, 'buy')`), else the reference prices (section 12); `prices.source` says which |
| `doses` | life or mana | what each grade restores: lib/supplies' `HEALTH_DOSES` and `MANA_DOSES` (only ratios within a kind are used, so the class coefficient cancels) |
| `vendor` | | the next executable vendor: `reachable` (an owned portal, a known waypoint route or town itself), `p_sale` (the measured chance of the sale appointment; absent is 0) |
| `leg.need`, `fallback.need` | doses, scrolls | the contract: whole counts of `hp`, `mp` (in nominal doses of the shelf grade) and `tsc` that the next leg and its checked fallback require; `fallback.executable` true when the fallback was checked |
| `policy.base`, `policy.extra`, `policy.basis` | counts, gold | the incumbent's quantity rule (rules.lua `POTIONS`/`DEEP_POTIONS`; services:want's two of each per thousand gold up to ten), and the settled balance it is read at |
| `space.u` | seconds per cell | measured future value of free cells, descending (T2); absent means unmeasured |
| `bounds[band]` | | `{ hi, value_hi }`: the band's top knot and the value there, for the sound bound above the support (5.2) |
| `bootstrap.earn` | | `{ executable, limit_s }`: the incumbent earning loop and its bound |

### 2.2 `economy.observe(args)`

The one reader of bindings: `game.me`, `game.items`, `town.sell_value`, `lib/supplies.available`.
It is given what only its caller knows (the band, the leg and fallback, the incumbent quantities,
the shop's ledger and pending trades, the sale and protection predicates, belt slots) and returns
a validated snapshot or `nil, why`. It is not exercised by the host tests and has not run live.

## 3. Quantities

### 3.1 Settled cash G

`economy.settled(s)`: the stats when `settled`, the vendor's answer when `answered`, nothing
(`nil, 'stale balance'`) when `stale`. Every pending purchase is debited at its full quoted cost
until its receipt; a pending sale is never credited. A stash deposit is a move between `carried`
and `stash` and changes nothing. Loot not yet sold, gold not yet picked up and drops not yet had
count for nothing.

### 3.2 Stock

`economy.available(s)`: usable units by kind (`hp`, `mp`, `rv`, `tsc`, `vps`, `yps`, `isc`) and
the items, ordered by id. A unit is usable when held in the belt or the pack, not on the cursor and
not reserved. A tome counts its charges. An active potion effect is not a unit.

### 3.3 Price references

Per kind, the cheapest grade that restores the kind (`{ code, gold }`). Requirements are counted
in doses of that grade; a held potion of another grade counts by what it restores over what the
nominal grade restores (a Light Mana Potion, 40, is two Minor ones, 20). A missing price makes the
obligation that needs it infinite (no quote).

### 3.4 The leg and its fallback

A leg runs from a departure (or a safe field boundary) to the next definite service opportunity;
its fallback is one checked portal, waypoint or doorstep path back to a stocked vendor (phase1,
T0). Save and exit is an emergency outcome and never certifies a departure. The contract is
whole counts of what the leg and the fallback require before the next vendor.

### 3.5 The floor and x

`economy.floor(s)` returns:

- `need`: leg plus fallback, by kind;
- `R`: the nominal cost of every required unit;
- `uncovered`: what the usable stock does not cover, in whole nominal units, rounded up exactly
  (in amounts: need x nominal amount less what the held potions restore, best grade first);
- rejuvenations: each covers one uncovered unit of the dearer remaining replacement (mana before
  healing at the reference prices), ties to healing, and the assignment is returned;
- `locked`: the item ids the requirement holds. They are out of optional spending and out of the
  sale list;
- `M`: the cost of the uncovered units at the next usable shop; `math.huge` when one of them has
  no price or there is no executable vendor.

Held units outside the requirement do not cancel an uncovered one (four healing potions are no
mana). `economy.x(s)` is `G - M`, the signed distance from the floor in fungible gold, and refuses
(`nil, why`) on a stale balance or an infinite M. Buying a required unit moves G and M by its price
together and leaves x unchanged; only optional spending moves x down.

### 3.6 The stock target

`economy.target(s)`: `want` by kind is the incumbent's quantity rule (base counts, plus for the
named kinds `min(cap, step x floor(basis / per))`) and never less than the requirement; `basket`
is what the usable stock lacks of it, with its cost. `economy.short(s, kind)` is that shortfall.
The shop buys to it and the ground pickup wants by it, so the two give one answer: a potion picked
up is one fewer bought (tested). The target is advisory; acquisition is bounded by real fit and
settled funds. The basis is the settled balance read once after a visit's sales settle and kept
for the leg; the field does not requote it.

### 3.7 Honest means

`economy.means(s)`: settled cash, plus what the saleable items fetch at their actual quantity
(each item's own quote: five keys of a stack of twelve quoted at 110 count 110), less the price of
the return scroll that will be bought when none is usable, at any stage. Reserved, protected and
locked items, and anything not in the pack, fetch nothing. The mana doses within those means are
the usable mana and rejuvenation units plus what the remainder buys at the reference mana price.
Means is an estimate for a visit, never money to spend in the field.

### 3.8 The pack as geometry

The real 10 x 4 grid, each item its rectangle. `economy.fit(s, w, h)` returns the first free
placement row by row (as `lib/gear.free_cell` scans) and the free cells. Free cells do not imply a
fit: four free cells apart fit no 2 x 1 (tested). Fitting is into free space only; nothing is
moved out of the way. The room the target's shortfall needs in the pack (`reserved_cells`: units
short that the belt will not take) is not given to loot.

### 3.9 Experience thresholds

Experience.txt, Normal: levels begin at 0, 500, 1,500, 3,750, 7,875, 14,175, 22,680, 32,886,
44,396, 57,715, 72,144 and 90,180 (level 12). No binding exposes the table, so the thresholds are
data in the artifact with this provenance (and the harness's `runlib.LEVELS`); the wiring slice
checks them against `game.me().level` at observe time and refuses a quote on a mismatch.

## 4. Hard conditions

Feasibility is separate from the score: these are gates, never penalties.

**The funded-departure certificate** (`economy.certify`) holds when all of these hold:

1. the balance is not stale;
2. nothing is pending (a pending purchase or sale defeats it);
3. there is a leg, and its fallback is checked and executable;
4. every unit the leg and its fallback require is physically held, usable and allocated (`locked`).

Gold counts for nothing at a departure, because the next vendor comes after the leg: no gold
stands in for a missing scroll. A last dose that is being drunk (reserved) or is on the cursor is
not stock. An emergency exit can preempt a certificate and is counted in its own category; an
uncertified departure is counted once per committed leg, not per tick.

**The optional-spend guard** (`economy.can_spend(s, cost, purpose)`): staff, hire, identify,
repair and optional potion commitments may spend `G - M` and no more, on a settled or answered
balance and a finite obligation. It refuses on a stale balance, an infinite obligation, and any
cost above `max(x, 0)`; pending purchases are already in G.

**What counts as settled:** the stats when no trade is outstanding, or the vendor's answered gold
while the stats lag it. Never: a pending sale, a quote, the value of what she carries, a drop on
the ground, an expected kill.

## 5. Comparisons

### 5.1 The gold curve and finite differences

The liquidity value of a band is `L(x) = A S exp(-x/S)`, in seconds (phase1's lambda(x) = A
exp(-x/S) is `-L'(x)`): S is the band's scale, A its level. Its finite forms are what decisions
use: receiving g gold at x is worth `L(x) - L(x + g)`; spending it costs `L(x - g) - L(x)`. The
network holds `L` at the band's knots (section 8), so every decision reads `V(x') - V(x)` of whole
values from the artifact: within a segment that is the local price times the change, across a knot
it is not (tested). Each consequence is priced once: a purchase of a required unit does not move
x, a basket's optional part is priced as one change of x, never item by item.

### 5.2 Pickup

`economy.pickup(s, offer, value)` with `offer = { id, code, w, h, sale, detour_s, request_s }`:

- Stock (a potion or scroll) is wanted only by the target's shortfall (3.6). It goes to the belt
  when a slot of its kind is free, else to a free rectangle; its own shortfall's reserved cell is
  released for it. It is worth the purchase it saves: `L(x) - L(x + price)`.
- Vendor loot needs a positive quote at its actual quantity and a supported sale appointment
  (`p_sale`); it is worth `p x [L(x) - L(x + sale)]`.
- Both are charged `request_s + detour_s` (the caller's validated local segments: detour is
  `max(0, time(here, pose) + time(pose, rejoin) - time(here, rejoin))`) and the future value of
  the free cells taken, `K(F) - K(F - c)` with K the prefix sum of `space.u` (zeros beyond its
  length) and F the free cells less those reserved: a cell that would stay free costs nothing.
- Taken only when the net is strictly positive. `leave` when it does not fit, would take reserved
  room, has no value or loses; `unknown` (the incumbent decides) without a validated detour, a
  measured fill table, a price, a finite x, or a supported cash range. Above the band's support
  the remaining value of gold is at most `V(hi)`; a pickup whose cost exceeds that bound is left
  (a sound rejection), anything else above the support is unknown.

### 5.3 Baskets

`economy.baskets(s, candidates, value)`: each candidate lists `{ kind, units, price }` and the
seconds its optional part is predicted to save (`saving_s`, with the caller's provenance). It is
feasible when the balance is settled with nothing pending, it costs no more than G, it leaves no
requirement uncovered, and it fits (belt slots of its kind first, then free cells). Its score is
`[V(x') - V(x)] - saving_s`, x' after it. The least score wins; ties go to fewer units, then to
the order given (the incumbent's shop order first).

### 5.4 Departure and the bootstrap

`economy.depart(s, legs)`: each candidate leg with its fallback is certified on the same
snapshot; the fastest certified one is chosen. With none certified the decision is never empty:
`earn`, the incumbent's earning loop bounded by `bootstrap.earn.limit_s`, until the candidate with
the least uncovered cost certifies; or, when earning is not executable, `recover`: a new game, in
which the healer is free and the shop is beside her (AGENTS.md, "A dead end is a new game"). The
supervisor's existing four-at-one-level limit still ends a run that recovers without progress.

## 6. Decision records

Every decision returns `{ decision, version, key, band, chosen, alternatives, inputs }`. Each
alternative carries `name`, `feasible`, `causes` and `predicted` (seconds, x after, cost,
liquidity seconds, space, placement, as applies). `economy.format(r)` is one deterministic log
line (keys in a fixed order), prefixed `economy:`, so that every decision is traceable in
`lua.log` with what was weighed against it.

## 7. Calibration

`tools/calibrate_economy.py TABLE ARM... --out tools/economy_calibration.json` reads a results
table and its run folders (`runs/<run>` beside the table) and writes the calibration the
generator consumes. Deterministic replicas (same seed, splits, experience, gold and trade count)
are one observation. Measured on 2026-11-23 from `train-m0c.csv`, arms `old1` and `old2` (the
frozen old script): 24 runs, of which 12 distinct (every `old2` run replays its `old1` seed exactly).

| band | S (gold) | q1 to q3 | positive bills / visits | anchor for A | A (s/gold) | status |
|---|---|---|---|---|---|---|
| pre_credit | 540 | 258 to 820 | 26 / 40 | Den scenario: x = -180, g = 180, c = 144 s | 0.674 | provisional |
| credit_to_8 | 585 | 368 to 930 | 34 / 36 | Den scenario | 0.683 | provisional |
| from_8 | 785 | 398 to 1,090 | 104 / 111 | Den scenario | 0.712 | provisional |

S is the median positive replacement bill (accepted healing, mana and rejuvenation potions and
town portal scrolls at their request cost) of a town visit in the band. The roster's anchors for A
in order, (i) an attributable cash-in detour priced against the reserve deficit it closed, (ii) a
paid restock against the incumbent continuation from a cloned shortage, (iii) a scroll's
town-return-against-reset difference, have no support in these runs: none recorded a leg and
fallback obligation (T0 has not run), and (ii) and (iii) need cloned starts. Eleven cash-in
detours were found (two in `credit_to_8`, nine in `from_8`) and are listed as candidates only. So
every band takes the documented Den scenario and is marked provisional; its sensitivity range is
48 to 144 s with a low bound of 0. At the floor the price comes out at about 0.6 s a gold piece
(a minor mana potion about 36 s).

Seconds per experience by level, from the harness's level splits (game time, the 5 s menu
convention once per game), median over the 12 distinct runs:

| level | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| s/xp | 0.0891 | 0.0667 | 0.0539 | 0.0347 | 0.0218 | 0.0253 | 0.0173 | 0.0180 | 0.0193 | 0.0190 | 0.0226 |
| min | 0.0664 | 0.0361 | 0.0243 | 0.0216 | 0.0112 | 0.0129 | 0.0058 | 0.0086 | 0.0109 | 0.0094 | 0.0169 |
| max | 0.1536 | 0.0940 | 0.0896 | 0.0515 | 0.0365 | 0.0532 | 0.0264 | 0.0446 | 0.0405 | 0.0305 | 0.0282 |

Integrated, they give T(0) = 2,050 s from a new character to level 12, against a median J of
2,111 s for the same runs.

## 8. Macro network v0

### 8.1 Execution contract

`V(band, x, xp) = L_band(x) + T(xp)`, game seconds, one scalar from the shipped scorer (one
hidden ReLU layer, inputs in 0..1, at most 64 inputs and units, weights within +-1000).

- `L_band`: the piecewise-affine interpolant of `A S exp(-x/S)` at the band's knots: -S, -S/2,
  -S/4, 0, S/4, S/2, S, 3S/2, 2S, 3S, 4S, plus the anchor's -180, 180 and 0, rounded to whole gold.
  The support is [-S, 4S]: one bill below the floor to the point where the price is e^-4 (1.8%) of
  its value at the floor. Convex and decreasing; its negative slope within a segment is the local
  price of gold.
- `T(xp)`: seconds to level 12, the integral of the measured seconds per experience of each level,
  piecewise-affine with knots at the Experience.txt thresholds; its negative slope is the going
  seconds per experience. Level 12 is absorbing and never quoted.
- Computed before the network (the front end, `macro.lua`): the encoding, the refusals, the
  choice of segment for the price rows, and the reading of slopes as differences of scores at
  knots. Computed in the network: the whole value.

Inputs: `cash = (x - X_LO) / (X_HI - X_LO)` with X_LO = -785 and X_HI = 3,140 (the union of the
supports); `experience = xp / 90,180`; `pre_credit`, `credit_to_8`, `from_8` one-hot.

### 8.2 Neuron map (51 units)

| units | pre-activation | role |
|---|---|---|
| `<band>.level` (3) | 200 band | constant: the band's value at its lowest knot less its linear part there |
| `<band>.slope` (3) | 200 (cash + 1) + 600 (band - 1) | the first segment's slope (the +1 keeps it on under a floor shift) |
| `<band>.knot_<k>` (3 x 11) | 200 (cash - n_k) + 600 (band - 1) | the change of slope at inner knot k |
| `progress.level` | bias 200 | T(0) |
| `progress.slope` | 200 experience | level 1's seconds per experience |
| `progress.level_<L>` (10) | 200 (experience - n_L) | the change of rate at level L's threshold |

A band's off input subtracts 600, more than the slope unit's largest 400, so every unit of another
band is exactly zero. Each output weight is the unit's seconds coefficient divided by the input
gain of 200, which keeps every weight within +-1000 with room for a price scale of 1.5 (asserted
by the generator).

### 8.3 Exactness

The artifact is exact, to rounding, for its own piecewise-affine curves: against the closed-form
reference in the test, at every knot, half a gold either side, the support's ends, the level
thresholds and either side of them, and random interior points in every band (9,954 comparisons
through the native scorer), the largest error is 3.0e-12 s. Planted faults of a 1% output weight
or a one-gold knot bias move the value by 1.16 s and 0.059 s and are caught. The price read from
it equals the chord slope in every segment. Where it only approximates: the exponential gold curve
is represented at the knots, and the chord lies above it between them by at most 24.2 s
(pre_credit, at x = -411), 26.7 s (credit_to_8, x = -445) and 37.3 s (from_8, x = -597), all in
the lowest segment; and the curves themselves are calibrated quotes, A from one provisional
scenario.

### 8.4 Residuals

Zero until trained; zero is the artifact by identity (`macro.apply` returns the table itself) and
bit for bit (scores of the artifact with the shifts applied at zero equal the artifact's exactly).

- `floor_<band>` (`lib/residual` shift, bound S/2 gold): moves every hinge of the band by theta,
  so that `L'(x) = L(x - theta)` exactly on the support (tested).
- `price_<band>` (scale, applied in `macro.lua` to the band's output weights, bound 0.5): `L' =
  (1 + theta) L`, which scales the price by the same factor (tested). It is a scale and not a
  `lib/residual` unit because one unit cannot scale a sum of hinges, and `lib/residual` is shared
  and frozen.

No residual on T(xp): DESIGN.md names none.

### 8.5 Refusals

`macro:quote{ band, x, experience, obligation }` refuses (nil, why, code) when the obligation is
not a finite nonnegative number, the band is not one the artifact carries, x is outside the band's
support (`below_support`, `above_support`), experience is outside [0, 90,180) (`goal` at 90,180)
or anything is not a finite number. `macro.row` refuses a missing, extra, non-finite or
out-of-range input: the scorer's silent clamp is never relied on. Without a quote the funded
incumbent earning or recovery branch is used. A comparison between successors in two bands is not
quoted in v0 (section 10).

## 9. What the module will replace

Each in a later slice, by bypassing the ported function in the pilot, never by an `if` beside it.

| ported (scripts/pilot) | what it does today | replaced by |
|---|---|---|
| `hooks.lua:185` `RAVEN.liquid`, `services.liquid` (188) | gold above `restock_gold()` and the staff fund | `can_spend(s, cost).spendable` (G - M), with the incumbent's priority among optional sinks (staff, then the tome, then the Rogue) applied inside it |
| `hooks.lua:528` `pack_value` | sum of `loot.sell_value` (full-stack scaled) of sellable pack items, every 2 s | `means(s).sale` |
| `hooks.lua:547` `means` | mana units plus what gold and pack buy, the scroll reserved only after the Den | `means(s).doses` |
| `adapter.lua:539` `restock_gold`, `broke` (543) | a fixed bill (10 x 60 + 4 x 30 + 100 = 820; 8 healing deep) and gold below it | `floor(s).M` and `x(s) < 0`; the restock bill for town is `target(s).cost` |
| `adapter.lua:36-37` `loot_lib.min_sale`, `gold_per_cell`; `:118` `loot_lib.SUPPLIES.yps` | global mutations of the loot library | `pickup(s, offer, value)` for vendor loot; `target(s).want.yps` for antidotes |
| `adapter.lua:107` `new_visit` | the shop's wanted counts | `target(s).want` passed to the visit |
| `adapter.lua:899` `ADAPTER.flags`: `elite_reserve`, `melee_ok` (stock and gold facts) | `stocked_up` = 480 gold, `funded` = 120 gold or vendor loot | `elite_reserve` = the requirement's `locked` mana units while `x(s) < 0`; `funded` = `x(s) >= 0`; `has_vendor_loot` = `means(s).sale > 0`. `hold_mana`, `spend_at` and `save_mana` are area and players policy and stay in the adapter, reading the economy's facts; the flags are written once per frame in the incumbent's order |
| `objective.lua:14` `opening`; `states/opening_clear.lua:20` and `opening_moor.lua:20` gates | `means(me) >= OPENING.stock` / `SUPPLY_OK` | `depart(s, legs)`: the Den leg certified, else the bounded earning loop |
| `objective.lua:801` `cash_in` | a full pack (five free cells, counted not placed) worth 340, or poor with means of 6 | the sale trip as an option: `L(x) - L(x + p x sale)` against the trip's measured seconds, the pack's state from `fit` |
| `objective.lua:62` `has_vendor_loot` | any sellable pack item | `means(s).sale > 0` |
| `objective.lua:160` `recovery_target`, `recovery_restock` (173) | two or six mana doses by area and level | the leg contract and `certify` |
| `lib/services.lua:241` `services:want`, `:254` `short` (frozen; read through the visit) | base plus gold extra, clipped by KEEP_FREE and room | `target(s)`, `short(s, kind)` |
| `lib/loot.lua:224` `loot:wanted` potion caps (`POTION_CAPS`, 124) | ground caps apart from the shop's | `short(s, kind)` |

## 10. Choices made where phase1-design.md left them open

1. **Support of the curve: [-S, 4S].** Phase1 gives the curve's form and its anchors but no
   domain. Below one bill short the exponential is extrapolated far from its one anchor (at -2S
   the price would be 7.4 times that at the floor); above 4S the price is under 2% of the floor's.
   Outside it nothing is quoted.
2. **Knots** at quarter, half and whole multiples of S plus the anchor's -180, 0 and 180, so that
   the anchor's finite difference is reproduced exactly (V(-180) - V(0) = 144 s in every band).
3. **One global cash encoding** for all bands, with a one-hot band: one contract, one row builder.
4. **The value is additive in liquidity and experience** (`L_band(x) + T(xp)`), and T is one
   curve for all bands: the level already determines the band except at the Den's credit, and no
   measured interaction supports more.
5. **No cross-band quote.** DESIGN.md asks that a band switch cannot manufacture a jump. v0
   offsets every band's curve to the same asymptote (zero at ample gold) and quotes finite
   differences only within one band; the comparisons of this slice (purchases, pickups, sale
   trips) never change band. A cross-band continuation offset needs the M2 solve.
6. **Stock in the target is counted in potions, the contract in doses.** The incumbent's quantity
   rule counts potions; a requirement is a quantity of restoration.
7. **Rejuvenation priority** uses the reference prices of the two kinds (mana 60 before healing 30).
8. **A tome's charges are scrolls**; the incumbent counted loose scrolls only.
9. **Above the support a pickup may still be rejected** by the sound bound V(hi), never accepted.
10. **The space table is required for a pack pickup.** Phase1 forbids estimating u from accepted
    drops alone and it has not been measured, so a pickup into the pack is `unknown` until it is;
    belt pickups need no table.
11. **Replicas are one observation** in the calibration: the support is 12 runs, not 24.

## 11. Departures from phase1-design.md

1. **Module location and form:** `scripts/pilot/economy.lua`, plain functions over a snapshot, not
   `lib/economy.lua` with per-character instance methods (Neon's binding rule 1 and DESIGN.md
   section 9).
2. **The leg contract is supplied, not measured here.** Phase1's demand model (median units on a
   completed leg, the largest on its route family for the fallback) needs T0's instrumentation,
   which has not run. The certificate and the floor take the contract as input; until T0 the
   wiring slice must state which contract it uses (section 12).
3. **A is from the Den scenario in every band**, because roster anchors (i) to (iii) have no
   support in the corrected-harness baseline (section 7). Phase1 allows this ("then the Den
   sensitivity anchor") and it is marked provisional in the artifact.
4. **The exponential is not evaluated live.** Decisions read the artifact's chords; phase1's
   closed finite-change forms are what the chords interpolate (exact at knots, section 8.3).
5. **Experience thresholds are data,** not read through a binding (3.9).
6. **The pickup's detour and request seconds are inputs.** Phase1's straight-line lower bound for
   rejection is the caller's to supply as a detour; without one the decision is `unknown`.

## 12. What the next slice needs, and what the ported code cannot keep

To wire the module in, function by function:

- `observe`: the shop's pending trade and ledger (lib/services keeps `buy_pending`,
  `upgrade_pending` and `ledger` on the visit object; the pilot needs read access, not a change);
  belt slots by kind for a potion not yet held (from the belt's columns and its rows: there is no
  binding for a hypothetical item); one sale predicate shared by the shop and the means (today
  `pack_value` uses `loot.sellable` and the shop `for_sale` adds surplus gear and checks
  reservations); the protection predicate (`loot.wear`, runes, unread finds); reference prices by
  code before the first visit (the baseline's accepted costs: hp1 30, mp1 60, tsc 100, to go into
  the calibration with their counts); the band (the Den reward from the quest record, not the
  harness's clear split); a check of the level thresholds against `game.me().level`.
- The leg contract: until T0 measures it, the incumbent's own quantities as an interim, declared
  contract (the opening's four mana doses for the Den, one scroll for any fallback), logged as
  such.
- `certify` and `can_spend` at the call sites of section 9, each decision logged with
  `economy.format`.
- `pickup`: a validated local approach and rejoin from the mover, `space.u` and `p_sale` from T0;
  until then belt stock only.
- The transition-frame fixture of DESIGN.md section 10 (`elite_reserve` allocated once) and the
  belt-slot proof of fact 8 (track E's unfreeze of `lib/supplies`).

What the specification cannot honour as written in the ported code:

- `pack_value` values a partial stack as a full one (`loot.sell_value`, lib/loot.lua 136); honest
  means does not.
- `means` reserves the scroll only after the Den's credit; honest means reserves it at any stage.
- `restock_gold`/`broke` and the 480- and 120-gold thresholds in `ADAPTER.flags` count gold
  without the stock she holds; the floor counts what is held.
- `services:want` reads live gold every tick and clips by `KEEP_FREE`; the target reads a settled
  basis once per leg and fit bounds acquisition.
- `services:funds` falls back to the stats 1.2 s after an answer even if they still disagree; the
  snapshot calls that balance stale.
- `cash_in` counts free cells, not rectangles; the module places rectangles.
- `loot.lua`'s `POTION_CAPS` and `loot.SUPPLIES` cap the ground apart from the shop; one target
  replaces both.

## 13. Tests

`tests/script_pilot_economy.lua`, in its own Lua state from `tests/script_host.cpp`: validation;
the certificate with a stale balance, a pending sale, a pending purchase, a missing scroll, a tome,
a reserved last dose and one on the cursor, an unchecked fallback; rejuvenation assignment; the
spend guard refusing the reserve, a stale balance, an unreachable vendor and a pending debit; an
unaffordable opening giving `earn` or `recover`, never an empty decision; one stock target giving
the same answer to the shop and the ground; honest means on a partial stack and with the scroll;
pack fit on the real grid with free cells and no rectangle; the pickup's free cell costing nothing,
the measured charge, no swapping, unknowns, reserved room and a long detour; a basket by the finite
difference of whole values across a knot; and the artifact against the independent reference, its
prices and rates, its anchor, its weight limits, its residuals at zero and moved, and its refusals.
