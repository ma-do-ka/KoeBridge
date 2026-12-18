"""KoeBridge: isolated AV evaluation. No capture, recognition, model or network.

Usage:
  python3 -IB scripts/qa_avista_offline.py
  python3 -IB scripts/qa_avista_offline.py --paired < COUNTS.json
  python3 -IB scripts/qa_avista_offline.py --promotion < PROMOTION.json
Only machine-generated counts and aggregate lifecycle/telemetry values may
enter --paired or --promotion. No paths, IDs, texts, or media.
"""
import argparse
import json
import math
import random
import subprocess
import sys
from array import array
from time import monotonic

RATE = 16000
CONDITIONS = ("clean", "snr0", "snr-5")
ENGINES = ("avista", "apple")
MAX_STDIN = 131072
GIB = 1 << 30


def check(expr):
    if not expr:
        raise ValueError("invalid_input")


def integer(n, lo=0, hi=1_000_000):
    check(type(n) is int and lo <= n <= hi)
    return n


def ratio(a, b):
    return a / b if b else None


def percentile(values, p):
    return sorted(values)[math.ceil(len(values) * p / 100) - 1] if values else None


def pcm(seed, voice):
    """An artificial, changing harmonic carrier with syllabic envelope; NOT speech."""
    rng = random.Random((seed + 1) * 257 + voice)
    phase = rng.random() * 2 * math.pi
    buf = array("h")
    for burst in range(5):
        freq = (125 if voice == 0 else 223) + rng.uniform(-18, 22)
        for i in range(RATE // 5):
            phase += 2 * math.pi * freq / RATE
            amp = math.sin(math.pi * i / (RATE // 5)) ** 2
            v = math.sin(phase) + 0.43 * math.sin(3 * phase) + 0.21 * math.sin(7 * phase)
            buf.append(round(5000 * amp * v))
    return buf


def energy(x):
    return sum(v * v for v in x)


def mix(clean, interference, target):
    """Re-measure residual noise in the quantized int16 mixture, not nominal gain."""
    check(len(clean) == len(interference) > 0 and target in (10, 5, 0, -5))
    s, n = energy(clean), energy(interference)
    check(s > 0 and n > 0)
    gain = math.sqrt(s / n * 10 ** (-target / 10))
    y = array("h")
    for a, b in zip(clean, interference):
        v = round(a + gain * b)
        check(-32768 <= v <= 32767)
        y.append(v)
    residual = energy(v - a for v, a in zip(y, clean))
    check(residual > 0)
    return y, 10 * math.log10(s / residual)


def classify_geometry(faces, mouths, offsets):
    """Synthetic frame flags and post-alignment timestamp residuals only."""
    check(len(faces) == len(mouths) == len(offsets) > 0)
    check(all(type(x) is bool for x in (*faces, *mouths)))
    check(all(not m or f for m, f in zip(mouths, faces)))
    if any(x is None for x in offsets):
        return "sync_invalid"
    if max(abs(integer(x, -60_000, 60_000)) for x in offsets) > 120:
        return "sync_invalid"
    if not any(faces):
        return "face_not_found"
    if not any(mouths):
        return "mouth_extraction_failed"
    if sum(mouths) * 5 < len(mouths) * 4:
        return "below_mouth_floor"
    return "ok"


def run_mock(mode):
    """Only the current Python interpreter and fixed no-I/O fixtures."""
    fixtures = {
        "ok": "print('1')",
        "death": "raise SystemExit(7)",
        "timeout": "import time;time.sleep(4)",
        "bad_frame": "print('!')",
    }
    check(mode in fixtures)
    t = monotonic()
    try:
        r = subprocess.run(
            [sys.executable, "-I", "-S", "-B", "-c", fixtures[mode]],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=0.25 if mode == "timeout" else 2.0, check=False,
        )
        status = "sidecar_dead" if r.returncode else ("ok" if r.stdout == b"1\n" else "invalid")
    except subprocess.TimeoutExpired:
        # run() terminates and waits for its direct child; these fixtures spawn no children.
        status = "timeout"
    return {"injection": mode, "result": status, "elapsed_ms": round((monotonic() - t) * 1000)}


def silence_counts(stats):
    """None is missing evidence, never a successful negative."""
    check(len(stats) == 10 and all(type(v) is bool or v is None for v in stats))
    errors = sum(x is True for x in stats)
    n = len(stats) - stats.count(None)
    return {"n": n, "missing": 10 - n, "false_outputs": errors,
            "false_rate": ratio(errors, n), "warning": errors >= 2,
            "zero_false_pass": n == 10 and errors == 0}


def compare(pairs):
    """Aligned counts supplied by an upstream, trusted paired benchmark.

    Each index is preassigned to one source take and must appear exactly once
    in every condition. None = observed failed recognition (deletion penalty).
    A missing attempt is NOT a failure value; reject incomplete input instead.
    """
    check(type(pairs) is list and len(pairs) == 60)
    grouped = {condition: {} for condition in CONDITIONS}
    reference = {}
    for row in pairs:
        check(type(row) is dict and set(row) == {"take", "condition", "n_ref", *ENGINES})
        condition = row["condition"]
        check(type(condition) is str and condition in grouped)
        take = integer(row["take"], 1, 20)
        check(take not in grouped[condition])
        ref = integer(row["n_ref"], 1)
        check(reference.setdefault(take, ref) == ref)
        for engine in ENGINES:
            if row[engine] is not None:
                integer(row[engine])
        grouped[condition][take] = row
    summary = {}
    for name, group in grouped.items():
        check(set(group) == set(range(1, 21)))
        total = sum(v["n_ref"] for v in group.values())
        engines = {}
        for engine in ENGINES:
            success = [v for v in group.values() if v[engine] is not None]
            errors = sum(v[engine] for v in success)
            denom = sum(v["n_ref"] for v in success)
            penalized = errors + total - denom
            engines[engine] = {
                "ok": len(success), "failed": len(group) - len(success),
                "successful_ref": denom, "successful_edits": errors, "all_ref": total,
                "penalized_edits": penalized, "cer_success": ratio(errors, denom),
                "cer_with_failures": penalized / total,
            }
        delta = engines["apple"]["penalized_edits"] - engines["avista"]["penalized_edits"]
        # Never infer superiority when a comparator failed.
        all_ok = all(x["failed"] == 0 for x in engines.values())
        cut = (100 * delta >= 15 * total and
               (name != "snr-5" or 100 * engines["avista"]["penalized_edits"] <= 60 * total))
        summary[name] = {"paired": len(group), "engines": engines,
                         "gain_pp": 100 * delta / total,
                         "accuracy_gate": None if name == "clean" else all_ok and cut}
    return summary



def validate_lifecycle(data):
    """Aggregate completion/deletion evidence; equality is judged as a gate.

    Counts are accepted when they are well formed even if incomplete, so a
    short or imperfect run returns a failed gate instead of being confused
    with malformed input.  No file names or paths are accepted.
    """
    keys = {"planned_speech_takes", "completed_speech_takes",
            "planned_silence_cases", "completed_silence_cases",
            "temp_files_created", "temp_files_deleted", "temp_residue_files"}
    check(type(data) is dict and set(data) == keys)
    result = {name: integer(data[name], 0, 1_000_000) for name in keys}
    check(result["temp_files_deleted"] <= result["temp_files_created"])
    created = result["temp_files_created"]
    result["temp_deletion_rate"] = ratio(result["temp_files_deleted"], created)
    return result


def promotion_read(stream):
    """Judge the normal-engine promotion criteria from numeric aggregates.

    The upstream real-take runner must first pair the same 20 source takes
    under clean/SNR 0/SNR -5, calculate CER edit counts with the Swift
    BenchmarkMetrics normalization, and aggregate silence, AVista warm
    telemetry, and temporary-file lifecycle counts.  This reducer never
    receives or emits recognition text or media and cannot verify the
    provenance of the aggregates; therefore it reports whether the stated
    criteria pass, while ordinary connection remains separately gated.
    """
    raw = stream.read(MAX_STDIN + 1)
    check(len(raw) <= MAX_STDIN)
    data = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    check(type(data) is dict and set(data) == {
        "paired_counts", "silence", "telemetry", "lifecycle"})
    summary = compare(data["paired_counts"])
    silence = silence_counts(data["silence"])
    metrics = telemetry(data["telemetry"])
    lifecycle = validate_lifecycle(data["lifecycle"])
    warm = metrics["warm"]
    dataset_complete = (
        lifecycle["planned_speech_takes"] == 20
        and lifecycle["completed_speech_takes"] == 20
        and lifecycle["planned_silence_cases"] == 10
        and lifecycle["completed_silence_cases"] == 10
        and silence["n"] == 10)
    gates = {
        "dataset_complete": dataset_complete,
        "accuracy_snr0_gain_at_least_15pp": summary["snr0"]["accuracy_gate"] is True,
        "accuracy_snr_minus5_gain_at_least_15pp": summary["snr-5"]["accuracy_gate"] is True,
        "silence_zero_false_outputs": silence["zero_false_pass"],
        "warm_rtf_p50_at_most_1": (
            warm["n"] >= 60 and warm["rtf_p50"] is not None
            and warm["rtf_p50"] <= 1.0),
        "warm_peak_rss_at_most_6gib": (
            warm["n"] >= 60 and warm["rss_missing"] == 0
            and warm["peak_rss_bytes"] is not None
            and warm["peak_rss_bytes"] <= 6 * GIB),
        "temporary_files_deleted_100pct": (
            lifecycle["temp_files_created"] > 0
            and lifecycle["temp_files_deleted"] == lifecycle["temp_files_created"]
            and lifecycle["temp_residue_files"] == 0),
    }
    return {
        "mode": "real_take_promotion_numeric_only_provenance_unverified",
        "summary": summary,
        "silence": silence,
        "telemetry": metrics,
        "lifecycle": lifecycle,
        "gates": gates,
        "promotion_criteria_passed": all(gates.values()),
        "ordinary_connection_allowed": False,
    }

def unique_object(items):
    result = {}
    for k, v in items:
        check(k not in result)
        result[k] = v
    return result


def paired_read(stream):
    raw = stream.read(MAX_STDIN + 1)
    check(len(raw) <= MAX_STDIN)
    rows = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    return {"mode": "external_numeric_only_provenance_unverified", "summary": compare(rows),
            "ordinary_connection_allowed": False}


def mock_pairs():
    """Fictitious counts for validating the reducer, not engine outputs."""
    return [{"take": t, "condition": c, "n_ref": 50 + (t % 2),
             "avista": t % 3, "apple": t % 4}
            for t in range(1, 21) for c in CONDITIONS]


def telemetry(records):
    """Future numeric metrics: cold/warm split and peak RSS, no text."""
    buckets = {"cold": [], "warm": []}
    for row in records:
        check(type(row) is dict and set(row) == {
            "kind", "ms", "duration_ms", "rss_bytes", "frames", "mouth"})
        check(row["kind"] in buckets)
        integer(row["ms"], 0, 600000)
        integer(row["duration_ms"], 1, 60000)
        if row["rss_bytes"] is not None:
            integer(row["rss_bytes"], 1, 1024 * GIB)
        integer(row["mouth"], 0, integer(row["frames"], 1))
        buckets[row["kind"]].append(row)
    metrics = {}
    for k, batch in buckets.items():
        ms = [v["ms"] for v in batch]
        rtf = [v["ms"] / v["duration_ms"] for v in batch]
        rss = [v["rss_bytes"] for v in batch if v["rss_bytes"] is not None]
        metrics[k] = {"n": len(batch), "p50_ms": percentile(ms, 50),
                      "p95_ms": percentile(ms, 95), "rtf_p50": percentile(rtf, 50),
                      "rtf_p95": percentile(rtf, 95), "rss_missing": len(batch) - len(rss),
                      "peak_rss_bytes": max(rss, default=None),
                      "mouth_ratio": ratio(sum(v["mouth"] for v in batch),
                                           sum(v["frames"] for v in batch))}
    return metrics


def synthetic():
    mixes = []
    for t in range(1, 21):
        clean, other = pcm(t, 0), pcm(t, 1)
        check(len(clean) == RATE and energy(clean) > 0)
        for target in (0, -5):
            y, observed = mix(clean, other, target)
            check(abs(observed - target) <= 0.5)
            mixes.append({"take": t, "target_db": target, "measured_db": round(observed, 7),
                          "peak_abs": max(map(abs, y)), "samples": len(y)})
    # Ten separate digital silence buffers with different durations.
    quiet = []
    for seconds in range(1, 11):
        x = array("h", [0]) * (RATE * seconds)
        quiet.append({"seconds": seconds, "sample_count": len(x),
                      "zero_energy": energy(x) == 0, "recognition": "NOT_RUN"})
    check(all(v["zero_energy"] for v in quiet))
    yes, no = [True] * 25, [False] * 25
    cases = []
    for label, faces, mouths, residual, expected in [
        ("no_face", no, no, 0, "face_not_found"),
        ("no_mouth", yes, no, 0, "mouth_extraction_failed"),
        ("mouth_76", yes, [True] * 19 + [False] * 6, 0, "below_mouth_floor"),
        ("mouth_80", yes, [True] * 20 + [False] * 5, 0, "ok"),
    ] + [("offset", yes, yes, v, "ok" if v in (-120, 0, 120) else "sync_invalid")
         for v in (-500, -121, -120, 0, 120, 121, 500, None)]:
        observed = classify_geometry(faces, mouths, [residual] * 25)
        check(observed == expected)
        cases.append({"label": label, "residual_ms": residual, "expected": expected,
                      "actual": observed})
    mock = [run_mock(x) for x in ("ok", "death", "timeout", "bad_frame")]
    check([x["result"] for x in mock] == ["ok", "sidecar_dead", "timeout", "invalid"])
    return {"mode": "synthetic_only", "rate_hz": RATE, "clean_n": 20,
            "mixes": mixes, "digital_silence": quiet, "frame_flags": cases,
            "mock_child": mock, "reducer_only_mock": compare(mock_pairs()),
            "real_engine": {"avista": "NOT_RUN", "apple": "NOT_RUN",
                            "cer": None, "telemetry": telemetry([]),
                            "silence": silence_counts([None] * 10)},
            "ordinary_connection_allowed": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--paired", action="store_true")
    mode.add_argument("--promotion", action="store_true")
    args = parser.parse_args()
    try:
        if args.promotion:
            result = promotion_read(sys.stdin.buffer)
        elif args.paired:
            result = paired_read(sys.stdin.buffer)
        else:
            result = synthetic()
        print(json.dumps(result, indent=2, allow_nan=False))
    except (ValueError, TypeError, OSError, OverflowError, RecursionError):
        print("EVAL_REJECTED", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
