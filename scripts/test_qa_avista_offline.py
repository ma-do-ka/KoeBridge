"""Independent invariants. Run directly via python3 -IB scripts/test_qa_avista_offline.py."""
import copy
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import qa_avista_offline as q


class Mixer(unittest.TestCase):
    def test_deterministic(self):
        self.assertEqual(q.pcm(1, 0), q.pcm(1, 0))

    def test_distinct_carriers(self):
        self.assertNotEqual(q.pcm(1, 0), q.pcm(1, 1))

    def test_reject_silent_target(self):
        with self.assertRaises(ValueError):
            q.mix([0], [1], 0)

    def test_reject_silent_interference(self):
        with self.assertRaises(ValueError):
            q.mix([2], [0], 0)

    def test_length_mismatch(self):
        with self.assertRaises(ValueError):
            q.mix([1, 2], [1], 0)

    def test_prevent_clipping(self):
        with self.assertRaises(ValueError):
            q.mix([30000], [30000], 0)

    def test_quantized_away(self):
        with self.assertRaises(ValueError):
            q.mix([1], [1], 10)

    def test_realized_power(self):
        for d in (10, 5, 0, -5):
            x, z = q.pcm(33, 0), q.pcm(33, 1)
            y, estimated = q.mix(x, z, d)
            # Independent time-domain residual power ratio.
            actual = sum((i - j) ** 2 for i, j in zip(y, x)) / sum(i * i for i in x)
            self.assertAlmostEqual(actual, 10 ** (-estimated / 10), places=10)
            self.assertLessEqual(abs(estimated - d), 0.5)
            self.assertLess(max(map(abs, y)), 32768)


class Geometry(unittest.TestCase):
    def expect(self, offsets, expected):
        self.assertEqual(q.classify_geometry([True] * len(offsets),
                                            [True] * len(offsets), offsets), expected)

    def test_late_frame(self):
        self.expect([0, 0, 121], "sync_invalid")

    def test_early_frame(self):
        self.expect([-121, 0], "sync_invalid")

    def test_boundary(self):
        self.expect([-120, 0, 120], "ok")

    def test_gap(self):
        self.expect([0, None, 0], "sync_invalid")

    def test_zero_frames(self):
        with self.assertRaises(ValueError):
            q.classify_geometry([], [], [])

    def test_inconsistent(self):
        with self.assertRaises(ValueError):
            q.classify_geometry([False], [True], [0])

    def test_missing_mouth(self):
        self.assertEqual(q.classify_geometry([True], [False], [0]), "mouth_extraction_failed")

    def test_no_face(self):
        self.assertEqual(q.classify_geometry([False], [False], [0]), "face_not_found")


class Metrics(unittest.TestCase):
    def test_silence_ok(self):
        self.assertTrue(q.silence_counts([False] * 10)["zero_false_pass"])

    def test_silence_incomplete(self):
        x = q.silence_counts([None] * 10)
        self.assertFalse(x["zero_false_pass"])
        self.assertIsNone(x["false_rate"])

    def test_silence_one(self):
        x = q.silence_counts([False] * 9 + [True])
        self.assertFalse(x["warning"] or x["zero_false_pass"])

    def test_silence_two(self):
        self.assertTrue(q.silence_counts([False] * 8 + [True] * 2)["warning"])

    def test_silence_boolean(self):
        with self.assertRaises(ValueError):
            q.silence_counts([0] * 10)

    def test_reject_short_silence(self):
        with self.assertRaises(ValueError):
            q.silence_counts([False] * 9)

    def test_empty_telemetry(self):
        self.assertIsNone(q.telemetry([])["warm"]["peak_rss_bytes"])

    def test_metrics(self):
        records = [dict(kind="cold" if i == 0 else "warm", ms=i * 1000,
                        duration_ms=10000, rss_bytes=25 if i else None,
                        frames=100, mouth=80) for i in range(21)]
        t = q.telemetry(records)
        self.assertEqual(t["warm"]["p50_ms"], 10000)
        self.assertEqual(t["warm"]["rtf_p95"], 1.9)
        self.assertEqual(t["warm"]["mouth_ratio"], .8)
        self.assertEqual(t["cold"]["rss_missing"], 1)

    def test_duplicate_json_key(self):
        with self.assertRaises(ValueError):
            q.paired_read(io.BytesIO(b'[{"take":2,"take":1}]'))

    def test_excess_json(self):
        with self.assertRaises(ValueError):
            q.paired_read(io.BytesIO(b" " * (q.MAX_STDIN + 1)))

    def test_no_text_echo(self):
        p = subprocess.run([sys.executable, "-IB", str(HERE / "qa_avista_offline.py"),
                            "--paired"], input=b'{"extra": "fixture_marker"}',
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=4)
        self.assertEqual((p.returncode, p.stdout, p.stderr), (1, b"", b"EVAL_REJECTED\n"))

    def test_numeric_input_only(self):
        d = q.paired_read(io.BytesIO(json.dumps(q.mock_pairs()).encode()))
        self.assertFalse(d["ordinary_connection_allowed"])
        self.assertEqual(d["summary"]["clean"]["paired"], 20)

    def test_bad_counts(self):
        for field, value in (("condition", "other"), ("take", False), ("n_ref", 0),
                             ("n_ref", 1), ("apple", -1), ("avista", float("nan")),
                             ("apple", "1"), ("other", 0)):
            rows = q.mock_pairs()
            rows[0][field] = value
            with self.assertRaises(ValueError):
                q.compare(rows)

    def test_missing_row(self):
        with self.assertRaises(ValueError):
            q.compare(q.mock_pairs()[:-1])

    def test_duplicate_take(self):
        rows = q.mock_pairs()
        rows[1] = rows[0]
        with self.assertRaises(ValueError):
            q.compare(rows)

    def test_failure_is_deletion(self):
        rows = q.mock_pairs()
        for r in rows:
            r["apple"] = None
        d = q.compare(rows)["snr0"]
        self.assertIsNone(d["engines"]["apple"]["cer_success"])
        self.assertEqual(d["engines"]["apple"]["cer_with_failures"], 1)
        self.assertFalse(d["accuracy_gate"])

    def test_accuracy_boundary(self):
        for apple, avista, expected in [(75, 60, True), (74, 60, False), (80, 61, False)]:
            rows = q.mock_pairs()
            for r in rows:
                r.update(apple=apple, avista=avista, n_ref=100)
            self.assertEqual(q.compare(rows)["snr-5"]["accuracy_gate"], expected)

    def test_insertions_uncapped_and_weighted(self):
        rows = q.mock_pairs()
        for r in rows:
            r.update(apple=0 if r["take"] % 2 else 400,
                     n_ref=100 if r["take"] % 2 else 20)
        d = q.compare(rows)["snr0"]["engines"]["apple"]
        self.assertAlmostEqual(d["cer_with_failures"], 400 / 120)


def promotion_input():
    rows = []
    edits = {
        "clean": (20, 10),
        "snr0": (75, 50),
        "snr-5": (75, 50),
    }
    for condition in q.CONDITIONS:
        apple, avista = edits[condition]
        for take in range(1, 21):
            rows.append({"take": take, "condition": condition, "n_ref": 100,
                         "apple": apple, "avista": avista})
    telemetry = [{"kind": "warm", "ms": 5000, "duration_ms": 10000,
                  "rss_bytes": 3 * q.GIB, "frames": 100, "mouth": 90}
                 for _ in range(60)]
    telemetry.append({"kind": "cold", "ms": 30000, "duration_ms": 10000,
                      "rss_bytes": 3 * q.GIB, "frames": 100, "mouth": 90})
    return {
        "paired_counts": rows,
        "silence": [False] * 10,
        "telemetry": telemetry,
        "lifecycle": {
            "planned_speech_takes": 20,
            "completed_speech_takes": 20,
            "planned_silence_cases": 10,
            "completed_silence_cases": 10,
            "temp_files_created": 120,
            "temp_files_deleted": 120,
            "temp_residue_files": 0,
        },
    }


def promotion(data):
    return q.promotion_read(io.BytesIO(json.dumps(data).encode()))


class Promotion(unittest.TestCase):
    def test_all_criteria_pass_but_connection_stays_separately_gated(self):
        result = promotion(promotion_input())
        self.assertTrue(result["promotion_criteria_passed"])
        self.assertTrue(all(result["gates"].values()))
        self.assertFalse(result["ordinary_connection_allowed"])
        self.assertEqual(result["summary"]["snr-5"]["engines"]["avista"]["cer_with_failures"], 0.5)

    def test_accuracy_gates_are_independent(self):
        data = promotion_input()
        for row in data["paired_counts"]:
            if row["condition"] == "snr0":
                row["avista"] = 65
        result = promotion(data)
        self.assertFalse(result["gates"]["accuracy_snr0_gain_at_least_15pp"])
        self.assertTrue(result["gates"]["accuracy_snr_minus5_gain_at_least_15pp"])
        self.assertFalse(result["promotion_criteria_passed"])

    def test_snr_minus5_absolute_cer_gate(self):
        data = promotion_input()
        for row in data["paired_counts"]:
            if row["condition"] == "snr-5":
                row.update(apple=90, avista=61)
        result = promotion(data)
        self.assertFalse(result["gates"]["accuracy_snr_minus5_gain_at_least_15pp"])

    def test_silence_must_be_complete_and_zero(self):
        for values in ([False] * 9 + [True], [False] * 9 + [None]):
            data = promotion_input()
            data["silence"] = values
            result = promotion(data)
            self.assertFalse(result["gates"]["silence_zero_false_outputs"])
            self.assertFalse(result["promotion_criteria_passed"])

    def test_dataset_must_be_complete(self):
        data = promotion_input()
        data["lifecycle"]["completed_speech_takes"] = 19
        result = promotion(data)
        self.assertFalse(result["gates"]["dataset_complete"])

    def test_warm_rtf_and_rss_boundaries(self):
        data = promotion_input()
        for row in data["telemetry"]:
            if row["kind"] == "warm":
                row.update(ms=10000, rss_bytes=6 * q.GIB)
        self.assertTrue(promotion(data)["promotion_criteria_passed"])
        for row in data["telemetry"]:
            if row["kind"] == "warm":
                row["ms"] = 10001
        self.assertFalse(promotion(data)["gates"]["warm_rtf_p50_at_most_1"])

    def test_warm_evidence_must_cover_all_conditions_and_rss(self):
        data = promotion_input()
        data["telemetry"] = data["telemetry"][:59]
        self.assertFalse(promotion(data)["gates"]["warm_rtf_p50_at_most_1"])
        data = promotion_input()
        data["telemetry"][0]["rss_bytes"] = None
        result = promotion(data)
        self.assertFalse(result["gates"]["warm_peak_rss_at_most_6gib"])
        data["telemetry"][0]["rss_bytes"] = 6 * q.GIB + 1
        self.assertFalse(promotion(data)["gates"]["warm_peak_rss_at_most_6gib"])

    def test_temporary_deletion_must_be_complete(self):
        for field, value in (("temp_files_deleted", 119),
                             ("temp_residue_files", 1),
                             ("temp_files_created", 0)):
            data = promotion_input()
            data["lifecycle"][field] = value
            if field == "temp_files_created":
                data["lifecycle"]["temp_files_deleted"] = 0
            result = promotion(data)
            self.assertFalse(result["gates"]["temporary_files_deleted_100pct"])

    def test_promotion_rejects_extra_or_missing_keys(self):
        for mutate in ("extra", "missing"):
            data = promotion_input()
            if mutate == "extra":
                data["transcript"] = "must not be accepted"
            else:
                del data["lifecycle"]
            with self.assertRaises(ValueError):
                promotion(data)

    def test_promotion_no_text_echo(self):
        p = subprocess.run([sys.executable, "-IB", str(HERE / "qa_avista_offline.py"),
                            "--promotion"], input=b'{"transcript":"fixture_marker"}',
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=4)
        self.assertEqual((p.returncode, p.stdout, p.stderr), (1, b"", b"EVAL_REJECTED\n"))


class Worker(unittest.TestCase):
    def test_dead_peer(self):
        self.assertEqual(q.run_mock("death")["result"], "sidecar_dead")

    def test_timeout(self):
        self.assertEqual(q.run_mock("timeout")["result"], "timeout")

    def test_fixed_child_modes_only(self):
        with self.assertRaises(ValueError):
            q.run_mock("other")


if __name__ == "__main__":
    unittest.main(verbosity=2)
