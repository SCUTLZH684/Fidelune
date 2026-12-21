# Fidelune Phase 3 & Phase 4 Development Ledger

- **Branch**: `P3-P4` (created from `origin/P2-T4` @ `e15810cf1e48c1a3e7420455c26b16052001754f`)
- **Visual Spec**: Sugina V3.2 (`design/P2-T3/C2-Sugina-V3.2/`), frozen
- **Architecture & Schema**: `docs/architecture/DATA_AND_MODULE_DESIGN.md` (Schema v1, Drift + `package:sqlite3` 3.x Build Hooks, Pigeon, libmpv/FFmpeg + C render gate + libFLAC + TagLib 2.3.2 + uchardet 0.0.8)

## Milestone Checklist

- [ ] Step 1: SDK Setup, PoC Survey & Sugina V3.2 Visual Inspection
- [ ] Step 2: P3-T1 Official Flutter App (`app/`), Sugina V3.2 Design Tokens/Icons/Art, Pigeon Contracts & CI
- [ ] Step 3: P3-T2 Drift Schema v1, FTS5, Native Sandbox/Metadata Bridges, Incremental Scanner (A/A.5/B/C), CUE/LRC/LOG Parsers, Artwork LRU Cache
- [ ] Step 4: P3-T3 Hi-Fi Playback Engine (libmpv/FFmpeg/C render gate + Swift AVAudioSession/DacSessionManager/NowPlaying), Frozen Playback Context, 4 Modes, Gapless, 06A Native Ban (A+C), Idempotent Receipts & 500-Item History
- [ ] Step 5: P3-T4 Sugina V3.2 Core UI (15s Welcome, 4 Tabs, Sources/Local 2/3/5 Grid & Folders, Library Favorites Fold/Expand & Locate, Playlists/Favorites/History, Floating Mini Player + Full Player Drawer + Lyrics/Output/Context)
- [ ] Step 6: P3-T5 & Internal G3 Checkpoint (Automated Domain/DB/State-Machine/Widget Tests + Visual Check + Commit)
- [ ] Step 7: P4-T1 & P4-T2 Native Album Correction/Duplicates, 7/30/90/180-Day Recovery, Custom Folder Albums & Sync, 2-Dim Categories & Batch 3-State Editor, Crash-Journaled File/Folder Ops, Missing-Index Cleanup & Lossless CUE Split/Merge
- [ ] Step 8: P4-T3 & P4-T4 Custom Playlists CRUD + 4-Tile Cover, Multi-Select Swipe & Grouped Drag Reorder + 5s Undo, Unified Search + Scoped History + Filters/Sorts, Discover 4 Sections + More Works, Synced Lyrics + Manual Import + Read-Only Info
- [ ] Step 9: P4-T5 & P4-T6 All 7 Settings Pages, 256MB-8GB LRU Cache Clear, Edge/Empty/Missing/Corrupt States, Portable Backup v1 (`.fidelune-backup.json`) Export/Preflight/Conflict/Dedup/Atomic Restore/Placeholder Promotion
- [ ] Step 10: Reverse Audit vs `V1_SCOPE_MATRIX.md` & G2 Audits, Full Test Suite, GitHub Actions iOS Release IPA Build, Final Reports & Push
