# The pilot: design

Approved 2026-11-23 after six review rounds between the orchestrating agent, Sol and Neon, on the
maintainer's terms: a rewrite of the Act 1 bot using flow fields, a macro network, a micro network
and dynamic programming; the old script kept as a reference; network weights written directly,
with post-training only. This is the text the code is built from. A change to it goes back to
review.

`game/act1.lua` stays in the tree, frozen, as the reference and as the opponent in every race.

## 1. What is kept, what is replaced

Kept as they are: the bindings; native path finding, route jobs and field jobs; `lib/action`,
`lib/supplies`, `lib/roomsetup`, `lib/netlog`, `lib/bolts`, `lib/world`, `lib/gear` (scoring),
`lib/observations`, `lib/intent`, `lib/scorer`, `lib/residual`, the mover's door and breakable
mechanics; the deterministic harness and its tools. The rewrite replaces decisions, not mechanics.

`game/act1.lua` stays in the tree, frozen, as the reference and the opponent in every race. Its
hard-won facts about the game are ported as host fixtures before anything new decides (section 8).

Still binding: client-side data only; clean room; nothing blocks; heavy work native; main thread
only; a 16 ms frame at normal pacing; no server changes; no commits unless the maintainer asks.

Scope lock until the level-12 confirmation passes: no hireling, no tome of identify, no Andariel,
no Blood Raven, no respec, no build search, no second act.

## 2. The decision contract

Each decision minimises expected elapsed game seconds plus continuation cost over the feasible
options.

- At campaign boundaries: Q(b, a) = E[τ + V(b′) | b, a], where b is the client-observable state or
  a documented abstraction of it. At combat boundaries: E[τ + U(z′)], where U covers unfinished
  encounter or travel work and hands back to V at a declared boundary.
- An option supplies weighted joint outcome branches, not a mean: at least *live*, *forced
  recovery*, *death* and *unresolved*, each with elapsed time and a successor state (progress,
  resources, position, access, active effects). Experience is credited on kill branches. The proved
  goal is absorbing: time stops at the first proof, even mid-option.
- Feasibility is separate from the score. A gate never becomes a penalty and a penalty never
  stands in for a gate.
- Prices are a fast path, not the definition. Within one affine region of V (or over a verified
  additive basis) the comparison reduces to a dot product of a price vector with an outcome
  vector. Anything that changes the feasible set or crosses a region is scored by the finite
  difference of whole continuations, V(s′) − V(s): a purchase, the last scroll, a waypoint, a level
  crossing, a pack item that needs space, the only mana potion in a corridor.
- Each consequence is priced once.
- An encounter declares when it yields (depletion, blocked movement, threat, receipt failure). A
  new quote cannot retire an owner in flight.

## 3. Layers

| layer | runs | owns |
|---|---|---|
| Campaign | game start, town, level-up, leaving ground | circuit, players count before a cohort can spawn, basket, new game, access investments |
| Encounter | at events | the option in force: engage a cluster, pass, search, go, collect, service, reset |
| Control | every frame | the one action request |
| Upkeep | every frame, beside control | potions, belt refills, points, field equips, each under its own handoff |
| Shield and supervisor | every frame | emergency potion and exit, the hard veto, death and watchdogs |
| Execution | every frame | proof of each request (`lib/action`) |

One owner per decision; authority flows down, receipts flow up; every decision is logged with the
alternatives it weighed and their predicted branches.

### 3.1 World model and fields

M0 and the two tracks use what is already native and measured: `map.safe_spot_pair` with its risk
map over a 24-subtile window, `map.begin_path` with `reuse_goal` (a goal-rooted search is a
cost-to-go field), `map.explore_choose`, checked legs (`map.evaluate_safe_leg`),
`game.missile_path`, `bolts`. Arrival and retreat fields stay advisory until validated for the use
they are put to.

Added only on a measured need, each with a fixture: a compact local combat field (49 × 49 cells:
her travel time with bodies, stamped risk with its burst figure, reachability of a refuge) on
event or a few times a second; expected density per room (in Lua, with the room's elite quota
counted down as elites die) for search; yield evaluated at the ten to sixteen candidate cells,
never as a grid.

Static topology has its own revision. Every dynamic result carries game, area, frame, anchor,
revisions, horizon, the sources it covers and its assumptions, publishes a supported yes, no or
unknown for a declared query, and is revalidated at publication and at use. Unsupported, stale or
out of budget means unknown, and unknown neither forbids nor permits: the incumbent reflex decides.

### 3.2 Campaign and the macro network

The model is a constrained semi-Markov process at receipt-defined boundaries. Its state keeps what
changes future options: exact experience and level with the goal latch; quest phase (Den
uncleared, reward pending, credited); entry, anchor and the waypoint mask including a refusal this
game; what this game has already spent (ground cleared, a live marker or portal); spendable
settled cash apart from physical stock in the field, pending commitments, pack geometry; vitals
and active delivery; effective build power (skill levels in use, Frost Nova and Static Field
usable, the staff's bonus). Actions: the incumbent, a bounded stay, a supported switch of circuit,
a costed access investment, a settled basket, a checked recovery, a players count set before a
fresh cohort can activate.

**Macro network v0 (track E), an authored quote.** Per context (stage band: before the Den's
credit; credit to 8; 8 to 12), a convex piecewise-affine liquidity *value* spline in ReLU hinges
at supported cash knots, over x = settled cash minus the uncovered obligation of the next leg and
its fallback (the economy specification, below). Its local marginal price of gold is the negative slope inside a
segment; across knots, and for every discrete change, the finite difference of whole successors is
used and each cost is counted once. (The integral of a sloping price curve is quadratic and is not
what one layer of hinges represents; the value is fitted at the knots and the price is read from
it.) Seconds per experience by level come from the measured table. A quote is run only with a
finite uncovered obligation and a supported settlement, vendor and route; without that support the
funded incumbent earning or recovery branch is used. Continuation offsets at stage boundaries
reflect measured changes in opportunity, with the Den's credit, access and physical stock
represented explicitly, so that a band switch cannot manufacture a jump. The stage curves and
experience rates are authored screening quotes; the 180-gold deficit before the Den is a
calibration scenario with stated uncertainty. The bootstrap has an explicit bounded earning and
recovery option for when no funded departure is yet executable.

**Macro network v1 (M2), compiled from the solved model.** Campaign transitions are fitted from
assigned eligible options on cloned starts, with assignment probability, eligibility and verified
exposure logged, every allocated attempt kept (access time, observations, interruption or
censoring, the resulting recovery and progress), and calibration and ranking validated on held-out
seed blocks. Priors nominate experiments; an unsupported option cannot displace the incumbent. The
solve starts offline with a short lookahead and an incumbent terminal estimate, and moves to
stochastic shortest-path iteration once repeat, switch and recovery transitions are supported and
the selected policies reach the absorbing goal. The artifact compiles the supported value slices
(a ReLU spline per context at fixed cash nodes, or a fixed joint triangulation of experience and
cash evaluated by its affine cell). Experience hinges are exact where V is continuous
piecewise-affine in experience within the context; a waypoint tier is a context only if its
members have equivalent actions and successors. The generated table stays callable as the
reference until the artifact passes the rank check on the deployed path.

Solvency is a hard certificate at departure and before optional spending: settled gold and
physical stock cover the next leg and its checked fallback, with nothing credited for drops not yet
had. The economy module's specification is Sol's phase 1 design of 2026-11-23 (kept with the harness
notes until track E brings it into this folder): one stock owner, honest means, the pack
as real geometry, fitting into free space first, with swapping out of a full pack deferred until
logs show it matters, since it needs a new verified binding.

### 3.3 Encounter

Options are small modules (start, step, end, yield conditions) that return outcome branches.
Options that depend on each other are scored jointly: collecting the mana potion on the floor is
part of the engage plan it changes, not a rival option priced at its shop value.

The cluster attrition estimate in half-second steps (monsters' life, resistances, damage, pace,
ranged or not, whether one resurrects; her life, mana, doses and usable skills; a close brawl with
the share of a close volley that lands on several, a fight from range, the staff when dry) is used
for screening. For a ranking that takes control, an option provides joint elapsed time, progress,
resources, active effects and its recovery, death and unresolved successors, and preserves event
order wherever damage, a kill or the delivery of a dose can change the branch within a step. An
unsupported tail stays unresolved and uses the incumbent. Mandatory work (the Den's full clear)
carries its completion value, so a straggler that pays under the going rate is still killed there.

### 3.4 Control and the micro network

Each frame starts with a currently executable incumbent fallback. A bounded list of contingent
plans of two to three seconds is expanded from the same snapshot: close and cast, chill then cast,
Static Field then cast, hold and cast, step out, dodge and advance, grab then fight, strike with
the staff. (Track C begins with three situations: a cast in range, a checked step then a
conditional cast, and the dry staff; a family is added when a trace shows the missing
alternative.) Plans are compared by time plus branch-specific continuation through a common
settlement horizon.

A plan is not expanded as a tree. At most three ordered trajectories are evaluated per plan
through the common horizon, and at most twenty-one plans a frame, so that every trajectory fits
one batched scorer call: the admitted *nominal* history; a *refused or interrupted* history; and
a jointly possible *adverse* history. Effects are conditioned on their actual prerequisites and
order: a refused move or an invalid target cannot spend the dependent cast or claim its kill. The
adverse history includes a jointly possible hit-recovery outcome when the supported 1.14d hit
result, hit class, fixed-point damage, victim state and reaction roll permit it, with its
supported animation lock and cast-release ordering: a cancelled unreleased cast earns no effect
and keeps its mana spent, and only a skill that carries the cancel flag can be cancelled this way;
effects already released and incoming hits keep their order with dose delivery. (The reaction rule
as read from the binary, tiers of fixed-point damage against her maximum life with separate random
checks and not a fixed fraction of life, is under "Facts from the binary" at the end of this
section.)
Where the reaction or its timing could change the ranking and lacks support, the affected
histories are carried as unresolved. The rollout includes animation and receipt commitment, route progress, events in
flight, and pending or active delivery. Each trajectory produces its own elapsed time and joint
successor (live, forced recovery, death or unresolved) by its own arithmetic.

To rank for dispatch, the histories are a supported partition with disjoint weights and
conditional total costs, or bounds on their contributions, including histories not represented.
If the refused branch also contains adverse outcomes they are in its conditional cost or carried
as unresolved. A representative's cost stands for its cell only within its validated
approximation error. A high-quantile stress trajectory screens and tests event order; it is given
no probability merely from the quantile, because blows with the same marginal chances can be
lethal together often, sometimes or never. Unsupported mass is carried as unresolved, and the
incumbent is used when its possible effect could change the ranking. The tests include histories
with identical marginal hit chances and different joint lethality, and a lethal refusal tail.

Where the weights come from. The Incoming block stays one scalar, the share of contact and
damage that arrives; it does not output probabilities. Over each plan's actual exposure through
settlement (the plan's horizon, not a shorter window), the rollout forms the distribution of
cumulative damage X, summed after mitigation and before healing, from the game's verified attack
distributions for the scheduled contacts (the melee model for physical swings; spells and hazards
that cannot miss), with effects of one hit merged into one outcome, mutually exclusive geometry
kept disjoint, and Incoming informing arrival (to use it for a tail, the way it changes the
joint contact law needs its own support: a blow of 100 that arrives half the time and a certain
blow of 50 have the same mean and different lethal tails). Before track C that distribution is validated
offline, on totals and on upper-tail exceedances, against complete reconciled windows of matching
duration, with delivery, life clipping and observation uncertainty accounted for. The validation
matches or conservatively covers the plan's whole claimed exposure: duration, positions and
routes, chill timing, pack classes, counts, attack modes and modifiers, her defence and movement,
and how the plan's kills, refusals and interruptions change contacts. Lethal and interrupted
attempts stay in the exposure population. A shorter or survivor-only window, or a regression of
mean loss, supplies no tail bound. Where contact geometry, modifiers or dependence between events
lack support, that mass is unknown.

Death during the first commitment is kept as its own mass. For each surviving successor, its
conditional exposure is weighted by that successor's mass. The successor includes surviving
threats, first-step refusals and interruptions, low outgoing rolls and any effects still in
flight. Forced recovery requires the supported recovery transition and survival through
settlement. A life threshold constrains only branches that require that crossing; other recovery
transitions (a dry retreat loses no life) need their own evidence. Live completed, live
unresolved, forced recovery and death are disjoint. Only live unresolved uses the continuation
head, for exposure after the horizon.

At the start of each claimed exposure, let H_min and H_max be supported lower and upper bounds on
her actual life in fixed-point units, and G_max a supported upper bound on all effective life
gained through settlement, including delivery, regeneration and level gains. Pending changes
between a vital observation and the start of the exposure are reconciled or bounded: a report of
85 followed by an unresolved loss can hide an opening life of 84, and an unobserved heal can hide
90. Damage X is counted nonnegative, after mitigation, before healing and before clipping the
lethal hit to remaining life. Other lethal mechanisms are accounted separately. Death by ordinary
damage requires X >= H_min - 255, and X >= H_max + G_max - 255 suffices for it. If her opening
life is known to floor to L whole points, the conservative whole-point form is

    P(X >= L + G)  <=  P(death)  <=  P(X > L - 1)

Each side is used only with a supported bound for its life endpoint and for the corresponding
tail probability, and is tightened when supported ordering permits. Missing support leaves that
side unconstrained. Zero death from ordinary damage requires a supported maximum below the
necessary threshold. Damage that the game does not let kill counts toward the upper side and not
toward the sufficient side (confirmed in the binary, at another address than first reported: net
negative life regeneration floors a player at one point in the regeneration tick at 0x580610; the
damage routine at 0x57C6C0 holds no one. See "Facts from the binary" below).

These constraints apply to the joint weights and the supported conditional total costs. A
positive lower tail can make stepping out win without observed deaths if it puts the greedy
finish above the alternative across all remaining weights and costs; threats that are merely
likely to survive supply no such bound by themselves. A plan is dispatched only when its ranking
survives those uncertainties. Otherwise the incumbent decides. Every arm reports exercised and
fallback coverage. M3 can refine Incoming and the window validation where supported.

Only the first request is committed. Its owner is respected through release or an allowed
emergency preemption. A legal cancellation's incremental future cost is charged once, in the
successors it affects; cast frames already elapsed are sunk. The choice is rescored on the next
eligible frame and the first action is revalidated before dispatch.

**What is in the network and what is not.** The exact transition arithmetic of the rollout
(damage capped per victim, Static Field's floor and declared mitigation order, Frost Nova's chill
window and its overlap with contacts, mana and dose headroom) runs as unit-tested rollout code
checked against named game-table references. It is not marshalled through the scorer monster by
monster and step by step: under the shipped interface (one hidden ReLU layer, a scalar output,
limits of 64 inputs, units and rows, inputs in 0 to 1) that would cost tens of calls a frame for
arithmetic that has no residual to learn. The micro network holds the three blocks that are
nonlinear, scalar, and worth post-training, in at most three batched calls a frame:

| block | units compute | status |
|---|---|---|
| Yield | what a volley lands, as a hinge spline over distance, fan occupancy, target motion and recent misses, initialised from the measured landing curve and the computed bolt paths | approximate; first residual target |
| Incoming | the share of table damage and burst that arrives (chill, corridor clearance, crowding, ranged count), initialised from table cadence | approximate; second residual target |
| Continuation head | unpaid work only, for the live unresolved successor: convex cost of low life after the plan in its context, ongoing delivery, commitment, pressure as slack after the horizon falls, the exposure still ahead of section 3.6, and remaining pack work with the resurrector's drag and the regime where mana no longer buys a cast | exact piecewise-affine within its documented context; a true discontinuity is an explicit regime or a tested discrete input, since a hinge changes slope and cannot jump; its knots are the post-training handles |

Completed, recovery and death successors use their explicit continuations, not the head. The head
is fitted or bounded against separately observed continuations and falls back to the incumbent
outside its support. If the scorer later gains a batched multi-output form on a measured need, the
per-victim cap and kill units may move into the network; until then they are code with the same
reference tests. Either way the network is not an inert pass-through: its three blocks are the
quantities the game's tables cannot give and the convex valuation.

Every block is tested against an independent reference through the native path, including masks,
overflows, normalisation, bin edges, the overlap of effects and commitment, and the final order of
candidates. Inputs are versioned, with units, ranges, masks and provenance; actors occupy fixed
slots in a stable order with an explicit unknown on overflow; a strict adapter replaces the
scorer's silent clamp and zero-fill.

Generated weights are factored so that steep slopes stay inside the scorer's weight limit of 1,000
per layer. The head is checked offline against observed clear and recovery times for track C; that
check is a sanity bound on authored scales, not a fit that track C waits for.

Authored weights stay frozen through track C and M2. In M3, bounded zero-identity corrections are
admitted only with supported labels: Yield and Incoming by regression over one-to-two-second
windows with requests joined to receipts. A complete window with several blows labels the
combined loss when its opening and closing vitals, delivery and clipping reconcile, and is used;
only intervals whose totals cannot be reconciled are left out, since dropping every aggregate
would bias the fit toward light fights. Such windows label totals, not the order of blows. The
continuation head's knots are tuned by paired checkpoint trials. Each correction is validated on
held-out seeds for calibration and for its paired effect on play.

**Facts from the binary (amended 2026-11-23).** Read from 1.14d Game.exe after this section was
signed (evidence and addresses: `work/yarb/council/c0-evidence.md`; wording as ruled in
`plan3-sol.md`). They correct what the section first said, and the rollout code is written from
them:

- *Hit recovery.* Only a hit whose result carries bit 4 can start it; result-bit priority and the
  victim's mode eligibility are part of the rule. The test (0x57CB00) takes the final whole
  encoded hit class: divisors of 8, 32 and 64 apply only to the listed untagged classes (2, 6, 10
  and 11; 4 and 8; 5), and the default is 16, which every hit that carries an element takes. With
  M her maximum life, X the damage the hit applied (both in fixed point) and D the divisor, the
  chance is 0 for X under one point or under M/D, 3/8 up to M/(D/2), 3/4 up to M/(D/4) and 1
  from there, on rolls drawn from her server seed: the client can bound them and never predict
  them. The lock is ceil(256 F / S) server frames, with F the frames of her GetHit record,
  S = floor(base (50 + e) / 100) and e = floor(120 FHR / (120 + FHR)).
- *What it does to a cast.* A current skill with the flag set (Skills.txt byte 7, bit 0x80) can be
  interrupted when the other gates allow it, the Concentration and state exceptions included.
  With the flag clear and a current skill, GetHit is refused outside Neutral: she keeps casting.
  A cancel before the do-event loses the effect and any mana already charged; the charge may be
  deferred to release. Effects already released stay.
- *Release.* The effect exists exactly n frames after the server admits the request, at the first
  animation marker of type 1 or 2 (0x5539B0, 0x56F640, 0x580460). Charged Bolt and Frost Nova
  generate missiles at release; Static Field applies its effect there.
- *Order within a frame* is limited to the server timer queues observed: missile events, then the
  player's, then the monsters'.
- *The floor at one point.* Net negative player life regeneration floors life at one in 0x580610.
  The exemption is scoped to that tick and to players: a monster dies of poison, and a hit's own
  total is tested for death as any other.
- *Potions.* Blending applies to an existing timed list of the same state: the rate becomes
  (r R + A) / (R + L) and the end now + R + L, with integer truncation, and what is undelivered is
  lost when life would overflow. A second potion neither adds its rate nor replaces the first.
- *The swing animation.* The client's own player seed picks attack 1 or attack 2 only for a Basic
  Attack with a weapon that is not a bow; the server swings in the skill's fixed mode and never
  sees the choice. Spells do not read it.

Open, each closed by a live read before the slice that rests on it. For the first aim arm: client
receipt-to-start and start-to-effect attribution, and Charged Bolt's cancel and charge flags and
start function if credit or mana prediction depends on them (a client animation or missile delta
includes observation latency and cannot alone establish the server's admission offset; a claim
that turns on server ordering needs the phase bound). For the dry staff and interrupt-sensitive
control: the staff's attack 1 and attack 2 lengths, speeds and markers, the timing of the
server's fixed Basic Attack mode, the skill-row flags of each admitted skill, her GetHit record
and applied-mode receipt, and missile row flags before missile reactions are admitted. For
delivery-aware recovery, incoming and shield v1: the Items.txt potion rows, and timing and joint
exposure validated before any exposure or shield claim.

### 3.5 Upkeep

Upkeep overlaps control only for an operation whose compatibility with the current animation,
cursor, belt and receipt owners is established. The existing guards and pending ownership are
kept across frames and reload. An ordinary dose overlaps movement and uses observed delivery;
belt transfers, point allocation and field gear keep their own acknowledged handoffs. Whether a
second dose adds rate or only duration is settled by a controlled replay before the drink rule
changes.

### 3.6 Shield and supervisor

- **v0, from the first frame of M0:** the incumbent validators, emergency owner, reflexes and
  executable fallback, unchanged. Identity, readiness, collision, known hazards, commitment and
  ownership are rechecked at first-action dispatch.
- **Session invariants, from M0:** a death is a new game and the corpse before any other work;
  the frozen-client, no-gain and repeat-loop watches sit at the supervisor so that a run cannot
  hang to the cap.
- **Trap cost (a score, control track).** From the state after the first commitment, estimate the
  burst along the best supported breakout or escape found, using its ordered contacts, effective
  life and delivery. Through settlement those contacts belong to the rollout. Only the exposure
  still ahead from a live unresolved successor is fed into its unpaid continuation, jointly with
  life, slack and delivery. Each consequence is charged once. A missing escape witness supplies
  unknown for the declared scope and leaves feasible breakout actions available under the
  existing guards. This is what lets her stand a subtile and a half from six Fallen (they cannot
  kill her from there), and why a corridor closed behind her by one harmless body leaves the
  fastest breakout as the best plan and not an empty set. A pocket that can kill her is priced
  where the killing would happen: in the weight of the death cell of section 3.4 during the
  plan, and in the exposure still ahead after it.
- **v1 hard veto (control track).** v1 vetoes a commitment only when fresh evidence establishes
  the declared unsafe condition under every supported in-game escape and recovery alternative in
  its claimed scope. Saving and exiting is not counted among those alternatives, since a forced
  exit is what the veto guards against. A commitment can be vetoed when supported loss, life and delivery
  bounds prove death even on the most favourable admissible in-game alternative through a
  witnessed endpoint. Otherwise it requires a certified lower bound on the probability of death,
  from the supported joint bounds of section 3.4, that reaches the strictly positive declared
  level even on that most favourable alternative. The resolved attack and victim state, including
  contact, hit, block and delivery, are applied to each alternative (ordinary melee does not roll
  to hit against a running character, and an attack that cannot miss can still fail to make
  contact). The declared level is drawn from a
  run-level risk allowance registered before the trial and carried in state, never granted fresh
  each frame. The allowance is allocated over disjoint committed intervals, so overlapping frames
  do not debit the same exposure twice, and the declared level derived from it stays at or above a
  registered positive floor, with an exhaustion event logged when the allowance is spent, so that
  a spent budget tightens the shield without making it fire on negligible risk. The rule that derives the level from the allowance,
  including when risk is reserved and retired, is frozen before the trial; unknown frames debit
  nothing and are reported beside the coverage counts; no ceiling on the run's chance of death is
  claimed from this accounting. Both conditions cover the proposed commitment and its surviving successors
  through the witnessed endpoint, with event order and supported delivery latency. Missing actors, alternative paths, event histories, unclosed
  horizons, ambiguous application, staleness and budget expiry are unknown whenever they could
  change the verdict. A single-route burst quantile, a margin, or a failed path search can inform
  the score; none of them alone establishes the veto.
- **v1 emergency exit.** A new exit requires fresh evidence that waiting until the next executable
  intervention reaches the same strictly positive declared bound across the in-game
  alternatives, potion delivery included, together with an executable exit (save and exit, or a
  portal) whose supported latency covers dispatch through the effect that prevents the loss.
  Otherwise v0's reflexes decide.
- On unknown, v0 has authority, and the known client guards hold on every branch.

## 4. No shadow-only work

A proposed component gets one bounded runtime logging iteration with a named use and coverage,
correctness and timing gates, exercising positive and negative cases including omissions, stale
captures and no-path results caused by budget. Then it enters an eligible isolated checkpoint arm
or is removed from the runtime path. Offline calibration and fixtures may continue. Every arm
reports allocated, eligible, exercised and fallback denominators, and a v1 arm must clear a
registered minimum of frames on which it actually intervened: a forecast that is vague or rarely
exercised cannot earn authority by winning on the frames where the incumbent decided.

## 5. Frame budget and native work

Emergencies are observed and an executable dispatch is kept ready before optional work. Wall time
is reserved for the final checks and dispatch; jobs advance only in bounded quanta within what
remains after dispatch. The full tick is timed, including synchronous capture, marshalling,
allocation, publication, release and logging, and stale work and deadline misses are counted.
Targets: snapshot and receipts 0.5 ms; fields and shield 1.0 ms; control 1.5 ms; encounter and
campaign amortised 0.5 ms; background quanta up to an 8 ms soft cap. Gate: 99th percentile at most
12 ms and no tick over 16 ms on normally timed runs across cold starts, town, transitions and
dense packs. A deterministic replay cannot satisfy this gate. The incumbent's and the pilot's
figures are both reported before either track starts.

The numeric library (decided 2026-11-23). Neon attributed the earlier misses to the unoptimised
DLL and proposed compiling the hook-free numeric code as a separately optimised static library,
leaving hooks and bindings as they are. That touches the ground rule that optimisation stays off
for the DLL, so it was measured first: the eleven pure files (path finding, navigation fields, the
scorer, rollout, race, projection, the damage and melee models, bolt paths) built with per-file
optimisation ran 1.7 to 7.5 times faster on 28 workloads with bit-identical results in every one,
and the unoptimised figures matched the live DLL's recorded costs. The maintainer left the
decision to the orchestrating agent ("I'll leave those up to you"), who adopted it: a static
library of those eleven files, optimised for speed per file with frame pointers kept, the same
floating-point and runtime settings as the DLL, no whole-program optimisation, and no change to
hooks, bindings or link options; the Debug build stays unoptimised. It lands after M0's gate
closes and before either track is scored, so that both scripts race on one DLL, with the parity
set replayed and the timing measured again on the new build. It does not touch the binding glue,
Lua, capture, allocation or logging, which several of the worst recorded ticks were.

## 6. M0: skeleton, adapter parity, replay

Freeze the incumbent binary, scripts, variants, residuals, telemetry, seed stream and harness.
`lib/combat` and `lib/neural_combat` are used unchanged; the new driver (`game/pilot.lua`)
provides what `game/act1.lua` provides around them, for the Act 1 states exercised:

- construction and retained state: the exact class and build overlay, the frozen residuals and
  switches, one combat and neural instance across frames, durable allocation and supply records
  across reload;
- encounter inputs and callbacks: each state's radius, accept filter, focus and travel heading;
  the worth and travel filters composed with the opening's and the Den's restrictions;
  disengagement when a target becomes disallowed; the loot mover's guard while combat holds a leg;
- campaign flags in the incumbent's write order (`elite_reserve`, `hold_mana`, `spend_at`,
  `melee_ok`, `save_mana`), the live mover and explorer ownership, the stall and marker state;
- one dispatch owner with the incumbent's order for covered states: protected movement and
  transactions, upkeep, emergency and recovery (chicken, urgent portal, dry retreat, death to a
  new game), loot, dodge, buffs;
- deferred jobs on the same deadline basis, and teardown on area change, game end and reload.

Capture: explicit game, area, player and frame epochs, client inputs, typed command admission and
receipt and effect order, clock samples, and native job replies at their original publication
frames. Callbacks and handles are recreated, or the recorded replies are injected. Telemetry stays
bounded at normal pacing.

Gate: the ten fixtures of section 8 pass with positive, late, stale, refused and preempted cases
and each fails when a bug is planted; two short targeted traces of ten to thirty seconds (an
opening crossing and pack; a later recovery and reset) replay through the same dispatch entry points with the same command
kind, target, count, ownership and effect as the incumbent on the same replies (intentional
corrections documented); a live cloned segment meets a preregistered matched-output parity
tolerance as a secondary check; whole-tick timing at normal pacing is reported for both scripts.
The endpoint latch is the first client level of 12 or more with authoritative Den reward credit.

Amendments to this gate (2026-11-23, each needing both reviewers' agreement; the reviews are with
the harness notes):

- *Parity evidence.* Offline replay of recorded traces stops at native job handles. In its place
  the primary parity evidence is exact identity, on paired deterministic live runs of the whole
  run to level 12, of every recorded table (requests with their admissions, state and purpose,
  frames, items, vitals, ground items, removals), together with a frame-by-frame comparison in two
  registered windows (the opening crossing with its first pack; a recovery after the Den through
  a reset into the next game) of what the tables do not hold: owner handoffs, send and
  suppression, receipt attempt, proof and cancel, and the publication, consumption and stale
  rejection of native replies. The fixtures cover the replies the live runs never produced.
- *The belt slot.* Proving the exact slot of a belt transfer needs a change to `lib/supplies`,
  which the old script shares. It moves to track E, where stock gets one owner: the fixture for
  fact 8 states today's behaviour (the right item in the belt) and is tightened to item and slot
  in track E's first slice, with a refreshed baseline.
- *The hire and the tome of identify.* The old script hires a Rogue at level 8 and keeps a tome,
  so the pilot at parity does both; section 1's scope lock is read as forbidding new work on
  them, not their presence at parity. The maintainer left the decision to the orchestrating agent (2026-11-23), who keeps both as
  inherited behaviour with no new work on them; track
  E's trial of deferring optional spending measures what they cost.

## 7. After M0

**Superseded in part, 2026-11-24 (plan 4; `work/yarb/council/plan4-final.md`).** The opening arms
were screened and parked, and offline sizing put the rest of the order below under 100 s a run.
What is executed now is plan 4: campaign arms raced from the Den's exit (a funded healing top-up,
the Tower at levels 10 and 11), with the purse and the forced exit as the states to change. By the
same ruling the macro and micro networks, the dynamic-programming solve, the certificates and track
C are set aside until plain rules beat the incumbent by 150 s or more; the method below and
section 10 still bind. This section is not amended further until then.

**Amended 2026-11-23 (plan 3).** Ruled on by Sol and Neon once M0 was met
(`work/yarb/council/plan3.md`, `plan3-sol.md`, `plan3-neon.md`; the text executed is
`plan3-final.md`, summarised here). The order and method of this amendment replace the sequencing
of the paragraphs that follow it. Their gates stand: the promotion requirements, the composition
check, the stop rules and the 48 reserved pairs. Track E's certificates are deferred to the first
decision that needs one (a funded departure, or a basket bought by finite difference).

Why the order changed. The full wiring of track E (provable cash behind a validity gate) was
stopped at its sixth review, because a gate written in Lua cannot enumerate the inputs of native
quotes and gear predicates (`e2-sol-6.md`). Track C's inventory found that nothing native produces
the distribution of cumulative damage X that section 3.4 dispatches on (`c0-inventory.md`). And a
measured account of the pilot's baseline (twelve seeds, 2,133 s to level 12) put a run's time in
cast cycles (about 560 s), travel between places (about 560 s), town (235 s), tactical movement
(240 s), coverage (176 s), staff blows (165 s) and standing (164 s). The two largest fall with
damage per cast, the circuit and the number of games, and none of those is the controller's.

Method, binding:

1. Stage 0 before code: one offline pass over archived logs and tables gives each idea a ceiling
   and a mechanism. An idea under about 50 s a run is dropped there.
2. A half-page contract (inputs, invariants, first failure mode) before coding anything that
   touches solvency, the shop's order, pack geometry or who commands in a fight; one check of it.
3. Screening: a change is a minimal arm, one decision changed on the incumbent's own figures,
   swapped in by reference and off by default (`pilot/arms.lua` names the switches, which are the
   pilot's own and never enter `lib/builds.lua`; `pilot/p8floor.lua` is the pattern; the first arm to win, `tower1011`, has since been rewritten as the plain module `pilot/circuit.lua` under section 10), with unit,
   parity and planted-fault tests, one reviewer on the treatment definition, the mechanism check
   and the endpoint, then a registered discovery screen. One mechanism check and one screen an
   arm; a failed arm is parked, not tuned.
4. Adoption, unchanged: only an arm that wins discovery is rewritten as a plain module under
   section 10 (snapshot in, typed decision out, the replaced branch deleted), reviewed by both
   reviewers, and passed through the normal-pacing timing gate and the one locked confirmation of
   one frozen composition.
5. Two review rounds at most on one design: a structural flaw found in the first stops it
   (redesign or park); local defects get one fix and one check.
6. The seeds used for sizing and every inspected archive stay out of discovery and confirmation;
   checkpoints are not reused across repeated tuning.
7. An arm that cuts a safety or return reserve reads settled funds, carried stock, free pack
   geometry and live shelf prices at the shop boundary itself. No arm leaves her without a way
   home except as a labelled probe, and adopting one needs the maintainer's word.

Order:

1. The opening economy: honest valuation, loot memory, the opening's players count; then one of
   ground potion caps or cheap saleable loot, whichever Stage 0 shows more exposure for.
2. The staff with levels to Charged Bolt. First a ledger of offers, prices, settled funds,
   optional spending and pack room by visit. Then a purchase-only arm: one early +1 under a frozen
   price cap and a last eligible level, with a floor after the purchase that still covers a basic
   restock and the return. The upgrade looked at before the optional extra potions comes only if
   the ledger shows spending that can be suppressed. Later, in the macro network, the staff is a
   discrete power state beside the liquidity spline.
3. Games a run. The low-life, no-potion restarts are diagnosed first (settled funds, active and
   queued healing, usable stock, portal access); then the best supported single change is raced
   against the unchanged parent, with both crossings and the service charged.
4. Campaign circuits, as assigned whole policies (entry, when to move on, blocked legs, renewal),
   from the credited-Den anchor as well as level 8, on checkpoints harvested again after 1 to 3
   are composed. Results feed macro network v1 as option transitions.
5. The mover's stop-and-go, only if Stage 0 finds more than about 35 to 40 s a run of same-leg
   stops with a legal earlier send.
6. Track C: data only while 1 to 4 run, then the slice C1.

**C1, the controller's first slice**, in place of the first controller of "Track C" below, whose
checkpoint families, parity bar and stop rules apply to it. Scope: the aim point of Charged Bolt
casts the incumbent has already admitted, from where she stands, with skill, target, origin,
commitment and the incumbent's gates fixed. One currency: expected seconds to the kill plus a
declared price of mana times expected mana, logged beside chosen and rejected candidates. Before
it steers: the bolt-contact constants calibrated against live shots; a typed decision from a
read-only snapshot placed before the single executor; the incumbent's state producer kept at its
real cadence, and its sender never run to obtain a gate; parity with the switch off; a set number
of actually changed dispatches on several seeds; the normal-pacing gate with the retained scorer
running. Its claim about risk is only that the same shield v0 logic applies to the same immediate
commitment, with recovery outcomes measured in the tested scope. Anything that raises exposure
(where she casts from, the choice of target or spell) is a separately defined step that waits for
the damage distribution and the two-sided bound of section 3.4. C1 grows toward the full
controller only if, after items 1 to 4 are frozen and measured again, the prize left in tactical
movement, chickens and positioning is over about 120 s a run and lies in trade-offs C1 may not
touch. The track stops if that prize is under about 100 s, if the full-table batch and the live
reads cannot reconcile two-to-three-second exposure windows, or if C1 fails on matched checkpoints
or the timing gate after one cycle.

*As first signed* (the gates stand; the sequencing above governs):

**Track E, the funded opening.** Changes the funded opening only: the economy module, the
opening's service, loot and earning choices, funded baskets, macro network v0. Combat, build, gear
policy, players count and quest and route behaviour stay the incumbent's, with the combat
modules' stock flags (`hold_mana`, `elite_reserve`) wired through the adapter so one stock owner
governs. Run under the Phase 1 preregistered bank, paired discovery looks in blocks of 8, 16 and
24 seeds, and its futility protocol, including all allocated starts. The Den's credit and the
first guarded departure are reported separately as the mechanism check; the judgement is elapsed
time through a common continuation to level 8 with confirmed Den credit, so that a cheaper Den
cannot win by leaving experience unearned. Registered: worthwhile gain 60 s on that measure;
reconciled receipts and funds; no payable mana stall or supply-forced reset; the funded
certificate after the bootstrap. If the historical incumbent breaks that certificate, the result
is also reported against a feasible guarded parent.

**Track C, control.** First the candidate controller with shield v0 against the M0 adapter with
shield v0. Then v1 as a separate assigned arm on the same controller, after it passes the checks
of sections 3.6 and 4. Eligibility, matched output, budget, parity margin, paired looks and stop
rules are frozen before outcomes are seen. Two checkpoint families, the Den's entrance at level 2
and the Barracks and Jail at level 8, each with poor and stocked starts where the manifest allows,
matched on entry, stock, gear, progression, current cohort and seed stream. Time, experience,
stock, recovery and failure are carried through a common completion boundary or a fixed
game-time exposure; experience per minute is secondary. Failures, resets, censoring and fallback
frames are in the allocated comparison. Required: matched progress and time at least at the
registered parity bar, no more chickens, no deaths, intact ownership, the timing gate; and for v1,
actual supported interventions and evidence of their benefit before it has authority. A segment
result authorises provisional use in the tested scope.

If the one-iteration logging gate of section 4 shows that v1 with full provenance cannot clear its
intervention floor in this scope, v1 is retired from the runtime path and track C promotes the
winning controller with shield v0, without delaying composition or M2.

**Composition check.** The controller changes the opening's mana demand, so before M2 uses a
composed policy the combined E and C branches are rerun through confirmed Den credit and the
matched level 8, and on the cloned level-8 control checkpoint. The comparators and the applicable
opening and checkpoint pass criteria are frozen before the reruns. Required: the opening's
matched-time and funding checks and the checkpoint's progress and time parity, recovery,
ownership and timing checks, with all allocated starts retained. An inconclusive or failed
composition stays provisional: a qualifying single branch or the incumbent is carried into M2, or
a revised composition is rerun before it is used.

**M2, the campaign.** A small registered menu of assigned checkpoint trials (two or three
circuits, such as the incumbent against Outer Cloister to Barracks to Jail and the Stony Field and
Rakanishu probe; two anchors, the credited Den and level 8; one or two players counts set before
activation; eight to twelve paired seeds each), with adjacent levels inside a measured circuit
bridged by the game's own tables. Then the solve and macro network v1. One composition is frozen
before the 48 reserved paired seeds against the frozen old script. Endpoint: first client level of
12 or more with authoritative Den reward credit, 90,180 experience as a cross-check, the existing
game-time and menu convention, a 6,000-second cap with capped and unfinished starts kept in the
analysis. Required: a positive one-sided paired lower bound, all runs finished, no deaths or
script errors, no certificate failures after the bootstrap, and the separate normal-pacing gate.

**M3, post-training** as in section 3.4. **M4, past level 12:** separate scope and review.

Stop rules: a reproducible invariant breach stops an arm. If after two engineering cycles track C
is under the registered parity bar or misses the timing gate, it pauses for diagnosis and the
incumbent combat stays. If after two cycles track E has not gained 40 s on the matched
continuation to level 8 with no payable mana stall, the rewrite pauses and the economy module is
fitted to the old script instead. Inconclusive discovery keeps the incumbent.

## 8. The first ten facts ported as fixtures

1. An own portal must materialise from the scroll, and a crossing must prove the intended
   destination. While a return is pending, competing moves and casts wait. An emergency
   preemption cannot later credit a stale crossing.
2. Quest refresh uses a fresh full-record revision without opening the panel. A stale
   reward-pending state at Akara triggers a refresh. A banked point or an unrelated allocation
   does not prove credit.
3. A waypoint the map lists in a room that is shown but not filled differs from a filled room
   without the object: a bounded step away and back, and proof that the room was filled, before
   retrying.
4. A waypoint ride must prove the destination. A refusal excludes that destination for the
   current game. A delayed panel close retains ownership. A fresh game may check access again.
5. Admission proves neither displacement nor the exact goal. The stall clock starts on the first
   admitted movement after combat releases ownership, and an unchanged resend cannot reset it. A
   fresh exact arrival retires the request.
6. Doors and breakables block otherwise valid routes: a single object request, proved by its
   observed mode or by clearance in a loaded room. The object unloading is not proof.
7. Identical sends are suppressed on the game-paced clock (200 ms in general, 50 ms for skills
   and attacks). A late effect prevents a resend. Distinct trades need no such delay.
8. A drink can leave belt slots unsettled. A refill waits for its own eligibility and proves the
   exact item and slot. A native refusal sends nothing.
9. A trade is proved by the vendor's answer and the item's effect, with gold reconciled while the
   stat lags. A refusal or an unrelated arrival in the inventory grants no spendable money.
10. A players count affects eligible future spawns. The assignment is proved before the first
    possible activation, an early marker entry included. Resident or unknown cohorts are
    preserved, and unsupported remote changes are rejected.

Each fixture feeds the host deterministic client replies, asserts request count, order,
ownership and effect, and must fail when a small bug is planted. Known policy mistakes of the old
script are not part of any oracle.

## 9. Code shape

    scripts/game/pilot.lua                 the pipeline only
    scripts/pilot/adapter.lua              the incumbent combat's surroundings (M0)
    scripts/pilot/state.lua  capture.lua   decision state; typed capture and replay
    scripts/pilot/economy.lua  campaign.lua  macro_weights.lua (generated)
    scripts/pilot/encounter.lua  options/*.lua
    scripts/pilot/control.lua  plans.lua  rollout.lua  micro_weights.lua (generated)
    scripts/pilot/upkeep.lua  shield.lua  supervisor.lua
    tools/author_macro_weights.py  author_micro_weights.py  campaign_dp.py  calibrate_models.py

Modules are divided by responsibility. Every number is a game-table value, a measured calibration
in a generated file, or a network weight with a named unit. Teardown on area change, game change
and hot reload is specified per module.

## 10. Notes for implementers, from the reviews

For M0 (both reviewers):
- Reproduce `game/act1.lua`'s per-frame write order, single-owner dispatch and reload and teardown
  lifecycle exactly; do not tidy the order inside M0. Upkeep reads the campaign flags before the
  per-tick updates, and reordering spends a reserved dose on a transition frame. `combat:fight` and
  `neural:execute` can send without returning a receipt for the start of an animation: ownership
  is consumed on the admitted send, and no second tactical sender runs that tick.
- A fixture that passes only the happy path hides adapter drift: each of the ten covers positive,
  late, stale, refused and preempted cases and fails under a planted fault.
- Normal-pacing whole-tick timing is measured apart from deterministic replay, for the frozen old
  script and for the pilot, before either track starts.
- The old script, the two combat modules, weights, residuals and the DLL's build settings stay
  frozen through M0. No economy fix, rollout, density fit or "obvious" correction of a known
  policy mistake enters the adapter; an intentional accounting or scope correction is documented,
  so that a parity difference is an adapter fault and nothing else.

For both tracks (binding; Neon's rule from the M0 ruling). The pilot at M0 is the old script's
logic in modules that all run against one shared environment table, so there are no real
boundaries between layers yet. They arrive with the tracks:
- No new module runs under the shared environment (`setfenv(1, P)`). A new module is plain Lua
  that takes an explicit read-only snapshot and returns typed decisions or quotes with the
  alternatives it weighed. Only the shrinking ported code may touch the shared table.
- The decision contract of section 2 applies from each track's first slice: feasibility and
  solvency are certificates apart from the score; discrete changes are finite differences of
  continuations; outcomes are weighted joint branches; chosen and rejected alternatives are
  logged with their predictions.
- Replace, do not layer: a slice removes the named ported functions in its scope and calls the
  new module in their place. It does not add another branch beside them.

For track C (non-blocking):
- The first three plan families stay within one 64-row batch per block; rows that depend on an
  earlier event's outcome are logged and tested against the ordered reference.
- Fixtures pair exposures of identical mean and different dependence between arrivals, and
  identical reported life with delayed losses and gains, to exercise both sides of the bound
  before any checkpoint trial.
- Until server cast-release frames and the reaction model at 0x57CB00 are verified and wired,
  one-cast finishes whose outcome turns on an interruption fall into unresolved; their share is
  watched in the deferral counts.
- The level gain in the bound on life gained is zero whenever the plan's greatest possible
  experience cannot reach the next level.
- The transition frame and a reserved last dose are exercised to prove that the adapter and the
  economy module allocate `elite_reserve` once.
