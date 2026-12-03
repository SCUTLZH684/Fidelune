#!/usr/bin/env python3
"""Deterministic fixture generator for Fidelune P1-T3 verification (FT-01 ~ FT-10).

Generates royalty-free deterministic audio fixtures, shared 2000x2000 artwork,
same-title distinct-album folders, exact same-byte-size overwrite kits,
CDDA-frame-aligned WAV + FLAC CUE images, 500 miniature WAV files, and
manifest-sha256.json.

Uses ffmpeg when available for multi-format lossless/lossy encoding (FLAC/ALAC/MP3/AAC);
falls back gracefully to pure-Python WAV/CUE/500-bulk generation when --no-ffmpeg is passed.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import struct
import subprocess
import zlib
from pathlib import Path


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def generate_pcm16_stereo(sample_rate: int, frames: int, freq_hz: float) -> bytes:
    """Deterministic stereo 16-bit signed little-endian sine PCM."""
    out = bytearray(frames * 4)
    two_pi_over_sr = 2.0 * math.pi / float(sample_rate)
    pack = struct.pack_into
    for i in range(frames):
        phase = i * freq_hz * two_pi_over_sr
        l_val = max(-32768, min(32767, int(math.sin(phase) * 14000.0)))
        r_val = max(-32768, min(32767, int(math.sin(phase * 1.005) * 14000.0)))
        pack("<hh", out, i * 4, l_val, r_val)
    return bytes(out)


def write_wav(
    path: Path,
    pcm: bytes,
    sample_rate: int = 44100,
    bit_depth: int = 16,
    channels: int = 2,
    info_tags: dict[str, str] | None = None,
) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    block_align = channels * (bit_depth // 8)
    byte_rate = sample_rate * block_align
    list_chunk = b""
    if info_tags:
        sub = bytearray(b"INFO")
        for tag, val in info_tags.items():
            raw = val.encode("utf-8") + b"\x00"
            sub.extend(tag.encode("ascii"))
            sub.extend(struct.pack("<I", len(raw)))
            sub.extend(raw)
            if len(raw) % 2 == 1:
                sub.append(0)
        list_chunk = b"LIST" + struct.pack("<I", len(sub)) + bytes(sub)

    riff_size = 4 + 24 + 8 + len(pcm) + len(list_chunk)
    header = (
        b"RIFF"
        + struct.pack("<I", riff_size)
        + b"WAVE"
        + b"fmt "
        + struct.pack("<IHHIIHH", 16, 1, channels, sample_rate, byte_rate, block_align, bit_depth)
        + b"data"
        + struct.pack("<I", len(pcm))
    )
    path.write_bytes(header + pcm + list_chunk)


def make_deterministic_png_2000x2000(path: Path) -> None:
    """Create a deterministic ~1.8-2.2 MB 2000x2000 PNG without external Python deps."""
    width, height = 2000, 2000
    # Deterministic high-entropy pseudo-random scanlines so compressed size is ~2 MB.
    raw = bytearray()
    state = 0x12345678
    row_base = bytearray(width * 3)
    for y in range(height):
        raw.append(0)  # PNG filter type 0
        # Mix fast LCG per row (vectorized via bytes slice pattern for speed)
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        seed_bytes = hashlib.sha256(struct.pack("<II", y, state)).digest()
        # Tile 32-byte digest with per-block variation to keep generation <0.5s
        pos = 0
        blk = 0
        while pos < width * 3:
            b = bytes((v ^ ((blk + y) & 0xFF)) for v in seed_bytes)
            take = min(32, width * 3 - pos)
            row_base[pos : pos + take] = b[:take]
            pos += take
            blk += 1
        raw.extend(row_base)

    def chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=1)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(png)


def run_ffmpeg(args: list[str]) -> None:
    cmd = ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *args]
    subprocess.run(cmd, check=True)


def generate_fixtures(out_dir: Path, use_ffmpeg: bool = True) -> dict:
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    has_ffmpeg = use_ffmpeg and (shutil.which("ffmpeg") is not None)
    tmp_dir = out_dir / "_staging_tmp"
    tmp_dir.mkdir(parents=True, exist_ok=True)

    try:
        # 1. music_batch/formats/ (including 2 x 20s files for FT-06 lock screen)
        fmt_dir = out_dir / "music_batch" / "formats"
        fmt_dir.mkdir(parents=True, exist_ok=True)

        wav_20a = fmt_dir / "lock_track_1_20s.wav"
        wav_20b = fmt_dir / "lock_track_2_20s.wav"
        write_wav(
            wav_20a,
            generate_pcm16_stereo(44100, 44100 * 20, 440.0),
            info_tags={"INAM": "Lock Screen Track 1", "IPRD": "Formats Suite", "IART": "Fidelune"},
        )
        write_wav(
            wav_20b,
            generate_pcm16_stereo(44100, 44100 * 20, 523.25),
            info_tags={"INAM": "Lock Screen Track 2", "IPRD": "Formats Suite", "IART": "Fidelune"},
        )

        # Track D (exact byte size reference for FT-02 same-byte overwrite)
        track_d = fmt_dir / "trackD.wav"
        write_wav(
            track_d,
            generate_pcm16_stereo(44100, 44100 * 2, 261.63),
            info_tags={"INAM": "Track D Original", "IPRD": "Formats Suite", "IART": "Fidelune"},
        )

        # Staging PCM for Track C & multi-format conversion
        track_c_wav = tmp_dir / "trackC_src.wav"
        write_wav(track_c_wav, generate_pcm16_stereo(44100, 44100 * 2, 330.0))

        if has_ffmpeg:
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-metadata", "title=Track C Original",
                "-metadata", "album=Formats Suite",
                "-metadata", "artist=Fidelune",
                "-c:a", "flac", str(fmt_dir / "trackC.flac"),
            ])
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-ar", "96000", "-sample_fmt", "s32",
                "-metadata", "title=HiRes 24/96",
                "-metadata", "album=Formats Suite",
                "-c:a", "flac", str(fmt_dir / "hires_24_96.flac"),
            ])
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-metadata", "title=ALAC Sample",
                "-metadata", "album=Formats Suite",
                "-c:a", "alac", str(fmt_dir / "sample_alac.m4a"),
            ])
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-metadata", "title=AAC Sample",
                "-metadata", "album=Formats Suite",
                "-c:a", "aac", "-b:a", "192k", str(fmt_dir / "sample_aac.m4a"),
            ])
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-metadata", "title=MP3 Sample",
                "-metadata", "album=Formats Suite",
                "-c:a", "libmp3lame", "-b:a", "192k", str(fmt_dir / "sample_mp3.mp3"),
            ])
        else:
            write_wav(
                fmt_dir / "trackC.wav",
                generate_pcm16_stereo(44100, 44100 * 2, 330.0),
                info_tags={"INAM": "Track C Original", "IPRD": "Formats Suite", "IART": "Fidelune"},
            )

        # 2. music_batch/shared_art/ (3 tracks with identical 2000x2000 artwork)
        art_dir = out_dir / "music_batch" / "shared_art"
        art_dir.mkdir(parents=True, exist_ok=True)
        cover_png = tmp_dir / "cover_2000.png"
        make_deterministic_png_2000x2000(cover_png)
        cover_jpg = tmp_dir / "cover_2000.jpg"
        if has_ffmpeg:
            run_ffmpeg(["-i", str(cover_png), "-q:v", "2", str(cover_jpg)])
            for i in range(1, 4):
                src_w = tmp_dir / f"art_src_{i}.wav"
                write_wav(src_w, generate_pcm16_stereo(44100, 44100, 300.0 + i * 40.0))
                run_ffmpeg([
                    "-i", str(src_w),
                    "-i", str(cover_jpg),
                    "-map", "0:a", "-map", "1:v",
                    "-c:a", "flac", "-c:v", "copy",
                    "-disposition:v", "attached_pic",
                    "-metadata", f"title=Shared Art Track {i}",
                    "-metadata", "album=Shared Art Album",
                    "-metadata", "artist=Fidelune",
                    str(art_dir / f"shared_art_0{i}.flac"),
                ])
        else:
            for i in range(1, 4):
                write_wav(
                    art_dir / f"shared_art_0{i}.wav",
                    generate_pcm16_stereo(44100, 44100, 300.0 + i * 40.0),
                    info_tags={"INAM": f"Shared Art Track {i}", "IPRD": "Shared Art Album"},
                )

        # 3. music_batch/same_title_albums/ (2 distinct folders, identical album tag "马勒第三交响曲")
        for folder, perf in [("Mahler_3_VersionA", "Abbado"), ("Mahler_3_VersionB", "Bernstein")]:
            d = out_dir / "music_batch" / "same_title_albums" / folder
            d.mkdir(parents=True, exist_ok=True)
            for i in range(1, 3):
                src_w = tmp_dir / f"{folder}_{i}.wav"
                write_wav(src_w, generate_pcm16_stereo(44100, 22050, 220.0 + i * 35.0))
                if has_ffmpeg:
                    run_ffmpeg([
                        "-i", str(src_w),
                        "-metadata", f"title=Movement {i} ({perf})",
                        "-metadata", "album=马勒第三交响曲",
                        "-metadata", f"artist={perf}",
                        "-c:a", "flac", str(d / f"0{i}_movement.flac"),
                    ])
                else:
                    write_wav(
                        d / f"0{i}_movement.wav",
                        generate_pcm16_stereo(44100, 22050, 220.0 + i * 35.0),
                        info_tags={"INAM": f"Movement {i} ({perf})", "IPRD": "马勒第三交响曲", "IART": perf},
                    )

        # 4. music_batch/nested/L1/L2/L3/ (Unicode / Emoji / spaces)
        nested = out_dir / "music_batch" / "nested" / "L1" / "L2" / "L3"
        nested.mkdir(parents=True, exist_ok=True)
        for name, freq in [
            ("夜想曲 第1番 (Live).wav", 392.0),
            ("日本語 テスト 🎵.wav", 440.0),
            ("Full Width　Space & Symbols [24-48].wav", 493.88),
        ]:
            write_wav(nested / name, generate_pcm16_stereo(44100, 22050, freq))

        # 5. music_batch/edge_cases/
        edge = out_dir / "music_batch" / "edge_cases"
        edge.mkdir(parents=True, exist_ok=True)
        (edge / "corrupt_truncated.flac").write_bytes(b"fLaC\x00\x00\x00\x22corrupt_truncated")
        (edge / "zero_bytes.flac").write_bytes(b"")
        (edge / "notes.txt").write_text("Non-audio text file ignored by scanner.\n", encoding="utf-8")

        # 6. overwrite_kit/
        ow_dir = out_dir / "overwrite_kit"
        ow_dir.mkdir(parents=True, exist_ok=True)
        # Same-byte-size overwrite for Track D (EXACT byte-for-byte length match, different audio!)
        track_d_diff = ow_dir / "trackD_same_size_diff_song.wav"
        write_wav(
            track_d_diff,
            generate_pcm16_stereo(44100, 44100 * 2, 880.0),
            info_tags={"INAM": "Track D DiffSong", "IPRD": "Formats Suite", "IART": "Fidelune"},
        )
        assert track_d_diff.stat().st_size == track_d.stat().st_size, (
            f"Same-size overwrite mismatch: {track_d_diff.stat().st_size} != {track_d.stat().st_size}"
        )

        if has_ffmpeg:
            run_ffmpeg([
                "-i", str(track_c_wav),
                "-metadata", "title=Track C Retagged With Extended Metadata Title",
                "-metadata", "album=Formats Suite Remastered",
                "-metadata", "artist=Fidelune QA",
                "-c:a", "flac", str(ow_dir / "trackC_retagged.flac"),
            ])

        # 7. cue_kit/ (exact 588-sample CDDA alignment: 44100 + 52920 + 35280 = 132300 frames = 3.000s)
        cue_dir = out_dir / "cue_kit"
        cue_dir.mkdir(parents=True, exist_ok=True)
        f1, f2, f3 = 44100, 52920, 35280
        cue_pcm = (
            generate_pcm16_stereo(44100, f1, 330.0)
            + generate_pcm16_stereo(44100, f2, 440.0)
            + generate_pcm16_stereo(44100, f3, 554.37)
        )
        cue_wav = cue_dir / "image_44100_16.wav"
        write_wav(cue_wav, cue_pcm)
        (cue_dir / "image_44100_16.cue").write_text(
            'PERFORMER "Fidelune Ensemble"\r\n'
            'TITLE "CUE Suite (WAV)"\r\n'
            'FILE "image_44100_16.wav" WAVE\r\n'
            '  TRACK 01 AUDIO\r\n'
            '    TITLE "Movement I"\r\n'
            '    INDEX 01 00:00:00\r\n'
            '  TRACK 02 AUDIO\r\n'
            '    TITLE "Movement II"\r\n'
            '    INDEX 01 00:01:00\r\n'
            '  TRACK 03 AUDIO\r\n'
            '    TITLE "Movement III"\r\n'
            '    INDEX 01 00:02:15\r\n',
            encoding="utf-8",
        )
        if has_ffmpeg:
            run_ffmpeg(["-i", str(cue_wav), "-c:a", "flac", str(cue_dir / "image_flac.flac")])
            (cue_dir / "image_flac.cue").write_text(
                'PERFORMER "Fidelune Ensemble"\r\n'
                'TITLE "CUE Suite (FLAC)"\r\n'
                'FILE "image_flac.flac" FLAC\r\n'
                '  TRACK 01 AUDIO\r\n'
                '    TITLE "Movement I"\r\n'
                '    INDEX 01 00:00:00\r\n'
                '  TRACK 02 AUDIO\r\n'
                '    TITLE "Movement II"\r\n'
                '    INDEX 01 00:01:00\r\n'
                '  TRACK 03 AUDIO\r\n'
                '    TITLE "Movement III"\r\n'
                '    INDEX 01 00:02:15\r\n',
                encoding="utf-8",
            )

        # 8. bulk_500/ (500 valid ~4 KB miniature WAVs across 25 subdirectories)
        bulk_dir = out_dir / "bulk_500"
        for alb in range(1, 26):
            sub = bulk_dir / f"Album_{alb:02d}"
            sub.mkdir(parents=True, exist_ok=True)
            for trk in range(1, 21):
                pcm = generate_pcm16_stereo(44100, 1000, 200.0 + ((alb * 20 + trk) % 400))
                write_wav(sub / f"track_{alb:02d}_{trk:02d}.wav", pcm)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)

    # Generate manifest-sha256.json
    entries = {}
    total_bytes = 0
    for p in sorted(out_dir.rglob("*")):
        if not p.is_file() or p.name == "manifest-sha256.json":
            continue
        rel = p.relative_to(out_dir).as_posix()
        sz = p.stat().st_size
        total_bytes += sz
        entries[rel] = {"bytes": sz, "sha256": sha256_file(p)}

    manifest = {
        "schema_version": 1,
        "ffmpeg_enabled": has_ffmpeg,
        "file_count": len(entries),
        "total_bytes": total_bytes,
        "files": entries,
    }
    (out_dir / "manifest-sha256.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate Fidelune P1-T3 verification fixtures.")
    parser.add_argument(
        "--out",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "fixtures-p1t3",
        help="Output directory for fixtures-p1t3",
    )
    parser.add_argument(
        "--no-ffmpeg",
        action="store_true",
        help="Generate pure-Python WAV/CUE/500-bulk fixtures without invoking ffmpeg",
    )
    args = parser.parse_args()
    manifest = generate_fixtures(args.out, use_ffmpeg=not args.no_ffmpeg)
    print(
        f"Generated {manifest['file_count']} files ({manifest['total_bytes']} bytes, "
        f"ffmpeg={manifest['ffmpeg_enabled']}) at {args.out}"
    )


if __name__ == "__main__":
    main()
