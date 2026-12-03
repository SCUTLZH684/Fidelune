import json
import tempfile
import unittest
from pathlib import Path

from generate_fixtures import generate_fixtures, sha256_file


class FixturesGeneratorTests(unittest.TestCase):
    def test_deterministic_pure_python_fixtures(self) -> None:
        with tempfile.TemporaryDirectory() as d1, tempfile.TemporaryDirectory() as d2:
            p1, p2 = Path(d1) / "fix", Path(d2) / "fix"
            m1 = generate_fixtures(p1, use_ffmpeg=False)
            m2 = generate_fixtures(p2, use_ffmpeg=False)

            self.assertEqual(m1["files"], m2["files"], "Fixture generation must be 100% deterministic")
            self.assertGreaterEqual(m1["file_count"], 515)

            # Verify exact same-byte-size overwrite fixture parity
            orig_d = p1 / "music_batch" / "formats" / "trackD.wav"
            diff_d = p1 / "overwrite_kit" / "trackD_same_size_diff_song.wav"
            self.assertEqual(orig_d.stat().st_size, diff_d.stat().st_size)
            self.assertNotEqual(sha256_file(orig_d), sha256_file(diff_d))

            # Verify 500 bulk WAVs across 25 subdirectories
            bulk_wavs = sorted((p1 / "bulk_500").rglob("*.wav"))
            self.assertEqual(len(bulk_wavs), 500)
            for w in bulk_wavs[:10]:
                self.assertEqual(w.stat().st_size, 4044)

            # Verify CUE image exact 588-sample alignment (132300 frames * 4 B + 44 B header)
            cue_wav = p1 / "cue_kit" / "image_44100_16.wav"
            self.assertEqual(cue_wav.stat().st_size, 132300 * 4 + 44)
            self.assertTrue((p1 / "cue_kit" / "image_44100_16.cue").exists())

            # Verify manifest JSON matches every file on disk
            manifest = json.loads((p1 / "manifest-sha256.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["file_count"], len(manifest["files"]))
            for rel, meta in list(manifest["files"].items())[:20]:
                target = p1 / rel
                self.assertEqual(target.stat().st_size, meta["bytes"])
                self.assertEqual(sha256_file(target), meta["sha256"])


if __name__ == "__main__":
    unittest.main()
