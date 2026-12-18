import contextlib
import io
import json
import math
import sys
import tempfile
import unittest
import wave
from pathlib import Path


SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import qa_avista_mix


def pcm(length, amplitude, phase=0.0):
    values = []
    for index in range(length):
        value = (
            math.sin(2.0 * math.pi * index / 79.0 + phase)
            + 0.35 * math.sin(2.0 * math.pi * index / 31.0 + phase)
        )
        values.append(int(round(amplitude * value / 1.35)))
    return values


def write_pcm_wav(path, samples, rate=16000):
    import struct

    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(rate)
        handle.writeframes(struct.pack("<{}h".format(len(samples)), *samples))


class QaAVistaMixTest(unittest.TestCase):
    def run_script(self, takes, interference, output):
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = qa_avista_mix.main(
                [
                    "--takes",
                    str(takes),
                    "--interference",
                    str(interference),
                    "--out",
                    str(output),
                ]
            )
        return code, stdout.getvalue(), stderr.getvalue()

    def test_creates_conditions_measures_snr_clips_and_tiles(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            takes = root / "takes"
            interference = root / "interference"
            output = root / "out"
            takes.mkdir()
            interference.mkdir()

            clean_samples = pcm(1600, 28000)
            short_interference = pcm(137, 30000, phase=0.4)
            write_pcm_wav(takes / "take-source.wav", clean_samples)
            write_pcm_wav(interference / "competitor.wav", short_interference)

            code, stdout, stderr = self.run_script(takes, interference, output)

            self.assertEqual(code, 0)
            self.assertEqual(stderr, "")
            report = json.loads(stdout)
            self.assertEqual(len(report["takes"]), 1)

            clean_path = output / "take-1-clean.wav"
            snr0_path = output / "take-1-snr0.wav"
            snr5_path = output / "take-1-snr-5.wav"
            self.assertTrue(clean_path.exists())
            self.assertTrue(snr0_path.exists())
            self.assertTrue(snr5_path.exists())

            clean = qa_avista_mix.read_wav(clean_path)
            snr0 = qa_avista_mix.read_wav(snr0_path)
            snr5 = qa_avista_mix.read_wav(snr5_path)

            self.assertEqual(len(clean), len(clean_samples))
            self.assertEqual(len(snr0), len(clean))
            self.assertEqual(len(snr5), len(clean))

            self.assertAlmostEqual(
                qa_avista_mix.measured_snr(clean, snr0),
                0.0,
                delta=0.5,
            )
            self.assertAlmostEqual(
                qa_avista_mix.measured_snr(clean, snr5),
                -5.0,
                delta=0.5,
            )

            conditions = report["takes"][0]["conditions"]
            self.assertLess(conditions["snr0"]["attenuation"], 1.0)
            self.assertLess(conditions["snr-5"]["attenuation"], 1.0)
            self.assertLessEqual(conditions["snr0"]["peak_abs"], 32767)
            self.assertLessEqual(conditions["snr-5"]["peak_abs"], 32767)
            self.assertLessEqual(qa_avista_mix.peak_abs(snr0), 32767)
            self.assertLessEqual(qa_avista_mix.peak_abs(snr5), 32767)

    def test_low_amplitude_interference_survives_attenuation(self):
        # Regression: clean 30000 with interference 1 must not be rounded
        # away when the clipping headroom attenuates both components.
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            takes = root / "takes"
            interference = root / "interference"
            out = root / "out"
            takes.mkdir()
            interference.mkdir()
            qa_avista_mix.write_wav(takes / "take-1.wav", [30000] * 1600)
            qa_avista_mix.write_wav(interference / "other.wav", [1] * 1600)
            code = qa_avista_mix.main(
                ["--takes", str(takes), "--interference", str(interference),
                 "--out", str(out)]
            )
            self.assertEqual(code, 0)
            clean = qa_avista_mix.read_wav(out / "take-1-clean.wav")
            snr5 = qa_avista_mix.read_wav(out / "take-1-snr-5.wav")
            self.assertAlmostEqual(
                qa_avista_mix.measured_snr(clean, snr5), -5.0, delta=0.5
            )

    def test_rejects_invalid_sample_rate(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            takes = root / "takes"
            interference = root / "interference"
            output = root / "out"
            takes.mkdir()
            interference.mkdir()

            write_pcm_wav(takes / "take-invalid.wav", pcm(320, 8000), rate=8000)
            write_pcm_wav(interference / "noise.wav", pcm(320, 8000, phase=0.2))

            code, stdout, stderr = self.run_script(takes, interference, output)

            self.assertEqual(code, 1)
            self.assertEqual(stdout, "")
            self.assertEqual(stderr.strip(), "EVAL_REJECTED")


if __name__ == "__main__":
    unittest.main()
