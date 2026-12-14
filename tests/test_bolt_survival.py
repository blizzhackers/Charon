import csv
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np

from tools.calibrate_bolt_survival import cast_records, dataset, fit, label, run_seed


START = dict(game_id="1", seq="1", frame="2", script_frame="2", lock_frames="13",
             phase256="0", speed256="256", cycle256="3584", player_id="1", area="2",
             target_id="4", target_class="5", alive="true", hostile="true", life_pct="70",
             source_x="0", source_y="0", target_x="4", target_y="0")
END = dict(game_id="1", seq="1", frame="2", marker_frame="9", last_frame="15",
           status="observed", reason="lock_end", last_alive="true", end_frame="15", samples="14")
FRAME = dict(game="1", epoch="2", player_id="1", area="2", mode="10",
             ordinary_valid="true", phase256="256", speed256="256", cycle256="3584",
             markers="7:1", missiles_seen="1")


def write_csv(path, fields, records):
    with path.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=fields)
        writer.writeheader()
        writer.writerows(records)


class BoltSurvivalTest(unittest.TestCase):
    def test_archive_integrity(self):
        with tempfile.TemporaryDirectory() as root:
            run = Path(root)
            (run/"launch-state.json").write_text(json.dumps({"Seed": 123, "Character": ""}))
            (run/"result.txt").write_text("status=abort\n")
            (run/"restored.txt").touch()
            (run/"exit.txt").write_text("exit_code=0\n")
            self.assertEqual(run_seed(run), 123)
            (run/"observed-transport.json").write_text('{"Complete": false}')
            with self.assertRaisesRegex(ValueError, "observation transport"):
                run_seed(run)
            (run/"launch-state.json").write_text('{"Seed": 0}')
            with self.assertRaisesRegex(ValueError, "positive seed"):
                run_seed(run)

            def line(event, fields):
                return "yieldtrace v1|" + event + "|" + "|".join(f"{k}={v}" for k,v in fields.items())

            shot = "[game] shot: Charged Bolt target=4"
            start = line("start", START)
            end = line("end", END)
            done = "[oog] harness: process ended"
            for lines in ([shot, start, end], [shot, start, done], [start, end, done],
                          [shot, start, line("end", dict(END, samples="-1")), done],
                          [shot, start, line("end", dict(END, samples="0")), done]):
                (run/"session.log").write_text("\n".join(lines))
                with self.assertRaises(ValueError):
                    cast_records(run)

    def test_death_and_censoring(self):
        self.assertEqual(label(START, END, FRAME)[0], 0)
        dead = dict(END, marker_frame="-", status="dead", reason="target_dead", end_frame="8",
                    last_frame="8", last_alive="false", samples="7")
        self.assertEqual(label(START, dead, FRAME)[0], 1)
        self.assertIsNone(label(START, dict(dead, marker_frame="9", last_frame="9", end_frame="9"), FRAME)[0])
        self.assertIsNone(label(START, dict(END, marker_frame="-", reason="target_missing", status="missing"), FRAME)[0])
        self.assertIsNone(label(START, END, dict(FRAME, player_id="7"))[0])
        self.assertIsNone(label(START, dead, dict(FRAME, markers="7:2;9:1"))[0])

    def test_missile_identity_and_future_motion(self):
        with tempfile.TemporaryDirectory() as root:
            run = Path(root)
            lines = ["yieldtrace v1|" + name + "|" + "|".join(f"{k}={v}" for k, v in row.items())
                     for name, row in (("start", START), ("end", END))]
            (run/"session.log").write_text("\n".join(
                ["[game] shot: Charged Bolt target=4", *lines, "[oog] harness: process ended"]))
            frames = [dict(FRAME, client_frame=f) for f in range(1, 16)]
            write_csv(run/"observed-frame.csv", frames[0], frames)
            write_csv(run/"observed-removed.csv", ("game", "epoch", "client_frame", "kind", "id"), [])
            bolt = dict(game="1", epoch="2", class_id="56", owner_type="0", owner="1",
                        area="2", y="0", id="9")
            missiles = [dict(bolt, client_frame=f, event=event, x=x) for f, event, x in
                        ((1, "appear", 1), (2, "change", 2), (3, "change", 0))]
            write_csv(run/"observed-missile.csv", missiles[0], missiles)
            x, y, _ = dataset(run)
            np.testing.assert_allclose(x[0], (1, .7, 4, 0, np.log(2), np.log(2)))
            self.assertEqual(y.tolist(), [0])
            missiles[1]["event"] = "appear"
            write_csv(run/"observed-missile.csv", missiles[0], missiles)
            self.assertEqual(dataset(run)[0][0, -1], 0)
            frames[1]["missiles_seen"] = "0"
            write_csv(run/"observed-frame.csv", frames[0], frames)
            with self.assertRaisesRegex(ValueError, "incomplete missile"):
                dataset(run)

    def test_map_weighting(self):
        x = np.array([[1., 0.], [1., 1.], [1., .5]])
        a = x, np.array([0, 1, 1]), {}
        b = x, np.array([1, 0, 0]), {}
        longer = np.tile(x, (10, 1)), np.tile(b[1], 10), {}
        np.testing.assert_allclose(fit([a, b], 2), fit([a, longer], 2), atol=1e-10)
