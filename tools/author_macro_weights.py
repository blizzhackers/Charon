"""Directly author the pilot's macro network v0 (scripts/pilot/ECONOMY.md section 8). No samples,
optimizer, fitting or randomness: every weight is derived from the calibration below.

    python tools/author_macro_weights.py [--calibration tools/economy_calibration.json]          # write
    python tools/author_macro_weights.py --check                                                # verify

The network is `inputs -> hidden ReLU -> 1 score` for the native `policy` scorer, and the score
is the campaign value in game seconds (OUT = 1 second a unit):

    V(band, x, xp) = L_band(x) + T(xp)

  L_band   liquidity value: the convex piecewise-affine interpolant, at the band's cash knots,
           of A S exp(-x / S) (phase1-design.md's gold curve, whose negative derivative is
           lambda(x) = A exp(-x / S)). x = settled cash less the uncovered obligation of the
           next leg and its fallback, in gold. Exact at the knots; a chord between them.
  T(xp)    seconds to level 12 from experience xp: the integral of the measured seconds per
           experience of each level, piecewise-affine with knots at the Experience.txt
           thresholds, exactly as tabled.

Inputs (all 0..1; the front end, scripts/pilot/macro.lua, refuses anything else):
  cash         (x - X_LO) / (X_HI - X_LO), X_LO and X_HI the union of the bands' supports
  experience   xp / 90180 (level 12 begins at 90,180 and is absorbing: never quoted)
  pre_credit, credit_to_8, from_8   the stage band, one-hot

Units, in order (the neuron map, also written into the artifact's `units`):
  per band b, gated by its one-hot input (ReLU(GAIN * u + GATE * (b - 1)) is off whatever the
  cash when b = 0, because GAIN * u <= 2 * GAIN < GATE):
    b.level      GAIN * band    constant: the curve's value less its linear part at X_LO
    b.slope      GAIN * (cash + 1)   the first segment's slope (the +1 keeps it on for a shift)
    b.knot_k     GAIN * (cash - n_k) for each inner knot: the change of slope there
  progress.level  constant T(0), from a bias (no input)
  progress.slope  GAIN * experience: level 1's seconds per experience
  progress.L      GAIN * (experience - n_L) for L = 2..11: the change at each level threshold

Each unit's output weight is its seconds-per-input coefficient divided by GAIN, so that no
weight leaves the scorer's +-1000 (headers/neural_policy.h); asserted below.

Knots per band (KNOT_UNITS below, plus the anchor's -180, 0, 180): 14, so 3 x (1 level + 1 slope
+ 12 hinges) + 12 progress units = 54. Each band carries the authority of its anchor
(e1-sol-1): `screening` for the Den scenario before the credit, `shadow` (advisory) for the
interim later-band scale; and the declared tail beyond its top knot. The generator also checks
the gates at the shift residual's limits (an off band shut, the slope unit open).

Residuals (zero until trained, the artifact exactly at zero):
  floor_<band>  shift (lib/residual.lua): moves every hinge of the band by theta gold, which
                translates L_band (L(x - theta)), bounded by S/2
  price_<band>  scale (scripts/pilot/macro.lua): multiplies the band's output weights by
                (1 + theta), which scales its price lambda, bounded by 0.5
"""
from pathlib import Path
import argparse, json, math

ROOT = Path(__file__).resolve().parents[1]
BANDS = ('pre_credit', 'credit_to_8', 'from_8')
# The band's cash knots as multiples of its scale S (gold), plus the anchor's own deficit and
# its mirror (an approximation choice: the mirror plays no part in reproducing the anchor), so
# that the anchor's finite difference is reproduced exactly. Support is one bill below the floor
# (-S) to four above (+4S: lambda is e^-4 = 1.8% of its value at the floor there). The -3S/4 knot
# (e1-sol-1) splits the lowest segment, where the chord lay furthest above the exponential.
KNOT_UNITS = (-1, -0.75, -0.5, -0.25, 0, 0.25, 0.5, 1, 1.5, 2, 3, 4)
GAIN = 200.0     # input gain of every hidden unit: splits each coefficient between w1 and w2
GATE = 600.0     # what a band's off input subtracts: above 2 * GAIN (the slope unit's most)
FLOOR_BOUND = 0.5  # a knot shift, in units of S
PRICE_BOUND = 0.5  # a price scale, (1 +- 0.5)
LIMIT = 1000.0
OUT = 1.0        # seconds per score unit
VERSION = 'macro-v0.1'  # v0 with the -3S/4 knot, the interim later-band anchors and the tail


def band_curve(band, cal):
    S = cal['S']
    a = cal['anchor']
    # A from the anchor (x, g, c): c = A S exp(-x/S) (1 - exp(-g/S)).
    A = a['c'] / (S * math.exp(-a['x'] / S) * (1 - math.exp(-a['g'] / S)))
    knots = sorted({int(round(u * S)) for u in KNOT_UNITS} | {a['x'], a['x'] + a['g'], 0, -a['x']})
    lo, hi = int(round(-S)), int(round(4 * S))
    knots = [k for k in knots if lo <= k <= hi]
    values = [A * S * math.exp(-k / S) for k in knots]
    authority = cal.get('authority')
    assert authority in ('screening', 'shadow'), f'{band}: authority {authority!r} is not screening or shadow'
    return dict(S=S, A=A, knots=knots, values=values, lo=lo, hi=hi, authority=authority)


def build(calibration):
    curves = {b: band_curve(b, calibration['bands'][b]) for b in BANDS}
    x_lo = min(c['lo'] for c in curves.values())
    x_hi = max(c['hi'] for c in curves.values())
    D = float(x_hi - x_lo)
    features = ['cash', 'experience'] + list(BANDS)
    n = len(features)
    units = []  # (name, w1 dict, b1, w2, residual tags)

    def cash_n(x):
        return (x - x_lo) / D

    for b in BANDS:
        c = curves[b]
        k, v = c['knots'], c['values']
        slopes = [(v[i + 1] - v[i]) / (k[i + 1] - k[i]) for i in range(len(k) - 1)]
        # value = C + s0 * D * (cash + 1) + sum_i (s_i - s_{i-1}) * D * ReLU(cash - n_i), on the band.
        s0 = slopes[0]
        C = v[0] - s0 * D * (cash_n(k[0]) + 1)
        units.append((f'{b}.level', {b: GAIN}, 0.0, C / GAIN / OUT, ('band', b)))
        units.append((f'{b}.slope', {'cash': GAIN, b: GATE}, GAIN - GATE, s0 * D / GAIN / OUT, ('band', b, 'hinge')))
        for i in range(1, len(slopes)):
            ni = cash_n(k[i])
            units.append((f'{b}.knot_{k[i]}', {'cash': GAIN, b: GATE}, -GAIN * ni - GATE,
                          (slopes[i] - slopes[i - 1]) * D / GAIN / OUT, ('band', b, 'hinge')))
        c['slopes'] = slopes
    levels = calibration['levels']
    top = float(levels[-1])
    rates = [calibration['seconds_per_xp'][str(L)]['median'] for L in range(1, 12)]
    T0 = sum(r * (levels[L] - levels[L - 1]) for L, r in zip(range(1, 12), rates))
    units.append(('progress.level', {}, GAIN, T0 / GAIN / OUT, ('progress',)))
    units.append(('progress.slope', {'experience': GAIN}, 0.0, -rates[0] * top / GAIN / OUT, ('progress',)))
    for L in range(2, 12):
        units.append((f'progress.level_{L}', {'experience': GAIN}, -GAIN * levels[L - 1] / top,
                      (rates[L - 2] - rates[L - 1]) * top / GAIN / OUT, ('progress',)))
    for name, w1, b1, w2, _ in units:
        for value in list(w1.values()) + [b1, w2 * (1 + PRICE_BOUND)]:
            assert abs(value) <= LIMIT, f'{name}: weight {value} outside +-{LIMIT}'
        assert set(w1) <= set(features)
    assert len(units) <= 64 and n <= 64
    # Residuals: a knot shift moves each hinge of the band by theta gold: b1 += -GAIN / D * theta.
    shifts, scales, margins = [], [], {}
    for b in BANDS:
        names = [u[0] for u in units if u[4][:2] == ('band', b) and 'hinge' in u[4]]
        bound = round(FLOOR_BOUND * curves[b]['S'])
        per = -GAIN / D
        # The shifted bias extrema (e1-sol-1): at either shift limit, with the band's input off,
        # every unit of the band stays shut over the whole cash range (its largest preactivation,
        # at cash = 1, stays below -GAIN / 2); with the band on, the slope unit stays open over the
        # whole cash range (its least preactivation, at cash = 0, stays above zero), so a shift
        # translates the curve and never switches the slope off.
        off, on = -math.inf, math.inf
        for name, w1, b1, _, tags in units:
            if tags[:2] != ('band', b):
                continue
            if 'hinge' not in tags:
                # The level unit: GAIN x band and no bias, exactly zero with the band off.
                assert b1 == 0 and set(w1) == {b}, name
                continue
            for theta in (-bound, 0, bound):
                bias = b1 + (per * theta if name in names else 0.0)
                off = max(off, w1.get('cash', 0) + bias)
                if name == f'{b}.slope':
                    on = min(on, w1[b] + bias)
        assert off <= -GAIN / 2, f'{b}: an off-band unit opens under a shift ({off})'
        assert on > 0, f'{b}: the slope unit shuts under a shift ({on})'
        margins[b] = dict(off=off, slope_on=on)
        shifts.append((f'floor_{b}', {u: per for u in names}, bound))
        scales.append((f'price_{b}', [u[0] for u in units if u[4][:2] == ('band', b)], PRICE_BOUND))
    return dict(features=features, units=units, curves=curves, x_lo=x_lo, x_hi=x_hi, D=D,
                rates=rates, T0=T0, shifts=shifts, scales=scales, calibration=calibration, margins=margins)


def reference_error(net):
    """Largest gap between the chord and the exponential inside each band, on whole gold."""
    out = {}
    for b, c in net['curves'].items():
        worst = (0.0, None)
        for i in range(len(c['knots']) - 1):
            k0, k1, v0, v1 = c['knots'][i], c['knots'][i + 1], c['values'][i], c['values'][i + 1]
            for x in range(k0, k1 + 1):
                chord = v0 + (v1 - v0) * (x - k0) / (k1 - k0)
                gap = chord - c['A'] * c['S'] * math.exp(-x / c['S'])
                if gap > worst[0]:
                    worst = (gap, x)
        out[b] = worst
    return out


def lua(v):
    if isinstance(v, bool):
        return 'true' if v else 'false'
    if isinstance(v, (int, float)):
        return format(v, '.17g') if isinstance(v, float) else str(v)
    if isinstance(v, str):
        return "'" + v.replace('\\', '\\\\').replace("'", "\\'") + "'"
    if isinstance(v, (list, tuple)):
        return '{' + ', '.join(lua(x) for x in v) + '}'
    if isinstance(v, dict):
        return '{' + ', '.join(f'{k} = {lua(v[k])}' if k.isidentifier() else f'[{lua(k)}] = {lua(v[k])}'
                               for k in sorted(v)) + '}'
    raise TypeError(type(v))


def artifact(net):
    f, units = net['features'], net['units']
    parameters = len(units) * len(f) + 2 * len(units) + 1
    number = lambda x: format(float(x), '.17g')
    cal = net['calibration']
    lines = ['-- Generated by tools/author_macro_weights.py from tools/economy_calibration.json; edit those.',
             f'-- Directly programmed {len(f)} -> {len(units)} ReLU -> 1; {parameters} parameters. No training.',
             '-- The score is the campaign value in game seconds (scripts/pilot/ECONOMY.md section 8).',
             'return {', f"  version = '{VERSION}',", f"  calibration = '{cal['version']}',", '  features = {']
    lines += [f"    '{x}'," for x in f]
    lines += ['  },', '  w1 = {']
    for name, w1, _, _, _ in units:
        lines += ['    -- ' + name, '    ' + ', '.join(number(w1.get(x, 0)) for x in f) + ',']
    lines += ['  },', '  b1 = {' + ', '.join(number(u[2]) for u in units) + '},',
              '  w2 = {' + ', '.join(number(u[3]) for u in units) + '},', '  b2 = 0,', '  units = {']
    lines += [f"    '{u[0]}'," for u in units]
    lines += ['  },',
              '  -- What a trained residual may change; zero is the network above exactly. A `shift`',
              '  -- (lib/residual.lua) adds `per` x theta to the biases it names: theta gold moves every',
              '  -- hinge of a band. A `scale` (scripts/pilot/macro.lua) multiplies the output weights of',
              '  -- the units it names by (1 + theta).',
              '  residual = {']
    for name, per, bound in net['shifts']:
        lines += [f"    {{ name = '{name}', kind = 'shift', bound = {number(bound)}, integer = false,",
                  '      per = {' + ', '.join(f"['{u}'] = {number(per[u])}" for u in [x[0] for x in units] if u in per)
                  + '} },']
    lines += ['  },', '  scale = {']
    for name, names, bound in net['scales']:
        lines += [f"    {{ name = '{name}', bound = {number(bound)},",
                  '      units = {' + ', '.join(f"'{u}'" for u in names) + '} },']
    lines += ['  },']
    # The contract the front end enforces and the calibration the economy module reads.
    bands = {}
    for b, c in net['curves'].items():
        src = cal['bands'][b]
        # The tail beyond the top knot: the exponential stays positive and falls to zero, so from
        # x >= hi no gain exceeds the value at hi. Declared for the artifact as authored; the front
        # end disables it under any residual.
        tail = dict(kind='exponential', nonnegative=True, monotone=True, hi=c['hi'], value_hi=c['values'][-1])
        bands[b] = dict(S=c['S'], A=c['A'], lo=c['lo'], hi=c['hi'], knots=c['knots'], values=c['values'],
                        authority=c['authority'], advisory=c['authority'] != 'screening', tail=tail,
                        provisional=bool(src['provisional']), anchor={k: src['anchor'][k] for k in ('x', 'g', 'c')},
                        anchor_c_range=src['anchor']['c_range'], anchor_c_low=src['anchor']['c_low'],
                        bills=src['positive_bills'], visits=src['visits'],
                        S_q1=src['S_spread']['q1'], S_q3=src['S_spread']['q3'],
                        roster_i_candidates=src['roster']['i']['candidates'], roster_supported=0)
    seconds = {}
    for L in range(1, 12):
        s = cal['seconds_per_xp'][str(L)]
        seconds[L] = dict(median=s['median'], min=s['min'], max=s['max'], n=s['n'])
    encoding = dict(out=OUT, x_lo=net['x_lo'], x_hi=net['x_hi'], experience_top=cal['levels'][-1],
                    one_hot=list(BANDS))
    lines += ['  encoding = ' + lua(encoding) + ',',
              '  -- Experience.txt, Normal: the experience each level begins at (level 12: 90,180).',
              '  levels = ' + lua(cal['levels']) + ',',
              '  -- Measured, per band: S (median positive replacement bill), A (from the anchor), the',
              '  -- support [lo, hi] and knots in gold, the value at each knot in seconds. `authority`',
              '  -- is e1-sol-1\'s: `screening` (the Den scenario, a registered hypothesis for the',
              '  -- opening band) or `shadow` (an interim hypothetical scale: `advisory`, logged and',
              '  -- never decided on).',
              '  bands = {']
    for b in BANDS:
        lines += [f'    {b} = ' + lua(bands[b]) + ',']
    lines += ['  },', '  -- Measured seconds per experience by level (median over distinct runs).', '  seconds_per_xp = {']
    lines += [f'    [{L}] = ' + lua(seconds[L]) + ',' for L in range(1, 12)]
    src = cal['source']
    lines += ['  },', '  source = ' + lua(dict(table=src['table'], arms=src['arms'], runs=len(src['runs']),
                                                replicas=len(src['replicas']), calibration=cal['version'])) + ',',
              '}', '']
    return '\n'.join(lines), f'{VERSION}: {len(f)} inputs, {len(units)} ReLU units, 1 score, {parameters} parameters'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--calibration', default=str(ROOT / 'tools/economy_calibration.json'))
    parser.add_argument('--check', action='store_true', help='verify the artifact instead of writing it')
    args = parser.parse_args()
    with open(args.calibration, encoding='utf-8') as fh:
        net = build(json.load(fh))
    text, summary = artifact(net)
    path = ROOT / 'scripts/pilot/macro_weights.lua'
    if args.check:
        assert path.read_text(encoding='utf-8') == text, f'{path.name} differs from its authoring source; regenerate'
    else:
        path.write_text(text, encoding='utf-8', newline='\n')
    print(summary)
    for b, (gap, x) in reference_error(net).items():
        c = net['curves'][b]
        anchor = net['calibration']['bands'][b]['anchor']
        # The gap scales with A, so at the Den scale (c = 144 s) it is gap * 144 / c.
        print(f'  {b}: S={c["S"]:g} A={c["A"]:.6f} s/gold ({c["authority"]}), support [{c["lo"]}, {c["hi"]}], '
              f'{len(c["knots"])} knots; chord above the exponential by at most {gap:.3f} s (at x={x}); '
              f'{gap * 144 / anchor["c"]:.3f} s at the Den scale')
        m = net['margins'][b]
        print(f'    shifted gates: off-band preactivation at most {m["off"]:.3f}, slope unit at least {m["slope_on"]:.3f}')
    print(f'  progress: T(0) = {net["T0"]:.1f} s')
