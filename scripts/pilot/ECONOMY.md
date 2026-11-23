# The economy: specification

Track E's first slice (2026-11-23), corrected after Sol's review of commit e053da4
(`work/yarb/council/e1-sol-1.md`, verdict FIX FIRST; its rulings bind this text). This is the
specification of `scripts/pilot/economy.lua` and of macro network v0.1
(`scripts/pilot/macro.lua`, `scripts/pilot/macro_weights.lua`), written so that later slices
need not open the harness notes. It brings Sol's phase 1 design
(`work/yarb/council/phase1-design.md`, "Common contract", "Economy API and price of gold", trials
T1 to T5) into this folder, as DESIGN.md section 3.2 said it would, under Neon's binding rules
for track E (`m0-neon-1.md` section 2). Section 10 gives the choices made where the source left
them open, with the review's ruling on each; section 11 the departures, likewise.

Nothing in this slice is wired into the running bot. The module is an isolated, host-tested
unit; section 9 says what it will replace and section 12 in what order and with what capture.

## 1. Purpose and scope

One owner for stock, cash and the funded departure. From one read-only snapshot it answers:

- the settled gold she has, apart from what is pending, from a receipt ledger (3.1);
- the physical units she holds, each allocated once across obligations and callers (3.2);
- whether the obligation of the next leg and its fallback is proved, and if so M and x (3.5);
- one stock target that the shop and ground pickup both read (3.6);
- her honest means (3.7) and where an item would fit in the pack (3.8);
- two hard conditions: the funded-departure certificate and the optional-spend guard (4);
- three decisions: a pickup, a basket, a departure with the bootstrap (5).

Every decision returns a typed record with its disposition and the alternatives weighed (6). The
module is plain Lua (no `setfenv`) over explicit inputs: nothing in it reads a binding or sends a
request. `capture` builds the snapshot from what the adapter reads at the transaction owner;
`reconcile` keeps the receipt ledger the snapshot's cash comes from. Every number in a decision
comes from the snapshot (a game table, the shelf, the incumbent's quantities passed in), from the
calibration in `macro_weights.lua`, or from a network weight.

Out of scope (DESIGN.md section 1's scope lock, and the slice's brief): hirelings, the tome of
identify as a new behaviour, swapping items out of a full pack (it needs a new verified cursor
drop binding), container opening, the players count, combat and route behaviour, and (e1-sol-1)
T5's optional sinks, full swaps, later recovery treatments and population changes, which are
later experiments under their own scope.

## 2. The snapshot

### 2.1 Fields

A snapshot is a plain table, `version = 'economy-snapshot-v1'`, read and never written by the
decision functions; results computed from it alone are kept by its identity. `economy.validate`
refuses a malformed one whole and every decision function raises on one. Refused: an item outside
the grid or overlapping another; **two items with one id**; an item without a code or with a
non-boolean flag; a sale quote that is not `{ gold, context }`; a tome without its charges and
capacity; fractional gold; an unknown band, a band the quest phase and level do not give; cash
that is not a reconciled capture, or a settled one with an open transaction; a price whose code is
of another kind or whose grade has no known restoration; a requirement outside hp, mp and tsc; a
portal fallback that commits no scroll; a caller without a name of its own; a shelf row without a
stock code, whole price and size; a space table that is not descending.

| field | units | meaning and provenance |
|---|---|---|
| `key.game`, `key.character`, `key.area`, `key.frame`, `key.owner` | ids | the frame the snapshot was captured on and the owner committed then (`charon.game_id`, the save's name, `game.me().area`, `charon.frame`, the pilot's owner of the tick) |
| `level`, `experience` | | `game.me()`: the client level and experience |
| `den` | | the authoritative Den phase from the quest record: `uncleared`, `pending` (cleared, reward not yet credited) or `credited` |
| `band` | | derived, and checked: `pre_credit` unless `den` is `credited`, then `credit_to_8` below level 8, else `from_8` |
| `cash` | | the `reconcile` capture of the frame (3.1): `state`, `carried`, `stash`, `pending` (each open transaction with `id`, `op`, `quote`, `item`, `embedded`), `sold` (items with a sale open), `why` when stale |
| `items[]` | | every unit she holds: `id`, `code`, `location` (`belt`, `pack`, `cursor`), for the pack `x, y, w, h`, `quantity`/`max_stack` for stacks and tomes, `reserved` (refused by `lib/supplies.available`: a drink, transfer or hand-off owns it), `committed` (an action in flight owns it: the portal owner's spare, the pickup's cursor item), `protected` (gear she will wear, a rune, a find to read), `sell` (the shop's own disposition), `sale = { gold, context }` (the exact current-quantity quote and what it was quoted against) |
| `pack.cols`, `pack.rows` | cells | the inventory page, 10 x 4 |
| `belt.free.{hp,mp,rv}` | slots | belt slots a potion of the kind would take now |
| `merge.tsc` | | true only where a scroll bought or picked up was observed to merge into the tome |
| `prices.{hp,mp,tsc,...}` | gold | `{ code, gold }` per kind: the offered grade on the latest proved Akara shelf, else the reference prices (section 12); `prices.source` says which |
| `doses` | life or mana | what each grade restores: `lib/supplies`' `HEALTH_DOSES` and `MANA_DOSES` (only ratios within a kind are used) |
| `leg` | | `{ id, route = { proved }, demand = 'measured' \| 'interim', provenance, need }`: the next leg, its checked route and where its demand row comes from |
| `fallback` | | `{ id, kind = 'portal' \| 'waypoint' \| 'doorstep', proved, executable, need }`: the one checked way back to a stocked vendor; a portal commits a scroll |
| `vendor` | | `{ id, route = { proved, horizon_s }, stocked, band, p_sale, p_visit, p_source, realized, trade_s, sells, remnant = { proved, need } }`: the next vendor's executable route and horizon, whether it is stocked, the band at the appointment, the measured unconditional appointment-and-sale and appointment chances and their source, the realized quote fraction, the seconds a trade request takes, the kinds it sells, and the obligation that stands there after the leg is used |
| `shelf` | | `{ id, vendor, frame, fresh, items = { id, code, price, w, h } }`: the live shelf, at the counter only |
| `callers[]` | | `{ name, kind, units }`: other claims on physical stock, in order (the elite reserve, an upkeep drink) |
| `policy.base`, `policy.extra`, `policy.basis` | counts, gold | the incumbent's quantity rule (rules.lua `POTIONS`/`DEEP_POTIONS`; services:want's two of each per thousand gold up to ten), and the settled balance it is read at |
| `space.u` | seconds per cell | measured future value of unreserved free cells, descending (T2); absent means unmeasured |
| `bootstrap.earn` | | `{ executable, budget_s, elapsed_s, exit = { proved, kind } }`: the incumbent earning loop, its finite game-time budget, the time it has used and its proved exit |
| `bootstrap.reset` | | `{ executable, owner }`: a reset the supervisor can execute now |

What the snapshot does not yet carry and section 12 asks the adapter for: the protected marker and
last exit, conflicting commitments, the leg's anchors and population. Until they are captured the
fields above stand for them as proofs the adapter supplies (`route.proved`, `fallback.proved`).

### 2.2 `economy.capture(inputs)`

A pure function from what the adapter reads to a validated snapshot (or `nil, why`): `game.me()`,
`game.items()` rows as the binding returns them (`location`, `page`, `grid_x`, `grid_y`, `width`,
`height`, `quantity`, `max_stack`; the stash, the body and other pages are dropped), the frame key
and owner, the quest phase, the sets of reserved, committed, protected and sellable item ids, the
exact quotes, the ledger capture and the proofs of section 2.1. It reads no global. It is tested
on binding-shaped rows (section 13).

## 3. Quantities

### 3.1 Cash: the receipt ledger and G

`economy.reconcile(prev, obs)` returns a new ledger and the frame's capture, without changing
`prev`. `obs` is what the transaction owner saw this frame: the stats, the requests sent (`id`
unique to the transaction, `op`, the quoted cost, the shelf item bought or the item sold), the
vendor's answers in order (0x2A: operation 4 bought, 5 merged, 3 sold, 0 refused, and her carried
gold after it; SUNITNPC_BuyItem 0x577830, SellItem 0x579510), the items present, and the
transactions the owner abandoned. The rules:

- A request is open from its send. An open purchase is debited at its quoted cost until an answer
  embeds it in the base; a pending sale is never credited, and the item being sold is excluded
  from stock and from means while the inventory still shows it.
- The server answers one client's requests in order, so an answer belongs to the oldest open
  request. A purchase's answer gives the combined balance (the base at send less the quote) and,
  with the carried gold answered, the stash; a sale's answer gives the realized payment (the vendor
  may pay less than the quote, never more). A refusal retires the request with no debit.
- A transaction retires when both its gold (the stats agree with the answer) and its item effect
  (the bought item present, the sold item gone) are seen; until then it stays open, so gold before
  item and item before gold are both `answered` and neither certifies a departure.
- Fail closed: no answer within 30 frames, stats that disagree with the answer or no item effect
  30 frames after it (vitals sync lags up to 20 frames, 0x52D980, 0x548760, and an item effect ten
  more), an answer that cannot follow its request (a negative or growing stash, an overpaid sale,
  an operation that does not match), an answer with no request, or a transaction abandoned without
  a receipt: the capture is `stale` for at least a sync window and while the cause is open.

`economy.settled(s)` is then G: the capture's carried and stash less every open purchase not yet
embedded; nil and why when stale. A stash deposit moves gold between carried and stash and
changes nothing. Loot not yet sold, gold not yet picked up and drops not yet had count for
nothing.

### 3.2 Stock, and allocation once

`economy.available(s)`: usable units by kind (`hp`, `mp`, `rv`, `tsc`, `vps`, `yps`, `isc`). A
potion is one unit with what it restores; a tome is one unit **per charge** (its last charge is
not the whole tome); a loose scroll is one. Not usable: on the cursor, reserved, committed, or
being sold. An active potion effect is not a unit.

`economy.allocate(s)` partitions the units across claims, each unit once: the leg, its fallback,
then the callers in their order. Potions are taken smallest first in restoration, so a large one
stays free for a later claim and, when taken, covers several nominal doses of its claim; a potion
given to the leg is not also the fallback's. A rejuvenation covers one remaining nominal unit of
the dearer replacement at the quoted prices, ties to healing, and its grade and claim are logged;
without the prices to choose, the obligation is unknown. The same allocation is read by the floor,
the target, means, the basket's successor and (when wired) dispatch.

### 3.3 Price references

Per kind, the offered grade (`{ code, gold }`). Requirements are counted in nominal doses of that
grade; a held potion of another grade counts by what it restores over what the nominal grade
restores (a Light Mana Potion, 40, is two Minor ones, 20).

### 3.4 The leg and its fallback

A leg runs from a departure (or a safe field boundary) to the next definite service opportunity;
its fallback is one checked portal, waypoint or doorstep path back to a stocked vendor (phase1,
T0). Save and exit is an emergency outcome and never certifies a departure. The contract is whole
counts of what the leg and the fallback require before the next vendor, with the demand's
provenance: `interim` (the incumbent's own opening quantities, until T0 measures demand) or
`measured`.

### 3.5 The floor and x

`economy.floor(s)` returns `status`, `need`, `uncovered` (in whole nominal units), the
rejuvenation assignment, `locked` (the item ids the obligation holds: out of optional spending and
the sale list), and, **only when the obligation is proved**, `R` (the nominal cost of every
required unit) and `M` (the cost of the uncovered ones at the next vendor). The obligation is
proved when there is a leg with an identity, a proved route and a demand row; a fallback with a
kind, checked and executable; a vendor with a proved route, a finite horizon and stock; and a
price for everything uncovered. Otherwise `status = 'unknown'`, `M = nil` and the causes are
listed: an unknown obligation is never a proved zero. `economy.x(s)` is `G - M`, refused on a
stale balance or an unknown obligation. Buying a required unit moves G and M together and leaves x
unchanged.

### 3.6 The stock target

`economy.target(s)`: `want` is the incumbent's physical-count rule (base counts, plus for the
named kinds `min(cap, step x floor(basis / per))`); `mandatory` is the obligation's missing
restoration in potions of the offered grade, after the held stock is allocated (nil while the
obligation is unknown); `basket` is the larger of the policy's count deficit and the mandatory
units. So a target of zero, two nominal mana doses required and one Light Mana Potion held need no
new potion (tested); the potion count and the dose count are never compared. `short(s, kind)` is
the basket of a kind: the shop buys to it and the ground pickup wants by it (a potion picked up is
one fewer bought, tested). The target is advisory: acquisition is bounded by real fit and settled
funds, and the necessary fit is protected before optional stock or loot (3.8). Rejuvenations and
stamina potions stay ground-only and antidotes keep the progression scope (phase1 T3): the shop's
`sells` decides what a pickup can save buying.

### 3.7 Honest means

`economy.means(s)`: settled cash, plus what the saleable items fetch at their exact quotes (five
keys of a stack of twelve quoted at 110 count 110), less the price of the return scroll that will
be bought when none is usable, at any stage (no marker exemption until T4). Reserved, committed,
protected, allocated and pending-sold items, and anything not in the pack, fetch nothing. `held`
is the physical count the legacy consumer uses (mana potions and rejuvenations), less any
rejuvenation the obligation assigned to healing; `affordable` is what the remainder buys at the
mana price; `contract` says whether an obligation was proved. Means is an estimate for a visit,
never money to spend in the field.

### 3.8 The pack as geometry

The real 10 x 4 grid, each item its rectangle. `economy.fit(s, w, h)` returns the first free
placement row by row (as `lib/gear.free_cell` scans) and the free cells; free cells do not imply a
fit (tested). Nothing is moved out of the way. `reserved_cells(s)` are the target's shortfall
units the belt will not take (and scrolls, unless the merge into the tome was observed);
`unreserved(s)` is free cells less those, and may be negative.

### 3.9 Experience thresholds

Experience.txt, Normal: levels begin at 0, 500, 1,500, 3,750, 7,875, 14,175, 22,680, 32,886,
44,396, 57,715, 72,144 and 90,180 (level 12). No binding exposes the table; `economy.LEVELS` and
the artifact carry the same thresholds (tested). Experience that disagrees with the client level
(a transient lag after a level-up) makes a quote unsupported; the band and goal come from the
level and the quest record, never from experience.

## 4. Hard conditions

Feasibility is separate from the score: these are gates, never penalties.

**The funded-departure certificate** (`economy.certify`) holds when all of these hold:

1. the balance is not stale and nothing is pending (a pending purchase or sale defeats it, and so
   does a purchase whose gold has settled but whose item has not arrived);
2. the obligation is proved (3.5): leg, fallback and vendor;
3. every unit the leg and its fallback require is physically held, usable and allocated once.

Gold counts for nothing at a departure, because the next vendor comes after the leg. A last dose
being drunk, a spare committed to an action in flight, or one on the cursor is not stock. An
emergency exit can preempt a certificate and is counted in its own category; an uncertified
departure is counted once per committed leg. Emergency preemption, payable mana stalls, dry staff
work and supply-forced resets are kept distinct (phase1 T0) by the caller's instrumentation.

**The optional-spend guard** (`economy.can_spend(s, cost, purpose)`): staff, hire, identify,
repair and optional potion commitments may spend `G - M` and no more, on a balance that is not
stale and a proved obligation. The cost is validated before any arithmetic or formatting (a string
is refused, not raised). It refuses on an unknown obligation, a stale balance and any cost above
`max(x, 0)`; open purchases are already in G.

## 5. Decisions

### 5.1 The gold curve and finite differences

The liquidity value of a band is `L(x) = A S exp(-x/S)`, in seconds (phase1's lambda is `-L'`):
S is the band's scale, A its level. Decisions read finite differences of whole values from the
artifact, `V(x') - V(x)`: within a segment the local price times the change, across a knot not
(tested). Each consequence is priced once. The additive XP term cancels for cash-only alternatives
at equal progress; the curve alone does not score effects on stock, access or gear, and completes
no joint endpoint. A comparison whose successors lie in two bands is not quoted: without a
supported common continuation the incumbent decides (section 10, choice 5).

### 5.2 Pickup

`economy.pickup(s, offer, quoter)` with `offer = { id, code, w, h, sale = { gold, context },
detour = { s, kind }, request = { s, kind = 'measured' }, incumbent }`. The order is the review's:
validate, then compute.

1. **Validate** the offer before any arithmetic: a GUID not already held, a code, a rectangle that
   fits the grid, typed nonnegative seconds (`measured` or `lower_bound` for the detour, `measured`
   for the request), and for vendor loot an exact positive current-quantity quote. Otherwise
   `incumbent`, disposition `invalid` (a -1 s detour is invalid, tested).
2. The proved goal: `terminal`.
3. **Physical feasibility**: the belt for a potion with a free slot of its kind, else a real free
   rectangle (no swap). Space is the unreserved free cells before against after the pick, with the
   target recomputed on the successor: `c = max(F_before - F_after, 0)`. A pick that fills its own
   reserved shortage, or goes to the belt, takes no unreserved cell (tested with positive space
   prices). A pick that leaves the unreserved cells below `min(0, F_before)` takes room the target
   needs: `leave`.
4. **Support**: a balance that is not stale, a proved obligation, experience that agrees with the
   level, and an appointment in the same band (otherwise `incumbent`, `unsupported`).
5. **The gain, each consequence once**: a potion that lowers the obligation now is worth that
   change of M, at the current x; else a purchase it saves at the vendor (the target's basket falls
   and the vendor sells the kind), weighted by the measured appointment chance `p_visit`; vendor
   loot is worth its realized sale (`floor(quote x realized)`) on the sale branch, weighted by
   `p_sale`, and nothing on the failure branch. Purchases and sales are priced at the **vendor
   successor**: `x_v = G - M_v`, with `M_v` the remnant obligation there after the leg has used
   the units allocated to it. Never `L(x) - L(x + p x sale)`.
6. **Space charge** `K(F) - K(F - c)`, K the prefix sum of `space.u` (zeros beyond it), required
   only when `c > 0`.
7. **The quote** through the quoter, with the obligation. Above the top knot: only when the
   starting x is at or above it and the active artifact declares a nonnegative monotone tail (at
   zero residual) is `p x V_tail(hi)` a bound that can reject; a pick that starts below the knot
   and ends beyond it has no bound (hundreds of seconds from x = 0) and goes to the incumbent
   (tested). Other refusals: `incumbent`.
8. Net = gain - space - request - detour. Not positive: `leave`. Positive on a `lower_bound`
   detour: `incumbent` (a lower bound only rejects). Positive on an advisory quote: `incumbent`,
   disposition `advisory`, with the shadow prediction in the record. Otherwise `take`.

Dispatch still rechecks route, GUID, fit, hazards, committed action and owner (phase1).

### 5.3 Baskets

`economy.baskets(s, candidates, quoter)`: each candidate is `{ name, buys = { { id = shelf item,
count } }, incumbent, continuation = { s, model, version } }`. A basket is feasible only on a live
shelf (fresh, of the snapshot's vendor and frame), with the balance settled and nothing pending, a
proved obligation, every buy a real shelf row with a whole count, the cost within G, every item
placed (the belt for its kind, then a real rectangle, in order), and the successor leaving no
requirement uncovered. Its successor is computed whole: the stock bought, the gold spent, the
obligation reallocated, `x' = G' - M'`, and the transaction seconds (`trade_s` per request). Its
paid order is one request at a time, replanned after each receipt. Its score is `[V(x') - V(x)] +
transaction - continuation`, where the optional part (anything that moves x) needs a supported
continuation. Without a supported score for every feasible candidate (an unsupported
continuation, an advisory or refused quote, no measured trade time), the incumbent's basket is
kept, or the first feasible one in shop order: compulsory stock stays executable through the guard
and incumbent ordering. Ties go to fewer units, then the order given.

### 5.4 Departure and the bootstrap

`economy.depart(s, legs)`, each leg `{ name, leg, fallback, seconds = { s, kind = 'measured' } }`:
each is certified on the same snapshot. The fastest certified one with comparable measured time is
chosen; certified ones without are taken in the order given. With none certified:

- `earn`, the incumbent's earning loop, only with a finite game-time budget not yet spent, a proved
  exit policy, and a supported candidate to earn toward (the one with the least uncovered cost
  among those whose route, fallback and vendor are proved: an uncertified fallback is never the
  target);
- else `reset`, only when the supervisor can execute it now;
- else `yield`: a typed result (`r.yield = { to = 'supervisor', reason }`), never an action. The
  supervisor's existing four-at-one-level limit still ends a run that recovers without progress.

## 6. Decision records

Every decision returns `{ decision, version, snapshot, model, key, band, chosen, disposition,
alternatives, inputs }`, plus `subject` (the offer GUID) and `incumbent` (the incumbent's choice
where the caller gives it). `disposition` is `decided`, `incumbent` (the incumbent's choice is
kept), `unsupported`, `advisory`, `invalid`, `terminal` or `yield`. Each alternative carries
`name`, `feasible` (physically possible), `supported` (a quote supports it), `causes`, `predicted`
and, for a pickup, its weighted `branches`. `economy.format(r)` is one deterministic log line,
prefixed `economy:`, with the module, snapshot and model versions, the full key and owner, the
subject, the inputs and every alternative.

## 7. Calibration

`tools/calibrate_economy.py TABLE ARM... --out tools/economy_calibration.json` reads a results
table and its run folders and writes the calibration the generator consumes, with its event rows
beside it (`tools/economy_calibration_events.csv`: every counted purchase and every detour
candidate with run, game, request and answer sequence, frame, cost, code, band and visit).
Purchases are keyed by event: a trade-wire request (`out op=50`, with its sequence and game), its
answer the first `in op=42` after it in the same game; another request or the end of the game
first leaves it unanswered; the kind is the code of the item the answer names, from
`observed-item.csv`. Bands are taken at the appointment start on the run's one script clock, from
the level splits (the client level) and the "Den credited" split, which is the clear, reward
pending included: a proxy until the reward's receipt frame is joined. Detours are banded at their
decision frame, once each. Deterministic replicas are one observation.

From `train-m0c.csv`, arms `old1` and `old2` (the frozen old script): 24 runs, 12 distinct. 2,232
accepted replacement purchases were counted; 60 accepted purchases were not replacement (identify,
antidotes, weapons) and none was unanswered or refused. The scales did not move with the
extractor: S = 540, 585 and 785. The rebuilt extractor finds 0, 1 and 8 detour candidates by band
(the old one counted 0, 2 and 9, one event in two bands).

| band | S (gold) | q1 to q3 | positive bills / visits | anchor | A (s/gold) | authority |
|---|---|---|---|---|---|---|
| pre_credit | 540 | 258 to 820 | 26 / 40 | Den scenario: x = -180, g = 180, c = 144 s (sensitivity 48 to 144 and zero) | 0.6741 | screening: a registered upper-case hypothesis for later opening screening after T0 |
| credit_to_8 | 585 | 368 to 930 | 34 / 36 | interim: c = 20 s for the same deficit (sensitivities zero and the Den scale) | 0.0949 | shadow only |
| from_8 | 785 | 398 to 1,090 | 104 / 111 | interim, as above | 0.0989 | shadow only |

The later 20 s is the review's explicitly hypothetical one-detour scale near the gross candidate
durations (20.82 s and 17.28 s) at an assumed 180-gold deficit closure: neither an estimated price
nor a proven lower bound. For live late behaviour the quote is unavailable and the incumbent
continues (8.5). Roster anchors (i) to (iii) have no support in these runs (no leg and fallback
obligation was recorded; (ii) and (iii) need cloned starts; the smallest calibration pass that
supplies them is the review's). S is to be recomputed on authoritative joined events (reward
receipt frame, exact transactions) before the profile is frozen for a race.

Seconds per experience by level, from the level splits (game time, the 5 s menu convention once
per game), median over the 12 distinct runs:

| level | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| s/xp | 0.0891 | 0.0667 | 0.0539 | 0.0347 | 0.0218 | 0.0253 | 0.0173 | 0.0180 | 0.0193 | 0.0190 | 0.0226 |
| min | 0.0664 | 0.0361 | 0.0243 | 0.0216 | 0.0112 | 0.0129 | 0.0058 | 0.0086 | 0.0109 | 0.0094 | 0.0169 |
| max | 0.1536 | 0.0940 | 0.0896 | 0.0515 | 0.0365 | 0.0532 | 0.0264 | 0.0446 | 0.0405 | 0.0305 | 0.0282 |

Integrated, they give T(0) = 2,050 s from a new character to level 12. The archive's median
"Level 12" split for the same runs is 2,111 s; the reward proof is not joined, so that is not J,
and with shared inputs it is a gross scale check on T(0), no independent calibration.

## 8. Macro network v0.1

### 8.1 Execution contract

`V(band, x, xp) = L_band(x) + T(xp)`, game seconds, one scalar from the shipped scorer (one hidden
ReLU layer, inputs in 0..1, at most 64 inputs and units, weights within +-1000). Artifact
`macro-v0.1`, calibration `economy-calibration-v1`; the front end's version string carries both
and any residual (`macro-v0.1@economy-calibration-v1`).

- `L_band`: the piecewise-affine interpolant of `A S exp(-x/S)` at the band's knots: -S, -3S/4,
  -S/2, -S/4, 0, S/4, S/2, S, 3S/2, 2S, 3S, 4S, plus the anchor's -180, 180 and 0, rounded to
  whole gold (14 knots a band). The support is [-S, 4S]. Convex and decreasing.
- `T(xp)`: seconds to level 12, the integral of the measured seconds per experience of each level,
  piecewise-affine with knots at the Experience.txt thresholds.
- In the front end (`macro.lua`): the encoding, recomputed from the artifact's own bands at load
  (the cash range is the union of the supports, the one-hot inputs exactly the bands); the
  refusals; the active knots and support under a residual; the choice of segment for the price
  rows. In the network: the whole value.

Inputs: `cash = (x - X_LO) / (X_HI - X_LO)` with X_LO = -785 and X_HI = 3,140; `experience = xp /
90,180`; `pre_credit`, `credit_to_8`, `from_8` strictly one-hot (each exactly 0 or 1, one set).

### 8.2 Neuron map (54 units, 379 parameters)

| units | pre-activation | role |
|---|---|---|
| `<band>.level` (3) | 200 band | constant: the band's value at its lowest knot less its linear part there |
| `<band>.slope` (3) | 200 (cash + 1) + 600 (band - 1) | the first segment's slope (the +1 keeps it on under a floor shift) |
| `<band>.knot_<k>` (3 x 12) | 200 (cash - n_k) + 600 (band - 1) | the change of slope at inner knot k |
| `progress.level` | bias 200 | T(0) |
| `progress.slope` | 200 experience | level 1's seconds per experience |
| `progress.level_<L>` (10) | 200 (experience - n_L) | the change of rate at level L's threshold |

The band's constant is `C = L(k0) - s0 D (cash(k0) + 1)`, its slope unit's output weight `s0 D /
200`, each hinge's `Δs D / 200`, with D = 3,925 gold. The generator asserts every weight within
+-1000 with room for a price scale of 1.5, and the gates under the shift residual's limits: with
a band's input off every one of its hinge units stays at most -180.0 over the whole cash range
(-186.2, -185.1, -180.0 by band) and its level unit exactly zero; with it on, the slope unit
stays at least +180.0.

### 8.3 Exactness and the measured gaps

Against a reference written from the curve's form (at every knot, half a gold either side, the
support's ends, the level thresholds and either side of them, and random interior points; 10,332
comparisons through the native scorer) the largest error is 3.5e-12 s. Independent of the
artifact, the test restates the review's table (S, the anchor, c), derives A from it, and checks
the artifact's A, every knot's value `A S e^(-k/S)`, the anchor's finite difference and the
-3S/4 knot. The price read from the artifact equals the chord slope in every segment.

Where it approximates: the chord lies above the exponential, at most (whole gold, all in the
lowest segment):

| band | at the active calibration | at the Den scale (c = 144) | before the -3S/4 knot (Den scale) |
|---|---|---|---|
| pre_credit | 6.833 s (x = -474) | 6.833 s | 24.248 s |
| credit_to_8 | 1.039 s (x = -514) | 7.479 s | 26.706 s |
| from_8 | 1.453 s (x = -689) | 10.465 s | 37.306 s |

Candidate order: six (gold, seconds) pickups compared at seven x per band, ranked by the artifact
and by the exponential: 1 of 315 pairs flips, inside twice the band's gap (asserted for every
flip). Where ranking still flips at plausible lot sizes the incumbent is preferred until the
comparison is stable. The curves themselves are calibrated quotes, A from one provisional scenario
(pre_credit) and an interim hypothesis (the later bands).

### 8.4 Residuals

Zero until trained; zero is the artifact by identity and bit for bit. **The raced artifact has zero
residual**: any nonzero residual makes every quote `decides = false` (log only), and disables the
tail bound.

- `floor_<band>` (`lib/residual` shift, bound S/2 gold): moves every hinge and the slope unit's
  bias of the band by theta, so `L'(x) = L(x - theta)` exactly. The front end moves the knots and
  the support by theta and intersects the support with the cash the encoding represents (a shift
  of `from_8` below -785 is cut there); quotes read their segments on the shifted knots (at +40 the
  0 knot is at 40 and x = 20 lies in [-95, 40], tested). Both shift limits are tested at the ends
  of the active support.
- `price_<band>` (scale in `macro.lua`, bound 0.5): `L' = (1 + theta) L`, tested at both limits.

No residual on T(xp).

### 8.5 Refusals and authority

`macro:quote{ band, x, experience, obligation, goal }` and the quoter's `difference(band, x0, x1,
experience, obligation, goal)` share one check and refuse (nil, why, code): `goal` when the caller
proves level 12 with the reward (terminal proof), apart from the domain refusals: `obligation` (not
a finite nonnegative number), `band`, `below_support`/`above_support` (outside the active
support), `experience_top` (experience at 90,180 or more: outside v0's quoted domain while the
reward may still be pending), `input` (anything not a finite number). `macro.row` refuses a
missing, extra, non-finite, out-of-range or not strictly one-hot input. A quote carries
`authority`, `advisory` and `decides`: the opening band (`screening`) decides; the two later
bands (`shadow`, `advisory`) quote for the log only, so no decision outside the opening band is
made on them yet.

## 9. What the module will replace

Each in a later slice (section 12 gives the order), by bypassing the ported function in the
pilot, never by an `if` beside it. Each arm installs one implementation of a named function at
its entry point.

| ported (scripts/pilot) | what it does today | replaced by |
|---|---|---|
| `hooks.lua:528` `pack_value` | sum of `loot.sell_value` (full-stack scaled) of sellable pack items, every 2 s | `means(s).sale`, from the shop's own disposition and exact quotes; the old `cash.value` and sold-set bookkeeping that `cash_in` reads keep their meaning while `cash_in` is the incumbent's |
| `hooks.lua:547` `means` | mana units plus what gold and pack buy, the scroll reserved only after the Den | `means(s).doses` (`held + affordable`, the scroll debited at any stage) |
| `hooks.lua:185` `RAVEN.liquid`, `services.liquid` (188), and the direct repair and identify sums in hooks | gold above `restock_gold()` and the staff fund | `can_spend(s, cost)`, with the incumbent's priority among optional sinks (staff, then the tome, then the Rogue) kept at the call sites |
| `adapter.lua:539` `restock_gold`, `broke` (543) | a fixed bill and gold below it | not globally: `restock_gold()` also divides the players-count formula and feeds container admission through `broke`, where M = 0 would change population. Those call sites keep the incumbent fact in their own scope; the town bill becomes `target(s).cost` |
| `adapter.lua:36-37` `loot_lib.min_sale`, `gold_per_cell`; `:118` `loot_lib.SUPPLIES.yps` | global mutations of the loot library | `pickup(s, offer, quoter)` for vendor loot; `target(s).want.yps` for antidotes |
| `adapter.lua:107` `new_visit` | the shop's wanted counts | `target(s)` passed to the visit, with legacy callers outside the pilot on the original contract |
| `adapter.lua:899` `ADAPTER.flags`: `elite_reserve`, `melee_ok` | `stocked_up` = 480 gold, `funded` = 120 gold or vendor loot | `combat.elite_reserve` is a Boolean whose enabled case reserves two doses (`lib/combat.lua:56`): feeding it a number, even zero, keeps the rule on. One explicit reserve count goes in as a caller (`callers`), through the funded pilot's entry point, with the incumbent's upkeep and flag write order and its elite and last-dose emergency semantics, the last dose allocated once across the transition (tested at the module) |
| `objective.lua:14` `opening`; `states/opening_clear.lua:20`, `opening_moor.lua:20` gates and the opening recovery quote | `means(me) >= OPENING.stock` / `SUPPLY_OK` | `depart(s, legs)`: the Den leg certified, else bounded earning, else a checked reset, else a yield; marker placement, travel, quest and state ownership stay |
| `objective.lua:801` `cash_in` | a full pack (five free cells, counted not placed) worth 340, or poor with means of 6 | the sale trip as an option priced at the vendor successor, `p_sale x [L(x_v) - L(x_v + realized)]`, against the trip's measured seconds, the pack's state from `fit`; necessity, quest and emergency routes stay |
| `objective.lua:62` `has_vendor_loot` | any sellable pack item | `means(s).sale > 0` |
| `objective.lua:160` `recovery_target`, `recovery_restock` (173) | two or six mana doses by area and level | the leg contract and `certify` |
| `lib/services.lua:241` `services:want`, `:254` `short` (read through the visit) | base plus gold extra, clipped by KEEP_FREE and room | `target(s)`, `short(s, kind)` |
| `lib/loot.lua:224` `loot:wanted` potion caps (`POTION_CAPS`, 124) | ground caps apart from the shop's | `short(s, kind)` and source eligibility |

## 10. Choices made where phase1-design.md left them open, with e1-sol-1's rulings

1. **Support of the curve: [-S, 4S].** Accepted as a provisional numeric domain. Route, vendor,
   settlement and calibration support are further requirements (3.5, 5.2); outside either support
   the executable incumbent or the current emergency owner decides; mandatory stocking stays
   executable when its physical and cash checks pass (5.3).
2. **Knots** at quarter, half and whole multiples of S, **-3S/4** (added on the review's ruling:
   the worst gap fell from 37.3 to 10.5 s at the Den scale), and the anchor's -180, 0 and 180. The
   mirror at +180 is an approximation choice and plays no part in reproducing the anchor. Ranking
   at real lots is checked against the exponential (8.3).
3. **One global cash encoding** with a strict one-hot band, the band from the proved quest phase
   and the client level, the encoding recomputed from the artifact (8.1, 8.5).
4. **The value is additive in liquidity and experience.** A local screening quote at supported
   matched contexts. The XP term cancels for cash-only alternatives at equal progress; the curve
   alone cannot score effects on stock, access or gear or complete the joint endpoint.
5. **No cross-band difference**, as a refusal in this slice. Sale trips, pickups and baskets do not
   necessarily stay within the band: a trip can gain experience or claim the Den's credit, and a
   common asymptote gives no finite-balance continuity or cross-band offset. A comparison that
   crosses a band without a supported common continuation goes to the incumbent (5.2 step 4). Any
   later slice that takes authority over such choices needs a measured cross-band comparison: at
   x = 0 the first to second curve adds about 36 s and the second to third about 159 s before any
   experience change at the review's scales, artifacts of A x S.
6. **Two units, explicitly converted.** The target counts potions, the contract restoration; the
   basket is the larger of the policy's count deficit and the mandatory potions after allocation
   (3.6); the two counts are never compared directly (the old `max` of a potion count and a dose
   count was the review's correction).
7. **Rejuvenation priority:** allocated once to the dearer remaining replacement at the quoted
   prices, ties to healing, with the grade, the claim and the unit logged; the same allocation in
   means, target, basket and (when wired) dispatch; unknown prices make the obligation unknown.
8. **Tome charges are units, one per charge**, the last charge distinct from the tome; merge
   capacity is used only where observed (`merge.tsc`). The same identity and count must reach the
   portal, spare and receipt code when wired (section 12): a snapshot-only change would leave the
   resource owners in disagreement.
9. **Above the support a pickup may be rejected** only when it starts at or above the top knot and
   the active artifact declares a nonnegative monotone tail at zero residual (the review's
   correction: a receiving endpoint alone beyond the knot can have a large supported gain).
10. **The space table** is required for a speculative vendor pickup that takes unreserved pack
    capacity. A pick into its own reserved cell, or into the belt, takes none (5.2). Missing
    geometry implies neither approval nor rejection.
11. **Replicas are one observation**: independent seeds are counted, run and visit denominators
    and per-seed spread kept; the 12 corrected-harness seeds are archive evidence, and the frozen
    race quote uses the registered B0 bank.

## 11. Departures from phase1-design.md, with e1-sol-1's rulings

1. **Module location and form:** `scripts/pilot/economy.lua`, plain functions over a snapshot,
   outside the ported environment. Binding capture and ledger reconciliation sit at the adapter's
   transaction owner, which passes one frozen record (`reconcile`, `capture`); `capture` takes its
   inputs explicitly and is tested on binding-shaped rows.
2. **The contract is supplied, not measured here.** Until T0 shows coverage the incumbent's opening
   quantities label a shadow-only forecast (`demand = 'interim'`): four mana doses and one scroll
   cannot certify a route or fallback by themselves. A certificate needs a checked path, a stocked
   vendor, a real scroll charge or a checked scroll-free alternative, a valid owner and topology,
   and a demand row with the applicable fallback budget.
3. **A**: the Den scenario is documented archive sensitivity and the preregistered provisional
   pre-Den calculation; it is withdrawn from late decisions, where the interim table applies in
   shadow (section 7). The active treatment profile is frozen before assignment.
4. **Chords**, as DESIGN.md calls for a value spline; the exponential is the calibration reference,
   and decisions are checked for changes at the actual discrete endpoints (8.3).
5. **Thresholds are versioned data**, checked against the client level; band and goal come from
   the level and the quest record; a transient experience lag is unsupported for pricing; the joint
   goal latch is kept (`goal` apart from `experience_top`).
6. **Route and request seconds are inputs**, typed: a measured nonnegative approach and rejoin can
   win; a `lower_bound` can only reject (when even the optimistic net fails); missing validation is
   invalid or unsupported. Dispatch rechecks route, GUID, fit, hazards, committed action and owner.

## 12. Wiring: order, and what the adapter must capture

### 12.1 Order (e1-sol-1, "Wiring sequence and first race")

1. **T0 instrumentation first.** Observe the unchanged pilot on the registered B0 seeds in shadow:
   each intended and committed departure, clean boundary, route, access and return anchor,
   population, receipt-owned demand, fallback proof and reason for refusal; settled, answered and
   stale cash, quote ids, stock and reservations, draws and replacements, next experience, route
   interruptions, the exit and depletion taxonomy; every reachable pickup candidate before policy
   filtering, appointments that succeeded and failed, receipt delay and movement and ownership
   time. Exercise the missing-leg, stale-balance, exhausted-Moor, vanished-marker and post-credit
   departure cases in shadow against the incumbent's actual options. Freeze route and band demand
   medians (rounded up) and the largest same-family fallback demand.
2. **Then honest means alone as the first raced arm (T1).** Replace `hooks.pack_value` and `means`
   and their opening consumers with one receipt-keyed projection, one shop disposition and quote set
   for both the sale and the projection. Hold fixed: the opening's stopping count, timeout and
   fallback, the **purchase order**, the pickup rule, the service and recovery state machines, the
   **route** and quest, **combat** and its flags, the build, gear, the **players count**, the
   controller, containers and late spending. Count physical potions in the legacy consumer's units
   and debit the missing return scroll before counting affordable mana, with no marker exemption.
   Report the Den reward and the first guarded departure apart, and rank through the agreed common
   level-8 continuation with the reward confirmed, in paired blocks of 8, 16 and 24 under the
   futility protocol; a reproduced receipt or invariant breach stops the race.
3. **Stock ownership** (target, the shop's want and short, both loot users' potion eligibility,
   the elite reserve as one explicit count), apart from T1's measurement.
4. **The funded opening gate and basket** (`opening`, `opening_clear`, `opening_moor`, the opening
   recovery quote; the optional-spend guard at `RAVEN.liquid`, `services.liquid` and the direct
   sums), when T0's legs and the executable bootstrap are ready; a mandatory guard failure goes to
   a presently executable recovery or yields to the owner, never to an unguarded departure.
5. **Vendor pickup and discretionary cash-in last**, after the vendor, space and rejoin quote and
   the two real loot entry points are supported; the empty-fit variant identified as such.

The guard, basket, pickup, residual and later-band blockers apply before the corresponding
replacement receives authority; the inactive artifact stays useful for diagnostic replay.

### 12.2 What the adapter must capture at the transaction owner

For a snapshot to be provable, once a frame, after receipts reconcile:

- [ ] **The trade trace**, not lib/services' internal objects (its pending purchase stores no quoted
  cost, and it can discard its ledger on a timeout): from `game.trade_trace`, each request's
  sequence, game, opcode (50 buy, 51 sell), item and cost, and each answer's sequence, operation,
  gold, result and item, fed to `reconcile` as `sent` and `answers` with a transaction id per
  request; `abandon` when services gives a trade up.
- [ ] **The stats** (`gold`, `stash_gold`) and the **item ids present**, for the gold and item
  effects.
- [ ] **The frame key and owner**: `charon.game_id`, `charon.frame`, the character's name,
  `game.me().area`, and the pilot owner committed this tick.
- [ ] **The client level** (`game.me().level`) and **the Den phase from the quest record**,
  distinguishing reward pending from credited (the skill point the reward adds is its proof), never
  the clear split.
- [ ] **`game.items()` rows** with grid position, size, quantity and capacity.
- [ ] **Reservations**: every item `lib/supplies.available` refuses; **commitments**: the portal
  owner's spare scroll or charge, the pickup's cursor item, any item an action in flight holds.
- [ ] **One sale disposition** shared by the shop and means (the shop's `for_sale`: sellable or
  surplus, unreserved), and the **protection** predicate (gear she will wear, runes, unread finds).
- [ ] **Exact quotes** (`town.sell_value` at the actual quantity) with their context (vendor class,
  item id, quantity, identification), cached and invalidated on a confirmed change: not every item
  priced every tick.
- [ ] **Belt slots free by kind**, from the belt's columns and rows (no binding for a hypothetical
  item); **the scroll-to-tome merge** where observed.
- [ ] **Prices**: the latest proved Akara shelf by code (`town.price`), else the reference prices
  (hp1 30, mp1 60, tsc 100, the baseline's accepted costs), with the source; **doses** from
  `lib/supplies`.
- [ ] **The leg and fallback proofs**: identity, checked route, demand provenance (interim until
  T0), the fallback's kind, checked path and scroll commitment; and the **vendor**: identity,
  executable route and horizon, stocked, the band at the appointment, `p_sale`, `p_visit` and their
  source (T0), the realized quote fraction, the seconds per trade request, the kinds sold, the
  remnant obligation there.
- [ ] **The live shelf** at the counter: item ids, codes, prices, sizes, the frame.
- [ ] **The bootstrap**: the earning loop's executability, finite game-time budget, elapsed game
  time and proved exit; the supervisor's executable reset.
- [ ] **Callers**: the elite reserve as one count and any upkeep drink in flight, so the last dose
  is allocated once across a level or flag transition.
- [ ] The decision records logged with `economy.format`, and the warmed 40-candidate scan measured
  live against the 16 ms ceiling before vendor pricing has authority (host figure in section 13).

What the specification cannot honour as written in the ported code:

- `pack_value` values a partial stack as a full one (`loot.sell_value`, lib/loot.lua 136); honest
  means does not.
- `means` reserves the scroll only after the Den's credit; honest means reserves it at any stage.
- The 480- and 120-gold thresholds in `ADAPTER.flags` count gold without the stock she holds; the
  floor counts what is held.
- `services:want` reads live gold every tick and clips by `KEEP_FREE`; the target reads a settled
  basis once per leg, and fit bounds acquisition.
- `services:funds` falls back to the stats 1.2 s after an answer even if they still disagree; the
  ledger calls that balance stale.
- `cash_in` counts free cells, not rectangles; the module places rectangles.
- `loot.lua`'s `POTION_CAPS` and `loot.SUPPLIES` cap the ground apart from the shop; one target
  replaces both.

## 13. Tests

`tests/script_pilot_economy.lua`, in its own Lua state from `tests/script_host.cpp`, through the
native scorer (and outside the host through `tests/policy_reference.lua`). It covers: validation,
including duplicate GUIDs and malformed rows; the receipt ledger (an accepted purchase, no answer,
a refusal, item before gold, gold before item, an agreed combined balance drawing on the stash, a
stale timeout, conflicting answers, an abandoned trade, a pending sale and its realized payment);
the certificate (stale, pending, a missing scroll, a tome and an empty one, a reserved last dose, a
committed spare, a dose on the cursor, an unchecked fallback, an absent leg or fallback, an
unstocked vendor, an unproved route); the spend guard (the reserve, an unknown obligation, no
executable vendor, a pending debit, a string cost); allocation (rejuvenations, one claim per unit,
the last dose across a transition); the target (one answer for the shop and the ground; the
zero-target Light Mana Potion); honest means (an exact partial-stack quote, the scroll, a
pending-sold item, the physical count); pack fit; the pickup (a free cell, the measured charge, the
vendor successor, weighted branches, the reserved one-cell pick, no swapping, unknowns, reserved
room, long and lower-bound detours, a negative or untyped detour, a malformed rectangle, the
start-below-end-beyond case, the sound tail bound, a band crossing, an advisory band, the goal,
experience lag); baskets (the finite difference across a knot, the paid order, a non-vendor, a stale
shelf, an unavailable tier, a negative count, an unsupported continuation, an out-of-range quote,
real placement); the departure (bounded earning, no budget, no exit, a spent budget, a reset that is
not executable, a yield, the earning target, the shorter supported route, an incomparable time); a
binding-shaped capture (potions of mixed grade, a reserved last dose, tome charges, an item on the
cursor, an exactly quoted sale lot, stash and body rows dropped, a pending sale); the artifact
against the review's table and the exponential (A, every knot, the anchor, the -3S/4 knot, candidate
order), against the curve's reference (10,332 comparisons), its prices and rates, weight limits,
residuals (zero bit for bit, shifted knots and segments, both shift and scale limits, the tail off,
no authority), and its refusals (the goal apart from the domain, the quoter's obligation, strict
one-hot).

Host measurement (Release host, native scorer, one fresh snapshot per scan, ten scans a sample):
a 40-candidate pickup scan took a median 1.5 to 2.6 ms and at most 3.2 ms across runs of the suite.
This is host time, not a live frame; it must be measured live before vendor pricing has authority.

Each of the review's regressions was restated in e053da4's own contract and run against the
e053da4 module (the corrected suite cannot run on it unchanged: v0 refuses every v1 snapshot):
all 27 fail there and pass here.
