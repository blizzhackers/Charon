# Working on Charon

This file is for AI coding agents (Claude, GPT, and others) and for the humans who
drive them. It covers how Charon is put together, the rules that keep it stable,
and how we develop YARB, the Lua scripting framework, and the bots written with it.
Read it before you change anything.

## What Charon is

Charon is a DLL for Diablo II 1.14d (Windows, 32-bit x86). Game.exe loads it at
startup, and it patches the game in memory: quality-of-life features, a native
OpenGL renderer, and YARB. It targets single player and TCP/IP games only;
Battle.net is disabled.

Only 1.14d is supported. Every address, structure offset and calling convention
in the code is specific to that exact Game.exe. Nothing here carries over to
other patches.

### Repository map

| path | contents |
|---|---|
| `dllmain.cpp` | entry point |
| `features/` | one file per feature. Each defines a `Feature` subclass (`headers/feature.h`) and overrides the hooks it needs: `gameLoop`, `oogLoop`, `chatInput`, `keyEvent`, the draw callbacks and so on |
| `framework/` | shared machinery: hooking (`hook.cpp`), the OpenGL backend (`opengl_*.cpp`), YARB's host and bindings (`script_*.cpp`), path finding (`pathfinding.cpp`) |
| `headers/` | declarations. `remote.h` holds the game's functions and globals by address; `D2Structs.h` and `headers/ghidra/` hold game structures; `script_game.h` holds the client layouts YARB uses |
| `scripts/` | YARB's Lua side: `oog/` menu scripts, `game/` in-game scripts, `lib/` shared modules. `scripts/README.md` is the API reference |
| `tests/` | standalone tests run by CTest (renderer decoders, script host, path finding, ABI checks) |
| `third_party/luajit/` | vendored LuaJIT 2.1 plus a CMake build for it |
| `PORTING.md` | design notes and evidence for the OpenGL renderer |
| `work/` | ignored local scratch: build trees, logs, test harnesses. Never commit from here |

## Ground rules

- **Main thread only.** Charon does its work on the game's main thread. Do not
  start threads that touch game state.
- **Optimization stays off for the DLL.** The assembly hooks and indirect game
  callbacks depend on code paths that the optimizer or linker can remove. Keep
  compiler optimization, whole-program optimization, reference elimination and
  identical-code folding disabled. LuaJIT and the standalone tests may be
  optimized. One exception, decided on 2026-11-23 (the maintainer left the
  decision to the agent running the rewrite, after it was measured): the eleven
  numeric files that contain no hooks, game pointers, assembly or Lua glue
  (path finding, navigation fields, the policy scorer, the combat rollout,
  race and projection, the damage and melee models, Charged Bolt's paths) are
  built as the static library `charon_numeric`, optimised for speed per file
  with frame pointers kept and no whole-program optimisation, and linked into
  the DLL. Its floating-point model, runtime and defines are the DLL's, and
  Debug stays unoptimised. On 28 workloads and on twelve whole deterministic
  runs its results are bit for bit those of the unoptimised build; script time
  on identical frames fell to 0.77 of what it was. Nothing else may join that
  library without the same proof, and no file with a hook or a game pointer
  ever. A crash address inside inlined code resolves in `Charon.map` to the
  enclosing function; the pdb gives the inline chain.
- **Addresses come from evidence.** Every function, global and structure offset
  must trace back to the game binary. Use the Redivivus Ghidra databases (see
  [Reverse engineering](#reverse-engineering)). Treat decompiled C as a
  hypothesis and check calling conventions against the disassembly: stack purge,
  which registers carry arguments, and what the function preserves.
- **Pin layouts.** When you add a structure, put the offset in a comment on each
  field and add a `static_assert` for the offsets you rely on (see
  `headers/script_game.h`).
- **Leave unrelated code alone.** Make the smallest change that solves the
  problem, and match the style of the file you are in.
- **Don't commit, push or publish unless the maintainer asks.** Do not overwrite
  their game install, saves or settings without keeping a backup.

## Building and testing

CMake is the development build. From a Visual Studio developer shell:

```powershell
cmake -S . -B work/local-build -A Win32 -DCHARON_BUILD_OPENGL_TESTS=ON -DCHARON_BUILD_LOCAL_TESTS=ON
cmake --build work/local-build --config Release --parallel
ctest --test-dir work/local-build -C Release --output-on-failure
```

The build writes `Charon.dll` and `Charon.map` to `Release/` (or `Debug/`) at
the repository root. Keep the map file: crash logs give Charon offsets, and the map
turns them into function names.

- The Visual Studio project (`Charon.vcxproj` / `.sln`) has not caught up with
  YARB: it lacks the `script_*`, `pathfinding` and `Scripting` sources and
  LuaJIT. Bring it in sync before a release; until then, build with CMake.
- CI (`.github/workflows/build.yml`) builds and packages the DLL, the `scripts/`
  folder and LuaJIT's license. Tests run locally, not in CI.
- Renderer tests need a working OpenGL 3.3 driver.

Release zips ship the DLLLoader as `dbghelp.dll`, which Game.exe side-loads. For
local testing, the maintainer installs the freshly built `Charon.dll` directly as
`dbghelp.dll` in the game folder. Back up whatever is there first.

## Reverse engineering

The Redivivus project keeps Ghidra databases of 1.14d Game.exe (and the Mac
build) with names, types and comments. Agents can read them through the
Redivivus MCP server: decompile, disassemble, list cross-references, read data,
and so on. Claude agents with the Redivivus plugin should load its skill before
the first call.

How we use them:

- Look a function up by address, read the decompiler output, then confirm the
  ABI in the disassembly before declaring it in C++.
- Functions with a custom register contract need an assembly adapter. See the
  adapters at the top of `framework/script_game.cpp`.
- Game data tables (Skills.txt, ItemTypes.txt, Objects.txt and so on) are read
  in memory at fixed record offsets. Record each offset in a comment where it is
  used, along with where it came from.
- A corrected name or type can be proposed back to Redivivus with the MCP
  `propose` tool. Proposals need evidence; follow the skill's rules.

**Crashes.** `features/Scripting.cpp` installs a crash tracer that writes to
`%APPDATA%\Charon\lua.log`. It logs the faulting address as module+offset, the
data address, the thread, the registers, the code addresses found on the stack,
and the last YARB binding entered. Resolve Charon offsets with `Charon.map` and
game offsets with Redivivus.

## YARB architecture

YARB is the scripting framework (Yet Another Reason Bot).

```
features/Scripting.cpp      command line, per-frame tick driver and game clock, /lua chat commands, log file, crash tracer
framework/script_host.cpp   one LuaJIT state per script, error isolation, hot reload, shared store
framework/script_game.cpp   `game` (reads client state) and `charon`
framework/script_actions.cpp `act` (moves, casts, interactions, item and gold handling)
framework/script_map.cpp    `map` (layout, path finding, exploration, line of sight, safe spots)
framework/script_town.cpp   `town` (vendors, hirelings, respec)
framework/script_oog.cpp    `oog` (menus and character select)
framework/script_policy.cpp `policy` (scores candidate rows with an authored network; neural_policy.cpp is the math)
framework/pathfinding.cpp   grid path finding, free of game dependencies and unit-tested
```

- `-oogscript` runs for the whole session. `-gamescript` loads when a game
  starts and unloads when it ends. Each script gets its own Lua state.
- In a game, `tick(frame, ms)` runs once per game frame: one step of the game's
  logic, 25 a second at the stock rate. Single player steps its server in
  lockstep with the frame rate, so a higher "Target Single Player FPS" plays
  the same game faster. That setting is the only limit: Charon paces the
  loop itself (`features/GameLoop.cpp`, `headers/frame_wait.h`) in place of
  the game's sleep after every pass, and vertical sync gives way when the
  target is above the display's refresh rate. A target of 175 plays about
  seven times real time. `charon.now()` is therefore game time (40 ms per
  frame; wall time only in menus): scripts time everything with it and never
  count ticks or assume a frame rate, and a run plays the same at any speed.
  The client's sender (0x478350) drops a request identical to the previous
  one within 200 ms, 50 ms for skill and attack requests, so identical
  repeats (two of the same purchase) are spaced by more. Charon runs that
  window on the game's pace as well (left on real time it was 1.4 seconds
  of game time at a target of 175, and a character whose step was
  interrupted stood still for it), so game time measures the gap too.
  `charon.wall()` is real time, for measuring a run. A tick over 8 ms logs
  a warning.
- An error in a script is logged with a stack trace, and that script stops; the
  game keeps running. In game, `/lua reload` and `/lua stop` control the game
  script.
- A script reloads when its file, or any module it loaded with `require`,
  changes on disk. Files loaded with `dofile` are not tracked: touch the
  top-level script to reload them.
- `print` and other script diagnostics go only to `%APPDATA%\Charon\lua.log`.
- `store` is process-wide (it survives game changes and is shared by both
  scripts). Plain Lua tables die with the game script.

### YARB's rules

These are the project's design decisions. Do not work around them.

1. **Client-side data only.** Bindings read what the game client holds and send
   only the requests the client itself sends. Never read server-side structures
   (`pGame`, D2Game units). Other Charon features do, but YARB must work in a
   TCP/IP game hosted elsewhere. Check every new binding against this rule.
2. **Clean room.** Do not read, copy or port code from other Diablo II bot or
   scripting projects. Sources allowed: Charon itself, Redivivus, and your own
   reasoning and testing.
3. **Nothing blocks.** No sleeping or waiting, in Lua or in bindings. A call
   starts something and returns; the script watches `game` on later ticks to see
   the result. Long behaviour is a state machine (`lib/fsm.lua`).
4. **Heavy work in C++.** Path finding, flood fills, exploration plans and threat
   maps belong in C++. Lua decides; C++ computes.
5. **FFI stays opt-in** (`-luaffi`): it gives scripts unchecked memory access.

### Adding a binding

1. Find the game state or function in Redivivus and confirm its ABI.
2. Add the layout or function pointer to `headers/script_game.h`, with offset
   comments and a `static_assert`.
3. Write the binding in the matching `framework/script_*.cpp`. Read arguments
   with `Script::ArgInt`, `ArgString` and the other readers, and report failures
   by throwing `Script::Error`. **Never raise a Lua error directly while C++
   objects are alive:** LuaJIT on x86 Windows unwinds with `longjmp` and skips
   destructors. `Script::Bind<F>` converts the exception for you once the stack
   is clean.
4. Validate before acting. Check that the player exists, that the game isn't
   being left (`RequirePlayer`), that the panel the request needs is open, and
   that ids and amounts are in range. A bad packet can desync or crash the client.
5. Register the function in the file's `luaL_Reg` table.
6. Document it in `scripts/README.md`, in the matching module's table.
7. Test it live (see [Live testing](#live-testing)) and read `lua.log`.

Request packets should copy what the UI sends, byte for byte. Do not call a UI
teardown function without checking what it frees. Calling the hire list's cancel
routine while the list was open corrupted memory and crashed the sound thread
several frames later. The bot now saves and exits after hiring, which resets the
UI cleanly.

## Writing Lua

- **LuaJIT 2.1 is Lua 5.1.** There is no `//` operator and no integer division
  (use `math.floor(a / b)`), and no 5.3 bit operators (use `bit.band` and the
  rest of the `bit` library).
- Modules in `lib/` return a table, usually with a `new` constructor, and keep
  their per-instance state in the object. Put a usage example in the header
  comment, like the existing modules.
- Constants are upper case at the top of the file, each with a comment saying
  why it has that value. Behaviour is mostly tuned by changing these.
- Units from `game` are snapshots. Keep the `id` (and type), not the table, and
  look the unit up again on later ticks.
- Positions are world subtiles; a tile is 5 subtiles.
- The policy networks are written by hand in `tools/author_policy_weights.py`.
  Change a named coefficient there, regenerate, and run the tests; never edit
  the generated `*_weights.lua`. Features are addressed by name through
  `lib/scorer.lua`, never by position.
- Prefix log lines with the module or state (`stash: deposit 1200 gold`). The
  log is the main debugging tool, and every decision a bot makes should be
  traceable in it.
- Act once per tick in menus, then read the screen again: menus change after
  every action.

## The Act 1 bot

`oog/campaign.lua` creates or reuses a character and enters games.
`game/act1.lua` plays Act 1 toward Andariel. It is an `fsm` whose `decide`
state picks the next job in priority order:

1. sync quest state
2. respec (only when the skill points have drifted from the build)
3. hire a mercenary
4. sync waypoints
5. town services
6. corpse recovery
7. Andariel or the Den of Evil
8. gold farming
9. the Countess
10. the next level toward the goal

The other states carry out those jobs. Progress survives across games in
`store` keys named `act1.<character>.<flag>` and in the game's own quest and
waypoint records, so a fresh game picks up where the last one stopped.

| module | role |
|---|---|
| `action.lua` | the form every request to the game takes: asked once, then proved from the client's state within frames, or failed with a cause; outcomes counted by kind |
| `residual.lua`, `stance.lua` | post-training: a correction added to a programmed network that is exactly nothing until trained; the rationing stance as a programmed network, audited against the rule it was written from |
| `netlog.lua`, `roomsetup.lua` | what the server sent about a spot, for when something the map lists is not among the client's units; and the one cause known, a room shown before it is filled, with what makes the server fill it |
| `builds.lua` | per-class skill and stat order, buffs, supply ordering and optional melee skill data |
| `combat.lua` | targets, line-of-sight filter, shared survival, tactical route execution, potions and point spending |
| `neural_combat.lua` | sole combat action policy: legal spell/melee candidates and native routes, described by expected damage rate and exposure, ranked by authored weights |
| `bolts.lua` | where each bolt of a Charged Bolt volley will go, by the game's own arithmetic |
| `strategy.lua` | Tower preparation versus the main route, ranked by its own authored weights |
| `scorer.lua`, `*_weights.lua` | named-feature front end for the native `policy` scorer; the generated weight artifacts (`tools/author_policy_weights.py`) |
| `supplies.lua` | counts of carried potions and scrolls, shared by every module that asks |
| `value.lua`, `leveling.lua` | what monsters and areas are worth to the build; which area to farm |
| `travel.lua`, `move.lua`, `explore.lua` | routes between levels, path following with door handling, level sweeps |
| `services.lua`, `stash.lua` | town visits: heal, sell, buy, belt, stash |
| `loot.lua`, `containers.lua` | what to pick up and sell; chests and other objects to open |
| `gear.lua` | which change of gear is the best on offer: the character as she is against the character with the item on |

### The redesign in progress

On 2026-11-15, after a day of one rule added at a time (several of which
then fought each other), the maintainer asked for the bot to be designed
from the top down as an engineering problem: "analyze this from the top
down, draw from knowledge of other industries like mapping, risk
assessment, physics, engineering... I don't want replicated bot code, I
want world class level engineering knowledge and analysis applied to this";
"No more laziness, no more workarounds, no more hacky solutions. If a
problem occurs give yourself enough visibility to analyze it and solve the
issue at its source"; "this game has RNG on limited scale, so it can
obviously be solved, at least moment to moment". This is that design, and
where it stands. Work on the bot follows it: a change that needs a new
threshold or a special case is a sign the model is wrong, and is taken to
the model.

What was wrong: danger was measured five different ways (the four-second
exposure, the pack rule, the chicken rules, the kite gates, the keep-off
zone), so they disagreed; the campaign and the fight both steered her;
requests were sent and taken to have worked, with clocks in place of
checks; and damage was reckoned as an average rate, when what kills her is
a burst.

The design:

- **One objective in one currency: expected seconds to the goal.** Life,
  mana, gold, a chicken, a death and a town trip each have a price in
  seconds, measured from the logs. Every decision compares expected
  seconds; nothing is decided by a threshold.
- **Four layers, authority in one direction.** Costs and goals go down;
  commands come from one place.
  - *Strategy* (which area, when to leave, when to restock): the marginal
    value rule of foraging theory, leave when the rate here falls below
    the best elsewhere with the way there counted.
  - *Engagement* (fight this pack, how, or go round): a race between two
    random processes, time to kill against time to die, as a ruin
    probability. Blows are events with a chance to land and a spread, so
    the answer is a chance of dying and an expected cost, not an average.
  - *Control* (what to do this tick): a short look ahead, two or three
    seconds, through a model of the motion (her cast frames, each
    monster's pace, reach, swing and the frame its blow falls on, missile
    speeds), scored in seconds; the first step is taken and the rest
    planned again next tick. In C++.
  - *Execution* (did it happen): every request is asked once and proved
    from the client's state within frames, or fails with a cause
    (`lib/action`).
- **One model of the world under all four.** Layers over the level's grid,
  as a robot's costmap has: collision; tracked monsters with where they
  will be; what she would lose on each subtile over time. And fields
  (floods from a point over walkable ground: a "flow field"), which answer
  for every cell at once what A* answers for one route:
  - her walking distance to every cell, and from all the monsters at once
    theirs, each by its pace. A cell she reaches before any of them is
    hers; the *slack* there is their arrival less hers.
  - **Never trapped, as a condition kept and not an event noticed** (the
    maintainer, 2026-11-15: "I like what you said about the flow field
    idea"; "let's do that, add it to the plan"). What robotics calls an
    inevitable collision state is one from which the crash is certain
    whatever is done next, and the rule is never to enter one. An action
    is allowed only if after it she still has a way out with time to
    spare. Three things make that true to this game: slack, not mere
    arrival (a cast roots her for its frames, so a cell is worth the casts
    its slack holds, and a retreat is worth the casts along it: kiting as
    a quantity worked out); bodies (a monster in a doorway closes it, so
    monsters are obstacles in her field, where they are and where they are
    going); and what she cannot see (ground she has cleared is empty,
    ground she has not searched carries what the level's density says, so
    the way she came is the way back). Not covered by it: what shoots (a
    matter of the damage layer), and being cornered already (leaving the
    game, and later Teleport).
  - once for each level, since a level does not change: which cells hang
    together (whether she can walk somewhere at all is then a lookup), and
    each cell's distance to the nearest wall, from which dead ends and
    narrow passages are marked before she fights in one.
  - A* stays for a route between two points. No navmesh: the game is a
    grid already.
- **Measured, not guessed.** Runs on fixed map seeds (the harness's
  `-Seed`: the same seed gives the same maps), one change to an
  experiment, enough runs to tell it from chance; every prediction logged
  against what happened (damage taken, time to kill, whether a request
  worked) and kept across runs; and a combat simulator built from the
  game's tables and checked against the logs, so that tactics are tried
  thousands of times a minute.

The maintainer's 16 ms frame ceiling governs immediate control. Each frame
observes receipts and hazards, checks emergency exits, and can dispatch a
legal first action without waiting for a plan. Give search a share of the
remaining time and cap the work between clock checks. Short-horizon control
starts with a currently executable action and improves it only while there
is budget. Recheck collision, hazards, action commitment and ownership at
dispatch. A retreat witness is conditional on its capture and assumptions;
its absence alone does not rule out a fight, and an old witness cannot
authorize a step.

Area search, long routes and progression decisions may resume on subsequent
frames from retained state. Build them from snapshots and keep the last
usable result while it applies. A map change, displaced start or changed
goal requires revalidation or a fresh search. Never wait for a job on the
immediate path. Judge changes by frame-time tails and deadline misses as
well as campaign time, resource depletion, chickens and deaths. Compare
fixed checkpoints on multiple seeds before promoting a change.

The order, each step with a measure it must pass before the next:

1. Execution: requests proved, in place of the forty clocks of
   `game/act1.lua`. *In hand:* `lib/action` is written and tested;
   waypoints (riding, activating, reading the town's) run on it, and so do
   the opening's portal (reading the scroll, stepping back through it).
   What the game was measured to take, 2026-11-15: a waypoint's panel is
   open, a ride has her in the other level and a town portal stands one
   frame after each is asked for; the waits they replaced were 1.5, 3 and
   4 seconds. As of 2026-11-16 the emergency portal's scroll and both
   crossings also use `action`, with the intended destination required.
   Quest synchronization now submits the stock client refresh request
   without opening the panel. On two checkpoint seeds the full-record
   revision advanced in one frame after one request. Each call took about
   0.03 ms. Opening the panel in the preceding probes took about 14 ms.
   On a fresh Den run, the town visit granted the Den skill point while
   the quest record still showed a pending reward. The second conversation
   went unanswered. The campaign now refreshes that pending record after
   services. The replay from the same Den exit save received the point,
   confirmed credit, and left town after one Akara conversation.
   Town purchases, sales, staff upgrades, repairs, belt transfers and shop
   opening/closure now require client evidence. Money transactions wait for
   both the item effect and the combined carried/stashed balance: vitals
   sync can delay gold by 20 frames (0x52D980, 0x548760). An observed item
   effect gets that cycle plus ten delivery frames, without resending.
   Supply counts and reserved-item receipts use a fresh compact inventory
   read. A Black Marsh checkpoint replay matched all 160 ordered reads
   against the full inventory, including equipped items, belt slots, and
   an occupied cursor. On inventories of 24–37 rows the median binding
   times were 0.028 ms for the compact read and 0.086 ms for the full read.
   The seed-4242 Den check `work/yarb/runs/1116-000951-exec-settled` observed
   sales and purchases completing in 18-20 frames, with no action failures.
   It does not establish a speed improvement or validate a full Act 1 run.
   NPC conversations now prove the intended speaker/menu (`town.dialog`),
   and dismiss speech through its native handler (`town.dismiss`), never a
   timed Escape key. The 2026-11-16 `npc-dialog` Den run acknowledged Akara
   and Charsi in one frame and completed selling, buying and repair without
   action failures. Native approach walking has a distance-based execution
   budget, as waypoint interactions do. Still on clocks: other town errands, hiring, the respec,
   the corpse, the walk home and leaving the game.
   And `game/act1.lua` itself is at Lua's limit of two hundred local
   names in one chunk: it is to be split into modules as the layers are
   drawn (step 4).
2. The seeded, paired harness and the calibration log. *In hand:* the seed
   option works (checked 2026-11-15: two games on one seed had the Den's
   portal on the same subtile, a third on another seed did not).
   The opt-in harness `-PipeLog` sends normal diagnostics to a local
   collector, with a single bounded non-wait write on the game thread.
   The collector reports sequence gaps and verifies the final watermark.
   Both live pipe replays to Tamoe (seeds 4243 and 5253) drained all 1,946
   records without drops or truncation. Neither logging mode reproduced
   the prior file-write stalls in those four checkpoint runs. All 23,136
   recorded harness ticks were under 16 ms. This covers those replay
   segments. The 16 ms ceiling still needs full-run validation.
3. The stochastic damage model, the race, and the fields; the five
   measures of danger go. Movement dispatch and escape-leg checks share
   one waypoint selector. The shadow forecast now compares the same
   checked leg immediately and after a prospective ordinary cast.
   A ten-minute seed-5253 replay logged two such comparisons. Both had
   the same modeled incoming contact on each trajectory. Unsupported
   attacks and delayed vital reports still limit live calibration. The
   current forecast computes conditional death and HP bounds from the
   captured client HP. In two seed-4243 replays, the latest retained
   receipt agreed with the target and mode of all 17 modeled markers.
   One source then received a neutral command inside the predicted
   window. Receipt order alone cannot establish application or hit time.
   The strict contact field currently admits ordinary walk/run sources.
   In the paired six-minute checkpoint traces, every loaded hostile in
   the 40-subtile capture window was walking or running on 1,370 of
   12,181 occupied field frames. This is a mode-admission upper bound.
   Geometry, capture availability and future motion impose further limits.
   Only 58 of those frames had the same in-window actor identities and
   locomotion modes throughout the preceding 56 frames. For comparison,
   the native 81×81 retreat fixture needs 55 calls at 256 work units to
   complete, after its arrival field has been built. Frame age therefore
   matters separately from CPU time.
   `field:begin_retreat` now advances a frozen witness across frames and
   samples individual successors. Two Black Marsh probes and a Blood Moor
   probe with one moving melee source matched the synchronous solver after
   closing the source snapshot. The live probes also checked frame gating
   and collision invalidation. A query-limited Blood Moor replay checked
   the same thirteen-cell contact witness, including its successor at
   every cell. With demand-initialized labels it took one retreat step
   and 302 work units. In the paired archived checkpoint traces, some
   same-class walk displacements on the second seed exceeded the first
   seed's maxima, even with mode and chill state matched. Observed maxima
   can parameterize scenarios but do not bound future pursuit.
   The campaign shadow queried the checked leg on two seeds.
   It had an answer for the sorceress's cell at publication in 11 of 12
   completed jobs. Every job omitted at least one loaded hostile because
   of mode or window limits. These witnesses remain advisory.
   A contact source can now supply a hypothetical pursuit pace while using
   the loaded monster's position and ordinary melee geometry. A live
   neutral-source probe checked that increasing this pace advances contact
   deadlines and that the query job preserves the hypothetical scope. In
   the 6 and 12 subtile-per-second campaign scenarios, 14 of 25 paired
   scenes had a changed retreat deadline. At the sorceress's publication
   cell, three of the nine evaluable pairs crossed zero slack. None of
   these scenario results controlled play.
   The live class-195 Lightning Enchanted missile probe confirmed 56
   consecutive waypoint suffixes and ten turns on captured cell centers.
   The held movement registers reproduced all 43 checked straight steps
   exactly. A second probe archived 350 path snapshots across 24 missiles
   for timed replay. The Win32 fixed-point solver matched position,
   direction and waypoint index at all 2,926 comparable forecast steps
   through 15 frames. Comparison required a consecutive surviving track
   with an unchanged motion scenario. A seed-4242 Jail replay captured
   no class-195 missiles. Disappearance and future collision remain
   separate from path prediction. The opt-in Lua prefix also matched all
   866 comparable live steps in the seed-4243 Tower replay, including
   21 comparisons at 15 frames. The peak observed 15-frame binding call
   took 0.027 ms in that probe.
   Twelve of the 24 archived missiles disappeared before the probe ended,
   each with substantial countdown and waypoints remaining. The subsequent
   seed-4243 Tower collision probe used four targeted Charged Bolt casts
   to elicit retaliation and collected 179 snapshots across 16 missiles.
   Every captured missile used width 1. All 163 comparable clear steps
   matched the exact next position. Each of the three observed `0x0004`
   terrain stops was followed by disappearance on the next client frame,
   with 57 to 73 countdown frames remaining. Peak probe time was 0.081 ms
   per captured missile. The diagnostic changed no production decisions.
   A later seed-4243 replay matched 10,519 comparable terrain-limited
   forecasts across 16 missiles, including 532 poses 16 frames ahead.
   All three confirmed wall stops were forecast one frame ahead. Room
   transitions truncated 486 prefixes. Sixteen clear-pose forecasts
   met an absent missile on the evaluated frame. The peak observed
   16-frame binding call took 0.167 ms. A repeat on that seed matched
   another 1,059 poses and forecast three wall stops at offsets 3, 9,
   and 3. All three bolts disappeared on the predicted client frame.
   The shadow forecast now compares each supplied bolt prefix against
   holding, moving immediately, and holding for a cast before following
   the same checked leg. The seed-4243 probe compared 2,844 pose pairs
   across six client frames. Immediate movement shared a floor cell with
   a bolt in three comparisons where holding and casting first did not.
   Peak prefix capture and forecast times were 0.392 and 1.234 ms. These
   comparisons did not select actions. Actor contacts and damage remain
   uncalibrated. The audited width-1 client actor scan tests the newly
   crossed cells in order, with the player's center and orthogonal neighbors
   eligible under native filters. It can skip the entire scan or return a
   different actor first. The pure check therefore requires stable player
   registration and an explicit assumption about earlier scanner returns
   before predicting that the local player reaches the client resolver.
   The opt-in native scan trace recorded two player returns and ten null
   returns in a phase-aligned seed-4243 replay. All twelve matched the
   modeled next pose, crossed cell, and aggregate flags. Both player
   returns were one orthogonal cell from her center. The scan uses the
   counter before `0x44C806` advances it, so its stored frame matches the
   preceding Lua snapshot. Reopening after close verified stock-byte
   restoration. This records scanner returns and the resolver gate.
   The forecast now carries admitted crossed cells through `field:project`
   and compares the player's positions before and after each update. In
   the follow-up Tower replay, update order changed the first projected
   overlap in three cases, and cast commitment changed it in six. One
   stationary overlap was outside the center-cell comparison. The probe
   performed 516 crossed-cell tests. Peak capture and forecast times were
   0.578 and 1.941 ms. This remained a shadow comparison.
   `game.player_path` now freezes the native route and projects up to 16
   client updates of ordinary active Walk or Run. The campaign replay
   matched 1,094 comparisons on unchanged active routes. Ten terminal
   comparisons ended at different poses during ordinary play. With later
   commands held, two Black Marsh seeds replayed eight accepted coordinate
   legs. All 3,200 comparable poses matched, including 140 comparisons at
   offset 16 and another 128 at terminal reset. The town Walk mode (6) was
   observed and remains outside the model. The projection holds the captured
   route and pace, and it requires fresh checks after any interruption.
   The combat forecast can now compare supplied player poses against the
   nominal interpolation of the same accepted route. In a controlled field
   replay, two supplied crossings overlapped the accepted Walk forecast at
   frame 16 and missed the nominal 14.1-subtile-per-second forecast. All
   1,600 comparable player poses still matched. The natural campaign probe
   did not encounter an eligible active route together with a captured
   retaliation bolt. Both comparisons remained outside the selector.
   Active-route comparisons can share a wall-time allowance across path
   capture, arrival-field capture, projection and cleanup. The native
   projection discards the full result on expiry. A Black Marsh replay
   verified refusal with zero and tiny allowances, live start validation
   under an expired allowance, and completed projections at 16 ms. The
   allowance does not bound indivisible capture, allocation or Lua work.
   The pending-melee forecast now passes a single allowance through source
   reads, geometry, bank compilation and all distinct risk schedules. Any
   expired stage discards the comparison. Two live Tower frames matched
   the untimed bounds with the allowance enabled. Act I passes the unused
   portion of its existing 8 ms planning window to the shadow forecast.
   In a separate campaign replay, eight of 27 calls expired cleanly and
   none completed a nonzero risk solve. Act I now freezes the shadow inputs
   before dispatch and runs map capture and risk solving after dispatch
   and route work. Changed frame, player, area or position rejects the
   prepared input. Emergency recovery drops it. A live Tower probe used a
   hypothetical attack schedule and observed capture, compile and solve
   after an accepted movement request. The comparison took 2.967 ms of
   its 5.028 ms allowance, including the dispatch gap. The standard replay
   produced no eligible melee ticket. The shadow result remains advisory.
4. One arbiter of her movement; the campaign stops steering. Outbound
   portal receipts own movement until observed completion, refusal or
   emergency preemption. The live checkpoint saw both one-frame crossings
   and a chicken retiring a pending crossing after 21 frames. Return portal
   receipts retain dispatch ownership through the first field frame. In
   controlled Black Marsh visits on seeds 4243 and 5253, one return request
   completed in 28 and 25 frames respectively, with one poll per frame and
   no competing motion or combat dispatch. Waypoint click and ride receipts
   use the same dispatch boundary. Both checkpoints confirmed the town
   click and the ride on the first Black Marsh frame without competing
   requests. The Den opening uses it too. On a fresh seed-4243 replay, the
   scroll opened its portal in one frame and the return took 28 frames,
   both from a single request. Corpse pickup shares the boundary and has
   send-sensitive host coverage. Reactive
   dodge headings read a matching active client waypoint from the current
   trip or exploration leg without running a route search. The ordinary
   mover keeps that matching live path instead of sending its timed
   waypoint retry. Position observations still govern the stall deadline.
   A coordinate receipt also distinguishes exact intent from an admitted
   move with another saved goal. Checked tactical legs retain a progressing
   exact path across the retry point. In controlled Black Marsh probes on
   seeds 4243 and 5253, each walk reached its endpoint with one request and
   held for six frames after the retry became due. Loot approaches and
   routine buffs yield while that intent still matches fresh motion and
   shows progress. In-range pickup remains available. The watchdog now
   keeps the receipt until a fresh exact arrival even if the selector
   drops the plan. A controlled Black Marsh walk on each seed retired the
   receipt in the arrival frame. The six-minute seed-4243 replay with the
   old watchdog reported six stalls after exact arrivals. Neither of the
   two replays with arrival reconciliation reported a stall. The shared
   travel trip advances immutable route jobs for open borders and warp
   approaches. Combat detours around walls use that same native planner
   after immediate control, while the fight owns the tick. Pending or stale
   work cannot issue movement or count as a route failure.
   The seed-4243 checkpoint reached Catacombs Level 2 with this enabled
   and no resets. A separate Cloister probe saw the client accept a movement
   request from a deferred detour. Cold collision unions for point and level
   route jobs now merge and pad in slices. A stationary seed-4243 probe
   matched the old border and point routes, including waypoint metadata.
   The cold border route needed 20 merge frames at the default budget,
   with a 0.53 ms peak merge slice. Cold native level loading remains
   synchronous (11.26 ms in that probe), along with route patches and
   publication costs. Default point movers still have synchronous searches.
   Route jobs also accept a cooperative wall-time allowance. Stationary
   Black Marsh border probes on seeds 4243 and 5253 returned the same
   routes and metadata with either scheduler. At up to 1,024 work units
   per frame, the two jobs took 22 and 16 frames, down from 87 and 62 at
   256 units. The opt-in shared trip uses the time left in Act I's 8 ms
   planning window and revalidates a deferred result before following it.
   The first comparable seed-5253 campaign search again took 16 frames
   for 15,494 work units. Both timed checkpoint replays reached Tamoe
   Highland. Capture and publication still have synchronous costs.
   One unfinished collision union can now outlive its route anchor. A
   replacement resumes the union only at the same level set, collision
   revision, and representation. Route results still validate their own
   start and context. The host fixture retained 5,120 otherwise discarded
   work units and matched cold grid and route results. A warm padded
   lookup preserves compatible exact work while the new anchor is routed.
   In stationary live probes on seeds 4243 and 5253, three discarded
   route anchors consumed one merge unit each. The replacement consumed
   the remaining 1,310 units and returned the same eight waypoints as a
   warm route.
   Native exploration choices now run across frames in the opt-in
   `bench.async_explore` trial. A result validates the player cell and
   the collision and coverage revisions before use. Two fresh Den trials
   on the same seeds received credit in 390.5 and 264.1 game seconds.
   The largest exploration step took 6.123 ms. Movement or other capture
   changes invalidated 527 of 645 started jobs. Across the two runs the
   five harness ticks over 16 ms were dominated by synchronous point
   routes to the Den portal or a waypoint being activated.
   Both point-route callers now use the existing timed native planner
   under `bench.budgeted_travel`. The next fresh opening on each seed
   activated the Cold Plains waypoint and cleared the Den. All 19,253
   measured ticks were below 16 ms, with a 10.187 ms peak. Den credit
   took 463.9 and 306.2 game seconds. The two observations show a
   frame-time improvement and do not establish a faster opening.
   The frame-attribution replay found two recurring costs. A broad
   60-subtile tactical search can take a full frame on its own. A collision
   cache reset also makes the next inter-area route recopy many levels.
   Collision-only invalidation now retires existing routes and retains
   complete level exits for the current game and act. In a stationary
   paired probe the same 17-hop route took a median 29.98 ms after the old
   reset and 0.09 ms after the collision-only reset. A full reset still
   clears both caches. Cold exit reads now capture topology without
   building Charon's collision grids. Live probes on seeds 4243 and
   5253 matched ordered exits and both route types. After a full reset
   with native rooms already generated, 34 exit lookups and a 17-hop
   route took about 0.3 ms. The campaign's opening warm state still
   spreads first-time native room generation across ticks.
5. The look-ahead control in C++, in place of the hand-weighted scorer.
   Run broad search on frozen terrain, occupancy and threat inputs after
   immediate control. A completed path proposes where to go. Current-frame
   collision, contact and hazard checks price and authorize its first
   action, while the rest of the route remains subject to replanning.
   The native safe-spot continuation now budgets route, sight, selection
   and reconstruction work and preserves the synchronous result.
   An opt-in client job takes an owning warm grid and freezes occupancy
   and threats. Its result keeps the capture frame and original cell after
   same-area movement. A collision revision change retires it. Occupancy
   capture and field preparation still happen during setup. The campaign
   shadow run exercises scheduling while the existing controller dispatches.
   The opt-in controller keeps the 24-subtile local search in immediate
   control and advances the 60-subtile search after it. Both paths offer
   only their next straight leg, checked by `map.evaluate_safe_leg` against
   current collision, bodies and hazards and scored with fresh risk.
   A live checkpoint trial issued 106 requests matching those checks.
   Binding and harness timing spikes late in the trial leave the 16 ms
   whole-frame budget unverified. In a later six-minute paired replay on
   seeds 4243 and 5253, deferred paths supplied 15 accepted moves. Both
   pairs had lower p99 tick time with deferral. Seed 4243 had an extra
   emergency exit, so the controller remains opt-in.
   When both immediate routes use the 24-subtile window and refresh
   together, `map.safe_spot_pair` captures collision and threats once and
   floods one grid for both candidates. Only the approach scores the aim.
   Two live replays to Tamoe matched both standalone results in all 40
   same-frame comparisons, including every path cell. Outside those
   instrumented frames the longest observed tick was 14.710 ms.
   With the comparison probes removed, a seed-4243 replay advanced from
   the level-8 checkpoint to Andariel quest credit in 866.2 game seconds,
   with no deaths or emergency exits. Across 21,656 recorded ticks, p99
   was 7.816 ms and the peak was 13.857 ms. This covers one checkpoint
   replay in opt-in deferred mode. A later fresh seed-4243 campaign
   received Andariel credit at 4,405.8 game seconds in 13 games, with
   three emergency exits and no deaths. The host also recorded 940
   harness ticks over 16 ms during this run. Sustained system CPU load
   affected the late timings. This run preceded resumable exploration
   and the restart-access pricing correction.
   A fresh seed-4243 replay with both budgeted navigation trials and the
   corrected restart estimate reached Black Marsh at 1,531.3 seconds.
   It stopped there at 4,248.6 game seconds after 32 low-life resets,
   with no healing or portal scroll available. The replay recorded
   594 ticks over 16 ms, including large spikes during sustained host
   CPU saturation. It earned no Andariel credit.
6. Strategy on the marginal value rule.
   Area priors read compact class facts while encounter diagnostics keep
   the full records. On two live seeds the same farming choice and
   ranking took about 3 ms on the first decision, down from about 19 ms.
   Directed travel observations record elapsed game time and XP through
   combat pauses on completed legs. On seeds 4243 and 5253, all 15 rows
   matched the independent client frame and request traces, including
   eight with XP gains. These samples describe completed travel, so a
   progression model must also price aborted legs and recovery.
   The objective now compares those travel times in shadow, using its
   existing route witnesses. Across two six-minute replays, the timing
   score changed the preferred farm from Catacombs Level 2 to Tower Cellar
   Level 4 once on each seed. Both alternatives still called for farming.
   The Tower estimate used pooled stair timings. No route choice was
   changed, and the largest measured sum of quote calls was 0.41 ms.
   The travel observer now records unfinished attempts separately. Two
   live replays captured three handoffs with verified end observations
   and two game teardowns with unavailable end timing. In one crossing
   to the Barracks, 23.48 seconds preceded a field gear change and the
   resumed attempt took 0.48 seconds. The completion bank prices only
   the resumed attempt, so its means depend on where attempts start.
   The opt-in executable farm trial made no switches across four
   nine-minute checkpoint runs. The free shadow comparison favored
   continuing down the Tower, but the baseline goal depended on acquiring
   the Catacombs waypoint from the field. The trial had no quote for that
   acquisition. This trial established no campaign speed improvement.
   The timing bank now retains the initial origin over a verified field
   gear pause when the same farm owner resumes the same directed leg.
   The attempt records remain separate. Controlled live probes on both
   seeds banked the elapsed time from the original frame once.
   The acquisition shadow quotes the first trip through a known anchor
   to an unactivated waypoint. In two live checkpoint runs it predicted
   the portal and Black Marsh ride the executor used. The portal crossing
   took two frames on each seed. Town work through the ride took 21–30
   game seconds. Neither run reached the Catacombs Level 2 waypoint
   within the 13-minute window, and one reset partway through the route.
   A second opt-in trial priced only the sampled walking in the baseline
   acquisition and assigned zero to every omitted cost. It selected Tower
   Cellar Levels 4 and 5 on both seeds. Both replays reached Tamoe Highland
   over two minutes later than their earlier same-seed baselines. Seed
   4243 gained no XP in 24.52 seconds on Level 4. Keep this experiment
   opt-in. The boss split requires valuing progress toward Andariel and
   the XP earned on that route in the same comparison.
   A fresh replay chose a reset in the Underground Passage while pricing a
   ride to the still-unactivated Black Marsh waypoint. Restart estimates
   now follow the town route to the intended anchor, ride only to a known
   waypoint, and price the remaining walk before pricing the destination.
   The fixture covers the added hop and its measured directed time.
   In two completed fresh campaigns, ten low-life/no-potion exits took
   16.09 to 57.02 game seconds from the leave request to the next field
   observation. Twelve confirmed same-area portal returns took 12.32 to
   44.92 game seconds from portal-state entry to field return. These spans
   measure different transitions. Some exits revisit the prior objective
   much later, and an unsafe portal return can require waypoint recovery.
   At all ten low-life exits the item trace still showed 5–15 mana
   potions, one town portal scroll, and no healing potions in the belt
   or backpack. At all five emergency exits the belt and backpack
   still held healing potions. Forecast burst risk and sustained
   healing depletion as separate events when pricing a trip.
   The Den-to-Tamoe interval ledger in
   `work/yarb/progression-xp-fresh-audit.md` attributes the largest delay
   between those campaigns to the Underground Passage. Three unfinished
   attempts toward Dark Wood accounted for 659.88 seconds and 8,174 XP.
   The successful approach contributed 4,546 more XP. Route measurements
   need a paired XP delta even when a leg ends unfinished.
   Travel receipts now carry the trip target, level, and configured player
   count at the proved boundaries. Configured count describes an endpoint,
   and spawned monsters can have a different multiplier. The offline
   `work/yarb/journey_time_xp.py` recurrence credits XP from failed
   attempts and includes recovery when a comparable retry was proved.
   Its checks use synthetic pairs. The archives do not yet identify the
   required compatible recovery samples.
   Four of eleven interrupted Tower legs were followed by a departure
   with the same observed route context in the next game. Each changed
   potion stock. One also lost 157 gold, and two shared a departure
   across adjacent retries. The measured recovery intervals ran from
   25.313 to 46.635 seconds. Keep resource state and censoring explicit
   when estimating retries. Ten save-exits had no paired interrupted
   leg, so those exits require an observation at the farm-attempt level.
   The opt-in `bench.farm_attempt_trace` now records those boundaries
   with stock captured before a leave request clears client state.
   A seed-5253 checkpoint replay matched 15 observed endpoints to the
   independent frame and inventory recorder, including a local
   Tower Cellar 3 attempt without a directed travel leg. That attempt
   lasted 8.6 game seconds and gained 1,245 XP. Its healing reserve
   fell from four to zero while it retained nine mana potions and
   848 gold. A teardown remained censored.
   The terminal frame showed active healing and a projected life of
   100% when the routine low-life reset ran. The earlier completed
   seed-4243 campaign had three such active projections at or above the
   50% retreat floor in four low-life resets. The later stalled fresh
   campaign had seven in 32. These are client observations at the
   leave-request frames. They cannot establish the outcome of staying.
   The routine leveling reset now checks the active potion's validated
   reported projection against the existing 50% floor. Urgent checks
   still use current life and dry-mana handling keeps its priority.
   A seed-4243 checkpoint replay matched 541 qualifying guard decisions
   to independent frame observations. In the first interval her life
   rose from 43 to 60 of 117 while she stayed in the farm state. She
   reached level 9 in one game. A separate replay confirmed the routine
   reset still occurred when there was no valid projection.
   In an archived Tower Cellar 3 encounter, the forecast's first
   rejection for six Ghosts was their modifiers, including during
   ordinary player-targeted attacks. Class 38's mana-drain addition
   also falls outside the physical-only forecast. The opt-in admission
   trace matched all 348 inspected source IDs, classes, and modes to
   independent client frames in a second Tower replay. It confirmed two
   class-38 A1 modifier rejections in actual sampled forecasts. Four
   preparations admitted a source and reached resolve. All four
   returned budget without a solved projection.
   The trace now names the stage at which resolve ran out of time.
   In a repeat at the same checkpoint, the sole attempt that admitted
   a source had used its allowance before entering resolve. The whole
   harness tick took 10.084 ms and its policy phase took 8.504 ms.
   Native evidence for Normal Ghost A1 separates the reach test from
   the damage roll. Extra Fast changes movement velocity. The client
   already exposes the held swing speed. The A1 mana-drain addition
   does not change the victim's HP damage total. Effective attack
   rating and physical damage can still depend on bonuses the client
   has not received, even when Extra Fast is the only visible modifier.
   See `work/yarb/ghost-a1-native-evidence.md` for the scoped evidence.
   The opt-in geometry forecast bypasses hit and damage evaluation.
   In the seed-5253 Tower checkpoint `work/yarb/runs/1119-094402-mg52`,
   two independently observed Extra Fast Ghost minions were in range
   at the projected swing marker after an ordinary cast. The same checked
   escape leg taken immediately put her out of range in both comparisons.
   In a third comparison, against a different class, both legs remained
   in range. These projections held the observed swing timing and source
   position fixed. Four other attempts with admitted sources exhausted
   the forecast allowance, three before resolve and one during capture.
   The shadow never selected an action. The checkpoint reached level 9
   in 121.8 game seconds in one game, with no deaths or chickens.
   Two of the 3,046 recorded harness ticks exceeded 16 ms, both in town.
   The 60.19 ms peak included 21.70 ms of policy and 36.27 ms outside
   the attributed phases. The source of the unattributed time is unknown.
   Projection now uses the frozen collision and body capture directly.
   The first step of each arrival phase constructs that phase's solver.
   On the same idle town checkpoint, 100 warm 81-by-81 projection-only
   samples had median construction times of 0.482 ms before and 0.216 ms
   after. Median close times were 0.097 and 0.002 ms. Both binaries also
   completed a stepped field and returned the same center sample and
   retreat witness. The rebuilt Tower replay
   `work/yarb/runs/1119-095617-mgl52` reproduced all three prior shadow
   results and solved four more. No forecast exhausted its allowance.
   It reached level 9 in 121.6 game seconds, in one game with no deaths
   or chickens. All 3,042 logged harness ticks were under 16 ms, with a
   10.37 ms peak. One checkpoint cannot establish the full-run ceiling
   or attribute all changes in frame times to solver setup.
   The deferred combat detour now gives its native point route the
   remaining time on the same 8 ms deadline. A completed result waits
   for an eligible tick and revalidates the route anchor before use.
   In the seed-5253 Tower replay `work/yarb/runs/1119-100041-db52`, seven
   native detour steps kept the 256-work limit, two dropped stale
   anchors, and four published a useful detour. The slowest native
   step took 0.065 ms. All 3,051 logged harness ticks stayed under
   16 ms, with a 13.11 ms peak. This run did not exhaust the allowance
   between finding and publishing a route. Fixtures cover that handoff.
   The archived seed-4243 Passage approach gives one reproducible
   movement failure. In game 4 the route was found at frame 7745.
   Combat cast through frame 7798. The mover sent no request to the
   next waypoint before declaring it stuck at frame 7811, which ended
   the 223.64-second attempt. The standstill replay
   `work/yarb/runs/1119-100339-route-stall-before` separately reproduced
   a retry on the first eligible tick after a 2.52-second pause, with no
   move sent for its newly published waypoint. The same live probe
   with first-admission timing sent once on that frame, used no replan,
   and moved 3.37 subtiles over the next six frames. The fixture also
   checks that a resend cannot postpone a genuine stall.
   A campaign pair from the archived pre-attempt save used the same
   seed, DLL, settings, and harness. Only `lib/move.lua` differed.
   The first divergent action was a level-route waypoint at
   (5175,4792) in Cold Plains: after equivalent routes were published,
   the baseline replanned without dispatch, and the fixed version
   received a client admission on its next frame. The baseline
   reached Dark Wood in 682.1 game seconds after one low-supply
   restart. The fixed version reached it in 317.0 seconds in one game.
   Neither replay died or chickened. All 24,957 recorded ticks were
   under 16 ms. This pair shows the dispatch difference and an observed
   split improvement. The magnitude needs additional seeds.
   The older Passage archive also has 654 stale point searches aimed
   at the Dark Wood warp's X coordinate in area 10. They charged
   7,869,853 work units, versus 1,560,542 for the 41 jobs that returned
   found. These counts include all observed collision revisions and
   do not imply all those searches could have been reused.
   The fresh seed-4243 run `work/yarb/runs/1119-102048-fresh-stall-fix`
   reached Dark Wood at 1,348.4 game seconds and Tower Cellar Level 5
   at 2,058.2, both ahead of the previous completed run on that seed.
   The Tower recovery loop then spent 967.7 seconds from level 8 to 9.
   Several completed games ended with 11 combined gold while XP rose.
   Jail Level 2 to Level 3 took 513.9 seconds across two games. Game 27
   repeatedly portaled around a pack including Pitspawn Fouldog before
   an interrupted emergency portal ended in a chicken. The same observed
   superunique, native ID 410, was alive at all eight recorded hop
   handoffs despite the changing positions. The archived positions and
   threat observations do not attribute the damage.
   The opt-in `bench.recovery_encounter` trial counts repeated urgent
   recoveries on a verified warp hop by an observed live superunique.
   It uses the existing three-attempt limit alongside location counting.
   In the live Jail waypoint replay `1119-113331-jail-waypoint-encounter`,
   the start save already knew the Jail waypoint and the harness seeded
   the progression objective. She reached Jail Level 3 at 99.0 seconds
   in one game with no deaths, chickens, or observed encounter counts.
   The run verifies ordinary travel with the trial enabled. The repeated
   recovery case remains covered by the campaign fixture.
   The run reached and activated the Catacombs Level 2 waypoint, then
   timed out at 5,098.0 seconds at level 11 after 28 games, seven chickens,
   and no deaths. The separate level-11 continuation
   `work/yarb/runs/1119-104816-fresh-finish` reached Catacombs Level 4
   and aborted with 71 of 146 life, no healing or mana potions, no portal
   scroll, and 5 gold. Neither run credited Andariel.
   The opt-in `bench.boss_supply_recovery` trial budgets for replenishing
   the last portal scroll and uses the town shop's actual sale filter.
   From matching depleted level-11 starts, direct Black Marsh restored
   the reserve on seed 4243 in 58.84 game seconds. Cold Plains restored
   it on 5253 in 106.76 seconds. Each other arm aborted without a reserve.
   With direct waypoints preferred, `1119-122914-boss-direct` chose Black
   Marsh, sold two drops, restored the reserve, and resumed progression.
   That replay later aborted in Catacombs Level 4 with Andariel uncredited.
   In the fresh run, 992 of 125,369 recorded harness ticks exceeded
   16 ms, including 618 whose policy phase alone exceeded it. The
   policy p99 was 9.04 ms. The fresh run used frozen inputs before the
   route-observation binding and compact loot reader were added.
   The opt-in route replay captured 216 attempts across 14 padded
   collision revisions for the seed-4243 Dark Wood warp, using the native
   job's retained grid. Ten contiguous groups contained 103 eligible
   no-avoid requests. With the recorded direct-search work windows
   capped at 1,024 units, fresh A* finished 13 routes and spent
   2,013,106 work units. Goal-rooted Dijkstra finished 83 and spent
   319,203. The focused reverse search finished 84 and spent 300,431.
   All returned paths matched the legacy optimal cost on their frozen
   grid. This replays old work opportunities and start cells. It does
   not establish live arrival time or compare the routes a new controller
   would execute.
   `map.begin_path` can request the native goal-rooted search with
   `reuse_goal=true`. Matching jobs can reuse one retained immutable
   padded search, with the old start still rejected on publication.
   The paired seed-4243 runs `1119-111438-moving-start-off` and
   `1119-111853-moving-start-on` checked each published path's start
   against its frozen and live player cells. The trial selected reverse
   search for 18 of 604 observed jobs, reused existing search work on
   seven, and published 14 reverse results. Avoid zones excluded 570
   jobs. The control reached Dark Wood in 409.2 game seconds in one
   game. The trial took 771.5 seconds across three games with one chicken.
   Their command streams diverged in town before the first opt-in
   request. This proves live reuse and fresh-anchor publication but
   does not isolate the cause of the slower split. Keep it opt-in.
   From the same level-8 Tower checkpoint, the four-potion reserve reached
   level 9 at 276.8 and 323.5 seconds on seeds 4243 and 5253. The
   eight-potion reserve took 470.1 and 618.2 seconds. The four-potion
   attempts reset twice each, including two emergency exits on 5253.
   The eight-potion attempts reset four and nine times with no emergency
   exits. Both first visits bought their intended reserves. This trial
   kept the campaign's existing potion reserve and dispatch policy.

### Post-training (begun 2026-11-21)

The maintainer's targets are a Den clear under five minutes and Act 1
under sixty, held consistently; then speedrun splits. The method is theirs:
the policy is written directly into network weights (weight-space
programming), which takes the place of pre-training, and only post-training
is run ("the main goal is to just skip the costly pre-training by
shortcutting it with weight-space programming, and then just running the
post training"). The design came from a panel of Codex, Opus and Neon that
day, reviewed again by Sol:

- **A residual over the programmed network, zero until trained**
  (`lib/residual.lua`). The artifact names what training may change: a
  `unit` direction is an extra hidden unit whose output weight is the
  parameter, a `shift` moves the bias of the units it names (a threshold).
  Every parameter is bounded. At zero the network is the programmed one:
  bit for bit through the native scorer (`tests/script_residual.lua`), and
  by identity (no residual returns the artifact's own table). The harness
  takes `run.ps1 -Residual` (combat network) and `-Stance` (below).
- **Rules with time at stake become programmed networks first.** The
  mana-rationing rule (cast or take the staff) is `stance-v1`
  (`lib/stance.lua`, `tools/author_policy_weights.py`): five steps, each two
  ReLU units, that decide as the `RATION` rule did on 143,520 compared
  states before and after every threshold shift, and on all 2,322 live
  decisions of two Den runs (the rule is kept as an audit; disagreements
  are counted and logged). What makes rationing possible at all (reach, a
  spell to save, not a boss) stays a mask outside the network.
- **Search is paired and seeded, outcomes are counted, nothing is
  updated online.** An arm is a fixed residual for a whole episode. A block
  is one map seed played by every arm in random order at the same load.
  Time to the goal is the measure; an unfinished episode is censored at the
  limit and counted, and rescues (chickens, deaths, portals) are reported
  beside it, never folded in (`work/yarb/train-report.py`). Screen bounded
  ± steps one coordinate at a time on about a dozen seeds, confirm a winner
  on thirty fresh seeds with a one-sided 95% bound, and stop after two
  sweeps without a confirmed gain (Sol).
- **What was found.** Den baseline over eight seeds, 16 runs: 281 to 389
  s, three under 300, median 352. Of a mean of 335 s, the Den clear itself
  took 183, the Blood Moor opening about 107; she walked (no stamina) for
  49, struck with the staff for 40 and stood for 25. Same-seed repeats of a
  fresh character differ by up to 50 s. The first pilot moved the combat
  network's exposure, tempo and move directions by ± (`exposure=±3`,
  `tempo=±1.5`, `move=±0.3`) over eight seeds: no arm was distinguishable
  from base (standard errors of 22 to 67 s), and three of the perturbed
  runs did not finish, against none of base's. Two of those were aborts at
  level 2 among an elite pack in the Blood Moor on seed 5253 (no mana
  potion, no scroll), the third a Blood Moor cleared to level 3 for 310 s
  short of its stock rule: the opening is the largest source of spread.
  The stance pilot (twelve seeds, 108 episodes) stepped each of its four
  thresholds by ± one bound: none beat the programmed rule, and three were
  slower by 29 to 82 s. The programmed rationing is parked as it is.
- **Full-run time, not the Den.** Over the seven archived fresh runs that
  killed Andariel (3,146 to 4,406 s), farming for the level gate was 63% of
  the time. The gate is therefore the first rule lifted for the Act 1
  objective: `progression-v1` (`lib/progression.lua`) is the level-12 rule
  as one step, with a whole-level residual `levels` (±6) that moves it
  (`run.ps1 -Progression`).
- **Episodes replay exactly** (`run.ps1 -Deterministic`, Charon's
  `CHARON_DETERMINISTIC`). Without it, two runs of one seed differed by up
  to 50 s, because the game and the bot time things on the clock and a
  machine under load runs a different number of frames in the same time.
  With it, sixteen Den runs of one seed played at twelve workers matched on
  every frame (7,629) and every request (2,180), all at 305.1 s, headless
  with the game's whole draw path running. A review by Neon (2026-11-21)
  found the remaining clock race, the uptime-based gate clock, the measured
  times and the map reveal's timer. What it
  changes, each found where two replays first parted (`work/yarb/det-diff.py`
  for the logs, `det-csv.py` for the observation tables):
  - The server's frame gate (0x52FC38) passes once per call, while the game
    loads as well, on a count that starts at zero rather than the machine's
    uptime. A sorceress came in 2 subtiles apart on one seed without it.
  - The game's `GetTickCount` import (0x6CC260) is one game-paced clock for
    the whole game, the clock of the client sender (`headers/frame_wait.h`):
    40 ms a frame in play, real time otherwise. Akara's speech holds 100 ms
    before it can be dismissed (0x4A12EA, 0x4A177C), which on real time was
    200 to 280 frames and different in every run; the server's waypoint,
    door, portal and walk block timers and the client's own frame loop read
    the same clock. A separate frame count for the client loop's tick
    (0x44F051) mixed two clocks in its frame-skip account, and a run's
    stamina changed a frame or two apart in replays at eight workers.
  - That clock starts at zero and enters play at the next multiple of 2^24
    ms, so in play it is a count of frames, and whatever the menus and the
    loading screen stamped on real time lies the same stretch in the past
    in every replay. The cursor's idle animation rolls the player's seed for
    5 s after the menus set it up (0x468310), and that seed picks attack 1
    or attack 2 (0x4C5710): with real time carried into play, the cursor
    stopped at a different frame in every run, and with it the swing.
  - The script clock (`charon.now()`) enters each game at the last game's
    end plus 5 s for the menus between (they took 1.0 s at the median and
    2.1 s at most over 857 games at twelve workers), and counts frames for as
    long as the game lasts, its save and exit and level loads included
    (`InGame()` is false through those). Before, it carried the menus'
    fractional wall milliseconds into play, and `t - last >= 160` came out
    159.99999999 in one replay and 160 in another: one run in three sent a
    move a frame late. Run times measured on it count each new game as 5 s.
  - The game loop counts each of its passes as a frame while the game is not
    in play (loading, leaving). On real time there the client stepped at 25
    frames a real second, and a save and exit took 401 frames over 16 s.
  - With `-seed` the game made every game of a run on that seed: one map,
    and in this mode one outcome. A broke character entered each new game
    the same and played it out the same until the campaign gave up after 50
    games (seed 1001, every arm). The first game of a run now takes the seed
    itself, as checkpoints were saved on, and each later game a seed mixed
    from it and the game's number (`_seedNextGame`, at 0x530D5C): a new map
    each game, the same sequence each replay.
  - Planning windows, native allowances and every job's elapsed time count
    work only (`WorkDeadline::IgnoreWallTime`), `charon.wall()` is the script
    clock, and the bindings report no measured milliseconds (`Measured` in
    script_map.cpp): a different number is a different string and
    allocation, and so another time for the collector and the finalizers
    that close native jobs. The arrival field's step had its own millisecond
    limit (`ArrivalStep`). Charon's map reveal (`revealLevel`) waits on the
    game's clock.
  - LuaJIT is built with a fixed hash seed (`LUAJIT_SECURITY_PRNG=0`), so
    string hashing and table order are the same in every process.
  The log stamps each line with the client frame (`f<frame>`) in this mode.
  Tables keyed by tables or functions still iterate in an address order that
  can differ between processes; none has yet been seen to decide anything.
- **Headless** (`run.ps1 -Headless`, `CHARON_HEADLESS`, or `-headless 1` by
  hand). The game draws as it would, menus and play alike, and Charon's
  renderer throws the drawing away: scenes begin, finish and present without
  a frame, and every draw callback returns at once (`features/OpenGL.cpp`).
  Whatever the game does on the way still happens. Skipping the game's own
  draw instead left out work that is part of play: the draw rolls the
  player's seed (the rain, 0x473F50), so a headless run played differently
  from a drawn one. The window starts minimized, inactive and not on top, on
  the taskbar, where it can be closed. Sixteen Den runs at twelve workers took
  2.3 minutes of wall time and replayed exactly. Drawn at forty times real
  speed, a game asks for sprites faster than Storm's file thread loads them;
  a save and exit then cancels each load still pending and waited for the
  thread's 250 ms wakeup on each, up to 16 s for a chicken among a pack. A
  scripted run wakes the thread with each cancel (`_cancelLoadAndWake`, at
  0x40AB69): exits take 0.1 s.

### Level 12 objective (2026-11-22)

The maintainer replaced the Act 1 target: "Fastest method to level 12
wins, progression is only required to reach leveling zones"; "I'll loosen
all of my constraints, nothing is off limits, except for this". Quests that
give skills, stats, resistances or life are mandatory in the acts that have
them (the Den, Radament, the Golden Bird, Lam Esen, Izual, Anya); the rest
only where progression needs them. From level 25 the penalty for monsters
above her level is gone (keep it in mind for later acts). A council of
Opus, Sol and Neon wrote the plan (`work/yarb/council/plan.md`): the measure
J is game seconds to the first frame with 90,107 experience, with the Den's
reward taken; unfinished runs are censored and counted; rescues are reported
apart; arms are paired on seeds and played deterministically and headless.
`work/yarb/score-l12.py` scores it, `standing.py`, `stretches.py`,
`ledger.py` and `econ.py` attribute it.

What was measured, eight seeds unless said (4243, 5253, 1001–1005, 1007):

- Baseline at one player: seven of eight reached level 12, median 5,079 s,
  827 s a run standing still with nothing sent.
- **The trip's route search was starved.** A search between levels takes
  25,000 to 80,000 work units; at the native default of 256 a frame she
  stood up to 150 s waiting for one, and many were made stale by her moving
  meanwhile. A unit costs about 0.7 µs live, so the trip now always gets the
  rest of the 8 ms planning window and up to 8,192 units a tick (native cap
  65,536). Standing fell to 152 s a run, all eight reached level 12, median
  about 4,290 s.
- **Held where she stands.** A step away accepted and not walked (bodies in
  the way), retried every second while what she would not fight hurt her:
  about 180 s a run in the baseline. Such a stall now admits everything in
  her spell range as a target until she moves (`combat:is_pinned`). The warp
  retry no longer waits 1.2 s after the step that brought her within range.
  Neither changed the time measurably; standing fell to about 100 s, chickens
  from 56 to 43.
- **A monster that walked off** was dropped as searched ground and chosen
  again every seven frames, with a new route each time: 60 s standing in one
  Tower cellar. Its own ends (its last place reached, the pursuit timeout)
  now decide.
- **Players count after the Den** (build variants `p3`, `p5`, `p8`, and by
  level `b35`, `b358`, read by `builds.players_at`). Life and experience both
  scale by (N+1)/2, so experience per cast is unchanged and experience per
  subtile walked rises; at one player she walked or ran 2,430 s of a run and
  cast 733. Medians of finishers: one player 4,547 s, three 3,309, five about
  2,450, eight about 2,440. Confirmed on twelve fresh seeds (2001–2012):
  five players 11 of 12 at a median about 2,410 s, `b35` 10 of 12 at about
  2,355. Every abort at five or more was broke at levels 4 to 8 (2 to 27
  gold), mostly in Tower Cellar 1 among Ghosts; at a fixed eight one run went
  through 45 games broke.
- **The economy is the limit at higher counts.** Per 1,000 experience, one
  player earned 328 gold and spent 284; five players 218 to 221 and 185 to
  190; eight 180 and 168. Spending is almost all potions; income falls with
  the kills per experience. `loot30` (30 gold a cell for what is picked up to
  sell, against 60) is the first trial on it.
- **An equip the server never answers.** `CheckItemMovePermission`
  (0x535610, called by SCMD_0x1D at 0x54AF50 and by 0x19) refuses an item
  move without a reply when her interaction record (stash, NPC, waypoint)
  names a unit that is gone, or an NPC whose state for her is 0. The client
  cannot see that record. The server answers one client's requests in
  order, so with the item still on her cursor the placement back into the
  pack proves the refusal; it ended a run once in 218 equips before.
- A new game keeps her life and mana from the save; Akara heals her within
  300 frames of it.
- **Five players after the Den and 30 gold a cell are the `level12`
  default** (the maintainer, 2026-11-22: "All rules are subject to change.
  We're basically only bound by the leveling speed rule. If we're not making
  a lot of progress, then we need to make bolder decisions"). With `loot30`
  twelve of twelve seeds reached level 12, the one broke abort at five players
  among them included, with no measurable change in time.
- **A trade is proved by the vendor's answer.** The server answers each
  purchase and sale in its frame with 0x2A (SUNITNPC_BuyItem 0x577830,
  SUNITNPC_SellItem 0x579510; sent by 0x53D740): operation 4 bought, 5
  merged into a stack or tome, 3 sold, 0 refused (result 7, 9, 10, 11, 12),
  and the carried gold after it. The client shows that gold only at the next
  vitals sync, and the trades waited for it: 243 trades and 153 s a run. Now
  a trade completes on its answer, the answered gold stands until the stats
  agree (`services:funds`), and only an identical request (the same shelf
  item again) waits out the sender's 200 ms. Town standing fell from 186 to
  70 s a run. The server also buys a belt's worth at once with bit 31 of the
  buy flags (shift-click, ShopAction 0x4B3870, SCMD 0x32 at 0x54BAC0): not
  used yet.
- **Eight players until the Den is done** (`den_players`, part of `level12`).
  Levels 1 to 4 were 566 s of a run at one player, mostly walking. Over 24
  paired seeds eight or five before the Den saved about 200 s a run (eight
  had fewer chickens). Eight after the Den as well (`level12+p8`) was faster
  on the first twelve seeds (1,943 s against 2,280) and slower on the next
  twelve (2,441 against 2,221), with runs past 3,000 s: kept a variant.
- **A dead end is a new game.** Where the game must not be left (the Den
  before its credit) and she has no scroll, hurt with nothing to drink or
  dry with no blow she will strike, the run was given up. Akara heals her
  in a new game for nothing, so that is what she does now; four at one level
  without gaining one still give the run up (`bot.dead_end`).
- A waypoint that she clicked and that would not open is not tried again
  that game (`wp_refused`): seeing it again sent her back to it twelve times
  in thirteen seconds, and the repeat watch gave the run up at level 11.
- **Cheaper frames for training.** Headless, the game's main-thread sleeps
  are patched out (`features/Headless.cpp`: the 5 ms frame hold in
  D2GFX_EndScene, the Sleep(0) after the draw and after each packet); twelve
  seeds replayed exactly, at 7.0 ms of wall time a frame against 7.8 at
  twelve workers. The harness then records only the frame, command, item and
  vital tables (`lib/observations` `skip`; `run.ps1 -ObserveAll` for the
  actor, missile, motion and incoming command tables and the field shadow):
  4.2 ms a frame and 25 MB a run against 195. That changes the allocation
  pattern, so the runs part from the earlier ones: two of twelve seeds
  replayed exactly, all twelve reached level 12, the paired difference was
  −77 ± 113 s. Compare arms within one batch.

### The rewrite (2026-11-23)

The maintainer asked for the bot to be written again from first principles ("If we just created a
new script from scratch, using a combination of stuff like flow field, a macro level neural net, a
micro level neural net, dynamic programming, etc, what would the ideal new architecture be?";
then: "have Sol and Neon review it, iterate until all three of you are happy, and then embark on
the rewrite after that. Keep the current script as a reference. Use weight-space programming to
short-cut past pre-training"), and added a requirement beside speed: she must never go broke
("Since I can personally level, progress, and not go broke as a player, I know this is possible").

- **The design is `scripts/pilot/DESIGN.md`**, signed off by Sol, Neon and the orchestrating agent
  after six rounds. Code for the new bot (`game/pilot.lua`, `scripts/pilot/`) is built from that
  text; a change to the design goes back to review.
- **`game/act1.lua`, `lib/combat.lua`, `lib/neural_combat.lua`, their weights and residuals are
  frozen.** They are the reference and the opponent in every race. No fix or feature goes into
  them; instrumentation that changes no decision is the only exception.
- A new component may log beside the incumbent for one iteration, then it races for control on
  cloned checkpoints or it is removed. Nothing merges that neither steers nor is a test.
- The first milestone (M0) is the new driver around the old combat modules, with parity proved by
  fixtures and replayed traces. Then two separate tracks: the funded opening (economy) and the
  new controller.

Where it stands at the end of that day. Both reviewers rule M0 met with conditions. The pilot is
the old script's logic moved into modules that run against one shared state table (the layers of
the design arrive with the tracks, which replace named ported functions with plain modules). On
twelve paired deterministic runs to level 12 the two scripts are identical in every recorded table
(requests with their admissions, frames, items, vitals, ground items) and in the client's native
send and suppress decisions (`game.begin_send_trace`: 87,306 sender calls an arm over the twelve
seeds, traced in two batches of seven and five seeds, each row compared); the one
residual is which of two swing animations the client plays, which differs between two runs of the
old script as well. A registered checkpoint comparison at normal pacing passed on its second
registration; the first failed and stays on the record. Before a track is scored: its arms carry
the same instrumentation, and the absolute frame gate (99th percentile at most 12 ms, no tick over
16 ms, pinned and normally paced) is still not met by either script (a few dozen ticks over 16 ms
in forty game minutes, some of them the harness's own recording). Training pools run faster with
Windows' power throttling off for the game processes (`train-pool.ps1 -ThrottleOff`: 10 to 14% in
both orders, replay unchanged).

What was measured that day on the 24-seed baseline (mean 2,189 s to level 12; tools `loss.py`,
`solvency.py`, `gain.py`, `compare.py` in the harness folder): she is under 100 gold for 35% of a
run, 70% of that at levels 1 to 5; 144 s a run are staff blows in the eight-player Den, entered
with no mana potions; income is 90% sales and mana potions are 6,310 of about 10,400 gold spent;
the 2.8 restarts a run for low life with no potion happen with a median of over 800 gold in
hand; moving is 1,042 s of a run against 660 s attacking. Level 12 begins at 90,180 experience
(the older tools cut at 90,107). The harness's "Den credited" split marks the clear, not the
reward: one skill point more than her levels give is the proof of the reward.

### Act 1 speedrun target and Charged Bolt build (2026-12-14)

The maintainer set the current Act 1 target and Sorceress skill plan:

- **Target:** 99% verified Normal Act I clears under **30 minutes** of game
  time (fresh start, Den of Evil reward proved, Andariel killed and quest
  credited, stock drops with `rebalanceDrops: 0` and `regenMap: 0`).
- **Committed Charged Bolt build** (`scripts/lib/builds.lua`, `CHARGED_BOLT`,
  default `builds.sorceress.skills` and `sprint.skills`; supersedes Maxroll's
  D2R leveling order for the Sorceress): dump into Charged Bolt through level 5
  plus the Den of Evil reward (rank 5), Frost Nova at level 6, Charged Bolt at
  level 7 (rank 6), Static Field at level 8, then continue Charged Bolt through
  rank 20 (spare points to Static Field) until the respec around levels 18 to
  20.
- **Level 8 Andariel gate:** `sprint.progress_level = 8`, committing to killing
  Andariel at level 8 once Static Field is learned so the run stays on track
  for Act 2.
- **Post-respec Nova plan** (around levels 18 to 20, `NOVA_RESPEC` /
  `novarespec` variant): 1 point each in Warmth, Frost Nova, Static Field,
  Telekinesis, and Teleport; dump into Nova up to Diablo II's per-level cap
  (`level - 12 + 1`, max 20); put spare points into Static Field.

### Gameplay knowledge baked in

These came from watching the bot play, and most came from the maintainer's
feedback. Keep them unless you have a reason backed by testing.

- **Builds are Maxroll's, and no one else's** *(superseded for the Sorceress on
  2026-12-14 — see above; the historical Maxroll order stays available as the
  `maxroll` variant)* (the maintainer, 2026-11-15:
  "make sure all of our different build variants align to maxroll going
  forward, including our existing speedrun build"; "if maxroll doesn't
  expose an early game variant for a build, consider it to be an invalid
  build choice"; "most guides will say plainly that they expect us to be a
  certain level before trying a build, so that's our cue for disqualifying
  a build"; other sites' "are inferior typically"). For the sorceress that
  is one build before level 75, the Sorceress Leveling guide's: Charged
  Bolt with the points of levels 2 to 4 and the Den's reward, the point of
  level 5 kept, Frost Nova and Static Field at 6, Static Field at 7 to 9
  (four in all: its reach is 5 subtiles and one more a level), Telekinesis
  at 10 ("I don't like it, but I don't really see a reason to change that
  part of the build, so we can use it as they defined it"), Frozen Armor at
  11, Nova from 12. Vitality with the stat points of levels 2 to 10,
  Strength with those of 11 to 13. Its fire and cold guides both assume a
  character of level 75, so there is no fire or cold build of Maxroll's to
  play this act with; a fire build, if tried, is the maintainer's own, to
  be written with them. Nova is cast when it buys more damage for the mana
  than her other spells do from where she stands (Maxroll: "Don't use it at
  Level 12, it has a terrible Mana per cast efficiency"): a pack around
  her; its reach is taken to be Frost Nova's, not yet measured. Not in the
  bot from that guide: its stamina potions (see below). Until that day every
  point after level 6 went to Charged Bolt and strength to 15 at level 4.
  Her points are never reset unasked (the maintainer, 2026-11-15: "Don't
  do this automatically. If the spec doesn't match then we should restart
  the character. There's no implicit respecs allowed going forward. Charon
  makes them infinite, but let's assume the normal behavior of 'only
  once'"; "we're going to use respecs at very specific points, we can't
  just use them all willy-nilly and I'll tell you when they need to be
  used"). A character whose points have strayed from the build order is
  not played on: the run is given up (`act1: ABORT ... off the build
  order`), and a checkpoint saved on another order is of no use. The
  `respec` state stays for a reset the maintainer asks for; nothing leads
  to it. Until then Akara's reset was taken whenever the points strayed.
- **What her gold is for, in order** (the maintainer, 2026-11-15): the
  restock; then the staff for her attack ("make it prioritize below
  restocking and higher than merc stuff"); then the tome of identify and
  its scrolls; and last her Rogue ("honestly merc is optional, we can
  leave it as the lowest priority, if we have the money for it"). The
  staff is Maxroll's: "With 3,500+ gold, buy a +x to Charged Bolt Short
  Staff" from Akara, "+2 costs about 3,500 gold and a +3 costs 5,500+".
  With Charged Bolt left at four points it is a third of the spell's
  level. At Akara's counter, after the potions and scrolls, the weapon on
  her shelf that adds most to the attack is bought if it adds two levels
  or more (`staff` in the build), the gear scales would put it on for
  that, the gold above a restock pays for it and the pack has room; one a
  visit, and none while one that would do is in her pack. Until she
  wields one, 3,500 gold is kept back from everything that ranks below
  it: the tome, and bringing back, changing and outfitting the Rogue. So
  a run that never has 3,500 above a restock never spends on the Rogue
  at all (potions from her belt are still handed over). Until that day
  the Rogue's gold came before the tome's. Not yet seen in a live game.
- **A trial is a build variant.** `builds.for_class(class, variant)` lays
  what a trial changes over the class's build, and `act1.build` in the
  store names the variant for a run (the harness's `-Build`). `level12`
  (the maintainer, 2026-11-15: "make it consider only act 1 areas for
  leveling until 12, then go back to the 'progression or level' dynamic
  that we had before"): short of level 12 only this act's areas are
  weighed, for levelling, and Andariel is not her objective whatever the
  next act would pay. Her own level is not one of them ("exclude cata
  level 4 from the leveling areas considered, since that's essentially
  progression anyway, and we don't want to deal with Andariel before
  level 12"). From 12 everything is as without the variant. How it came
  to this, one run each on Maxroll's build that day: with no variant she
  reached Andariel's level at 10 or 11 after 61 and 78 minutes and did
  not kill her in 80; held to the Tower's levels until 12 and then sent
  straight at her, Andariel was dead at 52:26 at level 13 (a rich run:
  seven or eight players from level 5); as Countess runs ("'Tower until
  12' specifically means tower level 5, so we should clear toward the
  countess specifically, not clear whole levels") the Countess fell twice
  in forty minutes, not before level 9, and Andariel had 7% left at 80
  ("okay so maybe we switch back to the 'tower levels to 12' instead of
  'countess to 12' then", and then "make it a 'act 1 to level 12' instead
  of tower levels"). The Countess-run code is gone. Not yet seen in a
  live game as it now stands.
- **The opening** (the maintainer's route). A new sorceress reads the town
  portal scroll she starts with beside the Den's entrance and leaves the
  portal standing, fights on to the Cold Plains waypoint (before her first
  spell she fights everything in sight: those kills are level 2; but
  nothing that would take more than three casts unless it is upon her: at
  eight players a zombie is ten Fire Bolts or twenty blows), rides the
  waypoint to town and steps through the portal to clear the Den with the
  bolt and the staff. With the Cold Plains waypoint known, the cleared Den
  ends the game: the next one starts beside Akara and the shop, and the
  waypoint leads on with no ground walked twice. Without the scroll, or in
  a later game, the Den is simply next. The Blood Moor is crossed at eight
  players on the way out and the Den cleared at one (what the runner the
  maintainer watched does: level 2 comes a few Fallen in, and the drops
  are the gold and potions the Den is otherwise fought without). The targets are the maintainer's
  (2026-11-13): the Den beaten by about 4:30, Andariel by about 30
  minutes. On 2026-11-14 she enters the Den at about 1:50 and it is
  credited at about 5:15 on average: 4:08 to 7:50 over twenty-five runs,
  three of them under 4:30 and one lost to a chicken; later that day,
  casting only from where the volley lands (see below), at about 5:00:
  4:28 to 5:51 over ten, none lost. On the way out the
  pool is for spending (her first level refills it and the healer is on
  the route): kept back, she clubbed Fallen at eight players, four blows
  to a kill that two or three casts make in half the time. At eight
  players a Fallen has 11 life (2.5 Fire Bolts) and is fought, a zombie
  43 and is left alone, and a Quill Rat, 14, is left alone because it
  shoots. With her first spell she fights only what is upon her from
  there to the waypoint: fighting on, one run made level 3 in the Blood
  Moor and reached the Den at 3:06, and the runs under 4:30 all entered
  it by 1:45. A search of the Blood Moor for gold before going on
  (`moor_first`) was tried and switched off: 300 to 600 seconds in four
  runs, and no richer for it on an unlucky map. At one player (2026-11-15) her first spell no longer
  comes on the way out, so with the portal standing by the Den she clears
  the Blood Moor until she is level 2 and stocked (four mana potions
  within her means: in hand, in gold or in what her pack sells for; ten
  at first, until the maintainer asked "we had a couple runs that entered
  den at 4 mana potions and did fine, so why are we waiting for 10
  potions?"), or there is no more of it, before going on to the Cold Plains
  waypoint; with no time limit, and no mana potion drunk there ("let's
  change that to 'clear blood moor until level 2 and stocked' instead of
  a full clear, if that's all we really need to do"). For five Den runs
  before that all of it was cleared: credited at 9:49 to 12:06, entered
  at 6:55 to 9:18 at level 2 or 3 with 4 to 14 mana potions, none lost
  (the
  maintainer: "we can probably just make a 'no mana potions in the blood
  moor' since we can 1 or 2 shot stuff even with a staff, and then have
  her just clear blood moor entirely, that may give her enough wiggle
  room to not spend mana potions early, and make some money for a head
  start on den... I know our den time will drop drastically, but it might
  be worth it"; then "do normal town stuff, and use the TP to go to den.
  That's the opening"). The Den is entered later for it: the 4:30 target
  is not this opening's. Her pool on that leg is rationed as anywhere; at
  eight players it was for spending. Tried on the way to this that day
  and withdrawn: on to the Cold Plains at level 1, levelling there from
  its waypoint (one run given up at level 1, 92 seconds in, among nine
  Fallen and a shaman, three healing potions drunk in ten seconds while
  she lacked 2 and 4 life of her 40: a potion for staff work that waits
  on her life now needs a quarter of itself to be of use; another
  chickened there among Dark Spearwomen); and the Moor only until level 2
  (of five runs, four credited at 5:13 to 7:39 and one given up at
  Corpsefire's pack at level 2 with 24 gold, twelve casts spent and none
  of the pack dead). At eight players she did not wait for level 2 (it came soon
  enough). While the
  portal by the Den stands no other scroll is read to restock (a second
  portal closes the first, and she walked to the Den from town after all),
  and a visit to Akara is not over until her menu has come up and been
  closed: left talking, on a first meeting she gives the Den's speech and
  the character answers nothing for its length, the portal included.
- **Gear is judged by what it does to her, in the maintainer's order**
  (2026-11-12), each line deciding only between loadouts the lines above
  call equal: damage of one cast of her attack (skill levels to it, the
  hardest thing to come by); mana after each kill; cast frames (faster
  cast rate counts only where it reaches a step); effective life (life by
  the average of her resistances, the physical one being damage reduced
  with block behind it); mana up to the size of a potion; run/walk; hit
  recovery; more mana and regeneration; then defence, potion slots on the
  belt, gold find and the weapon's own blow. A loadout is judged whole: a
  two-handed staff is weighed against wand and shield together. Only a
  gain in her attack may cost her the blow of the weapon she holds (the
  maintainer, 2026-11-15: "we can't let a defense pick drop our damage,
  just to be safe"): a caster's weapon is not weighed for its blow, and a
  Buckler took the place of her staff in the Den for its defence, which
  left her nothing to club with.
  Requirements are a filter, by the client's own check. Her stat points
  are Maxroll's (Vitality to level 10, strength with those of 11 to 13);
  until 2026-11-15 strength went from 10 to 15 at level 4, for armour.
  What is better goes on before a town visit sells it, and in the field
  when nothing is near: hers and her Rogue's alike, looked at every
  second and a half between fights (the maintainer, 2026-11-15: "we
  should always be doing it ASAP just so we don't have to think about
  'gear being saved'"). So that a find can be read where she stands, she
  keeps a tome of identify: bought last of all in a restock, out of gold
  above a restock, once it and two scrolls can be paid for, and filled the
  same way ("we would buy the identify tome only if we intend to carry
  more than 1 scroll"); with less she takes the single scroll as before.
  Her Rogue's gold comes before any of it ("we can put merc gold first
  before identify scrolls, since the merc needs to stay alive as much as
  possible to level with us"): twice what bringing her back costs is
  kept out of what scrolls may take, and the smith's money while a slot
  of hers is empty.
  With her pack full and what sells for 340 gold or more in it, she
  portals to town, sells and comes back ("if we run out of pack space,
  then we do the equip/sell loop and then continue what we're doing"). What is picked up to be weighed goes by quality
  against what the slot holds (the maintainer's rule): unique, set and
  rare together (a good rare can beat a bad unique, and all three nearly
  always beat magic), then magic, each when everything it would take the
  place of is its like or less. That is for what is not yet read; an item
  already known where it lies (anything plain) is weighed there and then,
  and picked up only if putting it on would be a gain (by quality alone a
  sorceress with a hand free picked up a short bow). Gear she carries and
  will not wear is sold for whatever it fetches: what came off, what was
  read and found wanting. So more picked up is more gold as well. Finds are
  read with scrolls of identify in town, as many as she can pay for after
  her restock; the rest are sold unread. Charms go in no slot and are for
  sale: the pack space is worth more than they are. Anything she wears
  that is down to a third of its durability is mended at Charsi's on the
  next town visit, after Akara's business. Nothing is bought for
  wearing yet. Not yet tried in a live game.
- **Skill choice is for damage now,** not mana efficiency. Compare damage per
  cast. Frost Nova only when unchilled, chillable monsters are close enough to
  matter. Static Field when its percentage damage across the monsters in range
  beats the best bolt. Never fall back to a one-point skill as the main attack.
- **Gold like a goblin.** Pick up gold, staves, wands and scepters of any
  quality (their staff mods sell well, unless the item type is class-only),
  small magic items, and runes. Open chests, urns, corpses and the like when
  they can be reached, but only while she is broke (short of the gold for a
  full restock, stash included): after that each one is a stop for nothing. Farm the Forgotten Tower (Countess) for gold, experience
  and runes. What is picked up only to be sold must fetch 60 gold for
  each pack cell it takes: a mana potion costs 60 and takes a cell, so
  what she carries sells evenly for the potions that would lie in its
  place (the maintainer, 2026-11-15: "the 60 per cell can stay, since
  that's how much mana potions cost"; "just drop the 120 minimum
  overall"). Until then nothing under 120 gold was picked up, whatever
  its size. What stacks (javelins, throwing knives) is judged by what a
  full stack of it sells for ("their 'max stack value' instead of the
  current value"). One run that day reached Andariel's level with 23 gold and an
  empty belt after twenty trips to town, and was given up there ("she
  kinda became broke before she got there, so we might have to have her
  pick up more items to sell").
- **Stash the gold.** A death drops the gold carried, but vendors can spend
  stash gold, so the bot deposits everything after selling.
- **No stamina potions are bought** (the maintainer, 2026-11-15: "don't buy
  stamina potions, we don't really need them"). Those found are kept, up to
  four, and drunk. Bought four a visit they were 475 gold of the 4,300 a
  fresh run spent in its first 29 minutes, against 3,600 of loot sold: a
  run without a lucky staff (three Short Staves and a Scepter were 9,800
  of the 13,100 the one finished run sold by then) is short by about that
  much, and two fresh runs in a row were given up broke at level 5 and 6.
- **Potions ahead of need, and no elites meanwhile** (the maintainer,
  2026-11-15, watching her "run face first into some elites while her
  health is low": "she should probably potion proactively, let's raise the
  minimum potion threshold to half of the potion's full healing value, and
  let her avoid engaging elite monsters when a potion is still doing
  work"). A healing potion is drunk once she lacks half of what it heals
  (15 life for a minor one), counting what a potion already at work will
  still restore; a rejuvenation still waits until all of it would be
  used. Until then she drank only when she lacked the whole dose. While a
  healing potion is at work in her (hurt, with the game's state for one),
  an elite and its minions are not picked as a target unless within 4.5
  subtiles, and in a fight with one she takes no step toward it: she
  casts from where she stands and steps away as ever. A boss is not put
  off.
- **Survival.** Drink a healing potion as above; use mana potions, then
  rejuvenations, for mana. Never drink in town; visit the healer instead. Chicken
  (save and exit) at 15–25% life depending on the crowd. On a sudden loss
  she leaves only when another two seconds like the last two would kill
  her: she has lost in them as much as she has left (the maintainer,
  2026-11-15: "I don't know why the bot is chickening so much, I can do it
  without chickening every time"). Until then two rules left sooner (a
  third of her life lost in two seconds ending under four tenths; any loss
  that, repeated, would end under 15%): over that day's runs they were 198
  of 206 chickens, against one death, the second firing at 43% of her life
  on average after a fall of 35%. Not yet known: what it costs in deaths.
- **Don't walk in under-levelled.** A build's `enter_gap` is how far an area's
  monsters may out-level the character (one level for the sorceress). Below
  that the bot levels up nearby instead of pushing on: at two levels behind,
  nearly every pack in the Barracks and the Catacombs forced an emergency portal
  or a chicken, and each chicken re-walks from the last waypoint. Where she
  may walk in she may also level: with a narrower farming bound she entered
  the Barracks, found the Jail gated, and walked back out to farm lower.
- **Where to level is the optimizer's choice** (`lib/leveling.lua`), among
  every area of the act: experience per point of damage her element gets
  through, spawn density, what was measured there at her level, and the way
  there. The way is one jump from the nearest waypoint of the act, whether
  she has it or not, plus the walk on, charged once in time against the stay
  it buys; a waypoint she lacks is fetched on foot when the choice hangs on
  it. Nothing but pay and the way enters the score: no bonus for lying on
  the route or anything else (the maintainer's rule), and a kill costs at
  least one cast, so that overkill is not counted as pay (by damage alone
  the Blood Moor out-scored the crypts at level 3, and she spent nine
  minutes there for a level). By this reckoning the Burial Grounds' crypts pay best to level 7 and
  the Tower's cellars from 8 to 12, the choice speedrunners made by hand.
  Reckoned from the waypoints she had, with a flat discount per level
  walked, she stayed in the crypts beside the Cold Plains at level 8. With
  a game's best areas cleared she takes a new game when that pays more
  with its cost counted: everything back, from town, and one more hop of
  travel for leaving and loading. What was measured sets the scale of the
  estimates only where something was gained: two stays in the Tower's
  cellars at level 6 that gained nothing made every area of the act worth
  0.0, and she levelled from 6 to 7 in the Blood Moor, the first on the
  list (2026-11-15).
- **One evaluation, trickling down.** For builds with `follow_pay` the
  question "what is she doing?" is answered in one place (`objective` in
  `game/act1.lua`) from the character alone, and held until its area is
  cleared or she gains a level. The planner asks there; the states below it
  carry the answer out and do not decide for themselves. Rules that each
  worked it out from where she stood sent her back and forth between two
  waypoints four times in a day (the Barracks, the Catacombs waypoint, the
  Monastery Gate, the Black Marsh and the Cold Plains). When a rule seems
  to be needed, it belongs in that evaluation, not beside it.
- **Broke mode.** Her means are part of that evaluation. With fewer than
  two mana doses in hand or within her gold she is poor until she can pay
  for six. Being poor changes how she fights, not where she goes (the
  maintainer, 2026-11-14: "broke mode is more of a mindset for me than a
  specific farm, and I don't even consider monster levels differently";
  "I never go out of my way to farm money, I always do it as I level or
  progress"): she opens chests and keeps what drops, the staff always
  comes before a restock, and her last two mana potions are kept for
  elites. Until that day the choice of area was also held to monsters at
  least five levels under her (level 3 at the least); not yet tried
  without that in a full run. What she carries that sells counts
  as her means: once it would pay for the six, selling it is what she does
  next (counting gold alone, she searched the Blood Moor for ten minutes
  with 51 gold and two thousand in staves on her back). Out of mana and broke with town
  far, she fights on with the staff, wherever she is, before the game is
  given up. Sent to the Tower with 69 gold she arrived
  dry, left the game, and did the same in the next one.
- **Progression.** Once an area of the next act pays more than anything a
  fresh game of this act offers, the act boss is the objective and stays
  it until dead (the maintainer's rule). From then on she is at one
  player, for good: the level she makes up after chickens on the way
  included (the maintainer, 2026-11-15: "when we're in 'progression mode'
  we should probably always have it on players 1... just so we have the
  easiest chance of making progress"; until then those stretches went
  back to what her gold paid for, which was an oversight). A boss is
  fought as soon as she stands on its level. Two chickens on the way to
  the boss put it off until her next level, and she levels where it pays
  meanwhile: at level 11 nine in a row went to the elite Afflicted by the
  stairs to Andariel.
- **When to level** is an experiment in progress (2026-11-12). With
  `follow_pay` in the build (the sorceress has it) nothing is gated by
  level: after the Den she is always where a kill pays best, and falling
  pay in out-levelled areas is what moves her on; a boss is fought as soon
  as she stands on its level. Without it she walks on while the next area's
  monsters are within `enter_gap` of her and asks the optimizer where to
  make up the difference. One run each so far: following the pay she was
  level 10 after an hour and had not left the Tower; the margin with the
  hand-written Tower preparation at eight players had reached level 12 and
  Andariel's level. The Tower preparation (`tower_prep`, the strategy
  network) is switched off while the optimizer is tried in its place.
- **One player after the Den** (the maintainer, 2026-11-15, after a day of
  the rule below: "I think the players settings are just not working for
  us, let's make it fixed to players 1"). The sorceress build's `players`
  is 1: after the Den the count is that whatever her gold. That day she
  met the Tower's champion packs at four players. The Blood Moor on the
  way out in the opening is at one as well ("let's pin that to players 1
  also"; it was eight, for an early level 2 and more drops): she is at one
  player from the first game on. What follows is the count by gold, which
  a build without `players` still gets.
- **Players by gold.** After the Den the players setting follows her gold
  (stash included) by what a monster's life is at that count, (X + 1) / 2
  times its life at one player: X players once she could pay for that many
  restocks. One player with less than a restock and a half, one more for
  each half restock after, eight from four and a half (the maintainer,
  2026-11-15: "4.5 restocks for players 8 instead of 8 restocks", "to
  match monster HP"; until then it was one more for each whole restock,
  eight from seven). The reasoning is the maintainer's:
  more players is more experience per monster for the same mana per point
  of it, and more potions on the way. It is kept at all times, on the way
  as well as where she levels (what she kills while travelling pays the
  same, and a level has spawned by the time a count set on arrival would
  apply); only Andariel's level and the one before it are entered at one
  player. Each emergency portal or
  chicken out of such a stint takes one player off, while she is that
  level, in every area whose monsters are at least as high as those that
  caused it: the monsters she left keep the life they spawned with, but
  what spawns next is lighter.
- **The Tower pays for the monastery.** Until the Barracks a sorceress cannot
  afford the mana potions her kills cost; the Countess and her cellars give
  the first gold and levels. Skipping them with a three-level gate reached
  the Barracks four minutes sooner at level 6, broke, and left the game seven
  times in five minutes.
- **A way home before potions.** The first 100 gold of any town visit buys
  a town portal scroll, before the Den as after it (the maintainer's rule):
  without one every restock is a new game and the walk back from the last
  waypoint, or three minutes on foot out of the Den and back. Left out
  before the Den, she came home through a portal with 1,141 gold, bought
  sixteen potions and went back with no scroll for the next time. A portal
  trip returns through its portal even when the visit could not buy the
  full reserve.
- **Out of mana among weak monsters, use the staff.** Mana comes back slowly
  without potions, and a town trip costs more than a few blows. In areas
  whose monsters are level two at most (the Moor, the Den, the Cold Plains)
  a dry sorceress clubs what dies in a few swings and hurts little, judged
  by what the fight costs against her life and the healing potions in her
  belt (life alone at first, to save their gold: then she stood off the
  last of the Den for ten minutes at 56% life with three potions unused,
  too healthy to drink one and too hurt to go in); what
  hits hard or takes many blows is still kited, and with a scroll and the
  gold for potions she restocks instead. Deeper in, monsters hit too hard
  for a staff to pay.
- **Ration mana.** Where the staff is allowed and she has fewer than four
  mana potions, one or two monsters that die in five blows and will not
  hurt her much meanwhile are clubbed; three or more together, and
  whatever the staff cannot deal with, get the spell (the maintainer, on
  how runners clear the Den: melee what can reliably be meleed, and "use
  melee more often unless we're sure charged bolt can hit multiple
  monsters"). In the Den that holds whatever her pool, short of nine
  tenths, until its elite pack is dead; elsewhere only below six tenths of the
  pool, which fills by itself. Cast at everything, a new character's pool
  was gone in ten casts and half of each Den clear was fought without it.
  The staff is the slower way all the same: clubbing and the walking up
  to it were over half of the clears where she rationed, and the fastest
  clears on record are those with seven to ten mana potions and no staff.
- **Cast from where the volley lands.** Charged Bolt fans out, and what
  reaches one target is measured, not assumed (`LANDING` in
  `lib/neural_combat`): each cast is logged with its distance and the
  life the client shows on its target (`shot:` lines), and over 313 casts
  in five Den clears a cast from three to five subtiles took 5.3 to 6.1
  off a target that had more to lose, of a volley of about 14; from five
  to six 4.5; from six to eight and a half about 2; from farther 0.7.
  Reckoned from the fan's width alone, the far casts came out two to five
  times too high, and half her casts in the Den were made from six
  subtiles or more: a far volley was taken to kill a Fallen where it
  stood. So: a volley that would put less than a fifth of itself on the
  nearest monster in its fan (from about six and a half subtiles) is not
  cast unless what arrives would kill; from there she closes or uses a
  single bolt. While the nearest monster in the fan is more than about
  four subtiles off and there is a safe step closer, she takes the step
  first; after two casts that took nothing off the target she closes to
  point-blank (the maintainer: on one player the bolt one-shots almost
  every normal monster, "it's like a very random machinegun"; "when I see
  that I'm missing with charged bolt I'll immediately reposition"; of
  Corpsefire: "kiting and the right amount of mana is enough for me every
  time"). With the measured share in place ten Den clears in a row were
  credited between 4:28 and 5:51 (two batches of five: 4:43 and 5:18 on
  average) with none lost and no chicken, the pack met with 25 to 38 of
  her 37 to 43 mana in hand; the batches before them that day averaged
  5:05 to 6:25, each with a run of six to nine minutes or a chicken.
  From five to six subtiles the later batches measured 2.7 a cast, not
  4.5: the curve may fall sooner than it is drawn. The measured share is
  for one target. Into a pack a far volley lands on something (twelve
  sent at Corpsefire from nine subtiles killed the five zombies standing
  between), and what connects with a pack is reckoned by the fan's width
  as it was before: reckoned by the single-target share, her casts in
  two full runs fell from four tenths of her choices to under a quarter,
  she walked up to the Tower's packs instead, and chickens there went
  from three a run to six and eight. The rule against casting from where
  next to nothing lands is for a monster alone.
- **As close as she can cast from and not be struck for it** (the
  maintainer, 2026-11-14: "for charged bolt closer is always better for
  damage, so just balance damage against safety"; "get as close as we
  can considering the melee range and travel speed of monsters"). From
  what she can step away from: its reach and what it covers while one
  cast is made (5.15 subtiles from a zombie; 5.6 until then, with a
  moment added for her feet). What keeps up with her is cast at as it
  comes. How long a monster's blow takes to land once it is in reach is
  not read from the game; with it she could stand nearer still.
- **No step back from what costs her next to nothing.** A step back is
  offered when standing where she is would cost her 3% of her life or
  more, and she does not walk nearer while a step away is being made.
  With any cost at all enough, eight subtiles from one monster and with
  no cast worth making from there, she stepped a subtile nearer and a
  subtile back, tick about, across the line between two Crypt rooms: 417
  times in one stay, without a cast or a kill.
- **Speeds are measured, in subtiles a second** (2026-11-14; the
  harness's `motion:` and `pace:` lines). She walks at 9.4 and runs at
  14.1. A monster covers 1.17 for each unit of its MonStats Velocity or
  Run: a zombie 3.5, a Devilkin Shaman or a Bone Archer 5.9, a Devilkin,
  a Dark One, an Afflicted or a Wraith 7.0, a Death Clan 9.4, Andariel
  9.4, a Black Rogue 8 walking and about 14 running. Until then the
  policy took her own pace as 6 and a monster's as its table figure, so
  that anything at half her running pace "kept up with her" and was not
  stepped away from. What is shed by a step and what is not are now
  shares of her pace at the moment (four tenths and less; 85 hundredths
  and more), running or, out of stamina, walking, and the step back may
  be eight subtiles: from what moves at half her pace, a cast from seven
  and a step of eight keep it off her. In four runs of fifteen minutes
  from a level 9 checkpoint this alone changed nothing that could be
  told from chance (emergency portals 11 a run against 6 to 10 before,
  chickens 2.2 against 3.5).
- **Out before they are round her.** With less than 200 degrees around
  her free of what can reach her and a step open through the gap, no
  cast is offered but Frost Nova: she steps out first (the maintainer:
  "we back off to prevent being surrounded, not in response to it";
  watching her in the Barracks at six players: "I've seen her let
  enemies get too close and they cut off her escape routes"). Charged in
  full for staying, a cast had still outscored the step until a third of
  her life was at stake.
- **What shoots may also strike.** MonStats cannot tell an Afflicted from
  an archer: both read "no melee attack, shoots" (the flags are logged
  for every class met). So in the fight's arithmetic every shooter costs
  a shooter's share wherever she stands and a melee monster's when it is
  near, counts for whether she is being surrounded, is stepped back
  from, and is not walked up to as "what stands off" (the maintainer:
  "if we can't figure out how properly differentiate, then we can treat
  all monsters as possible melee/ranged hybrids and build around that").
  The rules for slipping past shooters no longer cover the Afflicted,
  the Tainted and their kin, named in `value.lua` because the tables do
  not name them: 33 of 40 chickens in twelve checkpoint runs were among
  their packs. They are judged like any monster: fought if they pay,
  gone around if not, fought when upon her or in her way. Not yet shown
  to help: the four runs after it had 8 emergency portals and 4.2
  chickens a run. What is left is mostly elite packs of that family met
  at level 10, where no spot within a step costs less than staying.
  Five Den clears with all of this in were credited between 4:28 and
  5:24 (4:52 on average), none lost.
- **What stands in her way is fought** (the maintainer, 2026-11-14:
  "she's not fighting monsters that are blocking her way while
  travelling (Afflicted type monsters in a doorway)"). On the route
  between levels a monster ahead of her within nine subtiles and two to
  a side of the line she walks is fought before she walks into it,
  whatever it pays and whether or not it shoots, and the six seconds she
  keeps to her route across a shooter's ground do not apply while one
  stands there.
- **Ways out are rated by what they cost her** (the maintainer,
  2026-11-15, watching her among the Tainted: "it's just straight up
  disqualifying small escape routes because they're within the range of
  another weaker monster... we should attempt to rate risk and take the
  lowest risk instead of just using hard rules"). `map.safe_spot` with
  `risk` works on a map of the life she would lose a second on each
  subtile, sixty subtiles each way around her (twenty-four tiles across;
  it was twenty-four subtiles each way for the runs counted below): every
  monster's blows from contact out to
  as far as it gets while she makes one cast (a Tainted: whole to 3.5
  subtiles, gone at 7.35, which is what was measured among them: 5% of
  her life a second under 4.5 subtiles, 0.8% from 6 to 8), each missile
  in flight along its line for what it would take, ground fire as a rate
  under it (assumed a quarter of her life a second; none burned in
  twenty-three runs to measure). What only shoots has no footprint. A
  route costs what she loses walking it and a spot that plus standing
  there for the rest of four seconds; staying is the same sum. Nothing
  about a monster is closed ground but its own body. Until then a monster
  counted one whatever it was and closed the ground within a subtile and
  a half of it, and "surrounded" was any monster within nine subtiles on
  each side; that now leaves out what would take under 3% of her life.
  Five checkpoint runs: 5.2 emergency portals and 1.8 chickens a run
  against 6 to 11 and 2.2 to 4.8 before the day's changes, inside what
  such runs vary by.
- **Where she casts from, as a trade: built, and off.** `map.safe_spot`
  with a volley and targets rates each spot by the damage one cast lands
  from it, as many times as her spendable life and her mana pay for
  between them (the maintainer: "how much damage could I theoretically do
  until my ehp is depleted"; "treat everything as the most efficient
  trade"). The build's `trade` switches it on. Off: in five runs she
  killed 50 a run against 68 and made 164 casts against 252, for as many
  emergencies; six in ten of the steps it took were for the same or less
  damage at a lower cost. With mana for fifty casts any cost outweighs a
  quarter second's walk: the seconds a spot costs are not in the measure
  yet.
- **A volley's paths are known before the cast** (`lib/bolts`; the
  maintainer: "each bolt from charged bolt travels the same path as the
  last cast, but each sibling bolt takes a different path"; "if you can
  actually predict where the bolts will go so they can all hit, that
  would be more precise"). Nothing fans out at the caster: every bolt
  starts on her own subtile, the volley takes one of eight directions
  toward the target, and each bolt then steps two subtiles at a time,
  straight on or 45 degrees to a side, by a seed that is the target's x
  coordinate plus the bolt's number (Game.exe 0x5C9300, 0x5C9290,
  0x67A240). So about a third of a volley ends on one target however
  near she stands, unless the spot is chosen: the policy works a volley
  out from where she stands and from the spots within three subtiles,
  counts a bolt for the first monster it meets, and takes the step
  (`aim` in the log) when a spot lands at least one bolt more; a volley
  worked out to end on nothing is not cast. How near a bolt must pass
  (one subtile) and how far it lives (seven) are fitted, not read: over
  139 casts a volley predicted to miss took 0.13 of a bolt's damage, one
  bolt predicted 1.1, two 1.5, three or more 1.8, and from six subtiles
  on nothing arrived whatever was predicted. Predicted bolts are counted
  at three quarters. It is switched off (`aim_bolts` in the sorceress
  build): side by side on the same code, five Den clears each, she was
  credited at 5:13 on average with it and 5:01 without, every run clean
  in both. Without it a volley is reckoned by the measured share alone
  (the bullet above).
- **What is left hurt heals, an elite excepted.** Every monster heals
  MonStats.txt's DamageRegen in 4096ths of its life each frame (a zombie:
  whole again in 80 seconds); a unique or a champion itself heals nothing,
  its minions do (`value.regen`, `monster_info`'s `regen`; the code is at
  0x573CB0, 0x5A6920 and 0x5A0DC0). An elite's life is its kind's raised
  by MonUMod.txt's figure: twice for a minion, four times for a unique in
  normal (`value.life`; a minion had been counted as an ordinary monster).
  Corpsefire has 38 life and 20% lightning resistance and his five
  zombies 19 each: about 140 in all against her 11 casts of about 14 at
  level 3, so the pack takes a pool and a potion even played well. A
  stand-off costs what the minions heal meanwhile, and casts dripped at
  one as the pool refills can come no faster than it heals: one run
  stood for four minutes that way. A rule that sent her back in with
  what the rest of the pack "should" take was tried for one batch and
  withdrawn: it assumed the damage stays.
- **Attack and avoid at once** (the maintainer, 2026-11-14: "the secret
  is being able to attack and avoid damage at the same time while gauging
  risk so we know when to commit and when to skip"; "we can accept lower
  anticipated incoming dps in exchange for higher outgoing dps, and
  that's where we save time"). With a way out and a spell in hand, what a
  spot costs her is reckoned by when each monster can be upon her: one
  already in contact costs what standing there costs; a slow one (walking
  at half her pace or less: zombies) that cannot arrive before the cast
  is made costs nothing, because a step sheds it; one that keeps up with
  her costs as before. So she casts from about four subtiles and takes a
  short step back when they close (`kite` in the log): straight back, or
  to a side, never toward a wall. She steps out before she is surrounded,
  not after: when less than 200 degrees around her are free of monsters
  that can reach her, staying is charged in full and the step goes out
  through the middle of what is open ("it doesn't have to back off any
  time there's more than one monster"). Charged for one strike's seconds
  alone, contact with anything slow was three times cheaper than before:
  she cast at Corpsefire's pack from three subtiles and lost a third of
  her life in two seconds.
- **An elite pack is fought from range.** No staff against an elite, its
  minions or anything beside them while she has a cast in her pool or a
  potion she may drink (dry in the Den at 59% life she clubbed the zombies
  around Corpsefire, drank three potions in ten seconds and left the
  game). Dry, its minions may be clubbed, each blow charged what the
  whole pack takes from her while the staff kills that one; the elite
  itself never (Corpsefire took a seventh of her life with each blow;
  the maintainer, watching her club him: "he's too strong for that").
  The Den's pack, found with less than ten casts in hand, is left
  where it stands and the rest cleared first; with nothing else left it
  is next, with what she has. Until 2026-11-14 she stood off first until
  her pool had filled: 75 seconds once, with a cast in hand, to kill one
  minion of 19 life (the maintainer, watching: "that's a huge problem").
  Hers and out of its sight, she walks back to where it was (left to the
  search she toured the last scraps of the Den for four minutes with a
  full pool).
- **In a fight she casts or strikes; she never waits for her pool** (the
  maintainer, 2026-11-14: "she should never wait to regen anything... if
  she's out of mana and meleeing is risky that's essentially a fail
  mode"; "we're always casting or meleeing in combat mode, if we can't do
  either we need to restock, and if we can't restock, then we abort").
  In order: a cast; the staff, if the policy will take that fight; her
  last mana potions, whatever they were kept for; a town portal scroll to
  town, where the healer is free and potions are bought if she can pay
  ("via TP scroll (not walking, waste of time!)"; with only the scroll,
  "an okay last resort"); and with no scroll the run has failed: she
  logs `act1: ABORT` with what she had and what stood around her, sets
  `act1.abort` in the store and leaves the game. Whoever runs her looks
  at an abort before running anything else (the harness ends the batch).
  The policy counts two seconds of having no cast, nothing to drink and
  no blow it will strike (`combat:stuck`): a step back and the walk up
  to a swing are not it. Without a scroll the staff may always be tried,
  wherever she is. The first abort (the Den, Corpsefire and two minions
  left, 1 mana, 39 gold) followed six volleys sent at Corpsefire from
  eight to ten subtiles with her last 21 mana, a minion standing nearer
  in the same direction (such volleys do land on what stands between: in
  another run they killed his five minions). Hurt with nothing to drink
  it is the same: a scroll, or a walk home from within a screen or so of
  town (its level the next one, its edge within 50 subtiles), or the run
  has failed ("we should never choose to walk back to town if we're not
  within a screen or so of town, that would be a failure mode"). Once
  the rest of the Den is searched its pack is never put off again:
  noted afresh after it moved, it was, and she wandered three minutes
  while her pool came back.
- **A step away is finished before she attacks again.** A cast roots her
  for half a second: choosing the step, then a cast, then the step, tick
  about, she stood two to four subtiles from one of Corpsefire's zombies
  with a full pool and went from 87% of her life to a chicken in seven
  seconds. Once a step away is chosen no attack is offered until it is
  made (0.7 seconds at most, and only while there is a way out). With
  that, ten Den clears in a row were clean (4:11 to 6:04, 5:07 on
  average); the five batches before it, after the stand-off went, had a
  chicken, an emergency portal or a walk home in about one run in
  three.
- **An elite's blow is reckoned by the game's own rules** (`value.elite_blow`;
  the maintainer, watching her club Corpsefire: "we're not estimating
  incoming damage properly for risk assessment"). A unique, a superunique
  and its minions are three levels above their kind and a champion two;
  a champion's and an Extra Strong elite's blow is raised by the
  percentage in MonUMod.txt; Spectral Hit adds an elemental amount by
  the monster's level (the code for all of that is in Game.exe and the
  figures are read from the client's tables, see `scripts/README.md`).
  Fire, Lightning and Cold Enchanted are taken to add as Spectral Hit
  does and a Cursed elite to hit twice as hard: neither has been read
  from the binary. Reckoned as the table's blow times two, Corpsefire
  came out at a fifth of what he did; by the rules he is 8.3 a blow (5.0
  and 3.3 of Spectral Hit), where 8 to 9 were seen, and his minions carry
  the modifier too. What a monster does with a spell or a missile is
  still not in the estimate.
- **Shamans first, hurt or not** (the maintainer's rule: it saves killing
  their Fallen twice). One in sight and in reach of the fight is the
  target ahead of the Fallen around it; only a monster within 3.5 subtiles
  that is no Fallen comes before it. One she cannot land a volley on
  from where she stands is reached through what is in her way: whatever
  is upon her or on the line to it, nearest first, Fallen included (the
  maintainer: "I'll essentially clear a path toward the monster and
  kill"). With every Fallen passed over she walked at a shaman eleven
  subtiles off, across ground the game refused her, while six of them
  took her from 71% of her life to a chicken. The rule had been kept for when she
  had nine tenths of her life, and she drinks at seven. MonStats `threat`
  (ten for most of Act 1, twelve for a Fallen Shaman) scales every
  target's priority as well. One she can see and not reach is given up
  after five seconds; dodging its fireballs does not start that count
  again.
- **The last mana potions are for elites,** while she is poor (the
  maintainer: "in normal we basically need to reserve enough mana potions
  to kill elites, since they drop a lot of potions (it's basically a net
  zero)"). Without the gold for a scroll and six potions, her last two
  are drunk only in a fight with an elite, its company or a boss; with
  only those she counts as out of potions. With that gold she drinks what
  she has.
- **A trip to town is for stocking up, never for the pool alone** (the
  maintainer: "I never portal to town just to refill mana... I'd rather
  melee with my staff"; "if we have money to stock up potions it's better
  to restock than melee"). Where the staff will do (monsters of level two
  at most), running dry sends her to town only with the gold for a scroll
  and six potions. With the gold for two she had left the Den twice in
  one clear, half a minute each, and come back with a full pool and
  nothing in her belt: the first hundred of each visit was the next
  scroll. The trip is by scroll: she does not walk to town for mana, from
  the Blood Moor or anywhere (see the rule above for when she has no
  cast and will not strike).
- **A town heal is for progression; levelling, a new game is the heal**
  (the maintainer, 2026-11-15: "let's stop doing 'town heals' unless we're
  in progression mode... normal leveling likely does better from just
  starting a fresh game"). `bot.town_heals` says where a trip to town for
  her life is still made: with the act boss the objective, in a boss
  fight (Andariel, the Countess, Blood Raven: a new game gives a boss her
  life back) and until the Den is done (a new game undoes the clear).
  Anywhere else the emergency portal on rapid loss of life is not taken:
  she fights on with her potions and the chicken rules decide when to
  leave, since leaving the game takes no cast and nothing has to be done
  early. Hurt (under half her life) with nothing to drink she takes a new
  game at once, scroll or no scroll, and the abort for that case is left
  to where town heals are. Trips to town to restock (dry with the gold
  for it, a full pack to sell) are as before. A fresh run that day made
  two emergency portals into the same Blood Clan in a Tower cellar and
  came back the second time with no healing potion, no scroll and 6 gold.
  Not yet measured against the portals it replaces.
- **Out of mana on the way, keep moving.** Leaving the game for mana cost the
  whole walk again, several times over. A dry traveller runs past what she
  cannot fight (`combat:dry`) and goes to town only when a scroll and the gold
  for potions are both there.
- **Bosses.** Andariel hits for three to four times her table damage, and
  does not heal while we are in town; her hall holds shooters and a
  shaman. (That she "runs faster than we do, 11 subtiles a second against
  9" was wrong, and the rules below were built on it: measured on
  2026-11-14 she moves at 9.4 subtiles a second, the pace the sorceress
  walks at, against 14.1 running. The maintainer, watching: "she should
  never be that close to andariel to get hit by her". Fighting her from
  out of her reach is not written yet.) So: her company is
  fought first, all of it she can fight, and the boss last (the maintainer,
  2026-11-15: "they tend to trap us while we're fighting the boss making
  kiting the boss impossible"; offered together with her by the usual
  target choice, she was aimed at with company still about every time);
  and a boss left for last (`combat.boss_last`) is not in what Static
  Field is reckoned on until she is alone, though it strikes her as well
  ("we want to exclude her from static field calculations until she's
  alone"; left out of every reckoning of damage, as it stood for an hour,
  was "too far": Nova, Frost Nova and what a volley lands beside its
  target count her as ever. "We can't go for the boss kill at the risk
  of getting surrounded and dying right after we kill her"; no rule turns
  on the boss for being nearly dead: "that's when our safety falls
  apart". With her counted, eleven
  Static Fields "at" a minion took 72% of Andariel's life from inside her
  reach with her company still about, and the sorceress died there);
  she is met back along the way in,
  not in her hall; she is struck with Static Field when she arrives and left
  again, or simply stood up to when the arithmetic says the fight is won
  (the README's two plans, for bosses only: against packs they caused every
  sudden loss of life in a run); and the potion reserve is
  topped up on the way in, never once the fight is on. Each engagement takes
  15 to 30% of her life, and what keeps the fight short is not losing that:
  a chicken is a new game and her life back, a town trip is not. So the
  chicken waits for the boss threshold while the emergency portal is being
  opened too (forgetting that left the game a third of a second after the
  portal was decided, twice); below half life with potions not keeping up
  she goes to town instead of sliding to a chicken (Andariel was at 17%);
  mana is drunk ahead while the boss is in sight; and a boss left with her
  company in sight is rejoined on foot from the Catacombs waypoint, because
  they gather at the portal (68% of a full life in two seconds on the way
  back in, with Andariel at 25%). No rule waits because a boss is nearly
  dead (the maintainer, 2026-11-15: "if andy is at 2% then I have no idea
  why we didn't just try to town heal and finish the fight"; "we shouldn't
  need a last ditch anything, it's not safe"): out of potions under half
  her life she goes to town and comes back, whatever the boss has left.
  Until then a boss with less of her life left than we had of ours was
  "finished rather than left", and one with a tenth left through
  everything but the lowest chicken (twice in one run a chicken at 8% had
  given it all back): with Andariel under 1% for some twenty-five seconds,
  her company being fought first and no healing potion left, she stood at
  45% of her life, was at 22% a moment later and dead the next. Tried and
  withdrawn:
  a Rogue hired with gold and left to herself (dead in every fight, and
  each hire is a new game); see the Rogue below for what replaced it.
  Clearing the way to her was withdrawn once (the elite Afflicted by the
  stairs ended five games in a row) and is back by the maintainer's word
  (2026-11-15), as the boss-level rule above.
- **The Rogue is hired, not earned** (the maintainer, 2026-11-15, after a
  day of the quest below: "no point, just remove the blood raven
  requirement and level until kashya organically offers a merc without
  the quest, then hire a cold merc and it's business as usual"). From the
  build's `hireling` level (8, when Kashya hires them out without the
  quest) she hires a Rogue who shoots cold, when the gold to spare pays
  for one (above a restock, and above what is kept for the staff), and one
  who lies dead is brought back, not replaced. `blood_raven` in the build
  is nil; the quest's code stays for a build that sets it. What follows
  is how the quest went while it was required.
- **Blood Raven, for the Rogue** (the maintainer, 2026-11-15: "her
  non-lightning damage could really help smooth out our runs, especially
  against the big head monsters"). With the Den done and at the build's
  `blood_raven` level (5: "we end up doing crypts until 5, then we should
  do blood raven at 5, it's right there"; "she should be doing it before
  she attempts tower"; at 6 she had gone to the Tower at 5, come back for
  Blood Raven and gone to the Tower again) she goes to the Burial Grounds
  by the Cold
  Plains waypoint and kills Blood Raven at one player: 113 life, half her
  lightning resisted, forty seconds and five mana potions the first time.
  A fight with her that sends the sorceress to town twice at one level
  is put off until the next, as one that ends in two chickens is. And
  what shoots is not waited for: with a spell in hand, nothing to cast
  from where she stands and a walk up on offer, standing there is not
  among her choices ("she should never wait to regen anything"; of
  shooters, "I'll dodge and advance on them at the same time"). At level
  5, the first run with the quest there, one lost fight marked Blood
  Raven three times as dangerous for the session, the walk up then
  scored below waiting every time, and she stood nine subtiles off with
  a full pool for eleven minutes, three trips to town and 800 gold.
  Blood Raven raises the dead for as long as she lives, so she is the
  target as a shaman is, not last as a boss is. Only from next door on
  foot; from farther the quest waits for town. Dead, the game is left,
  the next starts beside Kashya, and she gives the Rogue. A Rogue who
  shoots fire is changed at once for one who shoots cold ("it will do the
  best against monsters that we're going to struggle against, and slow
  down bosses like Andariel"): `town.hire_offers()` and
  `town.mercenary()` give each hireling's skills, from the row of
  Hireling.txt the game rolls her from.
- **The Rogue is kept alive and geared, out of liquid gold only.** What
  may be spent on a hireling is the gold above a restock, never the
  restock itself (the maintainer: "anything regarding mercenaries, we
  need to consider only the liquid funds we have"). Hurt below six tenths
  of her life she is given a healing potion from the belt, one every
  three seconds at most, the last one staying the sorceress's: without
  any she fell two minutes into her first fifteen and was gone for the
  rest; with them she stood through whole runs. Dead, she is brought back
  by Kashya on the next visit to town (the client holds only that there
  is one to bring back and the price: `town.dead_mercenary()`). Her gear
  is weighed item against item in each of her three slots (a bow, a body
  armour, a helm), by the sorceress's order with attack speed where cast
  rate is: the weapon's blow, levels to all skills, attack speed, life,
  resistances, hit recovery, defence. She wears what the sorceress
  carries and will not wear herself: that is how her gear gets better,
  as loot comes. Charsi is only for filling a slot that is empty (the
  maintainer: "the charsi shopping is just a one time deal... it's just
  to fill the slots once and then rest of gearing should happen
  organically as we get loot"): the bow first, then whichever of the
  armour and the helm adds more to her effective life, then the other
  with what is left ("she should attempt to buy weapon first and then
  armor or helm based on whatever gives the higher EHP gains"), all at
  one visit to the counter. The armour and the helm bought are the ones
  that add the most effective life for the gold ("not the cheapest, but
  the most efficiently priced EHP gain per item"; the best on the shelf
  had been a magic armour at 2,079 gold, taken for its hit recovery), and
  between pieces that add none, the most defence for the gold. The bow is
  the one that hits hardest of those she can pay for, the cheaper of two
  that hit alike ("whatever bow gives the most damage, with tie-breakers
  being cost"). A new Rogue wears nothing (her bow is her
  own). Poisoned, she is handed an antidote from the pack. Antidotes
  are bought only once Andariel is the objective (the maintainer:
  "we should only buy antidotes when we're trying to progression kill
  andy, otherwise poison really isn't an issue"): two for the sorceress,
  four with a Rogue; before that none are kept, and any she holds are
  sold. Bought from level 1, four cost a new character 160 gold at level
  4 and she went on with 1 gold and no scroll. Things are picked up for her as for the
  sorceress ("we'll need to pick up items and equip them for ourselves
  AND the rogue"): a bow, a body armour or a helm lying known is weighed
  where it lies by her order, an unread one goes by quality against her
  slot, and what is carried for her is not sold. Not yet: what strength
  and dexterity do for her.
- **How dangerous a monster is comes from the game's tables and nothing
  else** (the maintainer, 2026-11-15: "we should be able to gauge how
  dangerous something is just by the damage they deal (IE base damage +
  elite modifier + extra strong, extra fast, aura enchanted, elemental
  enchanted, spectral hit, etc), there's no reason for a 'dynamic threat
  system' since monsters don't get stronger once they've spawned"). What
  she loses no longer marks the monsters around her, or their class, as
  hitting harder (`value.learn` is gone; the paragraph below describes it
  as it was). A blow is the strongest of what her two attacks strike and
  what any of her animations lets fly ("rate all enemies better, since
  we're not currently doing that, instead of increasing their threat"):
  the physical damage, what MonStats.txt says it carries (`additions`:
  fire, lightning, magic, cold, burning, by their chance), and for a
  missile its own damage and the share of its owner's blow Missiles.txt
  gives it (`game.missile_info`; the game's own sum is at 0x64B860),
  raised as an elite's modifiers raise it. What the tables say, read on
  2026-11-15: an archer's arrow is the whole of her first attack and
  nothing more (a Dark Archer 3 to 4 a hit, a Bone Archer 4 to 6), so
  archers were never under-priced a hit: a pack of them is many arrows.
  The Tainted and the Afflicted spit their second attack, which strikes
  for nothing and carries 6 to 8 lightning every time (Misshapen 3 to 4,
  Disfigured 4 to 6, Damned 12 to 18): that was missing, and the "three
  times their table" they had been counted at is gone with it. Blood
  Raven's fire arrow is 1 to 3 and 5 to 11 fire. One thing remains that
  is not from the tables: `value.lands`, the share of a class's blows
  that are seen to land (how often a monster swings is in no table she
  reads). An elite with Multiple Shots whose blow is a missile lets
  three fly at a time, two of them aimed a subtile to each side of her
  (0x5A3610): counted as three blows, all taken to land, which is not
  measured. Mana Burn gives an elite mana-drain damage between
  MonUMod's rows 28 and 31, as shares of MonLvl's damage figure
  (0x5A1F90: "add mana burn to the list of dangerous mods"), counted with
  what drains her mana. Might and Fanaticism raise the blow of every
  monster that shows the aura's state (33, 49), at the level the game
  gives the aura (the elite's level over 6 and over 8: the table at
  0x73BF68); what a level does (40% and 10 a level; 50% and 17, and
  swings 14% faster) is the skill as players know it, not read from
  Skills.txt. Lightning Enchanted adds lightning to the blow between the
  same two rows (0x5A1B00), as it was already reckoned; what it answers
  a hit with is below. Extra Fast is in how fast it comes, not in its
  blow: the modifier adds 2048 over the class's Velocity less 128 to its
  velocity, in percent, between 10 and 100 (0x5A1910), which doubles the
  pace of everything in this act (`value.quickened`). Not yet in an
  elite's blow: Holy
  Fire, Holy Shock, Holy Freeze, Conviction and Blessed Aim; and a
  missile whose damage is a skill's is not worked out.
  With the learning in, one lost fight marked Blood Raven three times as
  dangerous for the session, the walk up to her then scored below
  standing still, and she stood off for eleven minutes.
- **In their face, chilled, and casting** (the maintainer, 2026-11-15,
  after a run of their own to the Tower): "all the way up to the tower I
  never kited anything once, especially since I have frost nova"; "the
  chill on that makes everything not nearly as dangerous"; "get right up
  in everything's face and kept them chilled and then got the highest dps
  I could"; "I was always trying to stay in a state of dps, instead of
  trying to dodge things... I'll dodge in a way that also keeps me
  approaching ranged packs, but I basically always bum rushed them and did
  max dps so they barely had a chance to attack"; "I literally didn't have
  to run away from anything, never ran out of money, never had to chicken,
  and my merc always stayed alive". And where it ends: "kiting does have a
  place"; Andariel is still kited, the big-head monsters will want a
  better strategy in time, and "make the math do this, not a hard rule.
  For example the smith is not a dude we can casually face tank, neither
  are serpents and some other nasty melee guys in act 2". What they would
  not stand beside: archers or big heads that are Extra Strong or have
  Might, Fanaticism, an elemental aura, an elemental modifier or Mana
  Burn. So nothing here is a rule about areas or levels. Three things
  changed, each in the arithmetic:
  - *How dangerous a monster is* was several times too high (the
    maintainer: "we might be rating things more dangerous than they were";
    "we need to be more accurate"). Every monster in reach was charged its
    blow once a second; in the two full runs before, most classes that
    were measured landed a fifth to two fifths of that, a fifth being the
    least the measurement allows. It is now as often as the monster can
    swing: one attack animation (AnimData.d2) and then its aidel, the wait
    until it next thinks (0x5A73E0). `value.cadence`; each class's figure
    is logged once (`value: class N ... takes F frames ... and D idle`).
    What an AI does between swings besides is still not in it, and
    `value.lands` still lowers a class by what is seen to land, measured
    only while it can strike her (in contact, or shooting): measured
    against everything in reach, a class she kept at a distance was rated
    down for blows it never had the chance to strike and then taken for
    harmless beside her.
  - *A chill* slows a monster's walk, its attacks and its other animations
    alike, by MonStats.txt's coldeffect (0x57AF80): half speed for most of
    this act. It was taken to leave six tenths of the damage whatever the
    monster. Frost Nova is now on offer in a fight whenever something in
    reach is not chilled, and its row carries what the chill spares her
    where she stands (`relief`): from about 5% of her life a second
    becoming under 3 it is cast ahead of a volley, so that she can stay
    ("if we're deciding to fight we need to chill any time it would open
    up dps windows by reducing attack speeds of the monsters"). Until then
    it was scored up only once she already meant to step away: in those
    two runs 57 to 69% of her steps away at levels 6 and 7 came within
    eight seconds of a Frost Nova. On her way it is cast only at what is
    faster than her walk ("otherwise they have zero chance of catching
    her").
  - *Where she casts from.* What a volley lands on one target was measured
    again over the day's runs (7,700 casts): 0.81 to 0.97 of it from the
    next subtile, 0.41 to 0.52 from 1.6 to 3.6 subtiles, 0.38 from five,
    0.26 from seven ("charged bolt's damage is essentially exponential..
    the closer she is the more bolts can hit"). Everything within two and
    a half subtiles had been taken to land 0.78, so nothing drew her nearer
    than that, and she cast from four and a half on average. The build's
    `face` adds a step up beside the target to her choices (`close`),
    worth what lands from there and charged what standing there costs.
- **Lightning Enchanted is not engaged up close, and not at all if it can
  be helped** (the maintainer, 2026-11-15: "it has reflective damage...
  each time you hit them, they spit out charged bolts, so the faster we
  hit, the faster they return damage, it's unlike the other mods"; "the
  math is similar to charged bolt... it's exponentially damaging the
  closer you get"; "certain quest monsters we would have to kill
  regardless, but they're too dangerous to engage in general"). The
  game's code: hurt, it lets eight bolts go, two each in four directions,
  on Charged Bolt's own paths, missile 195 at half its level, and no
  sooner than ten frames after the last time (0x5A29A0, from the
  modifier's row at 0x73C250). `value.answer` is what that costs her a
  second for striking it from a given distance: six of the eight from
  beside it, the two sent her way by her own volley's measured share from
  farther (reckoned, not measured). It is charged to every attack that
  strikes one and to a step toward one, and it is in what a pack would
  take from her, which is what decides whether an elite is gone around.
- **Risk is measured, not counted.** Combat weighs each choice by the share of
  the remaining life the monsters in reach would take (`value.dps`), so one
  Fallen is shot where it stands and a pack that takes a third of what is left
  is kited. Shooters count for the chicken rules from across the screen; an
  archer pack killed a sorceress from 71% in three seconds while nothing was
  "near". The damage tables know a blow, not spells or poison: losses beyond
  them correct the estimate on the spot and are remembered for the session
  against the monster class that took most (`value.learn`). Losses and
  tables are compared over the same two seconds: asked only about the
  moment, the tables said next to nothing of a zombie she had just stepped
  back from, and in every run its first blow in the Den marked zombies four
  times as dangerous for the session, after which a sorceress out of mana
  would not close with one to club it. The Tainted, the
  Afflicted and their kin (Misshapen, Disfigured, Damned), whose lightning
  took two to four times their table in every run, start out at three
  (`value.lua`). Elite packs that would take a third
  of her life are not sought out on the way.
- **What drains her mana is a danger too** (the maintainer, 2026-11-15, of
  the Tower's ghosts: "they drain her mana"; "maybe we should give extra
  threat from those to encourage her to move away from ghost types and
  other mana drainers (finger mages, wraith types)"; "that makes the 'mana
  per cast' way higher than I think we're predicting"). Which monsters do
  is read, not listed: `game.monster_info`'s `additions` are MonStats.txt's
  three elemental slots (the code that applies them is at 0x5A4F50 and
  0x6538A0), and type 7 is mana drain. `value.harm` is what a monster in
  reach costs her a second: its blows, and what they drain, a share of
  her pool counted as the same share of her life (the bot's figure,
  nothing measured). That is what a spot costs her and what she steps
  away from; the rules that leave the game still go by her life alone.
  Each class's additions are logged once (`value: class N ... adds mana
  drain`). Not yet: the amounts checked against what a blow takes, what
  drains by missile, and the drain in what a kill is reckoned to pay.
- **Fight what pays.** What a kill pays is experience per point of damage
  her element gets through (resistance, an elite's life and experience, the
  level penalty): for a caster, experience per mana. The measure is what
  the monsters around her level pay, averaged over the act's areas whose
  monster level is near hers; the area she is in would call everything
  usual where everything is poor. A monster that pays less than nine tenths
  of that (the maintainer's figure) is left alone, on the way and while
  levelling, and an elite of that kind is gone around like a dangerous
  one. Being upon her does not make it worth the fight (the maintainer,
  2026-11-15: "the 'kill while travelling' should probably only apply to
  stuff that's >= 0.9 and we should just try to walk around < 0.9 unless
  they literally block the path"): she walks on, and turns on what stands
  on her line or has held her within five subtiles for three seconds.
  Until then anything within five subtiles was fought whatever it paid,
  and a Tainted, which pays a fifth of a kill at her level (it resists
  60% of her lightning) and always walks up to her, was fought from
  inside its reach every time. Where everything must die (the Den, a boss
  and her company) the rule does not apply: on a boss's own level
  (`AVOID.boss_levels`: Andariel's, and one line for each act boss to
  come; an act boss's level and no other, the maintainer, 2026-11-15: "I
  had intended this rule to only be for act bosses, not for all monsters
  with the 'boss' flag". The Countess's cellar was one until then: the
  fight walked her up to an elite pack there that the rules for packs
  walked her out from, a subtile each way for minutes) everything within eight tiles of her, sixteen across
  and about the screen, is killed whatever it pays and the way in is
  cleared, not run ("we should actively clear the boss level"; "I meant
  16 tiles, approximately the size of the screen": it was sixteen subtiles
  for the runs counted below. The room is what the kite needs: "the wider
  clear in my own gameplay is nearly required to leave room for kiting
  andy". With it two runs from level 9 killed her at 25:01 and 23:43, two
  chickens each, where the one run with the narrow clear took 17:50 with
  none, which the maintainer puts down to luck; walked away from, the Afflicted followed her to
  Andariel and pinned her against a wall). The maintainer saw her spend
  her mana on an elite pack that shrugged off most of her lightning. In
  five checkpoint runs with the skip rule and the boss levels as they now
  are she killed 88 a run against 68 before, for 7.4 emergency portals and
  2.0 chickens against 5.2 and 1.8, and twice had Andariel at a fifth of
  her life or less within fifteen minutes of level 9.
- **How far a pack is kept off: its reach and what it covers in one cast**
  (the maintainer, 2026-11-15, of the twelve subtiles it was for every
  pack that must close in: "12 subtiles seems a bit excessive for the
  speed of typical ghosts"; "set distance by speed and the amount of time
  we need to cast a spell"). 6.6 subtiles from a Ghost, 8 from a Blood
  Clan, and by twice the run from one that is Extra Fast; eighteen from
  what shoots, as before. Each pack kept off is logged with its distance
  and its modifiers.
- **Go around what is not worth the fight.** An elite whose pack would
  take a third of her life or which does not pay is remembered where it
  was seen, nothing standing on that ground (12 subtiles) is fought by
  choice, she walks out of it when she finds herself on it with nothing
  upon her, and travel and the search of a level plan around it while a
  way round exists that is not much longer. With no way round it is fought
  from range, on purpose, rather than walked into. A town portal out of
  such a pack and a new game after it cost the whole walk again: two elite
  packs of Misshapen inside the door of the Underground Passage took half a
  level-4 life in two seconds, and the portal led back into them.
- **Slip past what shoots,** under review. The maintainer's later word
  (2026-11-14) is the opposite: "I'll dodge and advance on them at the
  same time, and then when I'm close enough to kill with my spells,
  that's when I commit and kill them", keep strafing against a pack that
  hits hard, "but I'll skip if it's not worth the time". The sorceress
  build's `fight_shooters` switches that on: what shoots, pays and is no
  danger is fought like the rest. It is off: in three full runs with it
  she was level 10 at 37:27 or not at all in 45 minutes and reached
  Catacombs 4 in none, against level 10 at 25:38 and 38:19 and Catacombs
  4 both times without. Allowing the fight is not dodging and advancing:
  she stood under champion Dark Archers in the Tower's cellars. The
  stutter-step itself (a shot baited, a step, a cast between shots) is
  not written yet. The rule as it stands:
  Anything that shoots is not fought by choice
  (the maintainer's rule: dodging it cost more time than it paid), and
  what it would pay counts for nothing in an area's worth. The ground it
  reaches (18 subtiles) may be walked through but not fought on: nothing
  standing there is sought out, on her way she keeps to her route across
  it with monsters upon her (six seconds at most, then she turns on them),
  and where she is levelling she steps out of it before a fight, and what
  is upon her comes along. Planned around like a dangerous pack, that
  ground closed whole stretches of a level: in the Blood Moor she walked
  away from Quill Rats 64 times in one run. A shooter whose pack would
  take a third of her life is still gone around.
- **Don't react to what can't reach you.** Monsters behind a wall don't trigger
  kiting, and objects behind bars aren't clicked (that froze the client).
  Nor is the staff swung at what she cannot walk to: a blow needs a
  walkable line (`map.line_clear`), which a missile's line of sight is
  not. At a Fallen 2.2 subtiles off across a low wall in the Den she
  swung, and was walked nowhere, for 110 seconds (the maintainer saw it:
  "on the other side of a wall that didn't obscure sight"). With a cast
  she sends it over; without one that monster is left for ten seconds.
- **Round a wall she can see over, by the level's path.** The fight's own
  route search looked twelve subtiles around her for where to stand
  (twenty-four for a way out). A monster in sight across a low wall, a
  fence or a pit had its way round outside that, and the search ended at
  the spot nearest it, the
  foot of the wall: in the Den she took step after step along one, each
  accepted by the game and none walked, at a Fallen fourteen subtiles off
  (the maintainer, 2026-11-15: "she's not always pathing properly around
  walls that aren't vision blocking... are we not giving a big enough area
  for A* to run over"). When the spot found is short of range with no
  walkable line on to the target, the approach is the first twelve
  subtiles of `map.path` to it, which is Charon's own A* over the whole
  level. And the searches around her are wide now: twenty-four subtiles
  each way for where to stand, sixty for a way out ("we need pathfinding
  to always be able to find a path... if you have to pick a limited area,
  then make it much larger, like 24x24 full tiles"). What that costs a
  tick in the unoptimized DLL has not been measured yet.
- **Travel by waypoint,** not on foot, after a restart. A waypoint she
  does not have and passes within 25 subtiles of is taken on the way,
  whatever she is doing.
- **What breaks and stands in the way is broken.** A barrel, an urn or a
  casket on the next leg of a route (within seven subtiles ahead and two
  and a half to the side) is struck before she runs into it, and so is one
  beside a step the game refused; twelve to a route at most. Two barrels in
  a Tower cellar doorway refused every step until the route gave up, four
  times over, and the descent was lost to a new game. What breaks is told
  by its Objects.txt operate function, and the plain barrel of the Barracks
  and the Jail (class 7, function 5) was not on the list until 2026-11-15:
  it stood beside 751 refused steps in the log, and one in a Jail doorway
  held her for two minutes until the maintainer broke it by hand. The
  barrel that explodes (class 11, function 7; beside 599) is still left
  alone: what its blast does to her is not known. Object collision is
  read into the path grid again as she comes near (the game spawns objects
  late), so routes go around what stands in the open; a refused step now
  logs what stands beside it.
- **Search a level in order.** Backtracking cannot be avoided altogether,
  but it is not invited: the next ground to search is the nearest, and
  ground that belongs to a large unsearched region counts as farther, so a
  side passage or a pocket is searched while she is beside it and not from
  the far end of the level (no tour is planned; it is one more flood fill).
  Monsters the fight would decline are not walked up to either. Monsters are walked to
  when they are within sight or stand on ground already searched; one
  loaded far off on unsearched ground is met when the search gets there
  (walked to at once, each took her across unsearched ground, and a
  quarter of the search's walking in the Blood Moor was legs of ninety
  steps and more, going back for what lay between). Where nothing has to
  die (levelling: `explorer.forward`) a monster out of sight on ground
  already searched is not gone back for while ground remains ahead: one
  such monster took her fifty and sixty steps back across a Tower cellar
  three times in a minute, between the same two rooms, for no kill.
- **Where levelling takes her is logged room by room** (the maintainer,
  2026-11-14: "during leveling mode can you start tracking the level and
  room coordinates for rooms she visits so you can analyze
  backtracking?"; "I'm still paranoid about it"). A `room:` line for each
  room of the area she steps into (its corner and size, which visit this
  is, seconds in, ground walked since the last line, kills) and a
  `rooms:` line for the area when she leaves it. Read with care: about
  four in ten returns to a room last under a second (she is walking along
  the line between two rooms), and of the rest most are a fight being
  stepped away from. In two full runs the search itself sent her into a
  room and straight back 23 times, five seconds each. The same runs: she
  is running for six tenths of her time outside town and casting for two
  tenths; town is a fifth of a run (eight to eleven games of it, each
  about a minute of town and the walk back from a waypoint). Fewer games
  is where the time is.
- **Dodge onward.** With somewhere to go (a route between levels, the next
  point of a search) a dodge out of a missile's lane steps toward it: a
  subtile onward counts for twice what a subtile walked costs in the
  choice of spot. With onward only breaking ties she dodged back and forth
  under the archers of the Tower's cellars and got nowhere.
- **Squeeze only at the doorway.** Paths keep a margin from walls. Where the
  margin closes the only way (a cellar doorway), the route is found on the
  exact collision with the margin's cells made expensive, so it stays on
  open ground and squeezes through the door alone, and it leaves a
  margin-covered cell (a stair landing beside a wall) by the open ground
  next to it. The plain shortest path on the exact grid hugged the walls
  instead: the game accepts a step along a wall's foot or into a corner and
  does not walk it, and on one map every Tower descent ended at the foot of
  the second cellar's stairs.
- **A death is a new game, and her corpse the first thing in it** (the
  maintainer, 2026-11-15: "if she dies, she should always start a new game
  and get her corpse", "without question, every time"; "don't even bother
  restocking in the same game after death, death = new game"). Back on her
  feet in town she leaves at once. In the next game the corpse comes
  before the quest record, the shop and everything else: it lies where
  she came in, she walks back there if she is out of sight of it, and
  takes another game if it is not there (three in all) before the walk to
  where she died. Until then she sold and restocked with nothing on, left
  the game, restocked again in the next and looked for the corpse from
  Akara's tent, where the client does not hold it: she set off for the
  Catacombs on foot, naked, and the earlier "level 11 character mostly
  naked" was the same.
- **Nothing is assumed to have worked** (the maintainer, 2026-11-15, after
  she opened the waypoint panel five times a second for a waypoint that
  kept refusing her: "if taking a waypoint fails, we shouldn't keep trying
  it, none of our actions should ever just 'assume it worked'"). A
  failure is seen in what the game shows within frames of asking, not by
  waiting out a clock ("I personally can tell when something doesn't work
  almost immediately, I don't need 45 damn seconds to figure out failing
  anything, including walking, activating waypoints, killing monsters, or
  anything else"; "the only reason you need more than a few frames to
  figure out if anything fails is because you're not checking it right";
  "you're just not giving yourself the ability to see failures and
  interpret them"). `lib/action` is the form for it: a request says what
  must hold before it is asked, is asked once, and is proved from the
  client's own state (`done`), with `busy` for as long as the game shows
  the work going on; ten frames without either is a failure with a name
  and what was seen, and each kind of request is counted. Waypoints are
  written that way (the click, which opens the panel, and the ride, which
  puts her in the other level): riding, activating one, and reading the
  town's. A waypoint that would not take her is not hers for the
  rest of that game, whatever her records say. The same has still to be
  done for the other states that wait on a clock: `game/act1.lua` holds
  some forty of them, from 15 to 150 seconds (hiring, the respec, town
  errands, the corpse, waypoint activation, the walk home). And the state machine itself watches
  for the same step taken for the same reason a dozen times in half a
  minute (`repeats` in `lib/fsm`; three is the most a full run does by
  itself, that loop did 28): the game is left the first time, and the
  same step again in the same session ends the run (`act1: ABORT`), to be
  looked at.
- **When stuck, start a new game.** A minute without progress triggers a
  re-plan. Three of those, a client stuck unable to act, a failed travel, or
  four minutes without experience, gold, a kill or new ground (pacing between
  two places looks like movement) all lead to a save and exit. A new game
  resets the client. A walk home is called off when a level gained on the way
  has refilled life and mana, and out of the Den it gets longer before it
  gives up: leaving the game there undoes the clear. The third emergency
  portal from one place is a new game as well (in a boss fight only while
  the boss is unhurt): the
  portal leads back to the pack that caused it, and a lightning pack beside
  the Inner Cloister waypoint sent her home seven times in ninety seconds.

## Live testing

The bot can only be judged in the live game. Ask before launching the game if
you have not been told you may.

- Keep test harnesses in `work/` (ignored), with paths for your own machine. The
  pattern:
  - A wrapper OOG script and game script set `package.path` to the repository's
    `scripts/` folder and run the real script with `dofile`. They add a time
    limit, a stop file (when it exists, the bot saves and exits and the OOG
    script ends the process), and an exit when the goal is reported in `store`.
  - A shell script installs the build as `dbghelp.dll`, switches Charon to
    windowed mode (`openGLFullscreen` in `%APPDATA%\Charon\settings.txt`),
    starts Game.exe with the script arguments, waits for it to exit, restores
    fullscreen, and prints the new lines of `lua.log`.
  - A relaunch loop starts the next run when a game ends, until the goal is
    reported.
- Follow `lua.log`, not the screen. Add log lines for any decision you need to
  see.
- A map can be played again by anyone: the harness's `-Seed` gives the
  game's `-seed`, which sets the map for the character it is started with,
  whatever seed her save holds. A fault that belongs to a map is gone back
  to that way (the save's own seed is the four bytes at 171 of the `.d2s`).
- **The game halts on an argument string over 255 characters**
  (`INI_ParseCommandLineArg`, 0x405745: `Halt` at line 0x103 = 259 in
  `Crash.txt`, exit code -1, "Error opening file: data\local\use" in the
  game's own log). Run labels go into the script paths on the command line,
  so a long label is enough. `run.ps1` refuses such a launch before it
  starts. (Two launches on 2026-11-15 and one 257-character probe ended this
  way before the cause was found on 2026-11-21.)
- **Several games at once** (2026-11-21). Charon takes `-charondir <folder>`
  or `CHARON_DIR` (its settings and `lua.log`) and `-savedir <folder>` or
  `CHARON_SAVEDIR` (characters in `<folder>\Diablo II\`; it answers
  `GetAndCreateSavePath`, 0x407050, in the game's place and never reads or
  writes the registry's `NewSavePath`). `run.ps1 -Worker N` gives each worker
  a game folder of hard links to the install (with a `dbghelp.dll` of its
  own), and a Charon folder and saves of its own, passed in the environment
  so that they cost nothing of the argument limit. `train-pool.ps1 -Workers N`
  plays a plan from a shared queue. On the i7-14700F eight workers played
  eight times as many episodes as one (16 fresh Den runs in four minutes).
  Under that load outcomes shift a little, because planning budgets are wall
  clock: compare arms within a block played at the same load, never against
  a baseline played alone.
- **A scripted game leaves the user's desktop alone** (the maintainer,
  2026-11-21: "when we're running scripts we should avoid the focus and
  mouse set position"; when they play themselves the stock behaviour stays).
  With `-oogscript` on the command line (`ScriptDriven()`): the window is
  created without `WS_EX_TOPMOST` and with `WS_EX_NOACTIVATE` (the dwExStyle
  pushed at 0x4F582C), shown without activation (0x4F585D), takes no mouse
  input (`WM_MOUSEACTIVATE` answers `MA_NOACTIVATEANDEAT`, mouse messages are
  dropped), and never moves the cursor. The game moved it whenever a panel
  opened or closed (`SetUIFlag` and `UI_CloseActivePanels` through
  `SetMouseXY`, 0x468770) and pulled it back inside an active window
  (0x4688BD, 0x4FA742). The bot needs none of it: menu clicks call the
  control's own handler, keys are posted messages, and actions are the
  game's own requests. Over two full Den runs on two workers, 686 samples
  saw the foreground window and the cursor unchanged. A real click that
  reached a worker's window is the likely way one sorceress run came up a
  necromancer; the creator now also refuses OK unless the game holds the
  wanted class (0x70CB80, `oog.create_state()`), and the harness ends a run
  of the wrong class as a setup failure and plays it again.
- **Time a game only when it is pinned** (2026-11-23). Windows slows a minimized, headless game
  by factors that change from run to run (it moves the process to slower cores or throttles it):
  the same frames took 59 s of script time in one unpinned run and 95 s in another, and one
  unpinned timing batch showed the pilot with 427 ticks over 16 ms against the old script's 29,
  which pinned and on identical frames became a ratio of 0.97 to 1.00. `run.ps1 -Affinity` pins
  the game to a performance core and turns power throttling off; `-RealClock` lets the harness's
  profiler measure with the C runtime's clock in deterministic mode, where the script clock is a
  frame count, without disturbing the replay. Compare script time as a ratio to the harness's
  own recording time on the same frames (`cost.py`). Frame timings taken unpinned before that
  day, the "ticks over 16 ms" counts above among them, are not to be trusted.
- A run from a checkpoint (a saved character copied back before each run)
  starts the same every time, which a new character does not. Date the
  copied files to the moment: the character screen lists the most
  recently played first and the menu script does not scroll. The
  maintainer does not need the bot's old characters (2026-11-14: "you can
  delete characters before we create new ones"); the harness keeps the
  newest seven, which with the new one is one screen.
- Emergency portals and chickens in fifteen minutes from a level 9
  checkpoint ran from 2 to 15 and from 1 to 6 with nothing changed:
  four runs do not tell a change of a third from chance.
- Edit Lua while the game runs; hot reload picks it up. C++ changes need a
  rebuild and a relaunch.
- In single player the pause menu stops the game clock, and the script
  with it: a run whose window took a click meant for something else sat
  on that menu until Escape was pressed. Nothing in the script can close
  it.
- The maintainer often watches and reports what they see. Treat those reports
  as bug reports: find the cause in the log and the code before you change the
  behaviour.

**Clean up after yourself.** When testing stops, kill the relaunch loop's
process itself, not just the tool task that started it. An orphaned loop
reopens the game every time it closes. Then stop the game with the stop file,
restore the settings you changed, and check that no harness processes are left.

## Known issues

- A rare crash on the sound thread (`SOUNDSMP_CheckBufferLost`, 0x515FD0,
  called from the sound update thread) has been seen twice, the second time
  on 2026-11-12 at a target of 175 FPS: an access violation at 0x515FD7
  reading a sample that was no longer there, on the sound thread, with the
  script idle ("in tick: no"). No clear link to YARB; the faster game frees
  and starts sounds seven times as often. Running the game with `-ns` (no
  sound) would sidestep it for unattended runs.
- A game halt in the client's belt handling, seen once (2026-11-12, at a
  target of 175 FPS): `HandleItemUpdateStats` (0x4c4c70), reached from server
  packet 0x9D with the put-in-belt action, found an item that was not in the
  player's inventory and stopped at line 3166 of `UNIT\Item.cpp`; the game
  exits with code -1 and writes `BlizzardError\<time>\Crash.txt` in its
  folder. Seen again twice on 2026-11-14, then reproduced with the belt
  logged: it was ours. With a belt of more than one row, a drink from a
  column's bottom cell and, in the same tick, a potion sent from the
  inventory to the belt (`act.to_belt`, the bot's refill). The server
  answers the refill at once, into the top cell, but tells the client that
  the potion above the one drunk slid down only at the end of its frame
  (`ITEMMODE_SortBeltColumn` 0x55EDC0 queues it); the client, for whom
  that cell is still taken, leaves the new potion in no inventory
  (`HandleItemPutInBelt` 0x4C4130 does not check the placement), and
  halts when that potion next slides. A player cannot shift-click within
  a frame of a potion key. `act.to_belt` now sends nothing, and returns
  `false`, while a potion that was drunk is still in the client's belt or
  a column has a potion above an empty cell. Potions picked up are safe:
  the server queues those behind the slide (0x63CC70 appends). Before the
  guard it halted in two of four runs of one character with a Sash; in
  the eighteen runs since (seven with potions in an upper row, 1,167
  refills behind a drink, two of them held back by the guard) it has
  not.
- A second fault in the sound code, once (2026-11-14, target 175 FPS):
  Storm's `SCOMP_ADPCMDecode` (0x41DCE0) wrote past its output at
  0x41DD29 on a worker thread, and the sound thread faulted at 0x5162C3
  a moment later. Two of four unattended full runs that day ended in the
  sound code; the harness now starts the game with `-ns`.
- A fault inside ntdll on a thread that is not the main one, three times
  in nine full runs on 2026-11-14 (with `-ns`; at 11, 27 and 38 game
  minutes; never in a hundred Den runs): a write to 0x14 entering a
  critical section at 0x7508D4, which is the lock of the game's second
  pool manager (`pGlobalPoolSystem.pManagers[1]`, 0x74F104 + 0x17CC + 4)
  and reads as zeroed, as a manager does once `FreeMemoryPool` (0x409C80)
  has freed it. Each came within a second of a Charged Bolt of six or
  seven bolts. Whose thread and what freed the pool are not known: the
  tracer listed twelve stack entries, all ntdll's or data. It now lists
  forty, where the thread was started, and what edi and esi point at.
- On one character's map every route out of the Blood Moor's entrance
  began with a step of under a subtile, which the game refused, and
  three games in a row ended there (2026-11-14). `lib/move` now passes
  over a refused waypoint that close for the next one, which it did
  three times in the next four full runs without a lost game. The cause
  was found later that day on another such map (four games lost): the
  road out of the Rogue Encampment ran along the border between the two
  levels, and all of it but one column belonged to the town, so that a
  path planned over the Blood Moor alone went up a passage one subtile
  wide between walls that were not there. `map.path` now plans over both
  sides of an open border within 40 subtiles of her; the same character
  then entered the Den at 1:27.
- On one character's map every route out of a Tower cellar doorway began
  with a step of 0.8 subtiles that the game accepted and did not walk
  (2026-11-14): a minute's stall and a new game, six times running,
  twenty minutes of a run. `lib/move` passes over such a step as it does
  a refused one.
- The hire list has no safe teardown (see above).
- **A waypoint's room that the server shows before filling it** (found
  2026-11-15; until then "the waypoint that is not there": nine times in
  Catacombs Level 2 and twice in Jail Level 1, against 94 and 89 times it
  was found. The maintainer doubted it from the start: "I doubt that the
  waypoint didn't spawn... or that some other bug occurred"; "in my
  decades of playing the game I've never seen it not spawn"). It is the
  game's own server, and nothing of ours: the server fills a room (preset
  objects, monsters) on the frame after making it, in one pass over the
  act's rooms, and then marks the act as having nothing new (InitNewRooms
  0x52D160; the mark is cleared at 0x52D21D). A room made during that pass
  goes in at the head of the list, behind the pass, and waits for the next
  time any room of the act is made. Placing a monster makes one: it asks
  how far the spot is from the level's spawn point
  (SPAWN_FindRandomPositionForMonster 0x54DD2F, CheckWarpSpawnCoords
  0x54DB50, DRLGSPAWN_FindSpawnLocationInLevel 0x66B2B0), which for a level
  with a waypoint is the waypoint's room, made on the spot (InitRoomEx
  0x61B730). Walking on makes rooms all the time, so it is nearly always
  filled before anyone gets there; where the rooms between the way in and
  the waypoint are all made in one batch, nothing more is made on the way
  and the room stands empty with her in it. Seen on the map where it
  happens every time (seed 1328786281, Catacombs Level 2; the old Drahaim
  character, seven launches in a row at the stock game speed, and again
  with another character on that seed): made at frame 1084, shown to the
  client at 1148, she in it at 1460, filled at 1658 when she walked back
  and two rooms were made again. What was ruled out on the way, each by a
  run on that map: the speed of the game, the rooms our map code sets up
  on the client (released again at once, it changed nothing), and
  Charon's automap reveal. The bot now tells it from the client (the
  server has shown the room, the map lists objects in it, the client holds
  none) and steps toward a room beside one the server has not made, which
  has every waiting room filled; the waypoint was hers 5 seconds later,
  twice out of twice (`lib/roomsetup`). How it was found is kept as tools:
  `game.net_trace` (what the server sent about rooms and objects),
  `map.room_state`, `lib/netlog`. The server is left as it is (the
  maintainer, 2026-11-15, of mending it in Charon for the games it hosts:
  "No server modifications. We're leaving the behavior exactly as-is"):
  the bot deals with it from the client, as it must in a game hosted
  elsewhere.
- **A hireling the server has taken out of the world** (found 2026-11-24 by
  exact replay of a run it had ended; until then "a hand-over the server never
  answered". The maintainer: "Considering the server is our game, it's likely
  a bug with detecting the equip or a blocking state we're not detecting").
  When the player has gone far enough from her that her room is no longer
  shown, the server hides the room and removes her from the client in the same
  frame. The client's handler (0x45CC10) ignores the removal of its own
  hireling, so her unit stays where it was, standing, alive on the roster with
  her last life figure. After ten idle passes (CleanupIdleRooms, 0x52D240) the
  server unlinks her from the room and keeps her, roomless, and every request
  about her (0x61: gear, a potion) is dropped without an answer, because
  SCMD_0x61_MercEquipItem (0x54D430) finds her in no neighbouring room. The
  handler is silent in five states in all (listed in
  `framework/script_town.cpp`); every other refusal sends an event.
  `town.mercenary()` gives `gone` and `blocked` from the client's own record
  of room and unit packets, the bindings send nothing while it holds, and a
  hand-over that still goes unanswered is put back in the pack, proved by the
  placement's answer, where it used to end the run. Seen once in 212
  hand-overs. Not known: when the server places her again (taken to be the
  next change of level), so for the rest of that stay the sorceress is
  without her. A
  request that gets no answer is read this way from now on: the handler's
  silent returns are listed from the binary, and the one that held is shown by
  replay.
- The Visual Studio project is behind CMake (see above).
