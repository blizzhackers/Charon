"""Fit a target-lifetime model from Normal pilot +yieldtrace, -ObserveAll archives.

    python tools/calibrate_bolt_survival.py --fit RUN1 RUN2 --test RUN3 --out report.json

One fresh-character archive per positive map seed. Use separate fitting and evaluation maps. The label
is an observed target death strictly before an ordinary Charged Bolt marker.
The returned coefficients use the named features in their original units.
Requires NumPy on the analysis machine.
"""
import argparse
from collections import Counter
import csv
from itertools import groupby
import json
import math
from pathlib import Path

import numpy as np


FEATURES = ("bias", "target_life_fraction", "range_subtiles", "recent_same_target_cast",
            "log1p_visible_bolts", "log1p_approaching_bolts")
LOCK, MARKER = 13, 7


def rows(path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        yield from csv.DictReader(stream)


def key(row):
    return int(row["game"]), int(row["client_frame"])


def cast_records(run):
    pending, records = {}, {}
    sequences = Counter()
    shots = 0
    ended = False
    with (run / "session.log").open(encoding="utf-8-sig") as stream:
        for line in stream:
            shots += "[game] shot: Charged Bolt target=" in line
            if "[oog] harness: process ended" in line:
                ended = True
            if "yieldtrace v1|" not in line:
                continue
            event, *fields = line.rstrip().split("yieldtrace v1|", 1)[1].split("|")
            row = dict(field.split("=", 1) for field in fields)
            seq = row["game_id"], row["seq"]
            if event == "start" and seq not in pending:
                sequences[seq[0]] += 1
                if sequences[seq[0]] != int(seq[1]):
                    raise ValueError(f"missing or repeated cast start at {seq}")
                pending[seq] = row
            elif event == "end" and seq in pending:
                start = pending.pop(seq)
                if row["frame"] != start["frame"]:
                    raise ValueError(f"mismatched cast record {seq}")
                samples = int(row["samples"])
                if samples < 0:
                    raise ValueError(f"negative target sample count at {seq}")
                if samples:
                    if (row["last_alive"] not in ("true", "false")
                            or int(row["last_frame"]) - int(start["frame"]) + 1 != samples):
                        raise ValueError(f"inconsistent target history at {seq}")
                if row["marker_frame"] != "-" and (not samples or not
                        int(start["frame"]) <= int(row["marker_frame"]) <= int(row["last_frame"])):
                    raise ValueError(f"unobserved marker at {seq}")
                if row["status"] == "dead" and (not samples or row["last_alive"] != "false"
                                                or row["last_frame"] != row["end_frame"]):
                    raise ValueError(f"unobserved terminal death at {seq}")
                at = int(start["game_id"]), int(start["frame"])
                if at in records:
                    raise ValueError(f"duplicate cast at {at}")
                records[at] = start, row
            else:
                raise ValueError(f"invalid cast trace sequence {seq}")
    if pending or not records or shots != len(records) or not ended:
        raise ValueError(f"incomplete or absent yieldtrace in {run}")
    return records


def label(start, end, frame):
    if (start["lock_frames"] != str(LOCK) or start["phase256"] != "0"
            or start["player_id"] != frame["player_id"] or start["area"] != frame["area"]
            or frame["mode"] != "10" or frame["ordinary_valid"] != "true"
            or start["speed256"] != frame["phase256"] or start["speed256"] != frame["speed256"]
            or start["cycle256"] != frame["cycle256"]):
        return None, "cast_context"
    marks = [int(m.split(":")[0]) for m in frame["markers"].split(";") if m.endswith(":1")]
    if len(marks) != 1 or math.ceil(256*marks[0]/int(start["speed256"])) != MARKER:
        return None, "different_marker"
    due = int(start["frame"]) + MARKER
    if end["marker_frame"] != "-":
        if int(end["marker_frame"]) != due:
            return None, "marker_timing_changed"
        if end["last_alive"] == "false" and int(end["last_frame"]) == due:
            return None, "simultaneous_death_and_marker"
        return 0, "alive_at_marker"
    if end["status"] == "dead" and end["last_alive"] == "false" and int(end["end_frame"]) < due:
        return 1, "died_before_marker"
    return None, end["reason"]


def dataset(run):
    casts = cast_records(run)
    changes = groupby(rows(run / "observed-missile.csv"), key)
    removed = groupby((r for r in rows(run / "observed-removed.csv") if r["kind"] == "missile"), key)
    change, remove = next(changes, None), next(removed, None)
    active, last_cast, counts = {}, {}, Counter()
    prior_context = prior_frame = pending = None
    last_observation = None
    samples = []
    for frame in rows(run / "observed-frame.csv"):
        game, f = at = key(frame)
        if last_observation is not None and at <= last_observation:
            raise ValueError(f"unordered or repeated player frame at {at}")
        last_observation = at
        context = game, frame["epoch"], frame["area"], frame["player_id"]
        if context != prior_context:
            active.clear()
            last_cast.clear()
        if pending:
            start, end, features = pending
            if context == prior_context and int(start["frame"]) == f-1:
                y, reason = label(start, end, frame)
                if y is not None:
                    samples.append((features, y))
                counts[reason] += 1
            else:
                counts["missing_next_frame"] += 1
            pending = None
        consecutive = prior_context == context and prior_frame == f-1
        old = active.copy() if at in casts and consecutive else {}
        if change and change[0] == at:
            for r in change[1]:
                if r["epoch"] != frame["epoch"]:
                    raise ValueError(f"missile epoch mismatch at {at}")
                if r["event"] == "appear":
                    old.pop(r["id"], None)
                active[r["id"]] = r
            change = next(changes, None)
        if remove and remove[0] == at:
            for r in remove[1]:
                if r["epoch"] != frame["epoch"]:
                    raise ValueError(f"removal epoch mismatch at {at}")
                del active[r["id"]]
            remove = next(removed, None)
        if any(cursor and cursor[0] <= at for cursor in (change, remove)):
            raise ValueError(f"unordered or missing frames at {at}")
        observed = frame["missiles_seen"] != ""
        if observed and len(active) != int(frame["missiles_seen"]):
            raise ValueError(f"incomplete missile population at {at}")
        prior_frame, prior_context = f if observed else None, context
        if at not in casts:
            continue
        start, end = casts.pop(at)
        target = start["target_id"], start["target_class"]
        recent = target in last_cast and f-last_cast[target] <= 2*LOCK
        if start["lock_frames"] != "-":
            last_cast[target] = f
        if (not consecutive or not observed or start["life_pct"] == "-" or start["alive"] != "true"
                or start["player_id"] != frame["player_id"] or start["area"] != frame["area"]):
            counts["missing_decision_inputs"] += 1
            continue
        tx, ty = float(start["target_x"]), float(start["target_y"])
        seen = close = 0
        for uid, missile in active.items():
            fields = ("class_id", "owner_type", "owner", "area")
            owner = ("56", "0", frame["player_id"], frame["area"])
            if tuple(missile[k] for k in fields) != owner:
                continue
            seen += 1
            previous = old.get(uid)
            if not previous or tuple(previous[k] for k in fields) != owner:
                continue
            x, y = float(missile["x"]), float(missile["y"])
            dx, dy = x-float(previous["x"]), y-float(previous["y"])
            dot = (tx-x)*dx + (ty-y)*dy
            if dot > 0:
                t = min(MARKER, dot/(dx*dx+dy*dy))
                close += math.hypot(x+t*dx-tx, y+t*dy-ty) <= 1
        distance = math.hypot(float(start["source_x"])-tx, float(start["source_y"])-ty)
        features = (1, float(start["life_pct"])/100, distance, int(recent), math.log1p(seen), math.log1p(close))
        if not 0 <= features[1] <= 1 or not all(map(math.isfinite, features)):
            raise ValueError(f"invalid decision inputs at {at}")
        pending = start, end, features
    if pending:
        counts["missing_next_frame"] += 1
    if change or remove or casts or not samples:
        raise ValueError(f"incomplete frame data or no labeled casts in {run}")
    x, y = zip(*samples)
    return np.array(x), np.array(y), counts


def fit(data, width):
    x = np.vstack([a[:, :width] for a, _, _ in data])
    y = np.concatenate([b for _, b, _ in data])
    weight = np.concatenate([np.full(len(b), 1/(len(data)*len(b))) for _, b, _ in data])
    mean = weight @ x
    scale = np.sqrt(weight @ ((x-mean)**2))
    mean[0] = 0
    scale[scale == 0] = 1
    scale[0] = 1
    x = (x-mean)/scale
    ridge = np.eye(width)*0.005
    ridge[0, 0] = 0
    beta = np.zeros(width)
    for _ in range(60):
        p = 1/(1+np.exp(-np.clip(x@beta, -50, 50)))
        grad = x.T@(weight*(p-y)) + ridge@beta
        hessian = x.T@((weight*p*(1-p))[:, None]*x) + ridge
        step = np.linalg.solve(hessian, grad)
        beta -= step
        if max(abs(step)) < 1e-10:
            beta /= scale
            beta[0] -= mean@beta
            return beta
    raise ValueError("fit did not converge; check map coverage and outcome counts")


def run_seed(run):
    manifest = json.loads((run/"launch-state.json").read_text(encoding="utf-8-sig"))
    seed = manifest["Seed"]
    if type(seed) is not int or seed <= 0 or manifest.get("Checkpoint") or manifest.get("Character"):
        raise ValueError(f"{run} must be a fresh character on an explicit positive seed")
    result = dict(line.split("=", 1) for line in (run/"result.txt").read_text().splitlines() if "=" in line)
    if (result.get("status") not in ("goal", "deadline", "abort")
            or (run/"exit.txt").read_text().strip() != "exit_code=0" or not (run/"restored.txt").is_file()):
        raise ValueError(f"unfinished archive in {run}")
    transport = run/"observed-transport.json"
    if transport.is_file() and json.loads(transport.read_text(encoding="utf-8-sig")).get("Complete") is not True:
        raise ValueError(f"incomplete observation transport in {run}")
    pipe = run/"log-transport.json"
    if pipe.is_file():
        log = json.loads(pipe.read_text(encoding="utf-8-sig"))
        if log.get("Mode") == "pipe":
            info = log["Pipe"]
            if (info.get("WatermarkVerified") is not True or info.get("Drained") is not True
                    or any(info.get(k) != 0 for k in ("GapsBeforeTail", "TailLoss", "Truncated"))):
                raise ValueError(f"incomplete log transport in {run}")
    return seed


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    for group in ("fit", "test"):
        cli.add_argument("--"+group, type=Path, required=True, nargs="+", metavar="RUN")
    cli.add_argument("--out", type=Path, required=True)
    args = cli.parse_args()
    data, maps = {}, {}
    for group in ("fit", "test"):
        for run in getattr(args, group):
            seed = run_seed(run)
            if seed in data:
                cli.error(f"map {seed} occurs more than once")
            data[seed] = dataset(run)
            _, y, counts = data[seed]
            maps[seed] = dict(group=group, run=run.name, casts=len(y), deaths=int(y.sum()), outcomes=counts)
    train = [data[k] for k in maps if maps[k]["group"] == "fit"]
    if len(np.unique(np.concatenate([y for _, y, _ in train]))) != 2:
        cli.error("fitting maps must contain both target outcomes")
    models = {}
    for name, width in (("life_range_recent", 4), ("including_flight", len(FEATURES))):
        beta = fit(train, width)
        models[name] = dict(zip(FEATURES, beta.tolist()))
        for seed, (x, y, _) in data.items():
            z = x[:, :width] @ beta
            p = 1/(1+np.exp(-np.clip(z, -50, 50)))
            maps[seed][name] = dict(brier=float(np.mean((p-y)**2)), logloss=float(np.mean(np.logaddexp(0, z)-y*z)))
    report = dict(outcome="observed_target_death_before_marker", lock_frames=LOCK, marker_frames=MARKER,
                  ridge=0.005, coefficients=models, maps=maps)
    args.out.write_text(json.dumps(report, indent=2, allow_nan=False)+"\n", encoding="utf-8")


if __name__ == "__main__":
    main()
