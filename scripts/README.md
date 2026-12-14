# YARB: Charon Lua scripting

Charon embeds LuaJIT 2.1 to automate Diablo II, both in the menus and in game.
Two scripts can run at once, each in its own Lua state:

```
Game.exe -loaddll Charon.dll -oogscript scripts\oog\create_character.lua -gamescript scripts\game\clear_blood_moor.lua
```

| option | meaning |
|---|---|
| `-oogscript <file>` | Runs while out of game, for the whole session. |
| `-gamescript <file>` | Loads fresh when a game starts and unloads when it ends. |
| `-watch 1` | For a visible `-oogscript` session, allow clicking the window to focus it for keyboard shortcuts. The game still ignores mouse actions and never warps the cursor. Unattended and headless windows keep their usual focus protection. Visible scripted runs enable background sound (`DSBCAPS_GLOBALFOCUS`) automatically unless `-ns` is passed. Also available as `CHARON_WATCH=1`. |
| `-luaffi` | Lets scripts `require 'ffi'`. Off by default: FFI gives scripts unchecked memory access. |

Relative paths resolve from `Game.exe`'s folder. `require` searches the script's
folder and its parent, so `scripts/game/x.lua` can `require 'lib.fsm'`.

With `-watch 1 -deterministic 1`, the single-player FPS setting paces
playback after each playable frame. The simulation and script clocks still
advance in fixed steps. Use 25 FPS to watch at normal speed. A replay can
still diverge if its starting state, settings, inputs or scripts differ.
Use a normal paced run to measure real frame deadlines.

The API reads only client data and sends only the requests the client itself
sends, so scripts work the same in single player and in TCP/IP games.

## Writing a script

Scripts never sleep or wait. Charon calls the script's global functions:

| function | when |
|---|---|
| `tick(frame, ms)` | In a game: once per game frame (one step of the game's logic, 25 a second at the stock rate). In menus: 25 times a second. `frame` counts ticks since load; `ms` is `charon.now()`. |
| `on_<event>(...)` | Before `tick`, for each queued event (reserved for future event sources). |
| `on_game_end()` | Once when a game ends, before its script is unloaded; not called on reload or `/lua stop`. The world is already gone: use only script state, logging and `store`, never game reads or actions. |

Keep `tick` short; a tick over 8 ms logs a warning. Long-running behaviour is a
state machine advanced by one step per tick; `lib/fsm.lua` provides one.

Nothing asked of the game is taken to have worked. `lib/action.lua` is the
form a request takes: what must hold before it is asked, the request, and the
proof read from the client's own state within frames (`done`, `busy`,
`broken`), or a named failure for the caller to handle. Write new requests
that way, not with a clock that is waited out.

An execution limit runs from the first observed work through interruptions;
alternating walking and idle cannot renew it. Before retrying, the action
checks for late completion, visible work, and failure. Portal arrival is
proved against its intended destination, not merely a change of level.

Town sales and purchases require both the inventory result and gold reply.
Repairs require restored equipped-item durability and the quoted debit;
belt transfers and panel operations require their corresponding client state.
An inventory or durability change with stale gold is an accepted transaction
awaiting settlement. The game's vitals sync can defer gold for 20 frames;
that phase has a 30-frame budget (one sync cycle plus the normal ten-frame
response allowance), rather than declaring failure at the initial deadline.
The 240 ms trade spacing remains because the client suppresses identical
requests within 200 ms; it is not a completion test. NPC conversations require
the intended NPC's speech or menu. Speech dismissal calls the native handler
synchronously, preserving its input debounce; it never posts Escape based on
elapsed silence. Walking to vendors and stash operations still have separate
timing logic.

When something the map lists is not among the client's units, the answer is in
what the server sent. Charon records the server's room and object traffic
(`game.net_trace`) and can say how the client holds any room
(`map.room_state`); `lib/netlog.lua` writes both into the log for a spot. One
cause is known and dealt with: a room the server has shown before filling it
(`lib/roomsetup.lua`, which has the game's code for it and what was seen).

When a script raises an error, Charon logs the error and its stack trace and
stops calling that script; the game carries on. A script reloads automatically
when it or any module it required changes on disk. In game, `/lua reload` and
`/lua stop` control the game script, and `/lua mem` reports memory use (see
`charon.memory()`). Script output, including `print`, `charon.log`, errors and
timing warnings, goes only to `%APPDATA%\Charon\lua.log`. Explicit `/lua mem`
requests also display their result in game.

Lua's `os.exit` ends the whole game process.

## Shared modules

### `charon`

| call | returns |
|---|---|
| `charon.context()` | `'oog'` or `'game'` |
| `charon.frame()` | Current tick count for this script context. Use this counter to schedule script work. |
| `charon.client_frame()` | Native client frame in the active, ready game, or `nil` while loading, leaving or outside a game. Compare it with the frame on motion snapshots and action receipts from the same game. The script tick and native frame can have different starting values and can advance by different amounts. |
| `charon.game_id()` | exact numeric process-local game-instance token, monotonically increasing from 1, or `nil` outside an active ready game (including loading/leaving). Assigned before the first game-script load; stable across area changes and script stop/reload, different next game even for the same character/GUID. Available in both script contexts and independent of whether a game-script host exists; before Scripting observes game entry it is `nil`, and `on_game_end` sees `nil`. Resets with process-local `store` on process restart, so it is not a persistent save identity. At exact-number exhaustion (2^53−1) subsequent instances return `nil`, log once per entry and refuse game-script loading rather than reuse a token |
| `charon.now()` | Script clock in milliseconds. Game time advances by 40 ms per client frame at any playback speed. The origin rounds forward to the next 1/1024 ms boundary on game entry so differences such as four frames are exactly 160 ms. Menu time follows the wall clock with a minimum allowance in deterministic runs. Use this clock for game mechanics, including identical request spacing (200 ms for ordinary requests and 50 ms for skills and attacks). |
| `charon.wall()` | Milliseconds since Charon started. Use it for planning deadlines in ordinary runs. In deterministic runs (`-deterministic 1` or `CHARON_DETERMINISTIC`) this returns `charon.now()` and stays fixed within a frame. Use native tick timings to measure actual elapsed time in either mode. |
| `charon.log(text)` | same as `print` |
| `charon.log_pipe_active()` | reports whether the local test harness's non-wait log pipe opened and has no recorded write error. Available in both script contexts. A true result can still drop records when the pipe is full. |
| `charon.log_pipe_stop()` | Reads the local launcher's stop request from shared memory. A requested stop stays true. False means the launcher polled recently and saw no stop. A missing pipe, unsupported launcher or poll older than two wall seconds returns nil so the harness can check its file. When running with a launcher that monitors the debug flag, a second boolean reports the presence of `dumpgrid`. Available in both script contexts. |
| `charon.overlay(lines)` | a table of up to 12 strings shown in the upper right corner of the game screen while the automap is off; `nil` or `{}` clears it. The lines stay until replaced, across games |
| `charon.cpu()` | milliseconds of processor time the calling thread (the game's main thread, where every script runs) has used since it started, user and kernel mode, from the cycles Windows charges to the thread (`QueryThreadCycleTime`, converted at the time-stamp counter's rate; a reading costs about 0.35 µs and resolves well under a microsecond). The difference across a span is the time the thread ran in it; wall time (`charon.wall()`) above that is time it waited for its processor. Interrupt time is not charged to the thread, so a busy span reads about 1% under its wall time. It is real time under every clock setting, deterministic runs included, so it is for measuring only: a decision made on it would not replay. Charon's own `warning: frame took` line gives it beside the wall time |
| `charon.memory()` | bytes in use: `oog` and `game` (each script's Lua heap, live objects plus uncollected garbage; absent when that script is not loaded), `map` (the `map` module's layout and coverage caches) and `process` (Game.exe's private bytes, game included) |
| `charon.version` | Charon version string |

Use `-fixedseedsequence 1` or `CHARON_FIXED_SEED_SEQUENCE=1` with `-seed` to
share a single-player map sequence between ordinary and deterministic
benchmarks. Ordinary benchmarks retain live clocks and wall-time planning
budgets. The YARB harness exposes this as `-FixedSeedSequence`.
Deterministic runs default to a new reproducible map for each game.
With a supplied `-seed`, use `-fixedseedsequence 0` or
`CHARON_FIXED_SEED_SEQUENCE=0` to keep that seed across save-and-exits
while retaining deterministic clocks. This leaves Charon's map regeneration
setting untouched.

The game host logs one `tick_timing` summary at normal game teardown. It counts
attempted script ticks, including queued event delivery, the Lua callback and
its GC step. Callback errors count toward elapsed time and increment `failed`
even if the script later reloads. It excludes script loading, the rest of the
game loop and the timing report itself.
`over_8ms` and `over_16ms` count every threshold crossing even when repeated
warnings are suppressed. `max_frame` and `max_cpu_ms` describe the tick with
the greatest wall time. `p99_upper_ms` rounds that game's nearest-rank 99th
percentile up to 0.1 ms. An empty game reports `na`. Above 64 ms the percentile
is `na` with `p99_saturated=1`. A process killed before teardown can lack its
last summary.

### `store`

A process-wide key/value store shared by both scripts (strings, numbers, booleans).
The out-of-game script can hand facts to the game script and back.

`store.get(key)`, `store.set(key, value)`. Setting `nil` removes the key.

## `oog`: menus

| call | returns |
|---|---|
| `oog.screen()` | `'main_menu'`, `'character_select'`, `'create_class'`, `'create_name'`, `'difficulty'`, `'popup'`, `'transition'`, `'none'` or `'unknown'` |
| `oog.controls()` | list of every control on screen (below) |
| `oog.click(control)` | presses a button, class portrait or character slot like a mouse click; `false, reason` if disabled, inactive or behind a popup |
| `oog.set_text(control, text)` | fills an edit box |
| `oog.focus(control)` | gives an edit box keyboard focus (takes effect next frame) |
| `oog.key(vk)` | sends a virtual key to the menus (Enter `13`, Escape `27`) |
| `oog.type(text)` | types characters into the focused edit box, validated as if typed |
| `oog.characters()` | saved characters: `name, class, class_id, level, hardcore, dead, expansion` |
| `oog.create_state()` | new-character settings `class_id, hardcore, expansion, selected_class` and the current `selected_character` list index |

Each control is a table with `id, index, type, x, y, width, height, enabled,
active, modal, focused, text` and, for controls the game uses for character
creation and selection, a `role`: `single_player`, `create_new`,
`character_slot`, `select_ok`, `class` (with `class`, `class_id`,
`anim_state`), `name`, `create_ok`, `hardcore`, `expansion`,
`hardcore_confirm`, `normal`, `nightmare`, `hell`. Pass the table (or its
`id`) back to `click`; a control that left the screen raises an error. Act once
per tick and read the screen again on the next tick: menus change after each
action. Character slots expose `character_name` and a zero-based
`character_index` in the save list.

Valid character names have 2 to 15 letters with at most one `-` or `_`, not
first or last; `lib/names.lua` checks and generates them.

Character-slot controls expose `character_name` from the saved-character entry
associated with the visible slot, independently of joined display rows/cells.

## `game`: what the client knows

Units are plain snapshot tables; refer to a unit later by `(type, id)` or by
passing its table back. Positions are world subtiles (5 per tile).
Positioned units also expose `area` from their client room's level (0 when
unavailable); carried items have no world position or area.

| call | returns |
|---|---|
| `game.ready()` | the player exists and stands in a room |
| `game.players()` | `{supported, configured, revision}` for Charon's local player-count configuration. `configured` is absent on unsupported modes, including joined TCP/IP clients. `revision` changes only when the native client accepts a `/players` command; applying a saved setting does not acknowledge a command. This is Charon-owned configuration, not server memory, remote-host state or the scaling of existing monsters |
| `game.me()` | the player: `name, class, level, size_x, x, y, area, act, in_town, difficulty, expansion, life, max_life, mana, max_mana, stamina, experience, gold, stat_points, skill_points, strength, dexterity, vitality, energy, left_skill, right_skill, alive, mode, can_act, cursor_item` |
| `game.units([type])` | every unit the client tracks. Player/monster snapshots include optional `size_x`: native class size for melee-distance geometry (all players 2, monsters signed MonStats2 SizeX 0–127); absent for unavailable secondary rows or negative monster sizes. It is not a DynamicPath collision pattern, radius, or full attack eligibility. Filter by type: `'player'`, `'monster'`, `'object'`, `'missile'`, `'item'`, `'warp'` |
| `game.unit(type, id)` | one unit or `nil`; same `size_x` metadata as `game.units` |
| `game.motion()` | frozen local-player client movement intent: `game_id, frame, player_id, area, map_revision, mode, active, path_flags, path_index, path_count, velocity, target_x, target_y, goal_x, goal_y, target_token_present`; optional `waypoint_x/y` for the current route point and `end_x/y` for the last reachable route point. `map_revision` reads the published collision-cache revision without refreshing collision. `active` requires native flag0x20, positive count, nonzero velocity and index below count. `target_x/y` are the current resolved path target, which native pathfinding may shorten; `goal_x/y` are the saved calculation goal, not necessarily the original request. Optional `path_target={type_id,id}` is included only when the cached pointer matches the client unit found by cached identity; that pointer is never dereferenced. `target_token_present` can be true even when that identity is unresolved. When player data exists, `pending_action` is its raw deferred-action-present flag, `queued_action` is its client action opcode (not a skill ID), and `pending_type/pending_id` are the separately cached deferred target. These may differ from the path target; neither proves request ownership. Completed/inactive paths can retain old goals/targets. Returns `nil, reason` for `no_player`, `no_path`, `leaving_game`, `path_owner_mismatch` or `invalid_path` (count outside0..78 or index outside0..count). Reports client intent, not server acceptance or interaction success. |
| `game.command_trace([limit])` | last 128 receipt-only ordinary-monster commands and local-player HP receipts in one process-monotonic dispatch order, oldest first (or last `limit`): `{sequence, game, frame, opcode, ...}`. `game` is actual `charon.game_id()` at receipt, including `0` when inactive; never inferred from frame rollback. `frame` is the receipt client frame. Second/third results: frozen current client frame and latest sequence; `limit=0` reads the watermark. Nonnegative integer limits only; values above capacity return the retained window. Sequence does not reset across games, and identical repeated commands remain distinct. Monster packets: `0x6B` actions 11/17 (coordinate ordinary A1/A2), `0x6C` actions 10/16 (target-directed ordinary A1/A2), and `0x6D` neutral. All have `monster,x,y`; attacks add `action,param`; `0x6B` adds raw `target_x,target_y,param2`, `0x6C` adds raw `target_type,target`; neutral adds raw `hp_percent128`. Identity/coordinates come from the packet even if no unit is loaded. `observed_available=false` means no matching client monster; otherwise frozen `observed_class_id,observed_mode,observed_phase256,observed_speed256,observed_cycle256,observed_record_frames,observed_sequence,observed_ordinary_valid` describe animation at receipt. A missing animation record has zero record frames and invalid ordinary timing. HP packets `0x18/0x95` reuse the vital decoder, exposing `reported_life,player?` captured before the native receipt handler. Existing `vital_trace` remains compatible and keeps its independent sequence and post-handler semantics. Loaded monster commands are queued before this receipt boundary and may apply later; receipt snapshots are not command effects or proof of local application. Receipt is neither server hit time nor a transport latency measurement. HP may aggregate or repeat; missing HP is not a miss. Lua results contain scalar copies frozen before allocation. Detect overwritten/omitted windows by sequence gaps. |
| `game.vital_trace([limit])` | last 128 local-player HP receipts (or last `limit`), oldest first, across games: `{sequence, frame, opcode, reported_life, player?}`. Opcodes `0x18/0x95` are recorded after the native client handler returns; `player` is present only when a local player exists. `reported_life` is the wire integer absolute HP: for ordinary nonnegative HP below 32768 life the sender floors fixed-point HP/256, and the client stores that integer times 256. This is not per-hit damage: notifications can aggregate hits or repeat HP. Second/third results: current client frame and latest process receipt sequence; `limit=0` reads freshness without events. Sequence increases even for unchanged HP and does not reset between games; frames may roll back and no authoritative game ID/epoch is supplied. Events can be missing before instrumentation, overwritten after 128 receipts, or omitted by `limit`; use sequence gaps to detect a lost window. Receipt frames are client observation times, not server hit timestamps. |
| `game.cursor_trace([limit])` | last 128 confirmed local cursor-item destructions (or last `limit`), oldest first: `{sequence, game, frame, player, item, class_id}`. Records packet `0x42` only when the same living local player and active `charon.game_id()` remain after the native handler, the cursor is empty, and the exact captured item is absent from the client unit table. A receipt proves destruction, not healing or a particular request. Second/third results: frozen current client frame and latest process sequence; `limit=0` reads the watermark. Sequence never resets between games; scope with `game` and `player`, and compare oldest retained sequence to the previous watermark to detect overwritten or omitted events. Uncertain cases produce no receipt. |
| `game.animation(type, id)` | client player/monster animation snapshot or nil: raw graphical `phase256`, actual `speed256` (256ths per game frame), `record_frames`, `sequence`, `ordinary_valid`, `action_kind`; ordinary playback adds `cycle256` and every nonzero `markers = {{frame, kind}, ...}` (zero-based frames, reads bounded to 144). Ordinary timing is invalid for sequences, records over 144 frames, nonpositive speed/cycle, or phase outside the cycle. Sequences instead add `sequence_phase256`, `sequence_speed256`, `sequence_cycle256`, `sequence_remaining256`, `sequence_mode`, with no markers/cycle256. For ordinary-valid monsters in mode4/5 with no current Skill, `attack_target_known` reports whether the current client presentation target is validated; only when true are `attack_target_type` (numeric unit type) and `attack_target_id` included. These fields are absent outside that scope. False/absence does not prove a coordinate attack: an unloaded or missing client target is also unknown. This is not an immutable swing target or a guarantee of ordinary melee behavior across special classes; repeated same-mode messages can retarget without restarting playback. All returned data is copied before Lua allocation. Markers are action kinds, not guaranteed damage events; target/phase do not prove attack start, server target, damage or an authoritative server hit timestamp. |
| `game.cast_animation(skillId [, ownerGuid=-1])` | prospective ordinary client cast animation for an owned Sorceress skill: Fire Bolt36, Charged Bolt38, Static Field42, Frost Nova44, Nova48, Town Portal scroll219/book220. Returns `{record_frames, base_speed256, speed256, cycle256, client_passes, fcr, effective_fcr, markers={{frame,kind},...}}`; marker frames are zero-based. `client_passes = ceil(cycle256/speed256)-1` counts client simulation passes from initialized phase0, assuming uninterrupted playback and unchanged equipment/stats. Returns `nil, reason` for unavailable/unsupported state, including transforms, sequences, missing inventory/animation, records outside1..144 frames, negative/overflowing FCR arithmetic, or speed outside0<speed<cycle. Reasons: `unsupported_skill`, `no_player`, `leaving_game`, `unsupported_class`, `skill_not_owned`, `unsupported_animation`, `transformed`, `inventory_unavailable`, `animation_unavailable`, `unsupported_timing`. Invalid negative skill IDs or owner IDs below-1 raise an error. Reads client data without starting a cast; does not predict marker dispatch times, server effect release, cast success, interruption, eligibility or cooldown. |
| `game.net_trace([limit])` | what the server has sent about rooms and the units in them, oldest first (the last 8192 events, or the last `limit`): `{ frame, op }` with `op` `'room'` or `'unroom'` (a room shown or hidden: `level`, and `x`, `y` its tile position), `'object'` (`type`, `guid`, `class_id`, `x`, `y` in subtiles) or `'remove'` (`type`, `guid`). Second result: the client's frame count now, the clock `frame` is on |
| `game.trade_trace([limit])` | last 128 client trade events (or last `limit`), oldest first, across games: `{ sequence, game, frame, direction, opcode, item }`. Outgoing `direction='out'`, opcodes `0x32/0x33`, adds `npc, flags, cost, sent` and is recorded after duplicate suppression; `sent` means transport accepted, not that the vendor acted. Incoming `direction='in'`, opcode `0x2A`, adds `operation, result, gold` (carried gold only; opaque receipt bytes are excluded). `sequence` increases per process; `game` is an observation epoch, incremented when client frames roll back (not an authoritative game ID). Second/third results: current client frame and latest process sequence. No event alone acknowledges an item effect or identifies a request: correlate sequence, operation and item with one outstanding transaction. |
| `game.stat(type, id, stat [, layer])` / `game.base_stat(...)` | a stat (life, mana and stamina are fixed point ×256) |
| `game.state(type, id, state)` | whether a unit has a state |
| `game.items()` | the player's items: equipped, inventory, belt, stash, cube and cursor |
| `game.inventory_slots()` | freshly reads the player's items in the same order as `game.items()`, with the cursor appended. Rows contain only `id`, `type_id`, `class_id`, `code`, `mode`, `location`, `page`, `grid_x`, `grid_y`, `width` and `height`, with the same omissions. The `type_id` and `id` still identify an item for `act` calls. |
| `game.belt_slot(item)` | automatic belt destination slot `0..15`, or `nil` when the owned inventory item has no eligible destination. Uses equipped belt capacity, the native same-kind potion rule across tiers, and auto-belt fallback into an empty bottom slot; refuses cursor occupancy, pending drinks/slides and game exit. Read again after acting: eligibility is not a transfer acknowledgement. Accepts an item snapshot or ID. |
| `game.skills()` | the player's skills: `id, name, level, base_level, left, right, usable, mana, charges, quantity, owner` (`owner=-1` is innate). All row values and names are captured before Lua allocation. Second return `complete` is true only when the client skill list exists and its entire list fits the 512-row capture budget; false for an unavailable list, truncation, or a cycle. A complete empty list can prove an innate skill absent; a partial array cannot. |
| `game.skill_info(id)` / `game.class_skills([class_id])` | Skills.txt facts: `name, class_id, required_level, max_level, prerequisites, passive, aura, element, state` (the state it puts on the caster, 0 for none), `animation_mode` (signed anim byte), `sequence_transition`, `sequence_id` (raw unsigned bytes), `client_start`, `client_do` (signed handler indices). Animation fields describe the table, not prospective duration or server effect timing. |
| `game.class_stats(class_id)` | Initial `{strength, dexterity, energy, vitality}` from the currently loaded client CharStats table. `class_id` must be an integer 0..6; returns nil outside a game, while leaving, or when the table/row is unavailable. These are class defaults, not current attributes or equipment bonuses; no stats or skills are changed. |
| `game.skill_damage(id [, level])` | `physical_min/max, elemental_min/max, element, to_hit_bonus, mana`, as the skill tree computes them for the player |
| `game.attack_damage()` | character-screen damage of the equipped weapon: `min, max` |
| `game.ui([panel])` | whether a panel is open, or a table of open panels (`inventory`, `npc_menu`, `npc_shop`, `waypoint`, `stash`, `cube`, `escape_menu`, `skill_tree`, `character`, ...) |
| `game.area()`, `game.level_name(id)` | current level id; localized level name |
| `game.locale(id)` | a localized string |
| `game.to_screen(x, y)` | screen pixel of a world position |
| `game.quest(id)` | quest state from the client's quest record: `completed` (reward collected), `reward_pending`, `completed_this_game`, `blocked_this_game`, `started`, `bits`. Act 1: 1 Den of Evil, 2 Sisters' Burial Grounds, 3 Tools of the Trade, 4 Search for Cain, 5 Forgotten Tower, 6 Sisters to the Slaughter |
| `game.quest_revision()` | process-wide count of full quest records applied by the client (server packet `0x28`, update type 6). Capture before requesting a refresh and poll for a different value on later ticks; unchanged quest bits still advance the count. Survives script reloads and game changes |
| `game.waypoints()` | `{ [level] = true }` for waypoints activated on this difficulty, as of the last waypoint panel opened (`nil` before any) |
| `game.level_info(id)` | Levels.txt facts for the current difficulty: `name, act, monster_level, density, unique_packs_min/max, waypoint, inside, monsters, unique_monsters` (spawnable class ids) |
| `game.hit_chance(class [, level])` | legacy character-screen approximation: `percent, block`, using the first nonzero class to-hit column, melee defence and displayed block; ignores attack mode and running penalties. Use `attack_chance` for an explicitly selected basic attack estimate |
| `game.attack_chance(class, mode, kind [, level])` | `{to_hit, block, provenance="class", includes_avoidance=false}` percentages conditional on an eligible attack reaching the player. Mode is 4 (A1), 5 (A2), or 7/8 (S1); kind exactly `"melee"` or `"ar_missile"`. Uses that class column even if zero, current player defence/level, melee Run auto-hit and actual moving block reduction. Omits unreplicated attacker bonuses and missile additional AR. Block is conditional on a blockable attack; not for auto-hit spells or pure elemental missiles. Level must be positive and within MonLvl.txt; nil for unavailable class/table/player level. |
| `game.monster_info(class [, level])` | MonStats/MonStats2 facts including `target_scan` (initial distance bound for the ordinary target scan, AiDist at current difficulty or 35 when zero, in integer subtiles using max axis difference plus half the smaller one rounded down. This cannot establish a target lock), `melee_range` (ordinary unsigned MonStats2 MeleeRng 0–254; absent with `melee_range_reason="weapon_fallback"` for 0xFF or `"table_unavailable"` for a missing secondary row). This is class geometry metadata, not skill range, collision/LOS, targetability, or a legal-attack guarantee; native size-adjusted distance and context extension are still required. Static attack facts are `mode_chart` (raw special-mode-chart byte), `attack_missile` / `attack2_missile` (signed IDs: negative absent, zero valid), `attack_has_additions` / `attack2_has_additions` (any raw slot matching A1/A2 with nonzero chance at this difficulty, regardless of element type), and `attack_moves` / `attack2_moves` (MonStats2 movement bits; omitted if the secondary row is unavailable). These describe the class, not its current skill, affixes, AI choice or attack eligibility; a class-based damage model must still check the observed ordinary no-skill attack, unaffixed actor and target, and retain class-estimate provenance. Other facts include `critical_chance` (raw Crit percentage; doubles physical, fire, lightning, magic, cold and poison damage together), `name, level, own_level, min_life, max_life, experience` and physical damage per hit `attack_min/max, attack2_min/max, skill_min/max` (all scaled with MonLvl.txt as the game does), `melee`, `ranged`, `threat` (MonStats.txt's own target ranking), `resist` (`physical, magic, fire, lightning, cold, poison`), `level_damage` (MonLvl.txt's damage figure at that level, which an elite's elemental additions are a percentage of), `regen` (MonStats.txt's DamageRegen: the monster heals that many 4096ths of its life every frame, 25 frames a second; a unique or a champion itself does not heal, its minions do), `ai_delay` (frames it stands idle after an animation before it next thinks: MonStats.txt's aidel, 15 where the column is empty), `swings` (how long its attacks take, from AnimData.d2: a list of `mode` (as for `missiles`), `frames`, `speed` in 256ths of a frame each game frame, and `hit`, the frame the blow falls on; one swing takes `frames * 256 / speed` game frames at its normal pace), `missiles` (what each animation lets fly: a list of `mode` (4 the first attack, 5 the second, 7 cast, 8 to 11 the skills, 14 sequence) and `id`, for `game.missile_info`), `additions` (what its blows carry besides, from MonStats.txt's three elemental slots: a list of `mode` (the attack mode the slot goes with), `type` (1 fire, 2 lightning, 3 magic, 4 cold, 5 poison, 6 life drain, 7 mana drain, 8 stamina drain, 9 stun, 10 random, 11 burning, 12 freeze), `chance` in percent, `min` and `max` scaled like the blow, `duration`), `boss, npc, undead, demon, killable, speed, run, cold_effect` (`speed` and `run` are MonStats.txt's Velocity and Run, in the units of a character's six walking and nine running). `cold_effect` is the signed slowing percentage for this difficulty; negative values slow, zero means no chill slowing, separately from cold resistance |
| `game.monster_value(class)` | Compact class record for area priors. Returns `level`, `min_life`, `max_life`, `experience`, `resist` (`physical`, `magic`, `fire`, `lightning`, `cold`, `poison`), and `ranged`, or `nil` for an unavailable class. Uses the same current-difficulty class level, life and experience scaling, base resistances, and ranged flag as the default `game.monster_info(class)` call. These are class values before actor modifiers. |
| `game.object_info(class)` | Objects.txt facts for a class id: `code, door, shrine, waypoint, subclass, operate, open_warp` |
| `game.difficulty_info()` | DifficultyLevels.txt facts: `difficulty, static_field_min, elite_damage_scale` (the percentage the game scales a champion's and an Extra Strong elite's damage bonus by) |
| `game.missile_info(id [, level])` | Missiles.txt facts for a missile that is not a skill's, in points: `min`, `max` (its own physical damage), `element` (as `additions`' `type`), `element_min`, `element_max`, `element_length`, `source_damage` (the 128ths of its owner's blow it carries), `of_skill` and `skill` (its damage is that skill's, not these columns'), `multishot` (false when an elite's Multiple Shots does not multiply it), `formula` (a formula on top, not worked out), `checks_to_hit` (ToHit column: this missile requests an AR roll; false does not prove collision or damage), `range` in frames, `velocity`. `level` defaults to a monster's missile level in this difficulty (1 in Normal) |
| `game.missile_path(id [, frames])` | offline-calibration snapshot of a loaded class-195 Lightning Enchanted missile's active randomized path (type 10), or `nil, reason`. `id` is the unsigned 32-bit client missile instance ID from `game.units`. Optional integer `frames` 0–77 adds a second result containing a conditional movement prefix from the same capture. Omission or `nil` returns the snapshot alone. |
| `game.bolt_arrivals(targets, frames)` | Project the player's loaded class-56 Charged Bolts over 1–16 updates against a dense list of 1–16 stationary `{x,y,size_x}` rows (size 2 or 3). Each projected first overlap returns `{id,target,offset}` with the missile ID, one-based row and update. Ties use input order. The list also carries `game_id, frame, player_id, area, seen, unsupported` and the optional `first_reason` for skipped missiles. Missing context or exceeding 512 scanned missiles or 24 owned bolts returns `nil, reason`. |
| `game.player_path(frames)` | Opt-in calibration snapshot and conditional prefix for an already-active player route, with integer `frames` 0–16. An unavailable capture returns `nil, reason`. |
| `game.missile_collision(id [, frames])` | Opt-in diagnostic for one modeled class-195 step. Returns the same raw snapshot as `game.missile_path(id)` and a second table with same-frame collision and room evidence, or `nil, reason` using the same capture rules. Optional integer `frames` 0–16 adds a third result with a conditional terrain-limited prefix. Omission or `nil` returns only the first two results. |
| `game.begin_missile_scan_trace()` | Arms a class-195 client scanner diagnostic and returns a trace handle, or `nil, reason`. One session at a time. Use `trace:read([after [, limit]])` and `trace:close()`. |
| `game.begin_send_trace()` | Diagnostic of the client sender `0x478350`, off until armed: returns a handle, or `nil, reason` (`busy`: one session at a time; `unexpected_sender_bytes`: a patch site is not as expected). While armed it replaces the sender's entry, its clock call (`0x478385`) and its transport call (`0x478525`); closing (`trace:close()`, collection of the handle, the game script's unload or failure) puts all three back, so with no trace the sender runs unchanged. It does not end with a game. `trace:read([after [, limit]])` returns `rows, cursor, latest, lost` like the scan trace (limit 0–512, default 512; a 4,096-row ring; `lost` counts rows overwritten since `after`). One row per call of the sender on the main thread, in completion order: `sequence, session, attempt` (entry order), `depth` (nested calls), `game` (`charon.game_id()`, 0 outside a game), `frame`, `size`, `opcode`, `bytes` (hex, at most 64 bytes; `truncated` beyond), `bytes_hash` (FNV-1a of all `size` bytes), `last_bytes` and `last_hash` (the same length of the last sent buffer `0x7BB3B8`, which is what the sender compares), `last_tick` (`0x7BB5B8`), `clock` (the tick the sender read) and `since_last`, `window` (0 for `0x3A`, 50 for opcodes `0x05`–`0x0A` and `0x0C`–`0x11`, else 200), `predicted` (`'send'` or `'suppress'` by that rule), `decision` (`'sent'` when the call reached `0x52AE50`, else `'suppressed'`), `transported` (sent rows: `0x52AE50` returned nonzero), `caller` (the return address at entry) and `stack` (up to eight more by the frame-pointer chain). Addresses in Charon are `C+0x...` offsets into its image (resolve with `Charon.map`), Game.exe ones plain. `trace:state()` reads the sender's last tick, its whole 512-byte buffer (`last_buffer`), the client's D2GS totals (`packets_sent`, `bytes_sent`, which count the direct senders `0x67`–`0x6D` too), and the session's `attempts`, `off_thread` and `overflow` counts. Packets the client sends without `0x478350` (leave `0x69`, ping `0x6D`, `0x67`–`0x6C`) do not appear. Client state only. |
| `game.umod_constant(row)` | the `constants` figure of a MonUMod.txt row (an elite modifier's size: 11 a champion's damage bonus in percent, 14 and 15 Extra Strong's, 28 and 31 the least and most of an elemental addition as a percentage of `monster_info`'s `level_damage`; 1 to 3 a minion's life bonus in percent by difficulty, 4 to 6 a champion's and 7 to 9 a unique's), or nil past the table |

Every unit has `type, type_id, class_id, id, mode, flags, x, y` (no position for
carried items). Monsters add `name, alive, attackable, life_percent, npc,
interactable, unique, champion, superunique, minion, boss, undead, demon,
mercenary, owner, enchants`. Objects add `name, code, door, shrine, subclass,
operate, open_warp`. Loaded shrines also expose the client instance's `shrine_code`
when its effect record is available. Items add `name, code, quality, quantity, max_stack` (the
last two only for what stacks), `location` (`container`,
`equipped`, `belt`, `ground`, `cursor`, `socketed`), `page, body_location,
grid_x, grid_y, item_level, identified, ethereal, socketed, runeword, width,
height`, plus `staff_mods` (the class whose skills the item type can roll) and
`class_only` (the class it is restricted to) from ItemTypes.txt when set. Players
add `name, class, level, alive`.
Missiles add `owner_type, owner` when known. Verified damaging ground-fire
effects add `ground_fire=true, ground_size` (1 point, 2 cross, 3 square).
This includes Fire Wall's two alternate client sprites; harmless blood and
decorative flames do not receive the flag. Ownership still determines whether
the effect threatens the player; absent ownership does not establish safety.

**Player path.** `game.player_path(frames)` freezes `game_id,frame,player_id,area`,
exact 16.16 `x,y` in subtiles, `goal_x,goal_y`, mode, path type/flags/index/count,
and the remaining `points` as a dense list of integer waypoints. It also records
`direction_x4096,direction_y4096,velocity,acceleration,step_scale,run_stamina_raw`,
`path_target_present`, and `queued_or_pending`. The second result is
`{conditional=true,requested_frames,status,steps}`. Each step gives
`frame_offset,x,y,path_index,consumed,direction_x4096,direction_y4096`. Consumed
waypoints are counted from the captured suffix. Native reset terminates the
prefix with `path_end`, and uses zero as the final row's index and direction.
`horizon` means the requested poses were computed, including zero frames.
Unsupported mode/layout, target/action, pace, and arithmetic return explicit
prefix statuses. Only ordinary active coordinate Walk/Run (modes 2/3, type 7)
is admitted for projection. The initial capture can also fail when the local
player or owned path is absent, inactive, unplaced, or malformed.

The projection holds the captured route, pace, and step scale and assumes
positive run stamina, accepted terrain/room steps, and no interruptions.
The native update under counter `f` contributes to the pose observed at `f+1`
if later callbacks preserve it. The binding queries an existing client route
and does not generate a route or dispatch movement.

**Charged Bolts in flight.** `game.bolt_arrivals` follows each supported missile's
remaining client waypoints at its current measured pace of 9/16 subtile per
update, stopping at countdown or path exhaustion. The initial double-advance
case is excluded. Each newly entered floor cell tests the target's center and
orthogonal neighbors, plus diagonal neighbors for size 3. The scenario holds
the targets still and assumes uninterrupted flight. Terrain, unlisted units,
future target motion and server effects can change the outcome. An overlap
predicts geometry only. The caller still needs a fresh observation of life or
death before confirming a kill.

**Class-195 missile path.** `game.missile_path(id)` returns ordinary Lua copies
scoped by `game_id,frame,area,id,class_id,mode`. `x,y` are the exact captured
16.16 position expressed in subtiles. `owner_type,owner` are the cached missile
owner tuple, present only when the native owner bit is set. The referenced
owner may already be unloaded. This lookup uses the client local-missile table.

`path_type=10`, `path_flags` and zero-based `path_index,path_count` describe
the owned active path. `points` is its unconsumed suffix, a dense array of
`{x,y}` integer subtiles starting at native `path_index`. The client aims at
these cells' centers (`x+.5,y+.5`). The first point can equal the current
center. Client class-195 creation (`0x4AD6E0`, callback `0x4E2ED0`) builds this
array using the same seeded random-path routine (`0x67A240`) as the Charged
Bolt kernel. The snapshot reads the materialized points directly. The fitted
contact radius and travel cutoff from `policy.bolt_contacts` are unrelated to
this observation. `path_target_present` reports only whether the cached target
token is non-null. A target check can stop or rebuild a path when the advance
routine uses that gate (`0x650840`, flag `0x40000` bypasses the gate).

`client_do` is the loaded class row's client frame handler index.
`missile_frame` is the signed unit-local `nCurrentFrame` read by `0x64A380`.
The basic handler (`client_do=1`, `0x4D30C0`) advances and decrements it, and
can remove the missile before it uses all waypoints. `step_scale` is the
captured signed value read by `0x44DB10`. In a native step, nonpositive values
use 1024. After any acceleration update, `q = (velocity * scale) >> 6` and
`(direction_x4096 * q) >> 12` (likewise Y) form the 16.16 movement components
before waypoint snapping and collision. These are native signed registers and
arithmetic shifts. `acceleration` is raw. When nonzero, `max_velocity` and
`acceleration_counter` are also captured for the native fifth-step update at
`0x6502D0`. Later steps use the then-current scale, live collision and missile
state. The snapshot supplies neither those future inputs nor a flight duration,
server trajectory or hit claim. Never extend a captured suffix across missile
removal or a missed identity interval.

With `frames` supplied, the second result is
`{conditional=true, requested_frames, status, steps}`. `steps` is a dense
prefix of rows `{frame_offset,x,y,consumed,path_index,direction_x4096,direction_y4096}`.
`frame_offset` is 1-based from the snapshot frame at 25 Hz in game time.
`x,y` are exact 16.16 positions expressed in subtiles. `consumed` counts
waypoints from the start of the captured suffix. `path_index` adds that count
to the snapshot's zero-based index, including on the terminal row where the
client may clear its path. Direction fields are the vector for the next
modeled movement and are zero when no active waypoint remains. Each step
uses the exact native snap and turn rules. A snap consumes the entire step.

`horizon` means the requested prefix was computed (including an empty
zero-frame request). `path_end` means path exhaustion or movement reset.
`lifetime_end` means the captured countdown expired under the assumed update
rate. The final row, if any, is the kinematic position before expiry handling.
`unsupported_state` covers unverified path flags, handler or mode, missing or
non-monster owner metadata, active acceleration, and a retained path target.
`invalid_input` means the captured counters or registers are outside the
projection's supported bounds. `arithmetic_limit` stops before an out-of-range
fixed-point operation. These statuses preserve the snapshot and any computed
prefix. A failed capture still returns `nil, reason`.

The projection assumes one basic client update per game frame, holds the
captured `step_scale` (1024 for a nonpositive value), and uses the captured
monster owner tuple to exclude the basic handler's local-player extra step.
The owner tuple records identity as held by the client and may outlast its
owner. Future steps assume resolvable rooms and uninterrupted movement and
countdown. They provide no claim about collision, missile presence, hits, or
damage.

Reasons include `not_in_game`, `missile_unavailable`, `unsupported_missile_class`,
`no_path`, `path_owner_mismatch`, `unsupported_path_type`, `invalid_path`,
`inactive_path`, `area_unavailable`, and `missile_data_unavailable`. Invalid
arguments raise an error. The binding changes no game state and returns no
native pointers.

**Class-195 collision probe.** `game.missile_collision(id)` reuses one capture.
Use the snapshot's `game_id,frame,id,area,x,y` as provenance and the modeled
step's origin. The evidence table has `kinematic_status` from a one-frame
`game.missile_path` projection, and `to_x,to_y` if that projection supplies a
step. Every query is anchored on the captured missile `anchor_room`, whose
`x,y,width,height,area` describe its client room in subtiles.

`width` is the path's native width selector. `move_mask,presence_flag` are its
terrain test mask and own presence bit. `prior_collision_flags` are the raw
accumulator at capture and can refer to an earlier step. `activate_frame` is
the signed missile activation counter compared against snapshot `missile_frame`
before native advance. `client_col,collide_kill,clt_src_town,town_allowed` are
client class-row gates. For a captured monster owner the probe also reports
`owner_loaded`, then `owner_room_present` if found and `owner_area` if known.
These record client lookup and room state at capture.

`samples` lists crossed cells tested in native order as `{x,y,flags?}`. Missing
`flags` means unavailable evidence. A returned sentinel such as `0x27` is a
known native answer. `accumulated_flags` ORs the observed answers and
`saved_cells` counts the accepted crossings when the trace runs. `destination`
appears when placement was checked, even on a same-cell step. It gives the
destination cell and `resolved` when known, with a `room` record on success.
The native width reader is read-only. A width-3 footprint requiring a room-grid
split is unavailable in this probe.

`status` is `geometry_allows`, `grid_blocked`, `room_rejected`,
`evidence_unavailable`, `no_modeled_step`, `unsupported_collision_state`,
or `unsupported_step`. This uses the observed mode-3 move mask `0x184` and
the stock presence flags `0` or `0x40`. Results describe the current grid and
room lookup for one proposed step. Actor filtering, the zero-velocity full-mask
recheck, particle state, and actual client interruption or expiry remain
outside the probe. The result carries no future grid, presence, hit, or damage
claim.

When `frames` is supplied, the third table has `conditional=true`,
`requested_frames`, `status`, and `steps`. Rows contain `frame_offset` (1-based
from the captured frame), `x,y` in subtiles, `accumulated_flags` for that step,
and `area` when known. It includes only poses admitted by the current grid and
room checks. This prefix supports native width 1, move mask `0x184`, and stock
presence flags `0` or `0x40` on the existing kinematically supported path.

An admitted step includes `crossed_cells={{x,y},...}` when captured path flag
`0x20000` establishes native saved-cell eligibility. The list contains up to
ten integer world cells in query order. Same-cell motion yields an empty
list, and nil means unavailable evidence. The stock kinematic admission
already requires the save flag, so its absence still stops the prefix.
These cells describe the modeled terrain traversal. Scanner invocation,
actor eligibility, and actual scanner returns are separate observations.

`horizon` means the requested poses were admitted, including zero poses for
`frames=0`. Otherwise `stop_offset` identifies the first rejected or unsupported
step, or the final accepted pose for `lifetime_end` or `path_end` (1 when there
was no such pose). Nonzero accumulated flags at a rejected step are copied into
`stop_flags`. A known grid stop produces `grid_blocked`. A known missing room
produces `room_rejected`; missing grid or lookup evidence produces
`evidence_unavailable`. The width-1 native sentinel `0x27` remains visible in
`stop_flags`. The second table preserves the raw one-step probe's statuses.

Each additional check starts at the previous accepted pose. Crossing to a
resolved client room changes the next check's anchor when path flag `0x1`
enables the native room transfer. With that flag clear, a crossing pose can be
admitted, but the next step stops with `unsupported_room_transition`. The prefix
holds the captured kinematics and queries the loaded client grid during the
same call. It makes no claim about future room loading, actor contact, missile
presence, hits, or damage.

**Class-195 scanner returns.** The diagnostic replaces only the scanner call
at `0x4D32EB` while armed and restores the stock call on close. A trace also
ends on collection, script unload or failure, or game end. Starting fails
with `busy`, `not_in_game`, `unexpected_scanner_slot`, or `session_limit`
when the corresponding prerequisite is unavailable.

`trace:read(after, limit)` returns `rows, cursor, latest, lost`, oldest first.
Pass `cursor` as the next `after`. Omitted or nil `after` starts at session
creation. Sequence numbers increase across sessions, and a cursor must be an
exact nonnegative integer within this session. The integer `limit` defaults
to 256. Limit 0 returns the watermark without consuming retained rows.
`lost` counts rows overwritten since `after` by the 256-row ring. A closed
or stale handle returns `nil, reason`. `close()` is idempotent.

Rows contain `sequence, game, session, frame, missile, missile_mode, cell_x,
cell_y, cell_index, cell_count, width`. The cell index is zero-based and
`width` is the native scanner argument. When the owned paths are available,
`missile_x, missile_y, path_width, collision_flags` and `player_x, player_y,
player_collision_pattern, player_collision_flag` describe the client state
just before the scanner call. Positions are exact 16.16 values expressed in
world subtiles. The local player identity, when present, is in `player,
player_mode, player_flags`.

`scan_room_x, scan_room_y` identify the post-move anchor origin when present.
`player_path_room_in_scan_list` and its zero-based `player_path_room_index`
describe the anchor's native adjacent-room array, with at most 32 slots checked.
`player_linked_in_path_room` checks up to 16 links in that path room's native
unit list. Unknown values are absent. These fields describe membership in
the captured lists. They do not establish which rooms or actors the scanner
visited before returning.

The actual scanner return is `target_type, target_id, target_mode,
target_flags`, all absent for a null return. `resolver_would_follow` applies
the caller's immediate dead-flag and mode predicate to that frozen return.
Rows only exist for calls the client actually made. A missing row supplies
no evidence of a miss. This trace records neither resolver effects nor
server hits, damage, or missile removal.

## Policy networks

YARB's bots make two kinds of choice with small neural networks whose weights
are written by hand, not trained: which combat action to take this tick
(`combat-v5`) and whether to prepare in the Forgotten Tower or push on
(`strategy-v2`). Both use the same pieces.

**Native scorer.** `policy.compile(weights)` validates and copies a network
into a model userdata and returns `model, inputs, hidden`. A network is
`inputs → hidden ReLU → 1 score`; its shape comes from the tensors
(`hidden = #b1 = #w2`, `inputs = #w1 / hidden`, each at most 64). `w1` is a
flat hidden-row-major array. Weights must be finite numbers in −1000…1000 and
the arrays dense; when the table has `features`, it must name every input.
`policy.rank(model, rows)` takes 1–64 dense rows of `inputs` finite numbers in
0…1 and returns the one-based index of the best row and every score. The first
candidate wins ties. Inference runs synchronously in C++ on the game thread
and does not read game memory or use FFI.

```
h = ReLU(W1 x + b1)
score = W2 h + b2
choice = first argmax(score over the legal candidates)
```

**Charged Bolt contacts.** `policy.bolt_contacts(from, targets, count)` ports
`lib.bolts`' existing deterministic path/contact model into C++. Positions have
finite `x,y` whose floors fit int32. `targets` is a dense array of 1…128 positions;
the first aims/seeds the volley. Integer `count` is 0…128. The result has one row
per bolt: `{victim=one_based_target_index, distance=path_subtiles}` or `{}` for a
miss. Exact contact ties favor the earlier target. Radius 1 and travel 7 are the
existing fitted assumptions, not verified native collision/lifetime limits;
distance is not impact time. Work is bounded by four segments per bolt per target.
The call reads no game state and sends no requests. `lib.bolts.contacts` exposes
these rows; `volley` preserves its target/others aggregate results. Older hosts
and scenes beyond the native size bounds retain the Lua calculation without
discarding targets.

`policy.bolt_aim(from, targets, count [, closing])` compares unit targeting with
ground clicks within three subtiles of the first target on each axis. Supply
1–16 positions and 1–24 bolts. The caster and first target must floor to game
coordinates in 0–65535. With `closing=true`, the solver also checks the target
one subtile nearer when the original distance exceeds 1.5. It returns `nil`
without an improvement. Otherwise the table gives `x,y`, mean modeled hits
`primary,others`, and the unit-cast estimates `direct_primary,direct_others`.
Neither total nor primary contacts may decrease in either scenario. Equivalent
bolt paths share work across clicks, with at most 480 traces per call.
Terrain, animation and damage are outside this calculation. The pilot's
`groundbolt` trial checks sight before sending a coordinate cast.

`policy.bolt_aim_cells(from, targets, count [, closing])` takes the same
arguments and returns the same fields. Also supply each target's `size_x`,
either 2 or 3. It checks newly crossed floor cells during the first 25
updates of each bolt. Size 2 covers the center and orthogonal neighbors.
Size 3 covers the entire 3×3 square. Earlier rows win overlaps. Among
improvements with equal contact counts the earlier total contact time
wins, followed by the smaller click offset. The model holds each scenario
still and assumes uninterrupted class-56 flight at the observed base speed.
It omits walls, unseen bodies, later motion, damage and interruption.
The pilot's `cellbolt` trial uses this geometry when all supplied sizes
are supported and keeps the original `groundbolt` calculation otherwise.

`policy.bolt_intercept(from, targets, count, course)` uses the same sized
targets and result fields. Supply `release` (1–16 client updates to the
action marker) and `dx`, `dy` (primary movement per update in subtiles,
each in [−2, 2]). Optional `points` lists up to three integer path cells in
order. The path scenario heads toward their centers. Two alternatives
continue along the observed direction at full and half speed. A stationary
target has one scenario. Other targets keep their captured positions.

By default, clicks are within six subtiles per axis of the captured
primary and within twelve subtiles of the caster. Set `course.click_radius`
to an integer from 1 to 20 to search the whole disk of that radius around
the caster instead. Clicks with the same horizontal coordinate and heading
share a volley. Ties prefer the click closest to the captured primary.
Check the line to the chosen click before dispatch.

Unit aim follows the primary to release. A coordinate cast fixes its aim
at dispatch. Each bolt counts its first geometric contact in the next 16
updates. The model omits walls and damage. A proposed click must improve
mean primary contacts without reducing mean total contacts. No improvement
returns `nil`. Optional `course.max_ms` (0–16) budgets the calculation from
binding entry. Expiry returns `nil, "budget"` and discards partial results.
Clock checks between click columns allow an in-flight column to finish.
The pilot's `interceptbolt` trial uses the incumbent `groundbolt` model
when size or motion evidence is unavailable. It keeps the unit cast on
expiry, a blocked aim line or no improvement.

`policy.bolt_positions(origins, targets, count, course)` compares the same
shots from a dense array of 1–12 `{x,y,delay}` origins. Coordinates must
floor to world subtiles in 0–65535. Integer `delay` is 0–12 client updates
from capture to cast dispatch. The primary advances for `delay + release`
updates before the volley, with the approach stop measured from that row's
origin. Other targets stay at capture. The same optional `course.click_radius`
and default click limits apply independently at each origin.
The result has one row per origin in the supplied order. When unit aim wins,
`primary,others` equal `direct_primary,direct_others` and `x,y` are absent.
One out-of-world forecast discards the batch and returns `nil, "unsupported"`.
One `course.max_ms` allowance covers the batch from binding entry. Expiry
discards every row and returns `nil, "budget"`.

**Physical melee risk (shadow model).** `policy.compile_melee(spec)` returns an
immutable compiled bank. Required fields are `max_life256` (native fixed-point
maximum life, 256…8388607), `bin_width` (HP; `bin_width*256` must be a positive
int32 power of two), and a dense `attacks` array of 1…32 rows. Each row requires
integer `min`/`max` damage stats and probabilities `to_hit`, `block`, `critical`
in 0…1; block is conditional on a hit, critical on an unblocked hit. Optional
`flat_reduction` and `resistance` are int32 physical-defense stats, default 0.
The builder uses native min/max clamps and half-open 1/256-HP rolls, one critical
roll before defense, and physical flat reduction before resistance. It models
normal unarmed physical attacks only; elemental hits, skills, affixes and attacks
stopping when an enemy dies are absent. Uniform independent rolls are an explicit
idealization of the game's RNG.

`policy.melee_steps(player, strikes, speed)` compares a stationary player to
straight steps under immediate and one-frame-delayed motion. Supply the
player's fractional `x,y` and integer `size_x`, up to 16 stationary monster
strikes with integer `x,y,size_x,range,frames` (1–16 frames until contact)
and a cost `seconds` in 0–3600, and speed in subtiles per second (0,100].
The results are up to 24 improving cells within eight subtiles on each axis
and the total exposure cost for holding. Each row includes `x,y,frames`,
`exposure` in seconds, and `gain` after movement time. A contact in either
scenario counts, and newly introduced contacts disqualify a step. This
uses the monster hit geometry only. Check hazards, collision, ownership
and actual client motion separately before relying on a step.

`policy.melee_leg(player, strikes, speed, x, y)` prices one proposed
straight run to the center of an integer destination cell, using the
same strike input and timing scenarios as `melee_steps`. It returns the
seconds of exposure for standing still, the seconds for taking the leg,
and whether the leg introduces any new contact. A strike counts once
if either start time puts the player in range. The comparison covers
the marker window even when the run continues past the last marker.
It excludes movement time, terrain, other bodies and projectiles.

`policy.melee_risk(model, reportedLife, events)` returns four numbers:
`death_lower, death_upper, expected_life_lower, expected_life_upper` at the final
event. `events` is a dense array of 0…128 `{seconds=..., attack=...}` rows;
seconds must be finite, nonnegative and ordered, and `attack` is a one-based
bank index. Same-time events keep caller order. `reportedLife` is the integer
wire HP (1…32767): the measurement-time floor of server fixed-point life, with
no guarantee about packet latency. Native death below one HP, latent fractional
initial HP and maximum-life clipping are included; dead states have zero expected
life and cannot revive. Empty events return zero death bounds and initial-life
bounds. Bounds cover discretization and the reported-life interval within the
supplied independent-event model, not model uncertainty or certified floating-point
rounding. The calls read no game memory and perform no actions or policy selection.

`policy.melee_risk_exact(model, initialLife256, events[, max_ms])` uses the same compiled
bank, ordered schedule and four returns. `initialLife256` is a caller-supplied
integer in 256…`max_life256`, in units of 1/256 HP. Both chains start from that
one value after subtracting 255 fixed units, then apply lower/upper grid rounding. These
conditional bounds cover grid binning within the same independent-event model.
The caller supplies which attacks occur in each scenario. The call does not
observe current HP, determine contact from position, or measure model uncertainty.

Compilation accepts optional `spec.max_ms`, and exact risk accepts the optional
fourth argument. Both take a finite number from 0 to 16 milliseconds. The
monotonic clock starts at binding entry, including Lua parsing and validation.
Invalid inputs still raise errors. A valid call with a zero or expired allowance
returns `nil, "budget"` and publishes no bank or risk values. Omission or `nil`
keeps the original behavior. The wire-HP evaluation has no wall deadline.
The kernels check cooperatively during compilation (up to 64 outcome rows per
chunk) and evaluation (up to 128 state visits per chunk). Validation, allocation,
container cleanup and Lua publication can run between checks. The allowance is
local to the call and cannot guarantee a frame deadline.

Construction caps each chain at 4096 states and the entire bank at 16384 outcome
work: each row costs the larger of its raw support and active normal/critical
candidates plus a nonzero miss/block outcome, before merging. These resource caps
are not an 8 ms runtime guarantee; repeated candidate schedules can exceed the tick
budget. Compile a bank once and reuse it while its attacks/defense/maximum are valid.
Changing its registry metatable or collector through `debug` invalidates binding
use; authentic userdata collection still works independently of the registry.

**Joint scheduled rollout (shadow primitive).** `policy.rollout(spec)` samples
only a supplied event schedule; it reads no game state, issues no requests and
does not select or score actions. All arrays must be dense:

```lua
local result = policy.rollout {
  actors = {{id=11, life256=1024, max_life256=1024},
            {id=22, life256=256, max_life256=256}},
  distributions = {
    {{probability=1, effects={{victim=2, loss256=256}}}},
    {physical={victim=1, min=1, max=2, to_hit=1, block=0, critical=0}},
  },
  events = {
    {frame=0, key=1, source=1, survives_source_death=false, distribution=1},
    {frame=1, key=2, source=2, survives_source_death=false, distribution=2},
  },
  player=1, horizon=25, seed=123, samples=64,
}
```

Actor `id`, event `key` and `seed` are exact nonnegative integers at most
9007199254740991. Actor IDs and event keys must each be unique. Actor, victim,
source, player and distribution indices are one-based; an absent event `source`
means the environment. `survives_source_death` is a required boolean: false
cancels that event if its source has died, true retains an already-released
effect. Frames/horizon are nonnegative uint32 integers; events must be ordered
by frame within the horizon, with caller order breaking equal-frame ties.

Each explicit distribution is a nonempty array of outcomes with finite
nonnegative `probability` summing to one within 1e-12. An outcome's `effects`
array may be empty; otherwise each victim occurs once. `life256`, `max_life256`,
`loss256` and optional `healing_before_loss256` (default 0) are int32 fixed-point
HP. Maximum life is at least 256; initial life is zero or at least 256 and no
greater than maximum. Each effect heals first (nonnegative healing capped at
maximum), then applies signed loss; negative loss heals. HP below 256 becomes
zero and dead actors never revive. Joint effects apply atomically to victims
alive at the event's start, before player death stops later events. An initially
dead player stops at frame zero. Otherwise `terminal_frame` is the death frame
or the supplied horizon.

A bank row may instead contain only `physical={victim,min,max,to_hit,block,
critical,flat_reduction?,resistance?}`. Physical defense fields default to zero.
This uses `compile_melee`'s reviewed normal unarmed physical attack model and
the same class/scaling/RNG limitations; it has no absorb healing. Physical and
explicit outcomes cannot share one row. All bank rows and effects are validated,
including unused rows, zero-probability outcomes and events after player death.

The result contains `samples={{life256={...}, terminal_frame=...}, ...}` in input
actor order, and `work={actors,distributions,events,outcomes,effects,
estimated_sample_work,event_visits,effect_applications}`. Draws depend on seed,
sample index and stable event key, so cancelling one event does not shift other
events' draws. These conditional finite samples are not calibrated death-risk
or confidence bounds.

Limits are 32 actors, 128 bank rows, 256 events, 1…256 samples, 16384 total
expanded outcomes, 65536 total expanded effects and 1048576 estimated primitive
work. Bank rows count once even when reused by many events. Physical expansion
also shares the entire bank's 16384 pre-merge construction-work budget. Inputs
are copied into a rooted POD scratch userdata (about 1 MB); native containers
exist only between Lua parsing and result allocation. Limits bound resources,
not an 8 ms execution guarantee. Validation failures raise Lua errors.

**Named features (`lib/scorer.lua`).** Scripts never index a feature row by
position. `scorer.new(weights, produced)` compiles the artifact and checks
that the features the caller produces are exactly the ones the artifact names;
`scorer:row{ name = value, ... }` builds a row (values clamped to 0…1, booleans
as 1/0, anything left out 0) and `scorer:rank(rows)` scores them. A renamed,
added or dropped input fails at load instead of silently reading zero, and the
order of inputs in an artifact does not matter to the code that fills them.

**Direct weight authoring.** `tools/author_policy_weights.py` holds both
networks as named equations and writes `scripts/lib/combat_weights.lua` and
`scripts/lib/strategy_weights.lua`:

```
python tools/author_policy_weights.py           # write the artifacts
python tools/author_policy_weights.py --check   # verify they match the source
```

```
score = bias + Σ BASE[f]·f + Σ out·ReLU(Σ coef[f]·f + gate_bias)
```

The first hidden units pass each input through unchanged (inputs are 0…1, so
ReLU is the identity on them) and carry the `BASE` preferences. One more hidden
unit per `GATE` encodes an interaction. The generator assigns the numbers
directly; there is no data set, optimizer or search. To change a policy, edit
the named coefficients, regenerate, and run the regressions. The artifacts are
ordinary modules, so a running script reloads them.

These are authored heuristics. They encode current hypotheses about good play
and are judged by end-to-end runs, not by a loss.

### Combat (`combat-v5`)

Every `combat.new(build)` ranks its offered candidates with this network: bolts,
Static Field, Frost Nova, staff or weapon attacks, Bash, an escape route, an
approach route, a step up beside the target (`close`, for a build with
`face`), and waiting. Target acquisition, potions, quest routing,
emergency portals and chicken stay outside it. Missile avoidance during travel
uses the same weights with attacks and approaches left out. Standing in known
ground fire is an immediate escape, before any ranking.

`lib/combat_forecast.lua` adds a diagnostic comparison after this ranking, at
most once per game second. It projects offered paths through an owned native
collision snapshot and bounds conditional incoming physical damage from
unfinished ordinary monster swings. It never replaces the selected action.
The log records the native game, player and capture frame, omitted sources,
scheduled event keys, frame offsets and attack modes, per-candidate HP and
death-probability intervals, and capture, projection and risk timing. Event
keys encode `monster_id * 256 + marker_frame`. Bounds start from the captured
client HP. Older hosts without the exact-state binding use paired sampling.
These forecasts are always incomplete: sources remain stationary and alive,
their client target and speed are held, client phase is assumed aligned with
server scheduling, and hit/block chances retain the player's current mode.
Damage uses unmodified class estimates. Outgoing attacks, future AI, healing,
unreported damage and notification delay are excluded. Nonmovement candidates
stand throughout the scenario. When a ranked cast and a current checked
escape leg are both available, the forecast also compares leaving now with
waiting the prospective cast's client animation passes and then taking the
same leg. Both trajectories use the same attack schedule and damage bank.
The conditional comparison leaves the selected action and survival rules
unchanged.

For Act I, set `store.set('bench.forecast_admission_trace', true)` to log the
source decisions of each deferred shadow prepare after immediate control. A
`forecast: admission` line carries the prepare's native game, frame, player and
area when available. `sources` lists `id/class/mode:reason` in inspection
order, up to 32 entries per part of a script-local `attempt`. The reason is
the first rejection or `admitted`.
`scan=partial` means preparation stopped during admission. `scan=not_started`
means it produced no source evidence, including failures before native capture.
`scan=complete` covers the supplied roster and can still accompany a later
prepare failure. Resolve budget failures include the stage in `budget_phase`.
`outcome` distinguishes `prepare_failed`, `resolved`,
`resolve_failed`, and a prepared ticket `discarded` without a solve. Admission
means the hypothetical attack was scheduled as input, with no evidence of
contact, a hit, or damage. Tracing is off by default and shares the existing
prepare budget. Internally, `forecast.prepare` takes an optional eighth argument `true`
to return this diagnostic snapshot as its third result, even on rejection.

Set `store.set('bench.forecast_melee_geometry', true)` in Act I to run the
deferred shadow in scope `conditional_pending_melee_geometry`. It uses the
same trajectories and pending client markers. Admission requires a finite
same-area position, ordinary A1/A2 playback with the retained player target,
and known ordinary static melee size and range. Class missiles, moving attacks
and unknown geometry are excluded. Affixes and attack additions do not decide
geometric admission. Sources are held stationary and alive. Their animation
advances from the captured phase at a held speed. Supported candidates return
`contact_count` and `contact_keys` for in-range markers, and the log prints
`in_range` counts.
These are geometric comparisons under the held scenario. HP and death fields
are absent. No chance, damage, mana, or hit outcome is inferred. The default
physical forecast and action selection are unchanged. The same deadline and
one-shot native context validation apply. For direct `forecast.prepare` calls,
the geometry option is an optional ninth argument `true`.

Each candidate is described by what it is expected to achieve
(`lib/neural_combat.lua`):

| input | meaning |
|---|---|
| `tempo` | its damage rate as a share of the best rate on offer. For a move: the rate from where it ends, for what remains of a 3 s horizon |
| `finish` | share of the target's remaining life it removes now |
| `progress` | for an approach that starts out of casting range: share of the gap it closes |
| `lethality_after` | how much of our remaining life the monsters in reach would take from where the action leaves us, as `x/(1+x)` of that share `x` (0.33 = half, 0.5 = all of it). Over 4 s for a position; for a strike, see below |
| `outlast` | share of what a fight may cost (life plus part of the healing in hand) that is left once the threats in reach are dead, fighting from where the action leaves us; 0 when the fight is not decided there |
| `missile_after` | projectile danger where the action leaves us (native lane danger / 2), scaled by the share of our remaining life such a missile takes (a quarter or more counts in full) |
| `move`, `time` | whether it walks; seconds it commits (capped at one) |
| `mana`, `mana_cost`, `thrift` | mana fraction; the cast's cost / maximum mana; its damage per mana as a share of the best the mana could buy (1 for what costs none) |
| `nova`, `target_chill`, `kite_intent` | Frost Nova; the target is unchilled, chillable, in Nova's reach and in sight; the first ranking chose escape |
| `continuity`, `target_priority`, `wait`, `engaged` | same action family and target as last time; elite or resurrector target; doing nothing; a fight is on (not the travel-time missile check) |
| `relief` | for Frost Nova in a fight: the `lethality_after` of standing where she is that the chill takes away (before less after); 0 for everything else |

**Damage dealt** comes from the client's skill and monster data. What a
volley of Charged Bolts puts on one target is measured (`LANDING`): 0.85 of
it from the next subtile, 0.47 from there to four subtiles and less beyond;
stray bolts find the target's neighbours and whatever stands between us and
it, a melee monster walks into a volley already
in flight, and every recent cast that did no damage discounts the estimate
from here. Damage is capped by the life it can still remove, so two attacks
that both kill are equal and the cheaper wins. An act boss's row carries the
boss's own life and damage; other uniques are scaled from their class.

**Damage taken** comes from `value.dps`, and from the game's data alone: the
monster's blow (the stronger of its two attacks and of what its animations
let fly, with what MonStats.txt says the blow carries, scaled by MonLvl as
the game does and raised as an elite's modifiers and the auras on it raise
it), as often as it can swing (`value.cadence`: one attack animation from
AnimData.d2 and then its `ai_delay`), by the chance the blow lands on her
(`game.hit_chance`) and by the share of that a class has been seen to land
while she stood in its reach (`value.lands`, which only ever lowers it). A
melee monster threatens fully within 2 subtiles and not at all beyond 9; a
shooter in sight counts half wherever we stand (dodging handles its
missiles). A chilled monster walks and swings by its own cold effect
(`value.chill`: half speed for most of Act 1), so it reaches half as far and
its animation takes twice as long. Only monsters in line of sight count.
What drains her mana counts as harm (`value.harm`: MonStats.txt's mana-drain
additions, and an elite's Mana Burn). Striking a Lightning Enchanted elite is
charged to the attack that strikes it (`value.answer`): eight bolts back for
a hit, most of them on her from beside it, few from afar. Nothing she loses
marks a monster as hitting harder than its data says. Because the share is
of the life that *remains*, the same pack matters more as life drops.

**Two kinds of fight are settled where she stands instead of kited.** A duel:
an act boss must die, cannot be shed and has more life than any kite is worth.
And staff work: out of mana where the campaign allows swinging (areas whose
monsters are level two at most), waiting for mana costs more time than
clubbing what dies in a few blows and hurts little. For every other fight
`outlast` is 0 and exposure counts in full: with spells in hand against packs
these plans were tried and withdrawn, because every one of eighteen sudden
losses of life in a run followed an attack they had allowed at an exposure of
0.3 or more.

- *Staying.* The fight is finished where we stand: each cast is the better
  of Static Field (a quarter of the current life of everything in its reach)
  and the best volley, until the threats in reach are dead, with a quarter
  added for what goes wrong. `outlast` is the share of the life budget that
  leaves; it is 0 when the fight needs more than 14 casts or more mana than
  the pool and the potions carried. The exposure thresholds below move up
  with it: Andariel alone at 88% died in 14 seconds of this. Staff work is
  budgeted in life alone (its point is to save the gold that potions cost)
  and walks straight up to its target when no safe route ends beside it, so
  three Fallen are clubbed and a pack that needs many blows or hits hard is
  left to the kite as before.
- *Striking* (duels only). With an escape route on offer, one cast costs the exposure of
  that cast and the first steps away (1.2 s) plus what leaving costs anyway.
  The step away is then owed: until the exposure has dropped or 2.5 s have
  passed, the next cast in danger is judged in full again. This is how a boss
  with a thousand life that outruns us is fought: Static Field when she
  arrives, away, again. With at least 60% of our life in hand the step is not
  owed and every cast is a strike: stepping away from a boss that outruns us
  buys nothing, and one strike in 2.5 s took thirty seconds beside Andariel
  for three quarters of her life.

Weights: `6·tempo + 2·finish + 2·progress − 14·missile_after − 0.4·move −
0.5·time − 0.5·mana_cost − 0.1·nova + 0.15·continuity + 0.3·target_priority −
0.2·wait`, and these gates:

| gate | effect |
|---|---|
| `exposure` | `−14·ReLU(lethality_after − 0.6·outlast − 0.1)`: free up to a ninth of the life that is left, so weak monsters are no reason to move |
| `heavy_exposure` | `−30·ReLU(lethality_after − 0.6·outlast − 0.2)`: steepens so that a real escape wins near 0.3. In live play nearly every large loss of life followed a choice made at 0.3 or more |
| `grave_exposure` | `−14·ReLU(lethality_after − 0.6·outlast − 0.4)`: steepens again past two thirds of the life that is left |
| `idle_in_a_fight` | `−1.5·ReLU(wait + engaged − 1)`: standing idle with a target achieves nothing |
| `scarce_mana` | `−3·ReLU(mana_cost − 0.35·mana + 0.1)`: a last sliver of mana is not spent on a weak cast |
| `wasted_mana` | `−12·ReLU(0.5 − mana − thrift)`: below half a pool, mana waits for what it buys most with (Static Field on a boss about to arrive, not a volley from where one bolt in ten connects) |
| `chill_before_kite` | `+24·ReLU(nova + target_chill + kite_intent − missile_after − 2)`: chill a reachable target before kiting it |

The ranking runs twice at most. The first pass leaves out a Nova whose only
purpose is a kite setup. If that pass chooses escape, `kite_intent` is set on
every candidate and all are ranked again, so an unchilled target in reach is
chilled first. Nova's cooldown, mana and usability still apply.

**Legality and execution.** Lua offers only usable, affordable skills in range
and line of sight, and routes whose every segment is clear of ground fire. A
weaker bolt is masked while the strongest learned bolt is unaffordable (the
build does not fall back to a one-point skill); staff hits are offered where
the campaign allows them. Native path finding supplies the escape and the
approach, cached for up to 120 ms. Animation ownership, refused requests and
movement progress budgets stay in the executor (`lib/combat.lua`), which also
publishes the policy's projection of the fight in hand: `combat:winning(margin)`
for the survival rules, and the mana the fight needs, so that a mana potion
is drunk at its first cast rather than when the pool is empty.

`combat:spend_points(me)` owns one stat or skill allocation at a time, persisted
in `store` for the current `charon.game_id()`, player id and character name.
It returns `state, receipt` and publishes `allocation_state` and
`allocation_failure` on the combat instance. Only an increase of exactly one
in the selected base stat or innate skill's `base_level` proves completion;
gear bonuses, item-owned skills and unspent-point counters do not. The next
allocation starts on a later tick. An unanswered request fails at `lib/action`'s
default frame budget and retains ownership across reload without resending;
late exact proof still completes it. Inconsistent ranks or an explicit native
refusal remain failed. Failure pauses allocation only, while upkeep continues
to poll client evidence. Missing base metadata or a live player blocks sending.
Receipt publication is marked incomplete before fields are written and complete
only afterward. Partial or malformed durable records stay quarantined across
reload; storage and observation errors return allocation failure without stopping
combat. If storage cannot record ownership, the current instance quarantines
locally and never dispatches. Skill proof requires an explicit innate owner
sentinel (`-1` or `4294967295`) and `game.skills()`'s second return must be
`true` (a complete native list). An incomplete list cannot establish a baseline
or prove a rank change; only a complete list can establish absent innate rank zero.

Every changed choice, and an unchanged one once a second, logs the version,
target and its distance, life, mana, exposure (with the measured correction),
`outlast`, missile danger and every candidate's score, so a bad decision can
be traced to the candidates, the inputs, the weights or the execution.

The pilot's opt-in `+bossdelivery` arm can defer only its elective
hurt/no-scroll/no-near-town dead end while fighting an already damaged,
engaged Andariel. The normal health-potion poll must prove consumption of
the caller's exact ordinary healing item. A confirmed inactive-to-active
onset anchors the native aggregate healing episode; an acknowledged top-up
while it remains active updates the latest dose without claiming that dose's
individual native contribution. Instant rejuvenation and an already-active
effect of unknown origin cannot supply this proof.

Admission also requires a current validated healing projection reaching the
existing retreat reserve, no dry/stuck condition, and ordinary control ready
to decide or a presently verified checked retreat/cast. Native cast proof is
retained by normal neural execution, without wrapping the bindings. After a
deferral is granted, reaching the reserve, a new dose, a missing recovery
frame, interruption, context/state change or lost evidence consumes it; the
same aggregate episode cannot re-arm. A fresh witnessed episode may qualify.
The arm issues no action and leaves higher emergency and quest handling intact.
It is an experiment pending matched live replay, not a validated safety bound.

### Tower strategy (`strategy-v2`)

At campaign decision points one network compares optional Forgotten Tower
preparation with the next main-route area after Black Marsh. Mandatory quests,
town services, corpse recovery, supplies and emergencies keep their priority.

Normal sorceresses become eligible after the Den, from level five, once Black
Marsh is reached, its waypoint is known, or a descent is under way. A descent
in progress is committed. Level eleven, three failed searches or no route make
the Tower unavailable. Choosing progress ends preparation for this character
and session; inside the Tower it leaves the game to resume from town.

| input | meaning |
|---|---|
| `progress`, `tower` | which candidate this is |
| `bolt_gap`, `control_gap`, `level_gap` | `(4 − bolt_rank) / 4`; missing Nova and Static (half each); `(10 − level) / 4`: preparation is favoured to about level nine, less as its wall time grows |
| `xp_value`, `travel_cost`, `reset_cost` | the candidate's share of both `leveling.prior` values; route hops / 6; the Tower needs a new game |
| `first_clear`, `commitment` | the Countess was never killed; a descent is under way |
| `failures`, `tower_time` | failed searches / 3; wall time since preparation began / 600 s |

The priors are estimated experience per damage times area density: comparable
area values, not measured rates. The network rewards missing controls, bolt
ranks, early levels and a first clear for the Tower, and charges travel,
resets, failed attempts and time already spent. Each changed decision logs both
utilities and their inputs.

## `act`: doing things

Calls return immediately; watch `game` to see the result. Movement, attacks and
interaction go through the client's own command path, so the character animates
exactly as for a mouse click.

| call | does |
|---|---|
| `act.ready()` | the player can start a new action now |
| `act.players(count)` | submit only `/players N` through the native client command path; exact integer 1–8, supported single-player/local-host mode and active player required. Returns whether a new native-command acknowledgement matches the requested count. Like Charon's manual command, this saves the setting and persists across games; local test harnesses must back up and restore settings |
| `act.move(x, y [, walk])` | walk or run toward a point, replacing a queued interaction as a new ground click does (short range; use `map.path` for long routes); returns whether the native local path search succeeds, not whether movement completes |
| `act.move_observed(x, y [, walk])` | same coordinate request once, returning the same native boolean followed by a frozen client motion receipt |
| `act.move_to(unit [, walk])` | run toward a unit |
| `act.select_skill(hand, id [, owner])` | put a skill on `'left'` or `'right'` |
| `act.cast(hand, x, y)` / `act.cast_at(hand, unit [, stand_still])` | Use the hand's skill on a point or unit; returns a synchronous receipt. `started=true` proves a new ordinary client attack/cast animation for the selected skill and requested target; `false` means unconfirmed, including same-mode requests, sequences, transformations and approach actions. Neither value proves release, server acceptance or a hit. Fields: `frame, player_id, area, action, hand, skill_id, skill_owner, skill_mode, current_skill_id, current_skill_owner, before_mode, after_mode, phase256, cycle256, speed256, ordinary_valid`, plus requested `x,y` or `target_type,target_id`. Skill IDs/mode are `-1` when unavailable; owners are signed (`-1` innate). |
| `act.interact(unit)` | talk, open, or use a waypoint, portal or stairs (stand next to it) |
| `act.use_shrine(object, expected_code)` | Single-player immediate use of a loaded shrine at native range with a clear interaction line. Admits refill (1), health (2), mana (3), stamina (14), and experience (15). Returns whether the client action was submitted. Observe the shrine's mode for consumption and the player's vitals or state for the effect. |
| `act.pickup(item [, to_cursor [, nearby_only]])` | request a ground pickup; returns whether a request was sent. `nearby_only` checks live client ground mode, rooms, native range and wall/door collision before sending; it does not confirm receipt or guarantee server range under latency |
| `act.pickup_in_reach(item)` | read-only check of the same client gate as `act.pickup` with `nearby_only`. Accepts an item snapshot or unsigned 32-bit item ID. Returns false if the item or active game context is unavailable, or the gate fails. Malformed arguments raise an error |
| `act.use_belt(slot [, mercenary])` | use belt slot 0–15 (0–3 is the bottom row); returns `false` without sending while an item occupies the cursor. Otherwise no return value; consumption still requires client evidence. |
| `act.add_stat(stat [, count])` | spend stat points: 0 strength, 1 energy, 2 dexterity, 3 vitality; count must be 1..unspent points |
| `act.add_skill(id)` | spend a skill point |
| `act.waypoint(level)` | travel from the open waypoint panel (interact with a waypoint first) |
| `act.use_item(item)` | right-click an inventory item: town portal scroll or tome, potions |
| `act.to_belt(item)` → sent | move an eligible owned inventory potion to the belt. Rechecks `game.belt_slot` immediately before sending; returns `false` for a full/incompatible belt, cursor occupancy or pending settlement after a drink: a potion that was drunk is still in it, or a column has a potion above an empty cell. The server answers this request at once but tells the client that a column slid down only at the end of its frame; the two out of order leave the client holding a potion in no inventory, and the game halts when that potion next moves (`HandleItemUpdateStats`, Item.cpp line 3166) |
| `act.pick_item(item)` / `act.place_item(item, page, x, y)` | lift an item onto the cursor; put the cursor item into a cell of `inventory`, `cube` or `stash` (cube and stash must be open) |
| `act.identify(item, scroll)` | read a scroll of identify (`isc`) on an unidentified item she carries; the cursor must be empty |
| `act.equip_action(item, slot [, ignore_requirements])` | what putting `item` into a body slot would do, by the client's own check: `0` it does not go there or she cannot wear it, `1` into the empty slot, `5` swap with what is worn, `2`/`7` a two-handed weapon in place of one or two held items. Slots: 1 head, 2 amulet, 3 body, 4 right hand, 5 left hand, 6 right ring, 7 left ring, 8 belt, 9 boots, 10 gloves. The item may be in the pack, on the ground or in a shop |
| `act.equip(slot)` | put the cursor item into a body slot as a click on the inventory screen does; returns `sent, action`. What was worn there comes back on the cursor: place it with `act.place_item` |
| `act.transfer_gold(way, amount)` | `'deposit'` inventory gold into the open stash or `'withdraw'` it; stash gold survives death (`game.me().stash_gold`) |
| `act.close_panel(name)` | synchronously close `"stash"`, `"inventory"` or `"belt_rows"` through the panel's native teardown; true when closed (including already closed), false while leaving the game; no queued Escape |
| `act.leave_game()` | leave the game, as the escape menu's Save and Exit does; the menus return (close the escape menu first) |
| `act.key(vk)` | press a key in the game window |
| `act.request_quest_refresh()` | submit the stock full quest-record request (`0x40`) through the normal client sender without changing any panel. Returns no values. The sender may suppress the request. Capture `game.quest_revision()` before calling and wait for it to advance to observe a newly applied full record |
| `act.quest_log(open)` | open or close the quest panel through the native UI command, independently of key bindings. `open` must be a boolean. Returns whether the requested panel state is active; opening may be refused by native UI guards or its 250 ms reopen debounce. Only a closed-to-open transition requests fresh quest data; requesting an already-open panel leaves it unchanged. Poll `game.quest_revision()` for the reply |
| `act.send(bytes)` | send a raw client request |

`act.move_observed` reports the normalized request `x`, `y`, `walk` and the
pre-dispatch `game_id`, `frame`, `player_id`, `area`, and `map_revision`.
`same_context` confirms the same actor, game, area, client frame, and published
collision-cache revision before and after dispatch. A comparable post-dispatch
snapshot is returned as `motion`, with the movement fields of `game.motion()`.
The surrounding receipt carries `game_id`, `area` and `map_revision`.
`matched_before` marks an already active path with the same saved goal, even
if it had a unit target. It is omitted when the prior path could not be read.
`before_reason` and `motion_reason`, when present, describe failed motion captures.

`status` is `refused` for a false native return, `state_missing` or
`state_changed` when observations cannot be compared, or one of these path
observations after admission:

- `retained_target` means a resolved path target or deferred action remains.
- `inactive` means there is no active path in walk, run, or town-walk mode.
- `other_goal` means the saved goal differs from the requested point.
- `adjusted_path` means the saved goal matches and the resolved target or path end differs.
- `ambiguous` covers unresolved target or pending data, an unknown prior path,
  or an exact path whose goal was already active before dispatch.
- `active_exact` means an active coordinate path now has the requested saved
  goal, resolved target, and end. The prior capture had no active path to that goal.

These observations cover synchronous client state. Progress, arrival, server
acceptance, and whether native movement follows a proposed trajectory require
separate evidence.

## `map`: layout and path finding

Levels of the current act are generated on the client from the game seed, so
the whole layout is available before it is explored. Path finding runs in C++.

| call | returns |
|---|---|
| `map.path(x, y [, {step=15, levels=..., avoid={{x, y, radius}, ...}}])` | waypoints `{ {x, y}, ... }` from the player to a point, with route metadata below, or `nil, reason`. Planned over the player's level and any level that shares open ground with it within 40 subtiles of her (a road can run along a border). `avoid` is ground to keep off (a dangerous pack): the route goes around every zone when such a way exists and is not much longer than the direct one (twice its cells plus 60), and the second result is then `true`. A zone that holds the player or the goal is ignored |
| `map.path_to_level(level [, {step=15, avoid=...}])` | waypoints that end just inside a neighbouring level; `avoid` as above. Same route metadata as `map.path` (below) |
| `map.begin_path(x, y [, {step=15, levels=..., avoid=..., reuse_goal=false}])` | opt-in point route job, `capture_ms, level_load_ms`, or `nil, 'busy'`. Uses the same capture rules and goal snapping as `map.path`. Finite coordinates floor to world cells. Optional `levels` is a dense array of integer level IDs in the current act. `step` and `avoid` have the same validation as `map.begin_level_path`. Strict boolean `reuse_goal=true` enables the retained reverse search below. Optional `owner` (a string of at most 31 bytes) names the caller for `map.route_job_holder`. Both jobs share one process slot and frame gate |
| `map.begin_level_path(level [, {step=15, avoid=...}])` | opt-in job for the same route selection as `map.path_to_level`, `capture_ms, level_load_ms`, or `nil, 'busy'` while another job holds the process slot. `step` is an integer at least 2. Optional `avoid` is a dense array of at most 64 `{x,y,radius}` zones with finite coordinates and finite nonnegative radii, capped at 40 subtiles as in the synchronous planner. Takes `owner` as `map.begin_path` does |
| `map.route_job_holder()` | `nil`, or `{owner, frame, game, state}` of the route job holding the shared slot: the owner it was begun with, the client frame of its capture, the game id, and `'running'`, `'finished'`, `'stale'` or `'failed'`. For diagnosing a caller that waits on `'busy'` |
| `job:step([max_work [, max_ms]])` | returns `status, work_used, elapsed_ms, phase, stale_reason`. At most one phase advancement per client frame across point and level jobs in the game. Integer work 0–65,536, default 256. Optional finite wall allowance 0–16 ms (`nil` omits it). Zero work or an already exhausted allowance polls without claiming the frame. `work_used` totals the units charged by this call. `phase` names the operation performed and is nil when the call only polled. `stale_reason` is nil unless the job is stale: `'moved'` (her cell, area or player changed first), `'collision'` (the collision revision changed first) or `'player'` (no player in the job's game) |
| `job:result()` | returns `waypoints, prepare_ms, serialize_ms, detour`. Waypoint table and metadata match the corresponding synchronous path call. `detour` is true only for an accepted avoid route. Returns `nil, status` until a current, completed route is available |
| `job:observation([include_collision=false])` | returns historical route capture metadata. Strict boolean `true` requests a second result with the original padded collision bytes, capped at 4 MiB. See the return shapes below |
| `job:close()` | releases the job and its process slot. Safe to repeat. Garbage collection also releases the slot |
| `map.begin_detour(via_x, via_y, goal_x, goal_y [, fixed_origin])` | distance query for the player cell, a via point and a goal in the current area. Takes integer world cells. Returns `job, capture_ms` or `nil, reason` (`busy`, `not_in_game`, `identity_unavailable`, `stale`). Pass boolean `true` to keep measuring from the captured cell while the player moves within this area. The detour slot and frame gate are independent of route jobs. |
| `detour_job:step(max_work [, max_ms])` | returns `status, work_used, elapsed_ms`. Work is an integer 0–65,536. The optional finite wall allowance is 0–16 ms from binding entry. Zero work or time polls the job. At most one positive-work step per client frame. Status is `running`, `found`, `unreachable`, `limit`, `stale`, `closed` or `failed` after a native error. |
| `detour_job:result()`, `detour_job:close()` | returns `{to_via, via_to_goal, direct, extra, game, player, area, frame, start_x, start_y}` after a successful search, or `nil, status`. The frame and unsnapped start cell describe the original capture. Both step and result check the game, player, area and collision revision. They also check the current player cell unless `fixed_origin` is true. Close is idempotent. The job holds its slot until close or garbage collection. |
| `map.arrival_field{radius=30, speed=6, monsters={{x=100,y=200,speed=4},...} [, contact=false [, recovery=false [, allow_hypothetical=false]]]}` | immutable local arrival snapshot userdata, or `nil, reason` when the current level's layout cache is not warm or current actor footprint ownership/patterns are unsupported. A rejected supplied monster source returns `nil, reason, rejection` (diagnostics below). Radius is an integer 1–40, speeds are finite positive subtiles per second, and there may be up to 128 dense monster entries. Center sources are `{x,y,speed}` with integer coordinates or `{id}` for strict conditional ordinary client locomotion. With `contact=true`, sources use `{id}` or `{id,assumed_speed}` and capture ordinary melee geometry. `recovery=true` supports ordinary monster get-hit with `{id}` contact sources. Combining `recovery=true` with assumed rows requires the boolean `allow_hypothetical=true`. Combining `id` with `x/y/speed` is an error. |
| `field:step()` | initializes each search when its phase starts, then advances components/clearance, player travel, monster center arrivals, and requested contact arrivals in chunks of at most 64 cells/pops/contact-work units. Returns whether all requested phases are complete; no partial field is exposed. Projection alone uses the capture without initializing these searches. Step timing includes setup; a chunk or allocation can exceed the soft 1 ms scheduling budget |
| `field:sample(x,y)` | only after completion: `player_seconds, monster_seconds, wall_clearance, component, scope, bounded=true, within_snapshot=true`, plus `contact_seconds` only when requested. `monster_seconds` always describes center arrival. Outside-window coordinates or pending/failed fields raise an error |
| `field:info()` | capture `frame, level, player_id, center_x, center_y, origin_x, origin_y, width, height, monster_count`, `complete, failed, bounded, provided_sources_complete, contact, scope`, and `construction_ms, capture_ms, last_step_ms, total_step_ms`. Contact mode also exposes `player_size_x=2`, `assumed_sources`, `recovery_sources`, source `size_x,resolved_range`, and cumulative frozen `contact_work` counters (below) |
| `field:retreat{refuges={{x,y},...}, horizon=seconds [, start={x,y}]}` | completed, nonfailed, nonclosed snapshot only. Uses its frozen player speed, collision/occupancy and requested monster deadlines: ordinary contact when `contact=true`, otherwise center arrival. No live reads or speed override. Required dense refuges array (0–128 entries), integer in-snapshot coordinates, finite positive horizon; start defaults to the captured center. Returns frozen `frame,player_id,level,start={x,y},horizon,latest_departure,reachable,path={{x,y},...},scope,bounded=true`. The scope records how the deadlines were derived (below). |
| `field:retreat_leg(path, horizon, max_work, max_ms [, allow_hypothetical=false])` | same-frame, ordinary contact capture only, radius at most 12 and at most 8 supplied sources. Computes the contact-arrival field and propagates deadlines backward along the specified leg. The path uses `map.evaluate_safe_leg`'s format and the final cell is the sole proposed refuge. Returns `latest_departure` in seconds, `contact_profile` (below), `scope`, `assumed_sources`, `recovery_sources` and capture provenance including `map_revision` when the refuge gains contact time after the walk and every supplied step is legal under the captured collision and occupancy, including diagonal corners. Otherwise returns `nil, reason` (`budget`, `stale`, `no_refuge`, `different_leg` or `unsupported`). Assumed rows require the final boolean argument `true`, and repeated IDs in a hypothetical field return `unsupported`. Takes a finite positive horizon, 0–65,536 total work units and a finite 0–16 ms wall allowance, checked every 128 units. Departure slack can be negative. Use `map.evaluate_safe_leg` for live tactical admission. |
| `field:contact_legs(points, start_x, start_y, lock_s, horizon_s, max_work, max_ms)` | same-frame strict ordinary contact diagnostic for up to 32 supplied endpoints, with one contact solve. Returns `held_contact_s`, ordered `legs`, and capture provenance (below), or `nil, reason` (`budget`, `stale`, `no_sources` or `unsupported`). |
| `field:begin_retreat{refuges={{x,y},...}, horizon=seconds [, query_cells={{x,y},...}]}` | from a complete, open snapshot. Returns `job, copy_ms, setup_ms`, or `nil, 'busy'` / `nil, 'stale'`. Same refuge and horizon rules as `field:retreat`. Optional `query_cells` limits which cells the job must answer and can sample. |
| `retreat_job:step(max_work [, max_ms])` | returns `status, work_used, elapsed_ms`. Integer work 0–65,536 and optional finite wall allowance 0–16 ms (nil omits it). Zero work or exhausted time polls without claiming the frame. At most one positive-work step per game/client frame across retreat jobs. Status is `running`, `complete`, `stale`, `closed`, or `failed`. |
| `retreat_job:sample(x,y)` | for an integer cell in the completed field, returns the local latest-departure witness and capture provenance (below). Returns `nil, status` while unavailable. |
| `retreat_job:close()` | releases the retreat slot and copied inputs. Idempotent. Garbage collection also closes the job. |
| `field:project(spec)` | bounded shadow projection over this snapshot's owned collision/body layers, without advancing its floods; pending fields are allowed, failed/closed fields are rejected. Requires the same current client frame/player/area and `spec.start={x,y,size_x=2}` exactly matching the actual fractional player position. Other inputs: positive `pace` in subtiles/second, `horizon_frames` 0–75, 1–32 dense `candidates={{key,path={{x,y},...},commit_frames}}` (at most 128 points each, commit 0–75), and 0–32 dense `attacks={{key,frame,x,y,size_x,melee_range}}` (frame within horizon, size 0–127, resolved range 0–254). Keys are exact nonnegative integers at most 2^53−1; keys must be unique within each input list. Returns capture `frame, player_id, level`, aggregate `cell_checks` and keyed candidate results with `supported, reason, end_x, end_y, distance, cell_checks, contacts={{key,frame,x,y,in_range}}`. Attack rows optionally add `source_path, source_pace, source_commit_frames` (below). Contacts use supplied fixed/moving sources and native ordinary-melee geometry with extension 3; no AI, outgoing damage, LOS, targetability, or legal-hit guarantee. Player collision checks cover its horizon prefix; moving-source checks cover only that event prefix. Untraversed tails remain numerically validated. Collision work is capped at 65,536 checks/candidate and 262,144 total; these resource limits are not an 8 ms guarantee. Unsupported paths are explicit and never partial safety results |
| `field:close()` | destroys the owned snapshot/searches and returns release time in ms; safe to call again. Closed fields cannot be sampled or stepped. Garbage collection also releases ownership |
| `map.rooms([level])` | rooms: `x, y, width, height, center_x, center_y` (walkable cell nearest the centre) |
| `map.presets([level])` | planned spawns: `type, class_id, x, y` |
| `map.exits([level])` | neighbouring levels: `level, kind` (`'warp'` with `x, y` for stairs and entrances, `'border'` for open ground) |
| `map.bounds([level])` | `x, y, width, height` |
| `map.walkable(x, y)`, `map.line_clear(x1, y1, x2, y2 [, exact])` | collision queries, with the margin paths keep from walls; `exact` asks `line_clear` about the collision as it is (whether anything stands between two points, one of which may be beside a wall) |
| `map.coordinate_endpoint_clear(x, y [, want_prefix])` | reads the ordinary sorceress coordinate-move footprint at the supplied destination. Returns `true` for a clear footprint, `false` for observed blocking collision, or `nil, 'footprint_unavailable'` for unsupported movement, ambiguous ownership, or incomplete collision without an observed blocker. Coordinates must be finite numbers in 0–65,535 and are truncated as for `act.move`. With `want_prefix=true` and a blocked endpoint, may return `false, prefix_x, prefix_y`, the integer cell of a shorter direct move checked against the same observation. |
| `map.passage{x, y, pace, detour_s, horizon_s, max_ms, disks}` | Synchronous local check for a direct run or a run via one cell center. Uses the current sorceress position and loaded coordinate footprint. A result supplies `direct`, first cell `x,y`, modeled `seconds,extra_s`, `reads,work`, and capture provenance. Unavailable results are `nil, reason`. |
| `map.line_of_sight(x1, y1, x2, y2)` | Tests the live missile collision grid between the two endpoints. Walls and closed doors block the ray. The endpoints are excluded. The query leaves route snapshots, their revision and the collision refresh schedule untouched. |
| `map.safe_spot{threats = {{x, y, weight}, ...}, target = {x, y}, range = 7, range_weight = 0.15}` | where to stand when monsters close in: `found, x, y, danger_here, danger_there, open_sectors, path`. Danger fades from each threat (assumed to keep closing in); cells beside a threat, slim gaps and live collision (monster footprints) are excluded, and routes need a corridor about a tile wide. `range_weight` (finite, 0-4) is the score cost per subtile beyond the target range; higher values favor staying near the target, but range remains a soft preference. `found` is false when nothing reachable is safer (trapped); `open_sectors` (0-8) counts the directions still offering a wide way out. With `risk = true` the window is a map of the life she would lose a second on each subtile instead: each threat gives `rate` (the share of her life its blows take a second) and optionally `full` (2) and `reach` (9), the distances at which that is whole and gone; each missile may give `share` (of her life, 0-1; a quarter when absent), charged along its line; each hazard may give `rate`, charged under it, and fire is then ground that costs, not ground that is closed. A route costs what she loses walking it at `pace` (14 subtiles a second) and a spot that plus standing there for the rest of `horizon` (4 seconds); only a monster's own body (`occupied`) and live collision are closed, and the margin routes keep is from walls. The result then also has `risk_here`, `risk_there` and `loss_there` (the walk alone), as shares of her life, and `danger_here` and `danger_there` are those risks times `life_weight` (8) |
| `map.safe_spot_pair(options)` | returns two `map.safe_spot` tables, escape first and approach second. Uses the standard options with one required `target` and without volley scoring. Both results share one synchronous capture and route flood. Only the approach scores the target and its range. |
| `map.missile_exposure(lanes, x, y [, to_x, to_y, travel])` | Returns raw missile danger using up to 64 `map.safe_spot` rows `{x=..., y=..., to_x=..., to_y=... [, share=...]}`. With a destination, evaluates closest approach over the same time interval for each missile and the player. The player can move `travel` subtiles (0–65,535) in that interval and stops at the destination. Assumes constant velocities and a clear straight leg. Each missile counts at most once. Coordinates are fractional world subtiles in −65,535 to 65,535. To match `missile_here` or `missile_there`, omit the leg and pass the cell center `(cell_x + 0.5, cell_y + 0.5)`. Numeric `share` values must be in 0–1 and apply only to risk scoring. Empty lanes return zero. The query uses only the supplied arguments. |
| `map.missile_loss(lanes, x, y [, to_x, to_y, travel])` | Uses the same motion assumptions and limits as `missile_exposure`. Weights each lane by its own `share` of current life (default 0.25). Each contribution falls linearly to zero at 1.5 subtiles of separation. Returns the sum, which may exceed one. This is a risk estimate based on the supplied paths. |
| `map.missile_losses(lanes, x, y, travel, endpoints)` | Returns a dense array of loss estimates in the order of the supplied `{x,y}` endpoints. Both inputs are dense arrays of up to 64 rows. A lane can specify `release_fraction` in [0,1), default zero. It travels from its start at release to its endpoint at the end of the common time window. The player starts immediately and travels up to `travel` subtiles during the entire window, stopping at the chosen endpoint. Include the start point to score standing still. For an unfired straight projectile, `aim_at_release=true` preserves the length of the supplied lane and aims it once at the center of the predicted player cell at release, separately for each candidate. This estimates the observed trajectories of Normal Afflicted and Tainted spells. Already airborne lanes keep their observed direction by default. No terrain or actor interception is inferred. |
| `map.begin_safe_spot(options)` | opt-in non-volley tactical search. Returns `job, setup_ms, prepare_ms`, or `nil, 'busy'` when the tactical slot is held, or `nil, 'grid_cold'` without a current padded single-area grid in the existing cache. The tactical slot is separate from route jobs. |
| `tactical_job:step(max_work [, max_ms])` | returns `status, work_used, elapsed_ms`. `max_work` is an explicit integer 0–65,536. Optional `max_ms` is a finite number 0–16 in wall-clock milliseconds from binding entry. Omit it or pass `nil` to use only the work limit. Zero work, zero time, or time already spent before search work polls without claiming the frame. At most one positive-work advancement per game client frame across tactical jobs. Status is `'running'`, `'complete'`, `'stale'`, `'closed'`, or `'failed'` after a native step error. |
| `tactical_job:result()` | returns the ordinary safe-spot table, `prepare_ms, serialize_ms` after completion. The table adds `game_id, capture_frame, player_id, area, anchor_x, anchor_y`. A completed search without a spot reports `found=false`. Otherwise returns `nil, status` while the result is unavailable. |
| `tactical_job:close()` | releases the slot and owned search. Safe to call again. Completed and stale jobs hold the slot until close or garbage collection. |
| `map.evaluate_safe_leg(options, path)` | evaluates one fixed leg from the current player cell. Requires `risk=true`, `clearance=1`, and non-volley options. `path` is a dense array of 1–4 adjacent integer `{x,y}` cells excluding the anchor. A legal leg returns a safe-spot-shaped table with `found=true`, `distance`, `travel_seconds`, `map_revision`, and the tactical capture provenance. Otherwise returns `nil, reason`. |
| `map.current_room()` | the player's room rectangle |
| `map.room_state(x, y)` | how the client holds the room of the player's level that contains that subtile, or `nil`: its rectangle (`x, y, width, height, tile_x, tile_y, level`), `live` (its data is set up), `near` (it is the player's room or next to it, so the server has shown it), `status` and `refs` (who refers to it: the game's own counts, `refs[2]` the server's showing it), `flags`, and `units` (how many the client has in it: `object, monster, item, player, missile, warp`) |
| `map.rooms_shown([levelId])` | how many rooms of the level the server has shown the client in this game |
| `map.fresh_room()` | the nearest room of the player's level, other than her own, with a neighbour the server has not shown in this game (stepping into it makes the server make that neighbour): its rectangle, `center_x, center_y` (a walkable subtile in it) and `neighbour_x, neighbour_y`; `nil` when there is none |
| `map.explore_plan([cell])` | a sweep of the player's level for exploring or clearing: `{ {x, y}, ... }` in walking order, and the planning time in ms. Reachable ground (one flood fill) is split into blocks of `cell` (12) subtiles ordered depth-first, dead ends first; linear in the level size, a few ms even for large areas |
| `map.explore_mark(x, y, radius)`, `map.explore_seen(x, y)`, `map.explore_reset([level])` | the level's coverage: cells seen from a point (walls block sight) |
| `map.explore_mark_rooms()` | marks the room the player stands in and the rooms the game keeps beside it, whose units the client holds: for a search after monsters that ground is done. Returns the cells newly marked |
| `map.explore_next([minimum])` | the nearest unseen walkable patch by walking distance: `x, y, steps, unseen, total`, or `nil` when nothing reachable is unseen |
| `map.explore_choose{minimum=24, cell=12, targets={{id,x,y},...}, exclude={{x,y},...}, heading_x=0, heading_y=0}` | adaptive selection by walking distance: always returns `found, unseen, total, gain, steps, elapsed_ms`; when found, also `kind` (`monster` or `patch`), `x, y`, and monster `id`. Reachable supplied targets take priority; otherwise the nearest connected unseen patch is chosen, where a patch that belongs to a large unsearched region counts as up to five times as far, so pockets beside the way are searched while they are close. `minimum=1` includes tiny remnants; exclusions temporarily suppress patch blocks without marking them searched. Maximum 512 targets and 64 exclusions; cell 4–40, minimum 1–1600 |
| `map.begin_explore(options)` | opt-in exploration job using the same options as `map.explore_choose`. Returns `job, capture_ms, setup_ms` or `nil, reason` (`busy`, `not_in_game`, `identity_unavailable`, `stale`). One process slot, separate from route and tactical search. Capture can synchronously load and compose a cold exact single-level grid and copy the seen mask. Setup snaps the start and allocates search scratch. |
| `job:step([max_work[, max_ms]])` | exploration job returns `status, work, elapsed_ms`. Status is `running`, `complete`, `stale`, or `closed`. Work is an integer from 0 to 65536, default 65536. The optional wall allowance is 0–16 ms from binding entry, checked before advancing and after at most 256 charged units. Validation and one in-flight chunk can exceed it. Zero work or allowance validates without claiming the gate. At most one advancement per client frame across exploration jobs. |
| `job:result()`, `job:close()` | result returns the usual exploration table when complete, including a table with `found=false` for an empty choice. Pending, stale, or closed returns `nil, status`. Changing the game, player, area, player cell, collision revision, or current level's coverage revision makes the job stale. Async `elapsed_ms` sums capture, setup, and search advancement, excluding gaps between calls, later validation outside advancement, and serialization. Close releases the slot and is idempotent. Garbage collection also releases it. |
| `map.doors([level])` | door spawns `class_id, x, y`; paths go through doorways, so open the live door object (`act.interact`) when you reach it |
| `map.invalidate([scope])` | forget cached layouts, or pass `'collision'` after a door or object change to refresh collision on demand and retain complete level exits for this game and act. Both forms stale existing route and exploration jobs. A full invalidation also advances coverage revisions while preserving seen values for the current game and act. |

`map.begin_detour` uses one exact static collision grid with doorways opened
as in `map.path`. It snaps each endpoint once to the nearest passable cell
within six subtiles, with ties in row order then column order. The three
distances are shortest grid costs in subtile units (1 straight, 1.4 diagonal,
with both neighbouring cardinal cells clear). `extra` is the cost via the
point minus the direct cost. An unsnappable endpoint or disconnected pair
returns `unreachable`. A search that hits the native heap-pop cap returns
`limit`. The search stops each leg at the goal pop and keeps its cost.

Capture may synchronously load the area's raw layout and refresh nearby
object collision. `capture_ms` measures this setup. A warm exact grid is
reused, otherwise the job composes its own grid and charges that work to
step. Step charges grid composition, endpoint snapping, and A* allocation,
initialization and search. It checks the deadline before each batch of at
most 32 units. Validation, memory allocation, and the last batch can run
past the allowance. As with other map jobs, deterministic mode uses the
work limit and honors a zero wall allowance.

`map.passage` checks the ordinary Sorceress footprint against loaded rooms.
Its goal is an integer cell. The center must be within 16 subtiles of
the player's exact position on each axis. Each of up to 32 `disks` has
fractional `x,y`, a `radius` and optional `vx,vy,pace` (default zero).
The center moves at constant velocity `vx,vy` (each component from −1,000
to 1,000 subtiles/s) throughout both legs. The radius grows at `pace`
up to `horizon_s`, then stays fixed. Both clocks start at capture.
These are caller-supplied motion scenarios. Recheck actual movement and
collision before following a second leg.
Touching a disk rules out that route. Both legs must clear every touched
cell, including corners. The occupied starting cell is exempt from terrain
checks. Unloaded collision on other cells blocks them.

The solver compares a straight run and two straight runs
through one cell center within 20 cells on each axis. The turn must be
between the endpoints along the direction of travel. Both legs must be
at least 2.5 subtiles, with total extra time at most `detour_s`.
Positions are in [0,65536), player pace is 0.01–1,000 subtiles/s, disk
radius and pace are 0–1,000 and both times are 0–60 seconds.
`max_ms` is a required cooperative allowance of 0–16 ms from binding
entry. Zero rejects the query. A work ceiling of 65,536 also applies.
Expiration discards the entire answer. Parsing, footprint setup and one
in-flight query can overrun a time check.

An optional dense `exposures` array of up to 32 moving regions prices
time in danger. Each row has a fractional world position `x,y`, a fixed
`radius` (0.01–1,000), and a peak extra cost in seconds per second
`cost` (0–1,000). Optional `vx,vy` use the disk velocity units and limits.
`begin_s,end_s` specify a positive-length interval within [0,3600],
defaulting to that entire range. Both motion and time start at capture.
The solver minimizes travel seconds plus the integral of
`cost * max(0, 1 - distance²/radius²)` in each active interval. This
cost adds across regions. Without exposure it selects the shortest path.
Clearance and the physical detour limit still apply. The direct route wins
ties. When at least one region is supplied, `exposure_s` is the integrated
cost of the selected route and `direct_exposure_s` is the corresponding
cost for a clear direct route, absent if blocked. `seconds` and `extra_s`
remain unweighted travel times.

Success includes `game_id,player_id,area,map_revision,capture_frame`,
integer `anchor_x,anchor_y` and fractional `start_x,start_y`.
Failure reasons include `not_in_game`, `identity_unavailable`,
`footprint_unavailable`, `outside`, `blocked`, `budget` and `stale`.
This models straight motion at the supplied pace. It cannot establish the
actual client path, future enemy actions, missile exposure or damage.

Act I's `bench.async_explore` trial uses the remaining time in its 8 ms
planning window for exploration. Pending work keeps any valid existing
movement plan. An exhaustion report requires a fresh completed search.
Native capture, result publication, and the selected route's movement
planning still run synchronously.

When farming for Andariel supplies, the pilot shares that deadline with
point routes and nested door approaches. The `bench.explore_frame` trial
extends this to other exploration states. The pilot can start an exploration job
and spend up to 65,536 work units in one step on the same tick. It discards
stale choices and releases the old planner when control changes state.
Urgent actions retain priority. Native capture and publication are still
synchronous, so this deadline alone cannot guarantee a 16 ms tick.

Successful `map.path` and `map.path_to_level` tables also contain `distance`,
the geometric polyline length in world subtiles over the final simplified route,
including its starting anchor (omitted from the indexed waypoint array).

`coordinate_footprint=true` opts synchronous safe-spot searches and fixed-leg
checks into the ordinary sorceress coordinate-move shape. The current path
must have type 7, pattern 1, and mask `0x1C09`. Each candidate center tests
its four orthogonal neighbors against live collision, with the player's own
presence removed and other observed overlapping presence retained. A successful
fixed-leg check echoes `coordinate_footprint=true`. Synchronous searches with
this option use a radius of at most 12. Unsupported scope or actor ownership
returns `nil, 'footprint_unavailable'`. The option is synchronous and observes
current collision. Actual movement can still require a fresh check.

`map.coordinate_endpoint_clear` uses the same footprint and ownership checks
directly on loaded client collision. A clear destination reports only its
footprint. The optional prefix is limited to lines of up to 12 cell steps. It
stops at the first blocked or unknown footprint or diagonal corner, then
checks the direct line to the proposed shorter cell. The result describes the
current collision observation. The experimental flowcombat pilot prices and
requests the shorter move when it gets closer and has a line to the target.
An unavailable result leaves the ordinary close candidate rules in effect.

Tactical begin uses the same padded grid as the synchronous safe-spot call,
including its full extent for target LOS. It reads only an already cached
snapshot and leaves cold grid construction to other callers. Options use the
safe-spot defaults. Deferred inputs require finite world coordinates within
±65,535 and dense input arrays. An active volley (risk, positive damage, and
targets) requires the synchronous call. The coordinate-footprint option also
requires a synchronous call.

`setup_ms` includes validation, cache acquisition, and synchronous
preparation. Its `prepare_ms` subset includes live occupancy capture, raster,
clearance, and search scratch initialization. Step work counts heap pops,
neighbor attempts, candidate visits, sight steps, and result reconstruction.
Step time and the optional wall allowance include identity and collision
revalidation. With `max_ms`, the search checks the clock after at most 256
work units. Revalidation and an in-flight quantum can exceed the allowance.
It covers only `step`. Setup, result preparation and Lua serialization have
separate timings, and `map.safe_spot` is synchronous.

The tactical result is a historical proposal anchored to its original frame
and cell. Same-area movement can occur while it is pending. A changed game,
player, area, collision revision, or observed game exit makes it sticky
stale. Cache-key eviction alone leaves its owning snapshot valid. Search uses
the captured occupancy and inputs, so callers must verify the first move
against the current position and collision before dispatch.

Fixed-leg evaluation consumes a warm padded single-area grid and checks the
current room's live movement mask on the destination and both side cells of
each diagonal. It uses cell centers and the same ground-hazard overlap test
as `map.hazard_clear`, including departure and diagonal corners.
`loss_there` covers the supplied walk. `risk_there` adds the endpoint exposure
for the remaining horizon. A legal leg can cost more than staying. The
result covers risk metrics and the supplied path, so `open_sectors` is absent.
Target and heading preferences remain part of search ranking. Possible
rejection reasons include `not_in_game`, `identity_unavailable`, `grid_cold`,
`not_adjacent`, `anchor_in_path`, `blocked`, `hazard`, `risk_unavailable` and `stale`.
The call uses no search slot or grid rebuild and sends no movement request.
`start_x, start_y, end_x, end_y` are that route's integer lattice anchors,
including any goal snapping. The existing `length` remains the raw cell count
including the start, before simplification. `distance` describes the planned
polyline, not actual distance travelled, travel time, or a globally shortest
Euclidean route. It excludes the player's fractional offset from the starting
anchor, door interactions, actors, stamina changes and transition latency.

The opt-in jobs and synchronous bindings share their goal and phase rules.
Level routes use the level center hint and three-cell interior goal. Point
routes include any supplied levels and the known neighbour containing the
requested cell if the initial merged grid does not cover it. On each collision
representation, snapping picks the nearest passable cell in the first
nonempty square ring up to radius six. An avoid attempt keeps the direct
route's snapped endpoint.
All four point and level path calls accept an optional integer `avoid_cost`
of at least 2. With this option, a step into any avoid zone costs that many
ordinary steps. Overlaps count once and zones containing either endpoint
still count. A route that crosses a zone can therefore skirt the rest of a
pack. It reports `detour=false` if any of its planned cells remain in a
zone. This prices a static snapshot of danger and gives no guarantee about
future monster motion.

With `avoid_cost`, an individual zone can instead specify `exposure`, a
positive number up to 25.5. It expresses extra seconds per second spent at
the center. At a cell center a distance `d` away the surcharge is
`exposure * (1 - d² / radius²)` inside the circle, rounded to tenths.
Overlapping graded surcharges add up to a maximum of 25.5. A uniform zone
overrides graded zones where they overlap. A cell rounded to zero carries
no penalty from that source. For example, two overlapping archers each
priced at 0.5 at a cell make it twice as expensive to cross.

An avoid route is considered after padded success and accepted only within
twice the direct cell count plus 60. If padding blocks the start, the
existing opened-start attempt runs first.
Exact squeezing is reached only when neither padded attempt supplies a route.
The exact grid comes from the same level key and collision revision. If its
start is blocked, the client collision check must admit departure before the
single start cell can be opened. Slot eviction leaves retained tiles intact.

`reuse_goal=true` applies only to `map.begin_path` with a passable padded
start, a snapped padded goal, and no positive-radius avoid zones. The map
retains one reverse search and its pinned padded grid across consecutive
matching jobs. The key is game, player, area, collision revision, sorted
level IDs, and requested goal. Ordinary grid-slot eviction preserves this
search. Observed context changes, collision invalidation, and a new
incompatible opt-in key retire it. Close a displaced job and begin a new one
to retarget the search. The old job's result remains stale. The `reverse`
phase uses the usual timed work and frame gate. Equal-cost paths can differ
from fresh A*. Reverse exhaustion enters the usual exact fallback. A reverse
lifetime pop limit instead yields to `prepare_direct` and ordinary A* on
subsequent steps. Later matching jobs skip the capped solver.

Both async path constructors accept `follow_steps` (integer 0–64, default 0).
By default a change of start cell invalidates a job. With a positive limit,
the search can continue while the player moves within that many cells on
each axis. A moved player must be on one of the first `follow_steps` raw
steps of the finished path. The result simplifies the remaining path again
from that cell and reports its start, length and distance. A lateral move
off the route, a failure to find a route from the old start, or needing to
check the old departure against live collision yields `stale`. The caller
still owns goal changes and checks for new obstacles before moving.

Step and result recheck game, player, area, start cell and collision revision.
A mismatch yields `stale` and stays stale. Close or collect any terminal job
before opening another. `closed` reports an already released job. `running`
covers searches and setup between phases and has no partial waypoints. `found`
means the selected route is reconstructed. If no route was selected, `limit`
reports a heap-pop cap during an attempt, `blocked_start` reports a prohibited
exact departure, and `exhausted` reports no route, including a point for which
no exact goal could be snapped. Synchronous `map.path` retains its more specific
`nil, 'target is not walkable'` for that case.
A native step error raises and the job subsequently reports `failed` until closed.

`job:observation()` returns `game_id`, `player_id`, `area`, `capture_frame`,
`start_x`, `start_y`, `map_revision`, and the sorted unique `levels` cache key.
For `kind='point'`, `goal_x` and `goal_y` are the requested cell before
snapping. For `kind='level'`, `goal_level` is the requested ID.
`avoid_count` counts the submitted rows, including any zero-radius entries.
`padded_ready` marks whether the job already retained the padded grid and
supplies `origin_x`, `origin_y`, `width`, and `height` when true.
`reverse_selected` records whether the job selected the reverse backend,
and `goal_reused` whether it retargeted a retained search. These remain set
after a fallback. Both are false while padded capture is still pending.

`job:observation(true)` returns the metadata plus a binary Lua string in
row-major order, one byte per cell starting at the origin. Zero is passable.
The string holds the original padded grid, before any opened-start, avoid,
or exact fallback. This call copies at most 4 MiB into Lua scratch and then
into the returned string. If collision is unavailable, it returns
`metadata, nil, 'padded_unavailable'` (including a pending merge) or
`metadata, nil, 'collision_too_large'`. Omitted, `nil`, and `false` return
only metadata and skip the collision copy. The job may be stale or failed
and still report its historical capture while open. The call performs no
live reads, freshness checks, or search work. Closed jobs return
`nil, 'closed'`. An invalid receiver or option raises an error, as does an
identity counter above the exact Lua number range (`2^53`).

Act I opts into route jobs for the campaign trip's open-border legs and warp
approaches with `travel.new{async_routes=true, avoid=...}`. Default movers use
synchronous routes. Travel begins or advances the job on an eligible tick after
reactive control, with 8,192 work units (about 6 ms live) bounded by the
remaining time on Act I's 8 ms optional-work deadline, and the first 64 avoid
zones. Act I also uses timed point routes to the Den portal marker and to
waypoints being activated. These approaches release the slot for a combat
detour or when their state ends. On an exhausted frame,
capture, advancement and publication wait with the existing job intact.
Pending work supplies neither waypoints nor a dodge heading.
A stale start is recaptured when travel resumes, and terminal route failures
use the existing door recovery. Within direct warp range, travel releases the
job slot and continues with the existing native approach or interaction.

On cache misses, `merge_padded` and `merge_exact` budget initialization, level
overlay and padding, with up to 256 cells in one pass per work unit. The cache
publishes only a completed union at the captured revision. Warm snapshots skip
merging. Point capture checks source level labels for target coverage before
merging, so admitting a target neighbour needs only one union. Search work
covers cell initialization, heap pops including stale entries, and reconstruction.
The search phases are `direct`, `reverse`, `avoid`, `opened` and `exact`.

`capture_ms` measures native begin setup after parsing and userdata allocation.
`level_load_ms` is its synchronous cold `LoadLevel` portion, including native
room generation and copying individual level collision and room data. Step
`elapsed_ms` and the optional wall allowance start at binding entry and include
validation. Without an allowance the call advances one existing phase chunk.
With an allowance it checks the clock after at most eight merge units (up to
2,048 cells of one pass) or 256 search units, and stops before another phase.
`prepare_direct`, `prepare_avoid`, `prepare_opened` and `prepare_exact` still perform copies or
patches as separate zero-work phases. Validation, a quantum in flight, and
atomic setup or publication can exceed the allowance. Result simplification,
serialization and disposal have their own costs outside `step`. Elapsed frame
costs still need measurement.

Arrival snapshots capture current client collision without loading a level. They
retain cached static blockers and live closed doors; missing/unloaded cells are
blocked. Player travel also blocks live actor footprints and reservations
(`0x1000 | 0x100 | 0x80`). The local player's actual native footprint is removed;
overlapping contributions from observed client players/monsters are restored.
An OR-ed grid cannot identify unobserved owners sharing those same bits, so this
remains a bounded client model, not a global safety guarantee. Enemy travel uses
the shared static collision and each supplied source's exact speed, preserving later
fast arrivals. Different native monster movement masks are not yet modeled.
Distances use 1 and sqrt(2), with no diagonal corner cutting.
Infinity means unreachable only inside this captured square; it does not prove
safety beyond it. The caller must supply every relevant threat, check snapshot
age and identity, and decide whether its bounded coverage is useful. No partial
field is exposed and the API sends no movement or combat requests. Capture,
allocation and destruction remain synchronous; timings are provided for shadow
measurement, and no hard real-time bound is promised.

`field:project` candidates may supply `poses={{x,y},...}` for exact positions
at consecutive frames 1 through `horizon_frames`. Frame 0 is `spec.start`.
A supplied candidate requires a common horizon of 0–16 and exactly that
many poses. `poses={}` is valid at horizon zero. For these candidates,
`path` may be omitted or empty and `commit_frames` may be omitted or zero.
Route candidates can share the same call and still use the spec's required
positive `pace` and their own commit times.

To pass a frozen `game.player_path(16)` prefix, check its status and that
its game, frame, player, area and start match the scene. With a horizon
equal to the available prefix length, set `spec.start={x=path.x,y=path.y,size_x=2}`
and use `{key=key,poses=prefix.steps}` as the candidate. For a shorter common
horizon supply only the first requested rows. The projection uses their
`x,y` values in array order. It never fills a missing frame by repeating an
early terminal pose.

Collision checks cover the start and each supplied segment, including
diagonal sides and occupancy. `distance` is the sum of the supplied segment
lengths. Attack contacts and both missile comparisons use the supplied
fractional positions. The output shape is shared with route candidates,
and reflects conditional geometry for the supplied horizon.

`field:project` also accepts optional finite `max_ms` from 0 to 16. The
steady-clock allowance starts at binding entry, including parsing and setup.
Syntax and field/context checks keep their usual errors. A valid call with a
zero or expired allowance returns `nil,"budget"`. The same reply discards the
whole forecast if a later checkpoint sees expiry. Omitting the option or
passing nil leaves the existing work limits and return shape in effect.

The projection checks time at most every 128 collision cell checks,
every 16 route-preparation points or checked segments, once per player or
moving-source frame and attack, and every four missile frames in each comparison
pass. A route sample can examine up to 128 segments. Conversion and result
freezing check between rows. Parsing, input validation, individual
allocations, field/context checks, cleanup and Lua serialization run
synchronously. Publication checks the allowance before and after
serialization. These phases and an in-flight work interval can overrun
the allowance. Field capture and the rest of the gameplay tick have
separate costs.

`field:project` attack rows may supply `source_path={{x,y},...}`: a dense array
of at most 128 destinations from the row's existing `x,y` source position.
Omitted path means empty and preserves fixed-source behavior. Optional
`source_pace` (subtiles/second) and `source_commit_frames` both default to zero.
Supplied pace must be finite and nonnegative, and strictly positive for a nonempty
path; hold must be an integer 0–75. Metadata and every path coordinate are
validated even when the path is empty, movement is held, or a tail is unused.
Malformed fields reject the call; an unsupported trajectory never falls back to
the old source position.

Moving sources reuse the player's segment arithmetic: hold through the supplied
commit frame, move at constant pace at 25 game frames/second, then stand at path
end. Each event uses its source position at `attack.frame`, with the same
floor-cell resolution and numerical-ambiguity checks as the player. Only source
motion through that event is collision-checked, even if the scenario horizon is
longer. Source center paths check static collision and diagonal sides; they
exclude the player's occupied mask because it can contain the source's own body.
Fixed sources retain their previous geometry-only behavior, without a source
collision check or LOS filter. Neither form infers pursuit, targets, future
movement, attack timing, hits or damage.

Source and player cell checks share the 65,536 per-candidate and 262,144 total
limits. Repeated source trajectories/events are evaluated and charged per
candidate; no identity inference or trajectory cache is used. A source failure
makes the candidate explicitly unsupported with no partial contacts. This is a
finite supplied scenario, not a safety or freshness guarantee. Lua parsing and
rooted output allocation precede snapshot acquisition; all native ownership ends
before result-table allocation.

Optional `missiles={{key,poses={{x,y},...}},...}` supplies at most 64 distinct
same-area missile paths, each with 1–16 poses at consecutive client frames
starting at offset 1. The caller supplies capture identity and checks freshness.
For example, take the admitted same-area prefix from `game.missile_collision`
captured in the current frame. Projected player and missile centers are compared
at matching integer frames within both horizons. Supported candidates return
`missiles` in input order with `key,observed_frames`, an optional
`first_coincident_frame`, and `closest_frame,closest_distance_squared` when
at least one frame was compared. Equal distances keep the earliest frame.
`missile_comparisons` counts pose pairs separately from collision checks for the
candidate and the whole call. An unsupported candidate returns an empty missile
array. Omitted or empty input preserves the existing return shape. These
comparisons describe center geometry within the supplied coverage. They carry no
actor hit, damage, or safety claim.

For a width-1 class-195 scenario, each pose may also carry `crossed_cells`,
a dense array of up to ten integer `{x,y}` cells in the range 0–65535. Supply
it on every pose in a missile's prefix or omit it throughout. An empty array
records that no cell boundary was crossed. When supplied, `crossed_cell_frames`
counts the compared frames with this evidence, including empty lists. Optional
`first_overlap_before_player_update` and `first_overlap_after_player_update`
give the first same-or-orthogonal cell overlap using the player's `frame-1` and
`frame` positions respectively. `crossed_cell_tests` counts both orderings per
cell, separately from pose and collision work. This comparison does not resolve
which actor update ran first or whether the client scanner ran or selected the
player.

The C++ `CombatProjection::Project` also accepts optional
`MissilePrefix::crossedCells` for width-1 class-195 geometry with a size-X 2
player. Supply one list of 0–10 unsigned 16-bit world cells per pose, or omit
the outer vector. For each supplied frame it compares each crossed cell
with the player's same or orthogonal floor cell at both `frame-1` and
`frame`. The result keeps the earliest 1-based overlap for each ordering.
`crossedCellFrames` includes frames with empty lists and is absent when
evidence was omitted. `crossedCellTests` counts the two tests per cell
separately from center comparisons. The comparison is limited to the
supplied horizon and supplies no scanner eligibility, hit, damage, or safety
evidence.

`field:retreat` reuses the completed snapshot without checking the live player,
current frame, or current threats. Identity in its result is capture identity;
callers choose whether that age/anchor is useful. Source provenance remains in
`field:info().sources`; the query does not duplicate or refresh it.

`field:begin_retreat` copies collision, body occupancy, chosen deadlines, and
refuges in `copy_ms`. `setup_ms` measures native search validation and allocation,
separate from input parsing and the live identity check. The retreat slot is
separate from tactical and route jobs. Closing or collecting the source field
leaves the job usable. Admission, step and sample match live game, player, area
and map revision. An observed mismatch makes the job permanently stale.
Movement within the area and elapsed frames preserve historical capture identity.
Step counts each initialized cell, refuge, and heap pop (including stale
entries). With a wall allowance, revalidation counts and the clock is checked
after at most 256 units. Validation and an in-flight quantum can overrun it.

Omitted or nil `query_cells` computes the full field. When supplied, it must be
a dense array of 1–128 in-snapshot integer `{x,y}` cells, each with both
coordinates. Duplicate cells count once toward completion. The requested set
publishes atomically once all walkable, unoccupied queries settle or the
frontier is exhausted. Blocked and occupied queries are unreachable. Each
requested answer has the same deadline and successor as a full solve. Sampling
an unrequested cell is an error. Limited searches write labels only when reached
by a seed or a relaxation, within that work unit. Setup still validates all input
deadlines and zeros compact two-bit cell metadata. Untouched cells are unreachable.

Samples return `x,y,latest_departure,reachable,terminal,successor,horizon,scope`
and `bounded=true`, with `game_id,player_id,area,map_revision,capture_frame,anchor_x,anchor_y`.
`successor={x,y}` is the next witness cell, or the sampled cell at a terminal.
Unreachable samples omit `successor`, with `terminal=false` and
`latest_departure=-math.huge`. A reachable negative time denotes an expired
departure relative to the capture. Sampling publishes no partial field or full route.

The supplied refuges and common finite horizon are caller assumptions, never an
inferred region. Backward propagation uses the existing latest-departure solver:
a terminal is limited by both its selected arrival deadline and horizon, and a whole
edge is constrained by both endpoints' deadlines. Diagonal sides must be
walkable/unoccupied. Bounds are inclusive; strict comparisons/margins belong to
the caller. Blocked/occupied refuges contribute no terminal; an empty refuge
array yields `latest_departure=-math.huge`, `reachable=false`, `path={}`.
`reachable=true` means a finite witness exists, including a **negative** departure
that would require leaving before capture time zero. It does not mean departure
now is feasible. The path includes the selected start and terminal world cells,
including a single-cell path when the start is itself a usable refuge.

Without `contact=true` this is **conditional center arrival, not melee contact**.
Contact mode uses ordinary melee geometric reach only; neither mode establishes
global safety. Unseen threats, fractional anchor offsets, future speed/modifier
changes and differing movement masks remain outside the model. The captured
player speed is held throughout traversal. Computation is synchronous over at
most 81x81 cells; input parsing and output scratch are rooted before acquiring
the field, and all owning C++ work ends before allocating Lua result tables.
Closed, failed, incomplete or out-of-window queries raise errors; snapshots are
never refreshed or advanced by this method.

Strict `{id}` sources are accepted only for loaded, living client monsters currently in
ordinary walk (2) or run (15), in the player's area/act, with matching path owner,
valid stats/class data, no animation sequence, no transformation and no path
acceleration. Neutral, attacks and special modes reject the entire field with
`ordinary_locomotion_unavailable`; no source is dropped or replaced by an explicit
speed. An absent/invalid ID, unsupported identity, invalid arithmetic or source
outside known walkable snapshot ground also rejects the entire field.

After Lua input parsing, all native reads are frozen before any Lua allocation.
For a strict ID source, let `R` be raw stat 96, `D=trunc(150*R/(150+R))` (zero for R=0),
`P=max(25,current67+D)` and `V=trunc((signed MonStats Velocity*256)*P/100)`.
The effective client step scale `S` is the captured signed scale if positive,
otherwise 1024; `Q=(V*S)>>6`. Zero denominators, signed 32-bit multiplication/
addition overflow (including a possible direction-component product), nonpositive
base velocity or Q are explicit failures. Native division truncates toward zero.
The nominal scalar pace is `Q*25/65536`; the flood uses
`(Q+sqrt(2))*25/65536`, bounding one ordinary step's vector norm given the native
direction-table norm at most 4096 and signed component-floor error. Stored path
velocity is preserved separately and is not substituted for recomputed V.
No additional Extra Fast/chill multiplier is applied to the captured stats.

`field:info().sources` preserves input order. Every entry has `x,y,speed,conditional`;
explicit scenario entries have `conditional=false`. Strict ID entries additionally have
`id,class_id,mode,raw96,current67,base_velocity,step_scale,effective_scale,
stored_velocity,recomputed_velocity,scaled_velocity,nominal_speed,used_speed`
and `conditional=true`. All provenance is frozen; reading info does not reread units.
This model requires unchanged percentage/modifiers and scale throughout modeled
travel, with one ordinary step per 25 Hz game frame; it does not predict a mode
transition, future movement message, modifier expiry, or maximum future chase pace.
Sources use integer grid anchors (floored path coordinates for IDs).
`monster_seconds` describes center arrival; fractional source/player offsets are
not accounted for. These fields cannot establish global safety or unconditional
hostile-arrival deadlines.

`contact=true` additionally captures player sizeX=2 (the native player branch)
and each admitted monster's signed MonStats2 sizeX and ordinary melee range.
Missing geometry, size outside 0–127 or range 0xFF (requiring weapon/transform
fallback) rejects the entire field with `ordinary_melee_geometry_unavailable`.
Strict `{id}` rows retain the walk/run checks. Frozen `info().sources` adds
`size_x,resolved_range`; `info().contact` records the request.

`contact=true,recovery=true` also accepts a captured ordinary monster get-hit
animation (monster mode 3). It uses the client pre-advance completion check:
`ceil((cycle256-phase256)/speed256)` passes at 25 Hz with the registers held.
The contact flood starts that actor's pursuit after these passes, at a walk pace
estimated from the captured stats and scale. This scenario assumes timely
pursuit after completion and held movement modifiers. New commands, fresh hits,
speed changes and actual AI resumption can change that timing. Frozen or special
endings, active skills, invalid registers and a mismatched animation record
reject the field. Source rows expose `recovery_phase256`, `recovery_cycle256`,
`recovery_speed256`, `recovery_passes`, and
`pursuit_pace_basis='held_stats_walk_estimate'`. The scoped contact and retreat
results report `conditional_melee_contact_with_recovery` when a recovery source
contributes to a field with no assumed pace. Walking and running sources
in the same field start immediately. `monster_seconds` remains the undelayed
center field. With `allow_hypothetical=true`, a field can combine recovery
and assumed sources on separate rows. Recovery continues to use captured
stats, and an assumed pace cannot describe a get-hit source.

An explicit `{id,assumed_speed}` row is available only with `contact=true`. Its
finite positive pace in subtiles per second models immediate ordinary pursuit
from the captured floor cell, held at that pace through the solve. It admits
ordinary neutral, walk, run, A1, and A2 (1/2/15/4/5) on a living, loaded,
same-area, untransformed monster with a supported owned path and melee geometry.
Unsupported modes, transforms and special movement return `ordinary_pursuit_unavailable`.
There is no inferred next movement percentage, attack hold, future pace bound,
or automatic fallback from a rejected strict source. It can be mixed with strict
rows in the same deliberately supplied scenario. Its frozen source row and
rejection diagnostics carry `assumed_speed` and `conditional=false`. The row
omits all client-derived movement stats. If any source uses the hypothesis,
`field:info`, field samples, synchronous retreat results and retreat job samples
report `scope='hypothetical_melee_contact'`. The retreat-leg witness keeps
that scope in mixed recovery fields and reports both source counts.
Without a recovery source or a supplied pace those APIs report
`conditional_melee_contact` or `conditional_center_arrival` as appropriate.

`pilot.evasion.query_scenario(c, me, spot, deadline, pace_for)` uses the same
checked tactical leg as `pilot.evasion.query`. It calls `pace_for` for each
admitted neutral, A1 or A2 monster with a copied
`{id,class_id,mode,x,y,area}` row, where `x,y` are floor cells. The callback
should be read-only and return an explicit finite positive speed in subtiles
per second, or the query returns `nil, 'pace_unavailable'`. Walk, run and
get-hit sources keep their captured pace and recovery rules. If none of the
sources uses the callback, the result retains its conditional scope. Evidence
describes geometric contact along the checked leg under these assumptions.

The successful retreat-leg witness's `contact_profile` contains
`{x,y,arrival_s,contact_s}` rows in route order. The anchor comes first with
`arrival_s=0`. Each following arrival time sums the native edge traversal
seconds at the captured player pace. `contact_s` is the earliest possible
ordinary melee contact at that player center cell under the captured scope.
It uses the same contact field as departure slack and is capped at the
supplied horizon. A value equal to the horizon covers contact at or beyond
that time, including cells unreachable by the captured contact model. The profile
describes conditional geometry. Actual hit timing and avoidance depend on
future motion and attacks. Both pilot evasion queries pass the profile through.

`field:contact_legs` takes a dense array of 1–32 distinct `{x,y}` integer
endpoints in caller order. Each is 1–4 cardinal or diagonal cells from the
captured anchor. The supplied fractional start must floor to that anchor.
Coordinates are within ±65,535. Timing requires finite
`0 <= lock_s <= horizon_s` and a positive horizon. The capture must be
strict ordinary melee contact with radius at most 12 and at most eight
sources. Captured get-hit recovery remains eligible. Empty captures return
`no_sources`. Malformed query arguments raise an error.

`held_contact_s` is the duration in possible contact during the lock when
holding the starting floor cell. A legal `legs[i]` has
`{x,y,legal=true,arrival_s,exposed_s,contact_s}`. The ray travels at captured
player pace from the supplied start to the endpoint center, then holds there.
`arrival_s` uses the full fractional ray length. `exposed_s` counts possible
contact while occupying each floor cell during the lock, including any hold
at the endpoint. Intersected corner side cells constrain collision and
occupancy. Zero-duration side contacts add zero exposure.
`contact_s` is the endpoint's contact deadline clipped to the horizon.
An arrival at or past the horizon carries no evidence of a contact-free
interval at the endpoint. Blocked or unknown rays retain their `x,y` rows
with `legal=false` and omit timing values.

The batch includes `frame` (also `capture_frame`), `game_id,player_id,area,
anchor_x,anchor_y,map_revision,scope,monster_count,assumed_sources,
recovery_sources,start_x,start_y,lock_s,horizon_s,work_used`. Work is bounded
by a shared 0–65,536 units for the contact solve and the rays. The wall
allowance is 0–16 ms, checked every 128 flood units and between rays, with
publication checks for wall time and capture identity. A zero allowance
returns `budget`. Only a completed, current batch is returned. These values
describe frozen center-cell contact geometry. Dynamic risk, actual dispatch,
movement and attack timing require separate observations.

For every player floor-cell p, the contact deadline is the minimum center-arrival
time plus any captured recovery delay at any reachable monster cell q where native ordinary `BasicGeometryInRange`
accepts q against p, using captured sizes/range and extension 3. Static collision
constrains the center path to q; bodies do not obstruct enemy paths. No LOS filter
is applied to contact geometry. Equal exact size/range/speed sources share a
multisource flood; size/range kernels are shared across speed groups. Exact
admitted offsets are split into contiguous x-spans for each dy row (holes stay
split). Each span contributes horizontal sliding minima of center-arrival rows;
no distance approximation, extra geometry assumption or floating-point sum changes.
Zero threats produce positive infinity, still only within this finite snapshot.
This models **geometric contact**, not whether a monster will attack, attack
timing, hits, damage, missiles or skills. Fixed pace and snapshot collision
remain assumptions; outside ground and unseen threats are
unknown, so contact-mode retreat is not a global safety proof.

`info().contact_work` contains cumulative `total,kernel_tests,queue_pops,
group_initializations,candidate_insertions,deque_pops,deque_expiries,
contact_comparisons,row_transitions,span_transitions,kernel_offsets,kernel_spans`.
Each kernel test, group initialization, flood pop, candidate insertion, deque
back-pop/front-expiry, output min comparison and row/span setup costs one unit
(including each group's terminal span transition). Shape counts
`kernel_offsets,kernel_spans` are included in kernel-test work. No deque loop is
hidden inside a unit. Sliding state resumes between operations; no contact values
are exposed before every phase completes. For N cells and H admitted spans per
group, the min scan is O(N*H), rather than O(N*admitted offsets). Large reach or
many split spans can remain expensive. Group setup/allocation and queue
operations can overrun the soft 1 ms scheduling budget; it is not a frame-time
guarantee. Info copies all counters/provenance before Lua allocation.

A rejected source's third return describes the first failure: `source_index`
(1-based), `x, y, speed`, capture `frame, player_id, level, center_x, center_y,
origin_x, origin_y, width, height`, and `inside_snapshot, cached_known,
static_cached, live_queried, live_bits, static_bits, own_center`.
`live_bits` is the original captured collision query; it is zero and must be
ignored when `live_queried` is false. `static_bits` applies the existing static
mask (`0x0C09`, excluding actor presence). The flags distinguish unknown cached
ground, cached blockers and observed live collision without assuming why a
bit was set. The record has `bounded=true, provided_sources_complete=false`;
it is diagnostic evidence and never a usable arrival field. ID-source rejections
also include `id,conditional` and, when identity was available, `class_id,mode`.
`conditional=true` identifies strict ID rows; assumed rows carry `assumed_speed`.
`position_available` indicates whether `x,y` and position-derived flags describe
a resolved source; ignore them when false.

`map.safe_spot` also accepts `missiles = {{x, y, to_x, to_y}, ...}`: up to
64 finite world-coordinate segments describing imminent missile flight.
Their danger is added along the route and at its endpoint; `missile_here` and
`missile_there` report that component separately (`missile_there` only when
`found`). Stationary segments contribute no flight danger.
`hazards = {{x, y, size}, ...}` accepts up to 128 confirmed ground effects with
finite world coordinates and integer size 1–3. Their floor-cell footprints are
expanded by the player's cross-shaped footprint. `hazard_here` and
`hazard_there` report overlap danger separately (the latter when `found`).
Routes cannot enter fire from clear ground, including diagonal corner crossings;
starting inside fire permits escape to a clear endpoint even if total monster
danger there is greater. `map.hazard_clear(x1, y1, x2, y2, hazards)` tests the
same footprints along a segment, including endpoints and touched corners.
A zero-length segment tests the point's floor cell. When checking native
waypoints, pass their cell centers (`floor(x)+0.5, floor(y)+0.5`).
Optional `heading = {x, y}` is a finite numeric direction vector, normalized
internally. It breaks ties between equal complete scores; it cannot outweigh
danger, travel cost or target range, or create movement without an improvement.
A zero vector keeps the default choice. It does not guarantee forward progress.
With `heading_weight` (0 to 1, default 0) each subtile of progress along the
heading adds that much to a spot's score, so a dodge made on the way somewhere
steps onward out of a missile's lane; the travel weight it is set against is
0.04 a subtile walked.

Optional `progress_goal = {x, y}` uses finite numeric world coordinates
within ±65,535. To reference a particular cell's center, use
`{x=cell_x+0.5, y=cell_y+0.5}`. Progress is the Euclidean distance from
the starting cell center to the goal minus the distance from the candidate
cell center to the goal. `heading_weight` applies to this signed progress.
At weight zero, progress only breaks ties between better-than-staying
candidates. Moving farther from the goal lowers the weighted score.
Supplying both `heading` and `progress_goal` is an error, including a zero
heading. Both escape and ordinary aimed searches use the goal, including
both results of `map.safe_spot_pair`. Aiming retains its range and sight
penalties. Active volley scoring rejects `progress_goal`. Deferred searches
copy the goal when they begin. Fixed-leg checks evaluate the supplied leg
independently of the progress preference.

`lib/move.lua` follows these waypoints one tick at a time and plans again when
the character gets stuck. `lib/explore.lua` pursues loaded same-level hostiles
(those its `accept` function allows, when one is set), then uses
`map.explore_choose` for the next unseen patch: nearest first, pockets before
the open ground ahead, so that little is left behind to walk back to. It
retains a useful approach, with a small preference for continuing the
previous direction. On paper maps (`tests/pathfinding.cpp`) a branching cave
is searched in a quarter fewer steps than by ground gained per step, open
ground in a fifth fewer, and a hall with side rooms in about as many. The legacy sweep and nearest-frontier APIs remain available.

Act I travel diagnostics distinguish the current leg (`from` and `to`) from its
intended trip destination (`trip_target` at departure). `hop_observed` logs
`start_level`, `end_level`, `start_configured_players`, and
`end_configured_players`, with missing values shown as `unavailable`.
`hop_interrupted` keeps the same departure fields and reports `last_level` only
from a native-stamped last observation in the same game and for the same player.
`hop_journey` uses the original departure across a gear pause, while the literal
`hop_observed` row starts at the resumed attempt. Configured counts are endpoint
observations. They do not specify monster scaling or how configuration changed
between the endpoints.

Set `store.set('bench.farm_attempt_trace', true)` to record Act I farm episodes
as `act1: farm_attempt_start` and `act1: farm_attempt_end`. The first playable
farm tick starts the episode in the character's actual area, including during
travel toward the selected `farm_area`. Pair rows by `attempt` within the loaded
script. `start_*` and `end_*` record native game, actor, frame, actual area,
game milliseconds, difficulty, level, XP, life, mana, gold and carried potions.
Potion counts are read when the endpoint is captured, including before a
save-exit clears the client state. This read leaves the controller's supplies
cache untouched. The configured player count describes each endpoint only.
Unavailable fields are explicit. A state exit records its FSM `successor`, a
target change starts a new episode, and teardown reports a censored end with
the retained origin only. The rows give episode boundaries and client snapshots.

Set `store.set('bench.boss_supply_recovery', true)` to opt into Act I's
Andariel supply staging. Quiet Catacombs 4 restock admission prices the
missing ordinary reserve after the portal, including the replacement cost
when opening it would spend the last scroll. The budget includes cash and
client quotes at the current stack quantities for items the shop visit can
sell. Emergency portal use keeps its existing rules.

After an urgent Catacombs 4 departure, the experiment may leave the old
portal unused if the departure was unsafe or the character has no escape
scroll once town services and their panels settle. Eligibility requires a
known unengaged approach or a fresh full-life boss observation
at departure, with no witnessed damage. The carried minimum is two healing
doses, two mana doses (rejuvenations qualify for both counts), and one
usable escape scroll. When the observed balance cannot fund the shortfall,
the existing farm ranking can select a lower-tier area at or one hop from
an activated waypoint, excluding Blood Moor. With no escape scroll, it
first ranks unspent farms with an activated waypoint in the area. The boss
route resumes once the carried reserve is observed. Staging lasts for this game
and clears on save-exit. Prices and sale quotes estimate affordability.
The town visit verifies the resulting inventory.

## `town`: vendors and mercenaries

Talk to an NPC with `act.interact` first; the client runs its own handshake and
opens the NPC menu (`game.ui('npc_menu')`). Requests return at once; read the
results back from `game.items()` and `game.me().gold`.

| call | does |
|---|---|
| `town.trade(npc)` | choose Trade (or Trade/Repair) in a vendor's open menu |
| `town.dialog(npc)` | `"speech"`, `"menu"`, `"shop"`, or nil, matching this NPC's id against the client's current speaker or interaction; accepts an NPC snapshot or id |
| `town.dismiss(npc)` | synchronously dismiss this NPC's active speech through its native completion handler; false if absent, another speaker, leaving the game, or within the UI's first 100 wall milliseconds; inspect `town.dialog` again on later ticks because another line may follow |
| `town.close()` | leave the shop or NPC menu the way the UI does |
| `town.respec(akara)` | Akara's one-time skill and stat reset (after the Den of Evil), from her open menu; the points come back in `game.me()` if it was available |
| `town.price(item, npc, mode)` | the client's price for `'buy'`, `'sell'` or `'repair'` |
| `town.sell_value(item [, npc_class=148])` | read-only client sale quote for a loaded ground or carried item; no shop required. Vendor classes: Akara 148, Charsi 154, Gheed 147. Returns `nil` if the item or client quest record is unavailable. Uses currently known item properties; identification can change the quote |
| `town.buy(npc, item [, fill])` | buy from the vendor's stock (`game.items(npc)`); `fill` is shift-buy |
| `town.sell(npc, item)` | sell an item from the inventory |
| `town.repair_quote()` | Read Charsi's current repair-all price without opening a shop, including charges and replenishment. The second return is a table of damaged, repairable equipped items keyed by numeric item ID with maximum durability as the value. It omits items that only need charges or quantity. Returns `nil, "inventory_unavailable"` or `nil, "quests_unavailable"` if those client records are missing. Requires a player in game and takes no arguments. |
| `town.repair_all(npc)` | Submit repair-all to the open shop and return the quoted price. Confirm the effect from item and gold updates. |
| `town.hire_offers()` | hirelings on offer after talking to a hireling NPC: `index, name, cost, level, life, hireling, skills` (`hireling` is her row's id in Hireling.txt and `skills` that row's Skills.txt ids: a Rogue with Cold Arrow among them is a Cold Arrow Rogue) |
| `town.hire(npc, index)` | hire an offer |
| `town.mercenary_wears(item)` | whether our hireling may wear the item, by her inventory screen's own check: identified, not broken, armour or a helm (a bow as well for a Rogue), requirements met by her. What she wears now is `game.items({type_id=1, id=<her id>})` |
| `town.mercenary_equip()` / `town.mercenary_unequip(slot)` | hand the cursor item to her (`false`, nothing sent, when she may not wear it or when `town.mercenary().blocked` says the server would ignore the request, which is logged with why; what she wore there comes back on the cursor); take what she wears in a body slot onto the empty cursor (an error, nothing sent, while `blocked`). Ownership transfers clone items with new IDs: prove the intended owner/slot and each returned item by unique new IDs matching frozen client descriptors, with the original IDs absent. Equip submissions log the game, frame and cursor item ID plus the client transport status (`not_seen`, `accepted`, `rejected`, or `ambiguous`). These statuses describe the sender only. Item lineage provides the transfer receipt |
| `town.mercenary_drink()` | give the healing, antidote or thawing potion on the cursor to her (what dropping it on her portrait does); `false`, nothing sent, when the cursor item is none of those, she is not in sight, or `town.mercenary().blocked`. From the belt it is `act.use_belt(slot, true)` |
| `town.dead_mercenary()` | `{cost}` when we have a dead hireling to bring back (one who died in an earlier game is not in `town.mercenary()` at all), or `nil` |
| `town.resurrect(npc)` | with the hireling NPC's menu open and a hireling dead: ask for her back, for the gold it costs. The outcome shows in `town.dead_mercenary()` and `town.mercenary()` on a later tick |
| `town.mercenary()` | our hireling: `id, class_id, area, life_percent, dead, near, gone, gone_frame, mode, blocked, hireling, skills`, or `nil` (`area` is the level she is on, `hireling` and `skills` as in the offers; her character level is `game.unit('monster', id).level` while she is in sight). `near` is whether she stands in the player's room or a neighbouring one, the server's condition for taking gear from the cursor (otherwise it ignores `town.mercenary_equip()` without an answer). `blocked` is why the server would ignore any request about her now (request 0x61, SCMD_0x61_MercEquipItem 0x54D430: the player or she is dying or dead, the server has taken her out of the world, or she is not `near`), absent when it would be handled. The handler also ignores a request while the player has a skill in progress, which the client cannot tell: its own current skill was set when one such request was answered. `gone` (with `gone_frame`): the server took her out of the world and has not sent her since. It removes her from the client (0x0A) in the frame it hides the room under her once the player is far enough away, the client keeps her unit anyway (0x45CC10 ignores the removal of its own hireling), and her server unit is then left roomless until the server places her again; told from the client's record of room and unit packets and her unit staying unchanged since. `mode` is her client unit's |

`game.items(npc)` lists a unit's inventory, such as a vendor's stock once trade is open.

## Experimental Act I choices

The pilot accepts these opt-in suffixes on a build such as `level12`.

- `+wayrecover` requires `+routeadapt`. If a rescue portal or save and exit interrupts the Catacombs Level 2 waypoint detour, continue toward Andariel on the next approach when Inner Cloister is available. The pilot matches difficulty, waypoint preset and onward stairs before reusing that experience. It still takes a live waypoint within reach on a clear line, honors pending interactions and lets emergency recovery run first.
- `+lanefire` scores each observed missile by its own impact estimate and its closest approach during a cast or the first straight movement leg. The motion estimate stops at the requested cell center. An older host without `map.missile_loss` uses the endpoint exposure check.
- `+gatewait` requires `+gatepull`. Once the lure reaches the cleared side, wait there while consecutive observations show Andariel approaching from beyond the door. Give control back immediately for a close guard, an enemy on the cleared side, a missile or hazardous ground. Losing sight of pursuit, moving away or needing an object interaction also ends the hold.
- `+gatepull` requires `+lurehold`. When Andariel starts closing, look back along the visited path for a meeting point at least nine subtiles behind her chamber door. Keep the ordinary pull distance if there is no such point. The approach still clears enemies and the combat policy still checks nearby threats.
- `+duel` requires `+andyfinish`. In Normal Catacombs 4 the pilot can step clear of a targeted melee windup or a projected nine-ray spray. It tests the landing and the straight run, rechecks motion each frame, and yields on interruption. The spray estimate requires the observed start of the sequence. A late cast can wait through the end of Andariel's recovery when she is isolated. Her companions retain target priority. These are predictions from the client animation, and the emergency controller runs first.
- `+waycost` requires `+routeadapt`. At a funded Catacombs 2 entry with an Inner Cloister fallback, measure the walk to the next stairs directly and via the waypoint. Compare the extra distance at running pace with one return from town. That return saves the observed rewalk from Inner Cloister and starts at the waypoint instead of the entry stairs. The pilot keeps the waypoint on a tie, a failed search or missing rewalk evidence. A quote runs only after reflexes yield, with at most 16,384 work units inside the remaining planning time per tick. It supplies distances only. Travel checks its own path from the current position. The estimate leaves out future fights, doors, stamina loss and the number of returns actually needed.
- `+denlight` sets the Den spawn count to three players. `+denrefill` also lets a level-up refill fund the trip to the Cold Plains waypoint after learning a second Charged Bolt rank, with two healing doses and the usual life and mana checks. It can leave the Moor with less XP and gold.
- `+plainsxp` requires `+denrush`. After the Den, request two players below level six in the Blood Moor, Cold Plains, Stony Field and Underground Passage level 1. Leave the boss route and a depleted reserve at one player. As with other count changes, wait for a quiet moment.
- `+denrush` replaces `+denrefill`. It keeps the same opening refill rule, spawns the Den at seven players, and requests one player after Den credit. This trades a harder mandatory clear for faster travel at higher levels. It can exhaust a poor opening's mana.
- `+roadstock` raises the stamina purchase and retention target to five between Den credit and the deep dungeon route. The normal healing and portal reserves still apply.
- `+supplyreturn` requires `+andyfinish`. Before leaving town for Andariel, an autonomous pilot with no healing or no mana doses and an unaffordable reserve starts supply recovery. It uses the usual travel sight once it can afford the refill and prefers another reachable farm after a failed recovery. An existing portal return keeps its own safety checks.
- `+readfinds` buys identification scrolls for gear still awaiting identification after ordinary sales and restocking. Loose scrolls and charges in an existing tome count toward the order. With this option the pilot skips speculative purchases of tomes and extra scrolls.
- `+sellspares` requires `+andyfinish`. An autonomous Sorceress created by this campaign can sell equipped, identified magic rings and amulets that provide no modeled spell, defensive or resource benefits when short of one restock on her Andariel route. The permission survives game resets and excludes characters supplied by name. Ordinary pack sales come first. Each vendor receipt updates the remaining shortfall. Rare, set and unique jewelry is excluded.
- `+fundreturn` requires `+sellspares`. In Normal, a ring or amulet whose only modeled benefit is extra mana can also fund a restock. The extra minor mana potions must restore more mana than that capacity over 54 full refills. The bot compares what it could buy by spending all current gold on mana with what it could buy after the sale and the full healing and portal order. It limits the comparison to missing doses and checks room for the whole order. Sale quotes can differ from the actual payout.
- `+firstpass` requires `+routeadapt`. With Inner Cloister secured, take the direct route on the first approach through Catacombs 2. Still activate a reachable waypoint beside the route. Later entries use the usual detour decision.
- `+returnprogress` requires `+andyfinish`. Count a gain in experience between urgent portals at the same Catacombs 4 landing as progress against the pack. Restart the local retry count at one. Rapid life loss still triggers a portal and immediate danger can still force an exit.
- `+retryroute` remembers emergency escapes in the Normal monastery when the crossing was confirmed and an unsafe landing sent her back by waypoint. If two departures in the same area are within the emergency repeat distance, the next route through that area tries to avoid both sites. Visible threats get the first route slots. A new game clears the history.
- `+roadprogress` applies the same experience check while crossing an area on the way to a farm or progression goal. It excludes the destination and trips to recover supplies. Three emergencies near the same spot without a confirmed gain still end the game.
- `+impactstep` requires `+andyfinish`. In Catacombs 4, compare a proposed cast with the first movement command of each ranked retreat. Check stationary swings aimed at the player and incoming missile lanes. A step must avoid more recovery time than its round trip costs, introduce no new modeled melee contact and retain at least the same projected survival. This is a client forecast. Later turns, new attacks and future movement interruptions remain uncertain.
- `+roadorder` ranks targets from Monastery Gate through Catacombs 3 by the harm they cause per second divided by the estimated seconds to reach and kill them. It uses the best learned bolt at close range, the ordinary 13-frame cast and one cast as the minimum cost. It keeps the preference for nearby resurrectors. The Den and Andariel's room use the ordinary target order.
- `+salvage` lets the pilot take a short, checked step toward a valuable drop that cannot be picked up by a direct walk. It caps the quoted value at the gap to two restocks and the staff fund, prices travel and exposure, and checks each remaining leg against current collision, hazards and movement. Ordinary loot rules still decide what fits and what to pick up.
- `+fundden` includes `+salvage` and widens the range of affordable vendor loot in the Blood Moor and Cold Plains. Before the Den reward, an autonomous Normal Sorceress through level three can trade an identified magic ring or amulet she just found for extra mana potions. The pilot reserves gold for a scroll and healing, counts only additional doses the shop can sell, and compares the gain to the mana capacity lost over repeated refills. Skill and defensive bonuses remain protected.
- `+plainsfund` lets the pilot earn supplies beside the activated Cold Plains waypoint while the portal at the Den still stands. With no spare scroll, less than the opening mana reserve and too little to buy one mana potion, she searches once before riding to town. She stops when she can replace the scroll, has enough mana potions, exhausts the search or needs to recover. When even a full mana dose is missing before the crossing, the trip uses the build's regular player count. The Den retains its own setting.
- `+denrecall` keeps last seen enemy positions and time spent searching for each missing monster when the Den sweep resumes. A fresh search checks the current monsters and plans its own route. Combat pauses suspend the timer. Failed routes retire the hint until a new sighting. A coverage reset, game change or player change discards the hints.
- `+stockorder` keeps the build’s potion order during a funded `+leancarry` restock. It waits out the duplicate purchase window between identical requests. A short wallet still prioritizes the more depleted stock. This reproduces the order used in earlier route experiments.
- `+returnpoint` counts the first setback after unlocking a deeper waypoint on the boss route as the first attempt from that waypoint. Both activations need evidence from waypoint history. A temporary ride refusal does not erase an unlock. Repeated losses on the same route retain the usual per-level retry limit. When that limit costs her a level of preparation, she prices the trip from usable waypoints and stops at the next level. Without an available waypoint she still plans how to acquire one.
- `+passage` checks whether a running Sorceress can keep her current trip waypoint or get around a blocker with one extra move before paying for a stationary cast. It uses the melee model for one cast interval, includes nearby hostiles across open borders, skips active ground and missile hazards, and spends up to 1.5 ms of remaining planning time. The native path must have one remaining waypoint matching the checked goal. A clear run owns that tick. Continuation requires fresh progress and a new direct check. A diversion also requires an exact movement receipt. Losing proof releases control to the ordinary controller without canceling native movement. The trip reassesses the onward route from the actual position.
- `+marshp1` requests one player after the Den on the Black Marsh, Tamoe Highland and Monastery Gate through Catacombs 4 route. Dark Wood and side areas such as the Tower keep the ordinary policy. A switch waits for a quiet, ready frame and affects new spawns. Earlier switches can reduce the XP available before the boss.
- `+waypointproof` retires a stable set of nine failed waypoint approaches. A clear missile ray through a nearby closed door leaves the mover in charge of opening it. An exhausted approach can resume at click range once the door clears.
- `+transitowner` lets an accepted retreat continue during travel, waypoint approach and an outbound farm trip while consecutive motion observations prove progress and the leg stays clear of ground hazards. Combat and urgent actions retain priority. A pending interaction keeps its own owner.
- `+recoveryclock` excludes consecutive observations of uninterruptible player hit recovery from the tactical no-progress clock. It requires the same accepted movement request, game, player and area. Request expiry, plan age, action pacing and refusal handling keep their original deadlines.
- `+andyfinish+guardcast` clears enemies around the current casting position while Andariel can reach it within one modeled cast. An enemy still takes priority over the boss if it is in spell range or could close within two casts. Distant enemies remain in the usual threat and missile checks. Once Andariel falls behind, the ordinary room clearance rules resume.
- `+andyfinish+clearfire` lets the combat scorer consider Fire Bolt against Andariel beyond seven subtiles and inside the existing 30-subtile engagement radius. It requires a clear line of sight, no other visible hostile within 16 subtiles of the player, and the usual mana and movement checks. A winning long shot rechecks the positions, encounter, and firing line before dispatch. The `clearfire: started` log records a client cast start. Another long shot from the same cell at the same boss cell requires a drop in displayed life since the previous long shot. Ordinary close-range casts remain available. A moving target or an intervening actor can still spoil the shot.
- `+andyfinish+bosscontactreturn` considers an immediate escape from melee contact after a confirmed portal return to Andariel. It requires the temporary return state, no other nearby hostile, a checked improvement in risk and a fresh movement receipt. Either arm can run independently.
- Town services use Charsi's repair-all quote before walking to her and again at the counter. They compare it with the latest confirmed funds and check the quoted durability targets and debit after a repair. Ordinary visits keep their old behavior when the quote is unavailable. `+repairvalue` also waits longer to repair plain armor, reserves the cost of a replacement portal scroll when needed, and estimates prices at a visible smith on older DLLs.

The combat scorer assigns one HP of useful direct damage to an alive, attackable target reporting both zero life and zero percent against a positive maximum. This keeps a finishing shot available after a portal return. Static Field still uses the reported fraction. Only observed death and refreshed quest records establish completion.

## Examples

- `oog/autopilot.lua` + `game/pilot.lua` run the standalone Normal Act I sorceress campaign. The pilot creates a character, re-enters it after routine resets, and saves and stops after confirmed Andariel quest credit. Launch from the game folder with `Game.exe -w -oogscript scripts\oog\autopilot.lua -gamescript scripts\game\pilot.lua` (add `-headless 1 -ns` for headless runs). A menu wrapper can set `store.set('character', name)` in the same process before loading `oog/autopilot.lua` to select a visible existing save. Terminal status and detail go to `campaign.result`, `campaign.detail`, and `lua.log`. After a supply failure on the boss route, the pilot can rebuild its reserve from a known waypoint before retrying.
- `oog/speedrun.lua` + `game/pilot.lua` select the experimental Normal Act I speed profile. Launch with `Game.exe -w -oogscript scripts\oog\speedrun.lua -gamescript scripts\game\pilot.lua` (add `-headless 1 -ns` for headless runs). The target is 99% verified clears under 30 minutes of game time from a fresh character's first playable frame through saved Andariel credit, with the Den reward proved along the way. Success still varies with the seed.
  The `sprint` build commits to Charged Bolt through respec: five points in Charged Bolt (levels 2 to 5 plus the Den reward), Frost Nova at level 6, Charged Bolt 6 at level 7, Static Field at level 8, then Charged Bolt onward. The profile starts the Blood Moor at eight players and spawns the Den at seven. After Den credit, `+plainsxp` requests two players on the early route through Underground Passage level 1 while below level six. It requests one player once the character reaches level six or leaves those areas, and during supply shortages and boss progression. It uses `+readfinds` to buy identification scrolls only as needed, `+plainsfund` for underfunded crossings to the Cold Plains and `+roadprogress` to recognize kills between emergency returns on the way to the next area. It levels forward toward Catacombs 2 with sufficient supplies and opens boss progression at level eight once Static Field is learned. It carries extra stamina potions on the road, can pass waypoints that require a detour, and checks recovery supplies before leaving town. In the final room it can lure through the gate, clear companions and time attacks against Andariel. The ordinary campaign launcher is unchanged. An explicit `act1.build` supplied before loading takes precedence. To replay the previous level-ten speed profile, set that key to `level12+earlyandy+andyfinish+flowcombat+bossroute+shortreturn+bossretreat`.
  Before the Den it can sell a verified new find to fund mana. From Monastery Gate through Catacombs 3 it weighs how much incoming damage each second of attacking a target could prevent. With Inner Cloister available, it can pass a distant Catacombs 2 waypoint on the first approach. In the final room it compares the next cast with a dodge, remembers progress at repeated emergency portals and weighs the risk of returning through the portal. For comparable runs leave **Tweak Drops for Solo** and map regeneration off. The launcher leaves both Charon settings alone.
- `oog/create_character.lua` creates a single player character with a random
  name and enters the game. It publishes the name as store `character`.
- `game/clear_blood_moor.lua` walks from the Rogue Encampment into the Blood
  Moor, explores every room and kills every hostile monster. It drinks potions,
  picks up gold and potions, spends stat and skill points, heals at Akara when
  out of potions, and recovers its corpse after a death.
- `oog/campaign.lua` + `game/act1.lua` play one character through Act 1 toward
  Andariel across as many games as needed (see the header of `act1.lua` for the
  plan). The libraries under `lib/` hold the reusable parts: `travel` (level
  routes, stairs), `combat` and `builds` (targeting, kiting, potions, point
  spending), `value` and `leveling` (what monsters and areas are worth to the
  build), `services` (healing, selling, potions), `loot`, `explore`, `menus`.

A class's build is `builds.for_class(class)`. A trial is a variant of it:
`builds.for_class(class, 'level12')` lays what the trial changes over the
build (several variants are joined with `+`; a name that is not a variant is
an error). `game/act1.lua` reads the variant from the store key `act1.build`,
which whoever starts the run sets before the game script loads; unset, it
plays the build as it is.

The campaign combat helper uses innate skills only (`owner == -1`); item-owned
skills and duplicate item grants are excluded from build selection, buffs and
point accounting. The native `game.skills` / `act.select_skill(..., owner)` API
continues to support item-owned skills. A failed innate attack selection stops
the script with a logged error; failed buff selection has a bounded retry delay.
Optional buffs run after emergency decisions and dodges, consume the tick, and
wait while `game.motion()` reports any native deferred action.
Learned bolt damage distinguishes spell immunity from a temporary mana shortage;
unaffordable spells do not make the target immune.
Stash recovery returns `failed` after ten seconds if
its own pending item cannot be settled; services stops with an error and retains
the recovery state instead of reporting a successful visit.

Combat keeps a target while it remains useful, but fights enemies blocking its
approach before pursuing a distant priority target. Ranged attacks stop at casting
range. In generic fights at 90% life or better, a visible Shaman inside the
engagement radius takes priority over ordinary Fallen, including a weak retained
Fallen, even during mana-starved melee. Elite and other monster blockers, quest
focus, target-switch cooldowns and emergency escapes keep their existing priority.
Ranged attacks use stand-still casts; melee stays aggressive against individual
targets and uses the native safe-spot planner to flank a crowd while favoring
positions near striking range. Short escape routes preserve their corners and
are reassessed as enemies move. Ignoring an immune target never removes it from
the danger calculation.
Charged Bolt is cast from up to ten subtiles and its whole volley connects
within 2.5; other bolts have a seven-subtile cast limit. The approach on offer
ends where the volley connects. From beyond casting range, when that spot
would cost a fifth of her life (`lethality_after` of 0.2), a second search
offers a leg that ends where the farthest bolts reach instead: with only the
close spot on offer, a pack beside it kept a sorceress with full life and
mana waiting fifteen subtiles off until the stall rule left the game. The
network weighs that progress against current crowd, missile and exposure
risk, and a move it turns down flat is logged with its walking time and the
lethality and missile share at its end. A fixed number of
retreats never forces an attack. One-cell tactical routes use cell identity for
fractional player positions; movement refusal and accepted movement without
progress have bounded retry delays and preserve animation readiness.

Missile enumeration and ID lookup use D2Client's local-effects table; other
unit types use its server-synchronized client table. Combat samples
hostile-owned client missiles once per game frame and projects
their observed motion 600 ms ahead. `combat:dodge(me)` uses a short native search
to step off incoming flight lanes, then resumes fighting or travel once clear.
The campaign resolves its current travel threat before global dodging. A passage
with no accepted threat suppresses stale combat-target retention and supplies
an onward heading during missile arbitration. That heading uses
a fresh native path toward the current hop, preserving the mover's retry and
progress state; stale hops, closed doors and nearby warp interactions provide
no hint. Equal-score choices prefer that direction. Fighting supplies its
validated target explicitly; active casts and dodge plans keep ownership.
Measured flight survives repeated positions for at most 200 ms after the last
motion sample; later movement uses that position's timestamp to avoid velocity spikes.
It ignores friendly, unowned, never-moving, stale and wall-obscured observations;
it does not predict a shot before the missile appears or infer splash radius.
Verified persistent ground fire is tracked separately from observed flight,
including environmental effects and patches whose monster owner has died or
unloaded. Player, pet and hireling fire is excluded. Ground overlap takes
priority over another cast, including Frost Nova. Native escape and approach
routes avoid known patches; firing positions and short loot walks use the same
footprint checks. Effects remain hazards until fresh client snapshots remove
them. The nearest 128 patches within 24 subtiles bound the work.
The campaign checks dodging after its emergency exit/restocking decisions.

Action readiness gates both attacks and evasive moves. Skill selection and the
following cast share a tick because selection updates the client synchronously.
Self-centered Nova/Static casts are evaluated against the nearby pack, not the
distance to the retained target. A temporarily unaffordable main bolt does not
promote a weaker one-point backup; combat resumes once an effective attack is
available, and the campaign still owns potion restocking and chicken decisions.
Frost Nova competes on chill, elite control, damage and casting risk. A reachable
unchilled primary is eligible for chill setup before an intended retreat;
groups, elites and close threats while hurt also supply defensive opportunities.
Actual mana cost, readiness and the 1.2-second per-controller cooldown apply.
Global missile arbitration can select eligible defensive Nova, while retaining
projectile escape and exposure penalties. A retained target supplies control
context only while hostile, visible and within the engagement range; global
sidesteps have no target leash and never initiate offensive attacks or approaches.

Exploration records wall-limited searched ground within 24 subtiles during combat
and looting as well as movement. Loaded monsters may be known farther away and
remain navigation targets even on searched ground or behind walls. Room allocation
is not proof of monster visibility: map loading allocates rooms for their layout.
Call `explorer:observe(me[, monsters])` during those interruptions;
`explorer:tick(me)` also observes before moving. A mover resumed after skipped
script frames replans from the current position if the player moved, instead
of returning to a stale waypoint. Dead ends can still require retracing.
Movement routes start at the player's actual cell. If clearance excludes that
cell, pathfinding uses exact collision instead of snapping across a nearby wall.
If the exact snapshot also blocks the occupied starting cell, a local search copy
opens that cell alone when a cardinal neighbor is passable and live blocking bits
contain only unit presence (`0x1000`), which native player pathing removes;
surrounding collision
and the cached map remain unchanged, and the live collision mask is logged.
Failed destinations get a temporary retry delay and never fabricate coverage.
Optional farms can finish with tiny patches remaining. `explorer:cleanup()` keeps
existing coverage and includes every reachable unseen cell. The Den first uses
that cleanup, then re-sweeps if necessary; only quest credit establishes completion.
The campaign also defends itself while warming map layouts after a hot reload.

Travel switches to walking below 20% stamina and resumes running above 60%,
recovering stamina while moving instead of stopping to rest.
The Act 1 campaign calls `stamina.upkeep(me)` to drink a stamina potion below
40% before walking becomes necessary. Town supplies include bounded reserves
of `vps` (stamina) and `yps` (antidote); `services.prepare_antidote(me)` prepares
up to two acknowledged doses near Andariel, with bounded retries.

The sorceress enters the Den at level 2 and then advances toward Andariel without
global character/area-level gates. Travel engages close threats, elites and
nearby dense packs; it limits loot and container detours. Farming ends as soon
as its goal is met, and resource farms stay on the main route. The sorceress
skips automatic Rogue hiring. In Normal, after the Den and reaching Black Marsh,
the strategic network may choose Tower preparation from level 5, refreshing
Countess and boss packs only while their preparation utility wins. Level 11 is
a maximum fail-safe, rather than a target. Two carried mana reserves permit Tower departure;
an actual shortage starts recovery, which buys six when affordable. P8 readiness
still requires six. Once inside the Tower, she continues with
one carried mana/rejuvenation potion or at least half her maximum mana.
Below both, a funded shortage uses a portal when available to preserve the descent.
Completion inside the Tower exits to town instead of walking
back up; three exhaustive searches without finding Countess abandon optional
preparation and resume the main route instead of failing Act 1.
Loaded Countess data behind a wall keeps exploration active until she is visible.
The campaign uses flexible player counts (PX), capped at the standard 1–8.
It reconciles P1 on each game load and before recovery or non-XP movement.
Before a Den or Tower-floor-1–4 hop, a Normal sorceress may select P8 when she
has at least 85% life, 75% mana, two healing/rejuvenation and six mana/rejuvenation
reserves, a portal scroll, action readiness, and no nearby hostiles or observed
missile lanes. These are initial tuning thresholds, not benchmarked optima.
Eligible Tower hops use P3 until Static Field has a learned point and positive
effective level, then permit P8 within the saved cap. Item-only skills and the
currently selected hand do not satisfy this gate; temporary skill unavailability
does not erase a learned point. Failed supply or safety readiness still selects P1.
The decision holds for that hop. Countess and Andariel approaches select P1
before their level transitions; lowering the setting does not undo the scaling
of monsters already created. A Tower chicken after acknowledged P8 exposure caps
later Tower XP attempts at P3; another after P3 exposure caps them at P1. The
per-character cap survives games in the same session and does not rise automatically.
Hot reload clears the current game's exposure history but preserves this cap.
Field, Den and P1-only chickens do not lower it. Den PX and all readiness and
emergency checks stay unchanged. Unsupported remote-client modes leave PX inactive.
This needs the DLL's `act.players`/`game.players` pair; a missing or unacknowledged
command fails explicitly instead of letting movement proceed under an assumed count.
Before Countess or Andariel, an empty healing reserve prompts a portal visit from
a quiet position when carried cash covers the missing mana and healing reserves,
or vendor loot can fund them. A failed purchase cannot repeat that visit until
healing supplies have actually been obtained.
After the Den, ordinary travel also seeks a quiet portal visit with at most one
carried healing/rejuvenation potion, no hostiles within twelve subtiles and no
observed missile lanes. It reserves funds for actual missing mana purchases
and two healing potions, or sells carried vendor loot. Waypoint activation takes
priority. Failed purchases are limited to one attempt per area until more than
one healing reserve has been obtained; the unfinished-Den opening is exempt.
Other builds retain the optional Countess resource run. The early route and supply choices draw on
[Teo's LoD guide](https://pf-mail.wixsite.com/d2speedruns/route-sgy2j) and
[Void's guide](https://nightfallx2.wixsite.com/d2speedruns/gw); full-run gear and
level milestones are not prerequisites for this Act 1 endpoint.
Melee remains an early mana fallback when cash and saleable loot are scarce;
once a town visit can fund potions, running dry triggers restocking.
Den recovery keeps the current game: use a portal when available, otherwise
walk home with defensive melee available against blockers. A failed path or
60-second walking deadline still exits, as do emergency chicken/frozen checks.
The deadline is checked before reactive dodges can take ownership of the tick.
Initial reserves of two requested mana and healing potions precede portal and stamina
stock; additional mana takes priority over optional stamina. Missing basic
mana/healing reserves hold the remaining cash instead of buying cheaper
optional supplies. Fewer than two carried mana/rejuvenation potions prevent a
initial Tower departure or a portal
return to a hard area. Dry recovery uses monster-level-two-or-lower farms where
the staff fallback works, stopping at six carried reserves (two during Tower
preparation when six are unaffordable). Town trades wait for both the inventory
and gold replies before sending another request, with a 240 ms minimum spacing.
The native sender suppresses identical outgoing packets less than 200 ms apart.
Missing item replies time out after 1500 ms and skip that item or kind; a received
item with an unsettled gold balance ends trading safely for that visit.
Belt transfers also wait for an ownership receipt. An unacknowledged transfer
after 700 ms skips that potion kind for the visit, so a full equipped belt does
not cost one failed request for every inventory potion; later visits may retry.
Plain javelins and throwing
knives join the small vendor-loot pool. A completed Den uses a portal to town
when available. Services skip a full unequipped starter belt and go directly
to the stash when no healing or trade is needed; quest-notification flags never
trigger Escape. At game start, quest synchronization calls
`act.request_quest_refresh()` and waits for `game.quest_revision()` to advance.
It leaves the quest panel alone. Older DLLs use `act.quest_log(true)` and
close the panel before continuing. On that fallback an already-open panel
closes before reopening to request the record. Synchronization makes at most
three refresh attempts and resets the game after ten seconds without a full
record. No NPC trip is needed.
An observed Andariel death requests this refresh before resupply or further
movement. Missing credit after that attempt resets the game instead of waiting
at the corpse; field dodges cannot postpone the refresh deadline indefinitely.
Travel engages ordinary monsters in the next short stretch of its path before
walking into them. Skipped nearby threats also suppress loot and container
stops, so travel keeps moving out of their reach. A money sweep ends for a
saleable drop or when 90 seconds pass without increasing the affordable/carried
mana reserve.
The NN ranks native approach routes against attacks, escapes and waiting using
current crowd and projectile risk. Missed shots can offer a closer firing
position or a four-subtile angle change. Tactical routes retain native corners
and use cell identity for fractional player positions; combat has no separate
ordinary mover or arrival tolerance.
Rejected tactical movement releases combat ownership without consuming an attack
interval. Dodge and retreat searches share a 400 ms retry delay after rejection,
so repeated path refusals cannot indefinitely suppress attacks.
Accepted tactical requests also yield to that retry delay after 600 ms without
0.75 subtiles of actual movement, even across replacement dodge/retreat plans.
Movement refreshes the budget; casting or a gap over 1000 ms without a tactical
request discards it, so a later fight starts fresh.
Thirty seconds without target damage releases that target. Unproductive waiting
also releases it after five seconds when a mana shortage is not the cause.
Ordinary movers shorten refused waypoints down to three subtiles, wait 300 ms
between retries, and consume the existing finite replan budget. A scheduled
retry keeps an active coordinate path when its saved goal, actor and frame
match the issued leg and no deferred interaction is visible. Stationary
interruptions do not renew the progress deadline. A destination's repeated-game
failure budget survives earlier successful hops and clears upon reaching it.

Loot uses the client's sale quote for loaded items, accepting at least 120 gold
total and 60 gold per inventory cell. This includes valuable gems, class items
and larger gear that the old whitelist missed. A sorceress through level 4 with
under 300 gold and fewer than four mana potions accepts 60 gold total and 20 per
cell to fund the opening. Already-carried vendor loot retains that lower sale
floor so it can be sold after cash or reserves improve. Quotes expire after one second
and immediately after identification changes; unavailable quotes retain the
known-item fallback. Quest items, potions, runes and required scrolls are not
sold. Ground potion pickups stop at four healing, ten mana and four
rejuvenation potions across belt and inventory, keeping room for vendor loot.
One ground portal scroll can replace a purchase.
Travel expands the pickup radius from six to twelve subtiles for visible,
saleable drops quoted at 600 gold or more; ordinary drops retain the short radius.
Campaign ticks also pick up filtered items within three subtiles while moving,
standing or casting, without stopping the current activity. Pickup requests share
a cooldown, including the final gather pass. Requests are logged separately from
receipts: only membership in our own `game.items()` confirms acquisition; ground
disappearance and gold-balance increases do not identify a successful pickup.
Three unsuccessful attempts suppress that identity for 60 seconds across loot
instances. History is bounded to 64 entries; old absent-drop history can be
discarded without claiming receipt so it does not block fresh supplies.
A short, straight loot approach may
precede combat only while the player, item and corridor remain unthreatened;
new melee pressure or ranged fire returns control to combat on the next tick.
A fresh safe drop already in reach keeps loot ownership while a previous pickup
settles. Confirmation in the player's inventory lets another pickup proceed on
the next frame. Without confirmation the shared guard lasts 500 ms. Missing,
unsafe, pending or refused drops still yield.

The pilot's opt-in `+reachloot` arm also considers already-wanted drops at
more than three and at most four subtiles for a routine grab. The closer
radius has priority. Outside it, the nearest drop that passes the live
`act.pickup_in_reach` gate can be requested without an approach. The optional
scan gives way to reactive control when its frame deadline expires or more
than eight outer drops qualify for consideration. Hosts without the binding
keep the three-subtile grab radius.
Recovery's six-potion target counts carried mana/rejuvenations. Cash reaching
the target triggers shopping, and a recovery destination is reconsidered if
the carried reserve falls below two while travelling.
The client mana-potion state (106) prevents stacking regular mana potions while
one is still restoring mana. Rejuvenations remain available for an instant
refill, and active regeneration delays an empty-reserve restock.
Regular healing chooses the largest carried healing potion whose normal dose fits
the missing life, including the healing already queued by an active potion
(client state 100 and projected final life in stat 74). A smaller inventory
potion remains eligible when a belt potion is too large. At or below half
current life, an oversized potion is allowed, including rejuvenation as a fallback;
critical life still prioritizes rejuvenation. Outside that emergency floor,
fallback rejuvenation must also fit its full healing amount. Active healing with
a pending or inconsistent projection holds normal requests until the data arrives;
emergency requests remain available.
Expired effects ignore stale projections. Normal doses use the vanilla 1.14d
potion values and class coefficients; unpredictable doubled healing is reflected
in the client projection after consumption.
For the routine Act I leveling reset, an active potion whose validated
projection reaches half life postpones the reset after the last dose leaves
inventory. Chicken and emergency portal checks still run first with current
life. Dry-mana recovery keeps its existing priority.
Visible Andariel takes the boss combat path, which excludes trash beyond five
subtiles and passes her id as combat's explicit focus. Immediate blockers and
defensive movement still take priority. Walls and closed doors keep the
approach/door route active instead of suspending movement for an obscured boss.
Reacquisition follows her live position, then her last observed live position,
and uses the spawn preset only before she has been seen. Live positions are saved
before restocking; small position changes do not restart route retries. The single
map refresh remains a per-game allowance across town visits. A terminal approach
logs the boss lookup, visibility, selected goal and actual route endpoint once.
Wide doors beside a blocked route are considered within four subtiles of its
line; the wider check never opens a side door beside a clear route.
With the early Den reward, the sorceress puts her first four points into Charged
Bolt and saves the level-five point. At level six she learns Frost Nova, then
Static Field as her sixth allocated point, before adding more Charged Bolt.
Skill allocation holds points for the first unmet known entry in the build;
an unavailable level or prerequisite cannot send them into a later entry.
Build-drift checks compare only the allocated-point prefix; unspent points,
item bonuses and basic skills do not force a reset.
Offensive self-casts such as Static Field obey normal escape decisions; Frost
Nova can cast first to chill nearby threats and create room.
During clearing, farming and boss fights, missile arbitration retains a fresh
engagement target beyond firing range as defensive-control context. Global
sidesteps have no target leash; normal combat ranks any later approach separately.
Recovery keeps the shorter retention range, and travel supplies its accepted
target or route heading. Hostility, sight and native route safety still apply.
Damage and target-value estimates apply the visible elite resistance modifiers
in their recorded order, including the two-immunity limit and Ghostly's physical
resistance. Ordinary minions retain class-base resistances. This estimates the
verified modifiers; temporary resistance changes from curses and auras are not
reconstructed.
With no healing or rejuvenation potions left, retreat starts below half life.
Rapid loss of at least 20% of maximum life within two seconds, ending below
60% life near danger, starts an urgent portal attempt even with potions left.
It uses a scroll or a nearby owned portal and skips loot. Existing hard chicken
thresholds still take priority. Damaging ground overlap counts as nearby danger
even without live monsters. An urgent attempt gets four seconds to reach town;
reactive dodges and the stall watchdog cannot cancel or extend that deadline.
An existing portal within six subtiles is reused; a farther one is replaced
with a fresh scroll when available, preserving the fight without a long exposed
run. Pending casts wait for the portal before retrying or using the old one.
Portal approach requests and entry retries have separate cooldowns, so arriving
within interaction range permits the first click without waiting on movement.
For 75 frames after crossing, the client rejects town portal clicks. If
repeating the observed two-second burst would kill the character, the pilot
applies its normal burst exit during this lockout even in a boss fight.
It rechecks the risk while waiting for an already-open portal.
Before entering a portal to town, the campaign records reachable enemies within
five subtiles of its field endpoint. Two ordinary enemies, any elite, or ground fire mark the
return unsafe. After restocking, a known progression waypoint replaces that
return in the same game, preserving cleared areas. Safe returns and returns
without a suitable waypoint keep using the portal.

The pilot's optional `returnrisk` arm requires `shortreturn`. When Andariel
has company, it estimates the damage from enemies loaded around the portal
during the next crossing lockout. It considers a direct return only after a
one-frame departure, with confirmed ownership and destination, healing
and a spare crossing available. Nearby elite companions, resurrectors and
ground fire rule out the shortcut. Another attempt requires observed
experience gain or lower life on the same boss. A failed crossing preserves
the previous record. The estimate assumes uninterrupted pursuit from the
departure positions. The returned player may encounter different threats.

Boss approach keeps an immediate blocker until it dies or leaves the personal
space radius, then resumes boss focus. Target changes preserve an active escape
from pressure; a boss already in close range keeps focus while escape decisions
handle surrounding enemies.
Forward travel deliberately detours for Black Marsh, Outer Cloister and
Catacombs Level 2 waypoints, allowing up to ninety seconds per attempt. After
the Den, a Normal sorceress also establishes Cold Plains as a recovery anchor,
with a forty-five-second limit during travel or gold farming. Farm activation
resumes its existing commitment after acknowledgement or timeout; a failed
same-game attempt is not repeated. Held vendor loot is cashed in first. A dry
ninety-second Cold Plains farm refreshes through its known waypoint instead of
walking back through the Moor. Other waypoints have a thirty-second limit and
must already be visible within twelve subtiles. Travel skips optional containers
once carried potions and gold
cover six mana doses. Andariel quest credit ends the campaign before any further
healing, shopping or looting.
An active exploration route keeps movement ownership through a brief neighboring
area crossing, so farming travel cannot pull it back at the boundary. Coverage is
recorded only in the explored area; a failed route or five-second detour releases
ownership for normal travel recovery.
Border travel likewise keeps a moving hop through a third-area detour for up to
five seconds. A stopped or failed mover replans from the actual area; warp hops
continue to replan immediately on area changes.
After the Den, gold recovery prefers reachable, unspent Cold Plains over another
Blood Moor sweep. A Normal sorceress at levels 3–5 can resume before Tower
preparation with two carried mana or rejuvenation potions when six are
unaffordable; affordable reserves still require shopping. Outside town on Cold
Plains, Stony Field, Underground Passage Level 1 or Dark Wood, she can also skip
or end a discretionary gold farm with at least 85% life, 75% mana, one carried
mana/rejuvenation and one separate healing/rejuvenation potion. This requires
the Den complete and no Tower preparation; Black Marsh departure reserves,
actual dry-combat recovery, town services and survival checks remain active.

The diagnostic `lib.observations` recorder adds `incoming_command`, `incoming_command_cursor` and
`incoming_command_gap` rows when `game.command_trace` is available. Its process cursor is
baselined when capture starts, then retained across area, player and game changes.
`receipt_game` and `receipt_frame` are native receipt identity/time; prefix `game`
and `client_frame` describe the recorder tick and can differ. Sequence gaps mark
lost evidence without attributing hits. Tick animation snapshots remain separate.
The harness writes these kinds to `observed-incoming_command.csv`,
`observed-incoming_command_cursor.csv` and `observed-incoming_command_gap.csv`.
Its outgoing binding request/result schema remains `columns.command` and writes
`observed-command.csv`; incoming receipts do not alter that CSV contract.
