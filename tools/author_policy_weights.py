"""Directly author YARB's policy networks. No samples, optimizer, fitting or randomness.

    python tools/author_policy_weights.py           # write scripts/lib/*_weights.lua
    python tools/author_policy_weights.py --check   # verify the checked-in artifacts are exact

Every network is `inputs -> hidden ReLU -> 1 score`, evaluated per candidate by
the native `policy` binding. A network is written as named equations:

    score = bias + sum(BASE[f] * f) + sum(out * ReLU(sum(coef[f] * f) + gate_bias))

The first hidden units pass each named input through unchanged (inputs are
normalized to 0..1, so ReLU is the identity on them) and carry the BASE
preferences. One further hidden unit per GATE encodes an interaction, so the
same observation can favor different candidates.
"""
from pathlib import Path
import argparse

# Candidates are described by expected outcomes (see lib/neural_combat.lua):
#   tempo            share of the best damage rate on offer that this action keeps
#   finish           share of the target's remaining life it removes now
#   progress         share of the gap to casting range that an approach closes
#   lethality_after  x/(1+x) of the share x of our remaining life that the monsters
#                    in reach take over the next seconds from where the action leaves us
#   outlast          share of what a fight may cost us (life plus healing in hand)
#                    that is left once the threats in reach are dead, fighting
#                    from where the action leaves us; 0 when it is not decided there
#   thrift           damage per mana of this cast as a share of the best the mana
#                    could buy (the leading volley at its distance, Static Field
#                    on the target in reach); 1 for what costs no mana
#   missile_after    projectile danger where the action leaves us, scaled by how
#                    much of our remaining life such a missile takes
#   engaged          a fight is on (a target, not the travel-time missile check)
#   relief           for Frost Nova: the lethality of standing here that the chill
#                    takes away (before less after), 0 for everything else
COMBAT = dict(
    name='combat', version='combat-v5', bias=0,
    features=(
        'tempo finish progress lethality_after outlast missile_after move time mana mana_cost thrift '
        'nova target_chill kite_intent continuity target_priority wait engaged relief').split(),
    base=dict(tempo=6, finish=2, progress=2, missile_after=-14,
              move=-.4, time=-.5, mana_cost=-.5, nova=-.1, continuity=.15,
              target_priority=.3, wait=-.2),
    # (name, affine input coefficients, bias, output coefficient)
    gates=[
        # Exposure is free up to a ninth of what life is left (0.1): weak monsters
        # are no reason to move. From a quarter of it (0.2) the cost steepens, so
        # that a real escape wins near 0.3: in live play nearly every large loss
        # of life followed a choice made at 0.3 or more. Past two thirds (0.4)
        # it steepens again. A fight that is won where we stand moves all three
        # thresholds up by 0.6 of the life budget it leaves (outlast): kiting
        # Andariel took minutes and more potions than standing in her reach
        # for the six seconds that Static Field and a few volleys need.
        ('exposure', dict(lethality_after=1, outlast=-.6), -.1, -14),
        ('heavy_exposure', dict(lethality_after=1, outlast=-.6), -.2, -30),
        ('grave_exposure', dict(lethality_after=1, outlast=-.6), -.4, -14),
        # Standing idle with a target in a fight achieves nothing.
        ('idle_in_a_fight', dict(wait=1, engaged=1), -1, -1.5),
        ('scarce_mana', dict(mana_cost=1, mana=-.35), .1, -3),
        # Below half a pool, mana goes to what it buys most with: Andariel was
        # met again and again without the nine mana for Static Field, spent a
        # moment earlier on a volley from where one bolt in ten connects.
        ('wasted_mana', dict(mana=-1, thrift=-1), .5, -12),
        ('chill_before_kite', dict(nova=1, target_chill=1, kite_intent=1, missile_after=-1), -2, 24),
        # Frost Nova is not an attack that loses to the volley it takes the
        # place of: it halves what everything it chills does to her for as long
        # as the chill lasts, many casts' worth. `relief` is the lethality it
        # takes off standing where she is. Under 0.03 it is not worth a cast;
        # from about 0.07 (5% of her life a second become under 3) it is cast
        # ahead of a volley, so that she can stay and cast the rest.
        ('chill_opens_a_window', dict(relief=1), -.03, 110),
    ],
    # Post-training: directions a residual may add to the programmed score,
    # each an extra hidden unit whose output weight is the trained parameter.
    # The directions are authored, like everything above; only the output
    # weights are searched, inside `bound`, and they start at zero, where the
    # network is the programmed one exactly (lib/residual.lua). Chosen for the
    # trade the maintainer describes ("in their face, chilled, max dps"; "we
    # might be rating things more dangerous than they were"): how much the
    # first exposure threshold costs, how much damage rate is worth, how much
    # a step costs. (name, input coefficients, bias, bound)
    residual=[
        ('exposure', dict(lethality_after=1, outlast=-.6), -.1, 10),
        ('tempo', dict(tempo=1), 0, 4),
        ('move', dict(move=1), 0, 1),
    ])

# Heuristic route utility between optional Tower preparation and the main route;
# the XP inputs are comparable priors, not measured rates.
STRATEGY = dict(
    name='strategy', version='strategy-v2', bias=0,
    features=(
        'progress tower bolt_gap control_gap level_gap xp_value travel_cost reset_cost '
        'first_clear commitment failures tower_time').split(),
    base=dict(progress=3, tower=.5, xp_value=2, travel_cost=-1, reset_cost=-1, commitment=2),
    gates=[
        ('tower_control_preparation', dict(tower=1, control_gap=1), -1, 8),
        ('tower_bolt_preparation', dict(tower=1, bolt_gap=1), -1, 4),
        ('tower_level_preparation', dict(tower=1, level_gap=1), -1, 6),
        ('first_tower_clear', dict(tower=1, first_clear=1), -1, 1.5),
        ('tower_time_cost', dict(tower=1, tower_time=1), -1, -2),
        ('tower_failure_cost', dict(tower=1, failures=1), -1, -3),
        ('unprepared_progress', dict(progress=1, control_gap=1, bolt_gap=1), -1, -6),
    ])

# Whether a caster rations her mana and takes the staff to what is in front of
# her (lib/neural_combat.lua, `ration`): the rule the bot played by until now,
# written as a network so that it can be post-trained. Each of its five
# conditions is a step made of two ReLU units, ReLU(u) - ReLU(u - 1), which is
# 1 where u >= 1 and 0 where u <= 0; she rations when all five are on (score
# above 4.5). Counts are steps on whole numbers, so they are exact; the pool and
# the harm are continuous, and their steps rise over 1/STEEP of a pool or of
# her life (MaxWeight in headers/neural_policy.h bounds STEEP). Inputs, all 0..1:
#   potions  mana potions in hand, of 8          short: fewer than 4 (RATION.plenty)
#   pool     her mana, of her pool               low: under keep (0.6; 0.9 saving)
#   saving   the campaign keeps the pool for a pack ahead (c.save_mana)
#   blows    staff blows the target takes, of 10  few: 5 or fewer (RATION.swings)
#   pack     monsters a volley would take along, of 4   alone: 1 or fewer (RATION.pack)
#   harm     what the target takes of her life while the staff kills it
#                                                bearable: 0.15 or less (RATION.harm)
STEEP = 1000


def step(name, feature, slope, threshold_bias):
    """Two units: 1 where slope * x + threshold_bias >= 1, 0 where it is <= 0."""
    return [(name, {feature: slope}, threshold_bias, 1), (name + '_cap', {feature: slope}, threshold_bias - 1, -1)]


def gated_step(name, slope, bias, gate, gate_on):
    """A pool step that counts only while `saving` is gate_on (1) or off (0)."""
    # The gate pushes u below zero by STEEP when it does not apply: the pool term is
    # at most STEEP * 0.9 < STEEP, so the unit is off whatever the pool.
    g = STEEP if gate_on else -STEEP
    b = bias - STEEP if gate_on else bias
    return [(name, {'pool': slope, gate: g}, b, 1), (name + '_cap', {'pool': slope, gate: g}, b - 1, -1)]


STANCE = dict(
    name='stance', version='stance-v1', bias=0,
    features='potions pool saving blows pack harm'.split(),
    base={},
    gates=(step('potions_short', 'potions', -8, 4)          # 4 - n >= 1 where n <= 3
           + gated_step('pool_low', -STEEP, STEEP * 0.6, 'saving', False)
           + gated_step('pool_saved', -STEEP, STEEP * 0.9, 'saving', True)
           + step('few_blows', 'blows', -10, 6)             # 6 - b >= 1 where b <= 5
           + step('alone', 'pack', -4, 2)                   # 2 - p >= 1 where p <= 1
           + step('bearable', 'harm', -STEEP, STEEP * 0.15 + 1)),
    # Thresholds are what training may move: a shift adds `per` times the
    # parameter to the bias of each unit named, so both units of a step move
    # together and it stays a step. Counts move by whole numbers only.
    residual=[
        ('potions', 'shift', dict(potions_short=1, potions_short_cap=1), 3, True),
        ('keep', 'shift', dict(pool_low=STEEP, pool_low_cap=STEEP, pool_saved=STEEP, pool_saved_cap=STEEP), .3, False),
        ('swings', 'shift', dict(few_blows=1, few_blows_cap=1), 3, True),
        ('harm', 'shift', dict(bearable=STEEP, bearable_cap=STEEP), .15, False),
    ])

# Whether she may make the act boss her objective yet (game/act1.lua,
# `objective`): the build's gate (`progress_level`, 12 in the `level12`
# variant) as a network, so that post-training can move it. One input, how far
# her level is from the gate, (level - gate + 15) / 30; one step, on from the
# gate's own level: 30x - 14 = level - gate + 1, which is >= 1 at the gate and
# <= 0 below it. Ready when the score is above 0.5. With no residual it is the
# rule exactly, on whole levels.
PROGRESSION = dict(
    name='progression', version='progression-v1', bias=0,
    features=['margin'],
    base={},
    gates=step('ready', 'margin', 30, -14),
    # A whole number of levels later (positive) or sooner (negative).
    residual=[('levels', 'shift', dict(ready=-1, ready_cap=-1), 6, True)])

# The value of retaining a way out is limited by both how much of a cast
# falls beyond the departure window and how much exposure that way out buys
# off. min(pressure, commitment) = pressure - ReLU(pressure - commitment).
FLOW_COMBAT = dict(COMBAT, name='flow_combat', version='combat-flow-v2',
                   features=COMBAT['features'] + ['departure_used', 'avoidable_pressure'],
                   base=dict(COMBAT['base'], avoidable_pressure=COMBAT['base']['tempo']),
                   gates=COMBAT['gates'] + [
                       ('limit_retreat_credit', dict(avoidable_pressure=1, departure_used=-1),
                        0, -COMBAT['base']['tempo']),
                   ])

# An active potion is already included in the measured net life slope. Charge
# only the part projected beyond the supervisor's remaining usable life.
DELIVERY_COMBAT = dict(FLOW_COMBAT, name='delivery_combat', version='combat-delivery-v2',
    features=FLOW_COMBAT['features'] + ['net_loss', 'life_margin'],
    gates=FLOW_COMBAT['gates'] + [
        ('uncovered_life', dict(net_loss=1, life_margin=-1), 0,
         next(weight for name, _, _, weight in COMBAT['gates'] if name == 'heavy_exposure'))])

# Primary-target share for the measured Charged Bolt fallback in neural_combat.lua.
# Ordinary input u is inverse distance normalised at the .47 plateau. Beyond the
# plateau d >= 2.5*.78/.47, so its fan factor is always 2.5/d. In the roll-off
# region (2.5/d)*(.78-.22*(d-5.5)) is affine in u, as are both adjacent regions.
# The point-blank regime has its own observation and uses u=0.
FAN_PLATEAU = .47 / .78
BOLT_KNEE = 2.5 / FAN_PLATEAU
TAIL_SLOPE = .15 * FAN_PLATEAU
ROLL_SLOPE = (.78 + .22 * 5.5) * FAN_PLATEAU
BOLT_YIELD = dict(name='bolt_yield', version='bolt-yield-v1', bias=0,
    constants=dict(plateau_distance=BOLT_KNEE, point_blank_distance=1.6),
    features=['inverse_range', 'point_blank'],
    base=dict(inverse_range=TAIL_SLOPE, point_blank=.85),
    gates=[
        ('roll_off', dict(inverse_range=1), -BOLT_KNEE/(5.5+(.78-.15)/.22), ROLL_SLOPE-TAIL_SLOPE),
        ('near_fan', dict(inverse_range=1), -BOLT_KNEE/5.5, .47-ROLL_SLOPE),
    ],
    # The first bound preserves nonnegative slope even on the shallowest tail.
    # The second preserves a physical share in the separate point-blank regime.
    residual=[('range_gain', dict(inverse_range=1), 0, TAIL_SLOPE),
              ('point_blank_gain', dict(point_blank=1), 0, 1-.85)])

NETWORKS = (COMBAT, FLOW_COMBAT, DELIVERY_COMBAT, STRATEGY, STANCE, PROGRESSION, BOLT_YIELD)


def artifact(net):
    features = net['features']
    assert len(set(features)) == len(features), 'duplicate feature name'
    assert set(net['base']) <= set(features), 'BASE names an unknown feature'
    units = [(feature, {feature: 1}, 0, net['base'].get(feature, 0)) for feature in features]
    units += net['gates']
    parameters = len(units) * len(features) + 2 * len(units) + 1
    number = lambda n: format(n, '.17g')
    lines = ['-- Generated by tools/author_policy_weights.py; edit the authoring source.',
             f'-- Directly programmed {len(features)} -> {len(units)} ReLU -> 1; '
             f'{parameters} parameters. No training.',
             'return {', f"  version = '{net['version']}',", '  features = {']
    lines += [f"    '{feature}'," for feature in features]
    lines += ['  },', '  w1 = {']
    for name, coefficients, _, _ in units:
        assert set(coefficients) <= set(features), f'{name} names an unknown feature'
        lines += ['    -- ' + name, '    ' + ', '.join(number(coefficients.get(f, 0)) for f in features) + ',']
    lines += ['  },', '  b1 = {' + ', '.join(number(unit[2]) for unit in units) + '},',
              '  w2 = {' + ', '.join(number(unit[3]) for unit in units) + '},',
              f"  b2 = {net['bias']!r},", '  units = {']
    lines += [f"    '{unit[0]}'," for unit in units]
    lines += ['  },']
    residual = net.get('residual', [])
    assert len({r[0] for r in residual}) == len(residual), 'duplicate residual name'
    if residual:
        lines += ['  -- What a trained residual may change; every parameter is 0 until trained, which is',
                  '  -- the network above exactly (lib/residual.lua). A `unit` adds a hidden unit whose',
                  '  -- output weight is the parameter; a `shift` adds `per` x the parameter to the bias',
                  '  -- of each unit it names (a threshold moved).',
                  '  residual = {']
        names = [unit[0] for unit in units]
        for entry in residual:
            if entry[1] == 'shift':
                name, _, per, bound, integer = entry
                assert set(per) <= set(names), f'residual {name} names an unknown unit'
                assert bound > 0, f'residual {name} needs a positive bound'
                lines += [f"    {{ name = '{name}', kind = 'shift', bound = {number(bound)}, integer = {str(integer).lower()},",
                          '      per = {' + ', '.join(f"{u} = {number(per[u])}" for u in names if u in per) + '} },']
            else:
                name, coefficients, bias, bound = entry
                assert set(coefficients) <= set(features), f'residual {name} names an unknown feature'
                assert bound > 0, f'residual {name} needs a positive bound'
                lines += [f"    {{ name = '{name}', kind = 'unit', bias = {number(bias)}, bound = {number(bound)},",
                          '      w1 = {' + ', '.join(number(coefficients.get(f, 0)) for f in features) + '} },']
        lines += ['  },']
    for name, value in net.get('constants', {}).items():
        lines.append(f'  {name} = {number(value)},')
    lines += ['}', '']
    summary = (f"{net['version']}: {len(features)} inputs, {len(units)} ReLU units, 1 score, "
               f'{parameters} authored parameters')
    return '\n'.join(lines), summary


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--check', action='store_true', help='verify the artifacts instead of writing them')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1] / 'scripts/lib'
    for net in NETWORKS:
        path = root / f"{net['name']}_weights.lua"
        text, summary = artifact(net)
        if args.check:
            assert path.read_text(encoding='utf-8') == text, f'{path.name} differs from its authoring source; regenerate'
        else:
            path.write_text(text, encoding='utf-8', newline='\n')
        print(summary)
