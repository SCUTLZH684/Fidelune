# Fidelune Phase 3 & Phase 4 Development Ledger

- **Branch**: `P3-P4` (created from `origin/P2-T4` @ `e15810cf1e48c1a3e7420455c26b16052001754f`)
- **Visual Spec**: Sugina V3.2 (`design/P2-T3/C2-Sugina-V3.2/`), frozen
- **Architecture & Schema**: `docs/architecture/DATA_AND_MODULE_DESIGN.md` (Schema v1, Drift 2.34 + `package:sqlite3` 3.5.2 Build Hooks with zero `sqlite3_flutter_libs`, Pigeon 26.3, LGPL `libmpv` v0.36.0 + `FFmpeg` n6.1.4 + C render gate + `libFLAC` 1.5.0 + `TagLib` 2.3.2 + `uchardet` 0.0.8)

## Milestone Checklist

- [x] Step 1: SDK Setup (`Flutter 3.44.0` / `Dart 3.12.0`), Phase 1 PoC Survey & Sugina V3.2 Visual Inspection (Light & Dark rendered screenshots verified)
- [x] Step 2: `P3-T1` Official Flutter App (`app/`), Sugina V3.2 Design Tokens/43 SVG Icons/Art Surfaces, Pigeon Contracts, Native iOS Swift/C/C++ Bridges & GitHub Actions + Codemagic CI (`a2d3930`)
- [x] Step 3: `P3-T2` Drift Schema v1 (28 tables + `album_tracks` view + FTS5 trigram + triggers), Parsers (CUE 75-fps rational / LRC+TXT+GB18030 / EAC-XLD LOG), Incremental Scanner (Stage A/A.5/B/C), Full-Hash Queue & Artwork LRU Cache (`a2d3930`)
- [x] Step 4: `P3-T3` Hi-Fi Playback Engine (reused & upgraded P1-T2 `libmpv`/`FFmpeg`/C render gate + Swift `DacSessionManager`/`NowPlaying`), Frozen Context State Machine, 4 Modes, Gapless, 06A (A+C) Native Ban, Idempotent Receipts & 500-Item History (`a2d3930`)
- [x] Step 5: `P3-T4` Sugina V3.2 Core UI (15s Welcome Gate, 4 Independent Tabs, Sources/Local 2/3/5 Pinch Grid & Folders, Library Favorites Fold/Expand & Locate, Playlists/Favorites/History, Floating Night Mini Player + 4-View Full Player Drawer) (`58c010a`, `8883523`)
- [x] Step 6: `P3-T5` & Internal G3 Automated Checkpoint (97/97 Flutter unit/DB/state-machine/widget E2E tests + C render gate tests passing on Windows & Ubuntu CI; physical iPhone checks retained for user) (`0dad8d8`, `9f01d03`, `77351dd`)
- [x] Step 7: `P4-T1` & `P4-T2` Exact-Content Duplicate Detection & 7/30/90/180-Day Recovery, Persistent `correction_rules`, Custom Folder Albums & Sync, 2-Dim Categories & Audit 09 Batch 3-State Editor, Crash-Journaled File/Folder Ops, Audit 02 Missing-Index Cleanup & Lossless CUE Split/Merge (`a2d3930`, `8883523`)
- [x] Step 8: `P4-T3` & `P4-T4` Custom Playlists CRUD + P12 A 4-Tile Cover, Edit-Mode Swipe Multi-Select & Grouped Drag Reorder + 5s Undo, Audit 08 Unified Search + Scoped History + P10 A Filters/Sorts, Discover 4 Sections + More Works, Priority Lyrics + Manual Import + Read-Only Info (`58c010a`, `8883523`)
- [x] Step 9: `P4-T5` & `P4-T6` All 7 Settings Pages, 256MB–8GB LRU Cache Clear, Read-Only Native-Spec Audio Notice, Edge/Empty/Missing/Corrupt States, Portable Backup v1 (`.fidelune-backup.json`) Export/Preflight/Conflict/Dedup/Atomic Restore/Placeholder Promotion (`a2d3930`, `8883523`)
- [x] Step 10: Reverse Audit, Cross-Platform Fixes (Linux `stat.modified` precision `9f01d03`, AVIF-in-PNG art transcode `77351dd`, Swift `RunnerTests` type-checker `19a6540`), Green GitHub Actions iOS Release Beta IPA Build (Run `51079203603`), Acceptance Report & Install Guide

## Verified Cloud CI Artifacts (Run `51079203603` @ `19a6540`)

- `fidelune-beta-unsigned-ipa-6` — **23.4 MB** (`sha256:a1c830d320cdc090dd77702a678a89dd9851cfe000cb1610689fae60b17a78d8`)
- `fidelune-beta-dsyms-6` — **38.7 MB** (`sha256:37907c9d9d186e4fa1cfd31bcbfd067bf3541566d223d06b91589d4bf8793790`)
