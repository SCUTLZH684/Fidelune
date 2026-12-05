# Fidelune P1-T3 Supplemental Verification Report (FT-06 / FT-07 / FT-10)

- Generated: `2026-12-05T12:09:55Z`
- Bundle ID: `io.github.scutlzh684.fideluneP1t3Iso.YVH7RXG9RB`
- Build Number: `1`
- Scope: `FT-06 (External Files App Copy Lock-Screen)` · `FT-07 (External Added File Detection)` · `FT-10 (Container Isolation & Delete/Reinstall Restore)`
- Organization Digest: `f9c839ea5584656251efa2c9`
- Music Excluded From Backup: `true`
- Documents Leaked Internal Files: `0`
- Raw Audio Bytes: `8643996` B
- Duplicate Audio Bytes (Caches+tmp): `0` B
- Temporary Work Dir Bytes: `0` B

## Supplemental Case Summary

| Case | Status | Summary |
| --- | --- | --- |
| `FT-06` | `PASS` | externalCopy=true, lockElapsed=20.6s, sqlOk=true, track2OpenOk=true, track2Done=true |
| `FT-07` | `PASS` | externalAdd=1, skippedUnchanged=2/2, opens=1, meta=1, redundant=0.00%, monitor(FP=1, DS=1) |
| `FT-10` | `FAIL` | isolation=false, freshEmpty=true, audioExact=true (3/3), fav=2/2, plItems=3/3, categories=isolation_failed |
| `FT-10-ISOLATION` | `FAIL` | autoEmpty=true, coexist=unsure, isolatedFolder=pass |

## Manual Observations (Tester Confirmed)

| Item | Choice | Recorded At |
| --- | --- | --- |
| 原测试版与正式播放器未被覆盖、数据完好并存 | `unsure` | 2026-12-05T11:52:57Z |
| 删除补测 App 后「文件」App 内原容器目录已清空 | `pass` | 2026-12-05T12:09:45Z |
| 删除补测 App 后容器外保存的音乐和备份文件完好无损 | `pass` | 2026-12-05T12:09:45Z |
| 在「文件」App 看到独立的补测文件夹且 Music 为空 | `pass` | 2026-12-05T11:52:57Z |

## Recent Scan Runs

| Trigger | FullEnum | Stat | Opens | MetaParse | ArtDecode | RedundantRate | StageA ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `supplement_ft10_post_reinstall_scan` | `true` | 4 | 3 | 3 | 0 | 0.00% | 5 |
