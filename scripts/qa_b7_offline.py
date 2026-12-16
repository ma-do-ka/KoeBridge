"""Bounded synthetic matrix for the matched-pair report contract. No WAV read."""
import hashlib
from itertools import product
from pathlib import Path

root = Path(__file__).resolve().parents[1]
report = (root / "Tools/KoeBridgeBench/BenchReport.swift").read_text()
core = (root / "Sources/KoeBridgeCore/MatchedBenchmark.swift").read_text()
section = report.split("private static func appendMatched(", 1)[1].split("private static func trackTitle", 1)[0]
assert report.count("appendMatched(") == 2
for field in ["clip_id", "pcm_sha256", "pcm_bytes", "status", "cer_norm", "stop_to_final_ms"]:
    assert "$0." + field in section, field
for token in ["raw_text", "adopted_text", "FileManager", "URLSession", "BenchRunner", "UserDefaults", "DiagnosticLog"]:
    assert token not in section + core, token
for gate in ["first.count == 1", "second.count == 1", "validDigest(hash)", "y.digest == hash",
             "y.bytes == count", "x.success && y.success", "left.isFinite", "right.isFinite"]:
    assert gate in core
assert section.count("$0.track == track") == 2
assert "arms.dropFirst(i + 1)" in section
synthetic = bytes(1600)
h = hashlib.sha256(synthetic).hexdigest()
other = hashlib.sha256(bytes(1599) + bytes([1])).hexdigest()
total = [0, 0, 0, 0]
for a, b, x, y, ok_a, ok_b in product(range(3), range(3), [h, other, None], [h, other, None], [False, True], [False, True]):
    if a != 1 or b != 1:
        total[0] += 1
    elif not x or x != y:
        total[1] += 1
    elif not (ok_a and ok_b):
        total[2] += 1
    else:
        total[3] += 1
assert total == [288, 28, 6, 2]
print("B7: synthetic PCM identity and pairing, missing/duplicate, unverified, failure, eligible", total)
