# Fidelune P1-T3 Verification Acceptance Report

- Generated: `2026-12-05T03:51:15Z`
- Bundle ID: `io.github.scutlzh684.fideluneP1t3.YVH7RXG9RB`
- Build Number: `2`
- Organization Digest: `173d94edcd1cb240bdf9860e`
- Music Excluded From Backup: `true`
- Documents Leaked Internal Files: `0`
- Raw Audio Bytes: `25681196` B
- Duplicate Audio Bytes (Caches+tmp): `0` B
- Extra Overhead Bytes: `3518676` B (`13.70%`)
- Temporary Work Dir Bytes: `0` B

## Case Summary (FT-01 ~ FT-10)

| Case | Status | Summary |
| --- | --- | --- |
| `FT-01` | `PASS` | auto=PASS, filesAppVisible=pass, filesAppExport=pass |
| `FT-02` | `PASS` | sameTitleAlbums=2, zeroRescan=true, retag=true, sameSizeConflict=true |
| `FT-03` | `PASS` | 4 file ops passed; double-confirm delete cancelVerified=true, deletedAfterConfirm=true |
| `FT-04` | `PASS` | noAbsPath=true, cleanRestore=true, tamperMismatchGuard=true |
| `FT-05` | `PASS` | codecs=wav+flac, allBitExact=true, rollbacksAndGuards=true |
| `FT-06` | `PASS` | lockElapsed=19.1s, sqlOk=true, track2OpenOk=true, track2Done=true |
| `FT-07` | `PASS` | bulk500=PASS, monitor(FP=7, DS=2), snapshot(add=0, rebind=1, missing=1, zeroReparse=true) |
| `FT-08` | `PASS` | artFiles=1 (142508B), 5roundsZero=true, deltaExtra=35275B, cacheClearIsolated=true, rebuilt=142508B |
| `FT-09` | `PASS` | overwrite 1->2: dbMatch=true, filesExact=true (519/519), added=0, removed=0, renamed=0, modified=0, categories= |
| `FT-10` | `PENDING` | Not yet executed on this device |

## Manual Observations (Tester Confirmed)

| Item | Choice | Recorded At |
| --- | --- | --- |
| 从文件 App 完整拷出音乐与保存歌单备份 | `pass` | 2026-12-05T03:41:50Z |
| 文件 App 仅见 Music 文件夹无杂乱内部文件 | `pass` | 2026-12-05T03:41:50Z |
| iOS 设置中「iPhone 储存空间」显示是否合理 | `pass` | 2026-12-05T03:49:43Z |
| iOS 设置中是否显示「卸载 App（Offload）」按钮 | `delete_only` | 2026-12-05T03:49:43Z |

## Recent Scan Runs

| Trigger | FullEnum | Stat | Opens | MetaParse | ArtDecode | RedundantRate | StageA ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `guided_cold_restart_check` | `true` | 521 | 0 | 0 | 0 | 0.00% | 65 |
| `guided_after_files_app_trip` | `true` | 521 | 0 | 0 | 0 | 0.00% | 216 |
| `guided_prepare_files_app_samples` | `true` | 522 | 3 | 3 | 0 | 0.00% | 198 |
| `guided_ft08_round_1` | `true` | 520 | 0 | 0 | 0 | 0.00% | 184 |
| `guided_ft08_round_2` | `true` | 520 | 0 | 0 | 0 | 0.00% | 188 |
| `guided_ft08_round_3` | `true` | 520 | 0 | 0 | 0 | 0.00% | 176 |
| `guided_ft08_round_4` | `true` | 520 | 0 | 0 | 0 | 0.00% | 192 |
| `guided_ft08_round_5` | `true` | 520 | 0 | 0 | 0 | 0.00% | 184 |
| `guided_ft07_bulk500_resume` | `true` | 520 | 350 | 350 | 0 | 0.00% | 168 |
| `guided_ft07_bulk500_unchanged` | `true` | 520 | 0 | 0 | 0 | 0.00% | 181 |
| `guided_ft07_concurrent_playback_scan` | `true` | 520 | 0 | 0 | 0 | 0.00% | 170 |
| `guided_ft07_bulk500_interrupt_30pct` | `false` | 520 | 150 | 150 | 0 | 0.00% | 173 |
| `guided_ft01_initial` | `true` | 20 | 16 | 16 | 1 | 0.00% | 7 |
| `guided_ft02_unchanged` | `true` | 20 | 0 | 0 | 0 | 0.00% | 7 |
| `guided_ft02_retag_c` | `true` | 20 | 1 | 1 | 0 | 0.00% | 7 |
| `guided_ft02_same_size_conflict` | `true` | 20 | 2 | 1 | 0 | 0.00% | 17 |
| `guided_ft03_after_remove` | `true` | 20 | 0 | 0 | 0 | 0.00% | 7 |
| `guided_ft04_tamper` | `true` | 20 | 0 | 0 | 0 | 0.00% | 8 |
| `guided_ft04_restore_back` | `true` | 20 | 0 | 0 | 0 | 0.00% | 7 |
