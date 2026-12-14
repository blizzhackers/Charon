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
    Its replacement bill is the sum of the vendor-accepted purchases of healing, mana and
    rejuvenation potions and town portal scrolls, each at the cost its request carried.
    Purchases are keyed by event (e1-sol-1, "Rebuild the archive extractor"): a request is a
    trade-wire `out op=50` with its sequence number and game; its answer is the first
    `in op=42` after it in the same game (the server answers one client's requests in
    order); another request, or the end of the game, before an answer leaves it
    unanswered; the kind comes from the code of the item the answer names
    (observed-item.csv, by game and id), never from a shop name carried across lines.
    Identify scrolls, tomes, weapons, antidotes, stamina potions, repairs and hireling
    spending are not replacement. The band is taken at the visit's first frame (the
    appointment start, on the run's one script clock): before the harness's "Den credited"
    split, then by the client level from the level splits. That split is the clear, which
    includes the reward pending: it is a proxy until the reward's receipt frame is joined.
  * Seconds per experience by level: (split "Level L+1" - split "Level L") / (Experience.txt
    span of level L), per run, on the script clock (game time, 5 s per game's menus).
  * The anchors for A, by phase1-design.md's roster, in order: (i) an attributable cash-in
    detour priced against the settled reserve deficit it closed; (ii) a paid restock against
    the incumbent continuation from the same cloned shortage; (iii) a spent scroll's
    town-return-against-reset difference. None of them is computable from runs without a
    recorded leg and fallback obligation (T0 has not been run): (i) is listed as candidate
    detours with their elapsed time and the gold their sale realised, unused; (ii) and (iii)
    need cloned starts. Detours are banded at their decision frame, once each. The
    anchors are then the review's (e1-sol-1, "Smallest calibration pass"): before the
    credit the documented Den scenario (x = -180, g = 180, c = 144 s, sensitivity 48-144 s,
    low bound 0), a registered hypothesis for screening; in the two later bands an
    interim hypothetical 20 s for the same deficit, for shadow only.
  * Event rows: every purchase and detour counted, with its keys, band and the exclusions,
    is published in the output beside the summaries.
"""
import argparse, csv, json, os, re, statistics, sys

# Experience.txt, Normal, the experience at which each level begins (level 1 at 0); level 12
# begins at 90,180. The client exposes no binding for the table (scripts/pilot/ECONOMY.md 3.9).
LEVELS = [0, 500, 1500, 3750, 7875, 14175, 22680, 32886, 44396, 57715, 72144, 90180]
BANDS = ('pre_credit', 'credit_to_8', 'from_8')
DEN_SCENARIO = dict(x=-180, g=180, c=144, c_range=[48, 144], c_low=0, authority='screening',
                    source='phase1-design.md, Calibrate A: the Den sensitivity anchor (three Minor '
                           'Mana Potions short at the first Akara visit, against the 144 s of staff '
                           'blows in the eight-player Den); provisional upper-case scale, a registered '
                           'hypothesis for opening screening after T0 (e1-sol-1)')
# The later bands (e1-sol-1, interim table): an explicitly hypothetical one-detour scale near
# the gross candidate durations (20.82 s and 17.28 s) at an assumed 180-gold deficit closure.
# Neither an estimated price nor a proven lower bound: shadow only, with zero and the Den
# scale logged as its sensitivities.
INTERIM = dict(x=-180, g=180, c=20, c_range=[0, 144], c_low=0, authority='shadow',
               source='e1-sol-1 interim table: hypothetical one-detour scale (20 s for a 180-gold '
                      'deficit); not an estimated price nor a lower bound; shadow only')
ANCHORS = dict(pre_credit=DEN_SCENARIO, credit_to_8=INTERIM, from_8=INTERIM)

LOG = re.compile(r'^\S+ \[\d+\] f(\d+) \[game\] (.*?)\s*$')
WIRE = re.compile(r'^trade-wire: seq=(\d+) game=(\d+) .* (in|out) op=(\d+) item=(\d+) .*cost=(\S+) .*operation=(\S+) gold=(\S+)$')
CASH_IN = re.compile(r'-> portal_heal \((.*a portal to town to sell it)\)$')


def replacement(code):
    """The replacement kind of a bought item by its item code, or None."""
    if code is None:
        return None
    if re.fullmatch(r'hp\d', code):
        return 'hp'
    if re.fullmatch(r'mp\d', code):
        return 'mp'
    if code in ('rvs', 'rvl'):
        return 'rv'
    if code == 'tsc':
        return 'tsc'
    return None


def item_codes(run_dir):
    """{(game, item id): code} from the first appearance of each item in observed-item.csv."""
    out = {}
    with open(os.path.join(run_dir, 'observed-item.csv'), encoding='utf-8', errors='replace') as fh:
        for row in csv.DictReader(fh):
            try:
                key = (int(row['game']), int(row['id']))
            except (TypeError, ValueError):
                continue
            if row.get('event') == 'appear' and key not in out:
                out[key] = row.get('code')
    return out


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


def purchases(lines, codes):
    """Purchase requests keyed by event: dict(game, seq, frame, cost, outcome, answer_seq,
    item, code). outcome is 'accepted' (operation 4 or 5), 'refused' (0), 'other' (any other
    answer) or 'unanswered' (another request or the game's end came first)."""
    out = []
    state = dict(pending=None, game=None)

    def close(outcome, answer=None):
        p = state['pending']
        if p is not None:
            p['outcome'] = outcome
            if answer is not None:
                p['answer_seq'], p['item'] = answer
                p['code'] = codes.get((p['game'], answer[1]))
            out.append(p)
        state['pending'] = None

    for _, f, text in lines:
        m = WIRE.match(text)
        if not m:
            continue
        seq, wire_game, direction, op, item, cost, operation, _ = m.groups()
        wire_game = int(wire_game)
        if state['game'] is not None and wire_game != state['game']:
            close('unanswered')
        state['game'] = wire_game
        if direction == 'out':
            close('unanswered')
            if op == '50':
                state['pending'] = dict(game=wire_game, seq=int(seq), frame=f, cost=int(cost), outcome=None,
                                        answer_seq=None, item=None, code=None)
        elif direction == 'in' and op == '42' and state['pending'] is not None:
            close('accepted' if operation in ('4', '5') else 'refused' if operation == '0' else 'other',
                  (int(seq), int(item)))
    close('unanswered')
    return out


def level_at(sp, elapsed):
    """The client level at an elapsed time, from the harness's level splits."""
    level = 1
    for lv in range(2, 13):
        t = sp.get(f'Level {lv}')
        if t is not None and t <= elapsed:
            level = lv
    return level


def one_run(row, root):
    run_dir = os.path.join(root, 'runs', row['run'])
    fr, lines, sp = frames(run_dir), log_lines(run_dir), splits(run_dir)
    codes = item_codes(run_dir)
    start_ms = fr[0][2] if fr else 0
    den_s = sp.get('Den credited')

    def band_at(elapsed):
        lv = level_at(sp, elapsed)
        return ('pre_credit' if den_s is None or elapsed < den_s else ('credit_to_8' if lv < 8 else 'from_8')), lv

    vs = visits(fr)
    bills = [dict(game=g, first=a, last=b, band=None, bill=0, kinds={}) for g, a, b, ms, xp in vs]
    for i, (g, a, b, ms, xp) in enumerate(vs):
        bills[i]['band'], bills[i]['level'] = band_at((ms - start_ms) / 1000)
        bills[i]['xp_level'] = level_of(xp)
    events, excluded = [], dict(unanswered=0, refused=0, other=0, not_replacement=0, outside_visit=0)
    for p in purchases(lines, codes):
        if p['outcome'] != 'accepted':
            excluded[p['outcome']] += 1
            continue
        kind = replacement(p['code'])
        if kind is None:
            excluded['not_replacement'] += 1
            continue
        visit = next((i for i, v in enumerate(bills)
                      if v['game'] == p['game'] and v['first'] <= p['frame'] <= v['last']), None)
        if visit is None:
            excluded['outside_visit'] += 1
            continue
        v = bills[visit]
        v['bill'] += p['cost']
        v['kinds'][kind] = v['kinds'].get(kind, 0) + 1
        events.append(dict(run=row['run'], game=p['game'], seq=p['seq'], answer_seq=p['answer_seq'],
                           frame=p['frame'], cost=p['cost'], code=p['code'], kind=kind, band=v['band'],
                           visit=visit))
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
        band = band_at((t0 - start_ms) / 1000)[0] if t0 is not None else None
        detours.append(dict(run=row['run'], game=game, frame=f, reason=m.group(1), band=band,
                            seconds=None if t0 is None or back is None else (back - t0) / 1000,
                            ends='first field frame after town (equivalent access not proved)'))
    fingerprint = (row['seed'], tuple(sorted(sp.items())), row.get('xp'), row.get('gold'),
                   sum(1 for _, _, t in lines if t.startswith('trade-wire:')))
    return dict(run=row['run'], seed=row['seed'], arm=row['arm'], bills=bills, per_level=per_level,
                detours=detours, fingerprint=fingerprint, J=sp.get('Level 12'), purchases=events,
                excluded=excluded)


def events_path(out):
    stem, _ = os.path.splitext(out)
    return stem + '_events.csv'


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
        detours = [d for r in runs for d in r['detours'] if d['band'] == band]
        bands[band] = dict(
            S=stats.get('median'), S_spread=stats, visits=visits_n, positive_bills=len(bills),
            S_source='median positive replacement bill (hp, mp, rv, tsc) of a town visit in the band',
            anchor=dict(ANCHORS[band]), provisional=True, authority=ANCHORS[band]['authority'],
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
        version='economy-calibration-v1',
        source=dict(table=os.path.basename(args.table), arms=args.arms, runs=[r['run'] for r in runs],
                    replicas=replicas, J=median_spread([r['J'] for r in runs if r['J'] is not None]),
                    J_label='the archive\'s median "Level 12" split; the Den reward proof is not joined, so it '
                            'is not J: a gross scale check on T(0) with shared inputs, no independent calibration',
                    den_label='"Den credited" split: the clear, reward pending included (a proxy)'),
        levels=LEVELS, bands=bands, seconds_per_xp=seconds,
        events=dict(file=os.path.basename(events_path(args.out)),
                    purchases=sum(len(r['purchases']) for r in runs),
                    detours=sum(len(r['detours']) for r in runs),
                    excluded={k: sum(r['excluded'][k] for r in runs) for k in runs[0]['excluded']}))
    with open(args.out, 'w', encoding='utf-8', newline='\n') as fh:
        json.dump(out, fh, indent=1, sort_keys=True)
        fh.write('\n')
    # The event rows, one per counted purchase and per detour candidate, with their keys.
    columns = ['event', 'run', 'game', 'seq', 'answer_seq', 'frame', 'cost', 'code', 'kind', 'band', 'visit',
               'reason', 'seconds', 'ends']
    with open(events_path(args.out), 'w', encoding='utf-8', newline='') as fh:
        w = csv.DictWriter(fh, columns, lineterminator='\n')
        w.writeheader()
        for r in runs:
            for e in r['purchases']:
                w.writerow(dict(e, event='purchase'))
            for d in r['detours']:
                w.writerow(dict(d, event='detour'))
    print(f'{len(runs)} distinct runs ({len(replicas)} replicas dropped) of {args.table} {" ".join(args.arms)}')
    for band in BANDS:
        b = bands[band]
        s = b['S_spread']
        print(f"  {band:12} S={b['S']} from {b['positive_bills']} positive bills of {b['visits']} visits "
              f"(q1 {s.get('q1')}, q3 {s.get('q3')}, min {s.get('min')}, max {s.get('max')}); "
              f"roster (i) candidates {b['roster']['i']['candidates']}, anchor c={b['anchor']['c']} s ({b['authority']})")
    print(f"  purchases excluded: {out['events']['excluded']}")
    for lv in range(1, 12):
        s = seconds[str(lv)]
        print(f"  level {lv:2}: {s.get('median', float('nan')):.5f} s/xp over {s['n']} runs "
              f"(min {s.get('min', float('nan')):.5f}, max {s.get('max', float('nan')):.5f})")


if __name__ == '__main__':
    main()
