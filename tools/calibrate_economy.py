"""Measure the economy calibration that tools/author_macro_weights.py consumes. No fitting.

    python tools/calibrate_economy.py TABLE ARM [ARM ...] --out CALIBRATION.json

TABLE is a harness results table (train-*.csv); its `run` column names run folders that
are read from `runs/<run>` beside the table. Only the arms named are read. Runs that are
deterministic replays of one another (same seed, same split times, same experience, gold
and request count) are one observation and are counted once; the replicas are listed.

What is measured (scripts/pilot/ECONOMY.md, section 7):

  * Per stage band (before the Den's credit; credit to level 8; level 8 to 12), the scale S:
    the median positive replacement bill of an ordinary service cycle. A service cycle is
    one town visit: a maximal stretch of in-town frames of one game in observed-frame.csv.
    Its replacement bill is the sum of the vendor-accepted purchases (trade-wire op 50 out,
    answered by op 42 with operation 4 or 5) of healing, mana and rejuvenation potions and
    town portal scrolls, each at the cost the request carried. Identify scrolls, tomes,
    weapons, antidotes, stamina potions, repairs and hireling spending are not replacement.
    The band is the visit's first frame: before the harness's "Den credited" split (the
    clear, which the reward follows on the next visit), then by the client level.
  * Seconds per experience by level: (split "Level L+1" - split "Level L") / (Experience.txt
    span of level L), per run, on the script clock (game time, 5 s per game's menus).
  * The anchors for A, by phase1-design.md's roster, in order: (i) an attributable cash-in
    detour priced against the settled reserve deficit it closed; (ii) a paid restock against
    the incumbent continuation from the same cloned shortage; (iii) a spent scroll's
    town-return-against-reset difference. None of them is computable from runs without a
    recorded leg and fallback obligation (T0 has not been run): (i) is listed as candidate
    detours with their elapsed time and the gold their sale realised, unused; (ii) and (iii)
    need cloned starts. Every band then takes the documented Den scenario (x = -180,
    g = 180, c = 144 s, sensitivity 48-144 s, low bound 0) and is marked provisional.
"""
import argparse, csv, json, os, re, statistics, sys

# Experience.txt, Normal, the experience at which each level begins (level 1 at 0); level 12
# begins at 90,180. The client exposes no binding for the table (scripts/pilot/ECONOMY.md 3.9).
LEVELS = [0, 500, 1500, 3750, 7875, 14175, 22680, 32886, 44396, 57715, 72144, 90180]
BANDS = ('pre_credit', 'credit_to_8', 'from_8')
DEN_SCENARIO = dict(x=-180, g=180, c=144, c_range=[48, 144], c_low=0,
                    source='phase1-design.md, Calibrate A: the Den sensitivity anchor (three Minor '
                           'Mana Potions short at the first Akara visit, against the 144 s of staff '
                           'blows in the eight-player Den); provisional upper-case scale')

LOG = re.compile(r'^\S+ \[\d+\] f(\d+) \[game\] (.*?)\s*$')
WIRE = re.compile(r'^trade-wire: seq=(\d+) .* (in|out) op=(\d+) item=(\d+) .*cost=(\S+) .*operation=(\S+) gold=(\S+)$')
SBUY = re.compile(r'^services: buy (.*?) (?:\(gold|\(\d+ gold|for \d+)')
SELL = re.compile(r'^services: sell (.*) for (\d+)$')
CASH_IN = re.compile(r'-> portal_heal \((.*a portal to town to sell it)\)$')


def replacement(name):
    """The replacement kind of a bought item by the shelf name the bot logged, or None."""
    if name is None:
        return None
    if 'Healing Potion' in name:
        return 'hp'
    if 'Mana Potion' in name:
        return 'mp'
    if 'Rejuvenation' in name:
        return 'rv'
    if name == 'Scroll of Town Portal':
        return 'tsc'
    return None


def median_spread(values):
    v = sorted(values)
    if not v:
        return dict(n=0)
    q = statistics.quantiles(v, n=4, method='inclusive') if len(v) > 1 else [v[0]] * 3
    return dict(n=len(v), median=statistics.median(v), q1=q[0], q3=q[2], min=v[0], max=v[-1])


def frames(run_dir):
    """(game, client frame, game_ms, in_town, experience) for every frame row."""
    out = []
    with open(os.path.join(run_dir, 'observed-frame.csv'), encoding='utf-8', errors='replace') as fh:
        for f in csv.DictReader(fh):
            try:
                out.append((int(f['game']), int(f['client_frame']), int(f['game_ms']), f['in_town'] == 'true',
                            int(f['experience'])))
            except (TypeError, ValueError):
                continue
    return out


def log_lines(run_dir):
    """(game, client frame, text): the game is counted from the "game ended" lines."""
    out, game = [], 1
    with open(os.path.join(run_dir, 'session.log'), encoding='utf-8', errors='replace') as fh:
        for line in fh:
            m = LOG.match(line)
            if not m:
                continue
            f, text = int(m.group(1)), m.group(2)
            if text == 'game ended':
                game += 1
                continue
            out.append((game, f, text))
    return out


def splits(run_dir):
    out = {}
    with open(os.path.join(run_dir, 'splits.csv'), encoding='utf-8') as fh:
        for row in csv.reader(fh):
            if row and row[0] != 'event' and row[0] not in out:
                try:
                    out[row[0]] = float(row[1])
                except ValueError:
                    pass
    return out


def level_of(xp):
    return sum(1 for b in LEVELS if xp >= b)


def visits(fr):
    """Town visits: (game, first frame, last frame, first game_ms, experience at the first frame)."""
    out, cur = [], None
    for game, cf, ms, town, xp in fr:
        if town and cur is not None and cur[0] == game:
            cur[2] = cf
            continue
        if cur is not None:
            out.append(tuple(cur))
            cur = None
        if town:
            cur = [game, cf, cf, ms, xp]
    if cur is not None:
        out.append(tuple(cur))
    return out


def purchases(lines):
    """Vendor-accepted purchases: (game, frame, cost, logged shelf name)."""
    out, name, pending = [], None, {}
    for game, f, text in lines:
        m = SBUY.match(text)
        if m:
            name = m.group(1)
            continue
        m = WIRE.match(text)
        if not m:
            continue
        seq, direction, op, _, cost, operation, _ = m.groups()
        if direction == 'out' and op == '50':
            pending = dict(game=game, frame=f, cost=int(cost), name=name, seq=int(seq))
        elif direction == 'in' and op == '42' and pending:
            if operation in ('4', '5'):
                out.append((pending['game'], pending['frame'], pending['cost'], pending['name']))
            pending = {}
    return out


def one_run(row, root):
    run_dir = os.path.join(root, 'runs', row['run'])
    fr, lines, sp = frames(run_dir), log_lines(run_dir), splits(run_dir)
    start_ms = fr[0][2] if fr else 0
    den_s = sp.get('Den credited')
    vs = visits(fr)
    bills = [dict(game=g, first=a, last=b, band=None, bill=0, kinds={}) for g, a, b, ms, xp in vs]
    for i, (g, a, b, ms, xp) in enumerate(vs):
        elapsed = (ms - start_ms) / 1000
        lv = level_of(xp)
        bills[i]['band'] = 'pre_credit' if den_s is None or elapsed < den_s else ('credit_to_8' if lv < 8 else 'from_8')
        bills[i]['level'] = lv
    for game, f, cost, name in purchases(lines):
        kind = replacement(name)
        if kind is None:
            continue
        for v in bills:
            if v['game'] == game and v['first'] <= f <= v['last'] + 2:  # the answer can land a frame or two after
                v['bill'] += cost
                v['kinds'][kind] = v['kinds'].get(kind, 0) + 1
                break
    # Seconds per experience by level, from the split times.
    per_level = {}
    for lv in range(1, 12):
        a, b = sp.get(f'Level {lv}'), sp.get(f'Level {lv + 1}')
        if a is not None and b is not None and b >= a:
            per_level[lv] = (b - a) / (LEVELS[lv] - LEVELS[lv - 1])
    # Roster (i) candidates: cash-in detours, from the decision to the next field frame.
    detours = []
    for game, f, text in lines:
        m = CASH_IN.search(text)
        if not m:
            continue
        t0 = next((ms for g, cf, ms, town, xp in fr if g == game and cf >= f), None)
        back = None
        seen_town = False
        for g, cf, ms, town, xp in fr:
            if g != game or cf < f:
                continue
            if town:
                seen_town = True
            elif seen_town:
                back = ms
                break
        detours.append(dict(game=game, frame=f, reason=m.group(1),
                            seconds=None if t0 is None or back is None else (back - t0) / 1000))
    fingerprint = (row['seed'], tuple(sorted(sp.items())), row.get('xp'), row.get('gold'),
                   sum(1 for _, _, t in lines if t.startswith('trade-wire:')))
    return dict(run=row['run'], seed=row['seed'], arm=row['arm'], bills=bills, per_level=per_level,
                detours=detours, fingerprint=fingerprint, J=sp.get('Level 12'))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('table')
    parser.add_argument('arms', nargs='+')
    parser.add_argument('--out', required=True, help='where to write the calibration (JSON)')
    args = parser.parse_args()
    root = os.path.dirname(os.path.abspath(args.table))
    with open(args.table, encoding='utf-8') as fh:
        rows = [r for r in csv.DictReader(fh) if r['arm'] in args.arms]
    if not rows:
        sys.exit(f'{args.table} has no runs of arms {", ".join(args.arms)}')
    runs, replicas, seen = [], [], {}
    for row in rows:
        r = one_run(row, root)
        if r['fingerprint'] in seen:
            replicas.append(f"{r['run']} replays {seen[r['fingerprint']]}")
            continue
        seen[r['fingerprint']] = r['run']
        runs.append(r)
    bands = {}
    for band in BANDS:
        bills = [v['bill'] for r in runs for v in r['bills'] if v['band'] == band and v['bill'] > 0]
        visits_n = sum(1 for r in runs for v in r['bills'] if v['band'] == band)
        stats = median_spread(bills)
        detours = [d for r in runs for d in r['detours']
                   if any(v['game'] == d['game'] and v['band'] == band for v in r['bills'])]
        bands[band] = dict(
            S=stats.get('median'), S_spread=stats, visits=visits_n, positive_bills=len(bills),
            S_source='median positive replacement bill (hp, mp, rv, tsc) of a town visit in the band',
            anchor=dict(DEN_SCENARIO), provisional=True,
            roster=dict(
                i=dict(supported=0, candidates=len(detours),
                       candidate_seconds=median_spread([d['seconds'] for d in detours if d['seconds'] is not None]),
                       why='no leg and fallback obligation was recorded in these runs, so the reserve '
                           'deficit a detour closed is unknown (T0 not run)'),
                ii=dict(supported=0, why='needs cloned shortage starts'),
                iii=dict(supported=0, why='needs cloned scroll and reset starts')))
    seconds = {}
    for lv in range(1, 12):
        v = [r['per_level'][lv] for r in runs if lv in r['per_level']]
        seconds[str(lv)] = dict(median_spread(v), span=LEVELS[lv] - LEVELS[lv - 1])
    out = dict(
        version='economy-calibration-v0',
        source=dict(table=os.path.basename(args.table), arms=args.arms, runs=[r['run'] for r in runs],
                    replicas=replicas, J=median_spread([r['J'] for r in runs if r['J'] is not None])),
        levels=LEVELS, bands=bands, seconds_per_xp=seconds)
    with open(args.out, 'w', encoding='utf-8', newline='\n') as fh:
        json.dump(out, fh, indent=1, sort_keys=True)
        fh.write('\n')
    print(f'{len(runs)} distinct runs ({len(replicas)} replicas dropped) of {args.table} {" ".join(args.arms)}')
    for band in BANDS:
        b = bands[band]
        s = b['S_spread']
        print(f"  {band:12} S={b['S']} from {b['positive_bills']} positive bills of {b['visits']} visits "
              f"(q1 {s.get('q1')}, q3 {s.get('q3')}, min {s.get('min')}, max {s.get('max')}); "
              f"roster (i) candidates {b['roster']['i']['candidates']}, A from the Den scenario (provisional)")
    for lv in range(1, 12):
        s = seconds[str(lv)]
        print(f"  level {lv:2}: {s.get('median', float('nan')):.5f} s/xp over {s['n']} runs "
              f"(min {s.get('min', float('nan')):.5f}, max {s.get('max', float('nan')):.5f})")


if __name__ == '__main__':
    main()
