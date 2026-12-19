"""AVista実測用の競合音声ミックスをオフライン生成する。

入力は権利確認済みのローカル素材のみを使用すること。
"""

import argparse
import datetime
import json
import math
import struct
import sys
import wave
from pathlib import Path


VALID_TARGETS = (10, 5, 0, -5)


def energy(values):
    return sum(value * value for value in values)


def peak_abs(values):
    return max((abs(value) for value in values), default=0)


def read_wav(path):
    try:
        with wave.open(str(path), "rb") as handle:
            if (
                handle.getframerate() != 16000
                or handle.getnchannels() != 1
                or handle.getsampwidth() != 2
                or handle.getcomptype() != "NONE"
            ):
                raise ValueError("invalid_input")
            frames = handle.readframes(handle.getnframes())
    except ValueError:
        raise
    except (OSError, EOFError, struct.error, wave.Error):
        raise ValueError("invalid_input") from None

    if len(frames) % 2 != 0:
        raise ValueError("invalid_input")

    try:
        return list(struct.unpack("<{}h".format(len(frames) // 2), frames))
    except struct.error:
        raise ValueError("invalid_input") from None


def write_wav(path, samples):
    packed = struct.pack("<{}h".format(len(samples)), *samples)
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(16000)
        handle.writeframes(packed)


def tile_to_length(samples, length):
    if not samples or length <= 0:
        raise ValueError("invalid_input")
    repeats = (length + len(samples) - 1) // len(samples)
    return (samples * repeats)[:length]


def mix(clean, interference, target):
    """Quantize a target-SNR mixture and re-measure residual noise energy."""
    if (
        len(clean) != len(interference)
        or not clean
        or target not in VALID_TARGETS
    ):
        raise ValueError("invalid_input")

    clean_energy = energy(clean)
    interference_energy = energy(interference)
    if clean_energy <= 0 or interference_energy <= 0:
        raise ValueError("invalid_input")

    gain = math.sqrt(
        clean_energy / interference_energy * 10 ** (-target / 10.0)
    )
    raw = [
        clean_sample + gain * interference_sample
        for clean_sample, interference_sample in zip(clean, interference)
    ]
    if max(abs(value) for value in raw) > 32767:
        raise ValueError("invalid_input")
    mixed = [int(round(value)) for value in raw]

    residual_energy = energy(
        mixed_sample - clean_sample
        for mixed_sample, clean_sample in zip(mixed, clean)
    )
    if residual_energy <= 0:
        raise ValueError("invalid_input")

    measured_db = 10.0 * math.log10(clean_energy / residual_energy)
    return mixed, measured_db


def measured_snr(clean, mixed):
    if len(clean) != len(mixed) or not clean:
        raise ValueError("invalid_input")
    clean_energy = energy(clean)
    residual_energy = energy(
        mixed_sample - clean_sample
        for mixed_sample, clean_sample in zip(mixed, clean)
    )
    if clean_energy <= 0 or residual_energy <= 0:
        raise ValueError("invalid_input")
    return 10.0 * math.log10(clean_energy / residual_energy)


def build_conditions(clean, interference):
    """Build the conditions in the float domain end to end.

    The interference gain comes from the original energies; a common
    attenuation (only when the mixture would clip) is applied in float to
    both components, and quantization happens exactly once at the end, so a
    low-amplitude interference is never rounded away before mixing. The
    measured SNR is taken against the quantized clean that is written out.
    """
    if len(clean) != len(interference) or not clean:
        raise ValueError("invalid_input")

    clean_energy = energy(clean)
    interference_energy = energy(interference)
    if clean_energy <= 0 or interference_energy <= 0:
        raise ValueError("invalid_input")

    gains = {
        target: math.sqrt(clean_energy / interference_energy * 10 ** (-target / 10.0))
        for target in (0, -5)
    }
    attenuation = 1.0
    for _ in range(32):
        raw_clean = [sample * attenuation for sample in clean]
        raw_mixes = {
            target: [
                clean_sample * attenuation + gains[target] * interference_sample * attenuation
                for clean_sample, interference_sample in zip(clean, interference)
            ]
            for target in (0, -5)
        }
        float_peak = max(
            abs(value) for raw in raw_mixes.values() for value in raw
        )
        if float_peak > 32767:
            attenuation *= 32766.0 / float_peak
            if attenuation <= 0.0:
                break
            continue
        clean_q = [int(round(value)) for value in raw_clean]
        conditions = {}
        for name, target in (("snr0", 0), ("snr-5", -5)):
            mixed_q = [int(round(value)) for value in raw_mixes[target]]
            conditions[name] = (mixed_q, measured_snr(clean_q, mixed_q))
        return clean_q, conditions, attenuation

    raise ValueError("invalid_input")


def order_take_paths(take_paths):
    metadata_paths = [path.with_suffix(".json") for path in take_paths]
    has_metadata = [path.is_file() for path in metadata_paths]
    if not any(has_metadata):
        return take_paths
    if not all(has_metadata):
        raise ValueError("invalid_input")

    ordered = []
    for take_path, metadata_path in zip(take_paths, metadata_paths):
        take_id = take_path.name[len("take-"):-len(".wav")]
        try:
            metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError):
            raise ValueError("invalid_input") from None

        if not isinstance(metadata, dict):
            raise ValueError("invalid_input")
        if "take_id" in metadata and metadata["take_id"] != take_id:
            raise ValueError("invalid_input")
        if not isinstance(metadata.get("exported_at"), str):
            raise ValueError("invalid_input")

        exported_at = metadata["exported_at"]
        if exported_at.endswith("Z"):
            exported_at = exported_at[:-1] + "+00:00"
        try:
            timestamp = datetime.datetime.fromisoformat(exported_at)
        except ValueError:
            raise ValueError("invalid_input") from None
        ordered.append((timestamp, take_path))

    has_timezone = [
        timestamp.tzinfo is not None and timestamp.utcoffset() is not None
        for timestamp, _ in ordered
    ]
    if any(has_timezone) and not all(has_timezone):
        raise ValueError("invalid_input")
    if all(has_timezone):
        ordered = [
            (timestamp.astimezone(datetime.timezone.utc), take_path)
            for timestamp, take_path in ordered
        ]

    timestamps = [timestamp for timestamp, _ in ordered]
    if len(set(timestamps)) != len(timestamps):
        raise ValueError("invalid_input")
    return [take_path for _, take_path in sorted(ordered)]


def process(takes_dir, interference_dir, out_dir):
    takes_path = Path(takes_dir)
    interference_path = Path(interference_dir)
    output_path = Path(out_dir)

    try:
        take_paths = sorted(
            path for path in takes_path.glob("take-*.wav") if path.is_file()
        )
        interference_paths = sorted(
            path for path in interference_path.glob("*.wav") if path.is_file()
        )
    except OSError:
        raise ValueError("invalid_input") from None

    if not take_paths or not interference_paths:
        raise ValueError("invalid_input")

    take_paths = order_take_paths(take_paths)

    interference_sources = [read_wav(path) for path in interference_paths]
    prepared = []
    report_takes = []

    for index, take_path in enumerate(take_paths, start=1):
        clean_source = read_wav(take_path)
        selected_interference = interference_sources[
            (index - 1) % len(interference_sources)
        ]
        tiled_interference = tile_to_length(
            selected_interference,
            len(clean_source),
        )
        clean, conditions, attenuation = build_conditions(
            clean_source,
            tiled_interference,
        )

        condition_report = {
            "clean": {
                "samples": len(clean),
                "peak_abs": peak_abs(clean),
            }
        }

        for name, target in (("snr0", 0), ("snr-5", -5)):
            mixed, measured_db = conditions[name]
            if abs(measured_db - target) > 0.5:
                raise RuntimeError("snr_out_of_range")
            condition_report[name] = {
                "measured_db": measured_db,
                "samples": len(mixed),
                "peak_abs": peak_abs(mixed),
                "attenuation": attenuation,
            }

        prepared.append((index, clean, conditions))
        report_takes.append({"take": index, "conditions": condition_report})

    output_path.mkdir(parents=True, exist_ok=True)
    for index, clean, conditions in prepared:
        write_wav(output_path / "take-{}-clean.wav".format(index), clean)
        write_wav(output_path / "take-{}-snr0.wav".format(index), conditions["snr0"][0])
        write_wav(output_path / "take-{}-snr-5.wav".format(index), conditions["snr-5"][0])

    return {"takes": report_takes}


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--takes", required=True)
    parser.add_argument("--interference", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)

    try:
        report = process(args.takes, args.interference, args.out)
    except (OSError, RuntimeError, ValueError, wave.Error):
        print("EVAL_REJECTED", file=sys.stderr)
        return 1

    print(json.dumps(report, separators=(",", ":"), allow_nan=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
