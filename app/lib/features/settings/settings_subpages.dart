import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_queries.dart';
import '../../domain/scanner/scan_models.dart';
import '../../platform/platform_models.dart';
import '../backup/backup_restore_page.dart';
import '../discover/discover_page.dart';

/// App version constants matching `app/pubspec.yaml` (`1.0.0-beta.1+1`).
abstract final class FideluneBuildInfo {
  static const String version = '1.0.0-beta.1';
  static const String buildNumber = '1';
  static const String fullVersionLabel = 'Fidelune $version (Build $buildNumber)';
  static const String githubUrl = 'https://github.com/SCUTLZH684/Fidelune';
}

/// Clean routing helper for all 7 Settings subpages (`UX_INTERACTION_SPEC.md` §设置).
abstract final class FideluneSettingsRoutes {
  static const String general = 'settings/general';
  static const String playbackAudio = 'settings/playback_audio';
  static const String library = 'settings/library';
  static const String filesStorage = 'settings/files_storage';
  static const String appearance = 'settings/appearance';
  static const String backupMigration = 'settings/backup_migration';
  static const String about = 'settings/about';

  /// Normalizes either full (`'settings/general'`) or short (`'general'`) route keys.
  static String normalizeKey(String key) {
    final String trimmed = key.trim().toLowerCase();
    switch (trimmed) {
      case general:
      case 'general':
        return general;
      case playbackAudio:
      case 'playback_audio':
      case 'playback':
        return playbackAudio;
      case library:
      case 'library':
        return library;
      case filesStorage:
      case 'files_storage':
      case 'storage':
        return filesStorage;
      case appearance:
      case 'appearance':
        return appearance;
      case backupMigration:
      case 'backup_migration':
      case 'backup':
        return backupMigration;
      case about:
      case 'about':
        return about;
      default:
        return general;
    }
  }

  /// Builds the widget for any of the 7 Settings subpages by [key].
  static Widget buildSubpage(
    String key, {
    String? highlightItemId,
    VoidCallback? onOpenCorrectionRecovery,
    PickBackupJsonCallback? onPickBackupJson,
    double bottomReservedPadding = 112,
  }) {
    switch (normalizeKey(key)) {
      case general:
        return GeneralSettingsPage(
          highlightItemId: highlightItemId,
          bottomReservedPadding: bottomReservedPadding,
        );
      case playbackAudio:
        return PlaybackAudioSettingsPage(
          highlightItemId: highlightItemId,
          bottomReservedPadding: bottomReservedPadding,
        );
      case library:
        return LibrarySettingsPage(
          highlightItemId: highlightItemId,
          onOpenCorrectionRecovery: onOpenCorrectionRecovery,
          bottomReservedPadding: bottomReservedPadding,
        );
      case filesStorage:
        return FilesStorageSettingsPage(
          highlightItemId: highlightItemId,
          bottomReservedPadding: bottomReservedPadding,
        );
      case appearance:
        return AppearanceSettingsPage(
          highlightItemId: highlightItemId,
          bottomReservedPadding: bottomReservedPadding,
        );
      case backupMigration:
        return BackupRestorePage(
          highlightItemId: highlightItemId,
          onPickBackupJson: onPickBackupJson,
          bottomReservedPadding: bottomReservedPadding,
        );
      case about:
      default:
        return AboutFidelunePage(
          highlightItemId: highlightItemId,
          bottomReservedPadding: bottomReservedPadding,
        );
    }
  }

  /// Pushes the matching Settings subpage onto the nearest [Navigator].
  static Future<void> openSettingsSubpage(
    BuildContext context,
    String key, {
    String? highlightItemId,
    VoidCallback? onOpenCorrectionRecovery,
    PickBackupJsonCallback? onPickBackupJson,
    double bottomReservedPadding = 112,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext _) => buildSubpage(
          key,
          highlightItemId: highlightItemId,
          onOpenCorrectionRecovery: onOpenCorrectionRecovery,
          onPickBackupJson: onPickBackupJson,
          bottomReservedPadding: bottomReservedPadding,
        ),
      ),
    );
  }
}

// ============================================================================
// 1. 通用 (GeneralSettingsPage)
// ============================================================================

/// Cold-start default home tab selector (`default_home_tab`).
class GeneralSettingsPage extends ConsumerWidget {
  const GeneralSettingsPage({
    super.key,
    this.highlightItemId,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final double bottomReservedPadding;

  static const List<({String key, String label, String desc, FideluneIconId icon})>
      _tabs = <({String key, String label, String desc, FideluneIconId icon})>[
    (
      key: 'discover',
      label: '发现',
      desc: '从本地曲库随机重温、最近添加与音乐风格开始聆听',
      icon: FideluneIconId.discover,
    ),
    (
      key: 'sources',
      label: '音源',
      desc: '默认进入音源入口，便于快速浏览本地音乐与文件夹',
      icon: FideluneIconId.signal,
    ),
    (
      key: 'library',
      label: '资料库',
      desc: '直接进入个人收藏专辑墙与分类、歌单入口',
      icon: FideluneIconId.shelf,
    ),
    (
      key: 'settings',
      label: '设置',
      desc: '冷启动后直接停留在设置页',
      icon: FideluneIconId.settings,
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SuginaColors colors = context.sugina;
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();

    return _SettingsSubpageScaffold(
      title: '通用',
      scene: SuginaPageScene.utility,
      bottomReservedPadding: bottomReservedPadding,
      children: <Widget>[
        _SettingsSectionLabel(
          title: '冷启动默认首页',
          highlighted: highlightItemId == 'general.default_home_tab',
        ),
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(top: 6, bottom: 12),
          children: _tabs.map((item) {
            final bool selected = settings.defaultHomeTab == item.key;
            return _SettingsRadioRow(
              key: Key('general_home_tab_${item.key}'),
              icon: item.icon,
              title: item.label,
              subtitle: item.desc,
              selected: selected,
              onTap: () async {
                if (selected) return;
                await ref
                    .read(appServicesProvider)
                    .database
                    .setDefaultHomeTab(item.key);
                showToast(ref, '下次冷启动将默认进入「${item.label}」');
              },
            );
          }).toList(growable: false),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            '更改默认首页仅影响下次冷启动时的初始页面，不会立即切换当前标签页。',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.48,
            ),
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// 2. 播放与音频 (PlaybackAudioSettingsPage)
// ============================================================================

/// Reopen resume position + read-only Native Spec Priority policy card.
///
/// Strictly NO quality tiers, NO EQ, NO software volume controls.
class PlaybackAudioSettingsPage extends ConsumerWidget {
  const PlaybackAudioSettingsPage({
    super.key,
    this.highlightItemId,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final double bottomReservedPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SuginaColors colors = context.sugina;
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();

    Future<void> setResume(bool enabled) async {
      if (settings.resumeToPosition == enabled) return;
      await ref
          .read(appServicesProvider)
          .playbackController
          .setResumeToPositionEnabled(enabled);
      showToast(
        ref,
        enabled ? '重开时将定位至上次播放秒数（保持暂停）' : '重开时将定位至该曲开头（保持暂停）',
      );
    }

    return _SettingsSubpageScaffold(
      title: '播放与音频',
      scene: SuginaPageScene.utility,
      bottomReservedPadding: bottomReservedPadding,
      children: <Widget>[
        _SettingsSectionLabel(
          title: '重开时的播放位置',
          highlighted: highlightItemId == 'playback_audio.resume_position',
        ),
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(top: 6, bottom: 10),
          children: <Widget>[
            _SettingsRadioRow(
              key: const Key('playback_resume_start'),
              title: '从该曲开头',
              subtitle: '重新打开应用时回到上次曲目的 0:00（默认）',
              selected: !settings.resumeToPosition,
              onTap: () => unawaited(setResume(false)),
            ),
            _SettingsRadioRow(
              key: const Key('playback_resume_position'),
              title: '从上次播放秒数',
              subtitle: '恢复到上次保存的曲目播放进度',
              selected: settings.resumeToPosition,
              onTap: () => unawaited(setResume(true)),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 20),
          child: Text(
            '无论选择哪一项，重新打开 Fidelune 时均始终保持暂停状态，不会自动出声播放。',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.48,
            ),
          ),
        ),
        _SettingsSectionLabel(
          title: '原生规格优先（只读说明）',
          highlighted: highlightItemId == 'playback_audio.native_spec_policy',
        ),
        const SuginaCardGroup(
          padding: EdgeInsets.symmetric(horizontal: 15),
          margin: EdgeInsets.only(top: 6, bottom: 14),
          children: <Widget>[
            _PolicyInfoRow(
              icon: FideluneIconId.album,
              title: '原生采样率与位深优先保留',
              detail: '无损 PCM 曲目按原文件采样率与位深直通解码，不提供音质压缩档位。',
            ),
            _PolicyInfoRow(
              icon: FideluneIconId.signal,
              title: '应用内零主动重采样',
              detail: '播放链路不注入主动重采样、均衡器或 DSP 音效染色，保持原始波形纯净。',
            ),
            _PolicyInfoRow(
              icon: FideluneIconId.music,
              title: '零 PCM 软件音量衰减',
              detail: '应用内不进行 PCM 软件音量缩放，音量全程由 iOS 系统与外接音频硬件控制。',
            ),
            _PolicyInfoRow(
              icon: FideluneIconId.device,
              title: 'USB DAC 失配保护与蓝牙系统协商',
              detail: '外接 USB DAC 无法匹配曲目采样率时自动暂停保护；蓝牙输出遵循 iOS 系统链路协商。',
            ),
          ],
        ),
      ],
    );
  }
}

// ============================================================================
// 3. 资料库 (LibrarySettingsPage)
// ============================================================================

/// Recovery retention selector (7 / 30 / 90 / 180 days) + guidance to
/// `资料库 → 更多 → 纠错与恢复`.
class LibrarySettingsPage extends ConsumerStatefulWidget {
  const LibrarySettingsPage({
    super.key,
    this.highlightItemId,
    this.onOpenCorrectionRecovery,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final VoidCallback? onOpenCorrectionRecovery;
  final double bottomReservedPadding;

  @override
  ConsumerState<LibrarySettingsPage> createState() =>
      _LibrarySettingsPageState();
}

class _LibrarySettingsPageState extends ConsumerState<LibrarySettingsPage> {
  static const List<int> _retentionOptions = <int>[7, 30, 90, 180];

  bool _updating = false;
  String? _lastRecalcSummary;

  Future<void> _selectRetentionDays(int days) async {
    if (_updating) return;
    setState(() {
      _updating = true;
    });
    try {
      final AppServices services = ref.read(appServicesProvider);
      final RecoveryExpiryResult result = await services
          .correctionAndRecoveryService
          .updateRecoveryRetentionDays(days);
      if (!mounted) return;

      final String summary;
      if (result.deletedRecoveryRecords > 0 ||
          result.releasedCancelCustomRules > 0) {
        summary = '已更新为 $days 天并即时重算：'
            '清理过期恢复记录 ${result.deletedRecoveryRecords} 条'
            '${result.releasedCancelCustomRules > 0 ? '，释放已过期自定义专辑规则 ${result.releasedCancelCustomRules} 条' : ''}。';
      } else {
        summary = '已更新为 $days 天并即时重算：当前没有已超过新期限的恢复记录。';
      }
      setState(() {
        _lastRecalcSummary = summary;
      });
      showToast(ref, '恢复期限已设为 $days 天');
    } catch (e) {
      if (!mounted) return;
      showToast(ref, '更新恢复期限失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();

    return _SettingsSubpageScaffold(
      title: '资料库',
      scene: SuginaPageScene.utility,
      bottomReservedPadding: widget.bottomReservedPadding,
      children: <Widget>[
        _SettingsSectionLabel(
          title: '索引纠错恢复期限',
          highlighted: widget.highlightItemId == 'library.recovery_retention',
        ),
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(top: 6, bottom: 10),
          children: _retentionOptions.map((int days) {
            final bool selected = settings.recoveryRetentionDays == days;
            return _SettingsRadioRow(
              key: Key('library_retention_$days'),
              title: days == 30 ? '$days 天（默认）' : '$days 天',
              subtitle: '自移除或取消之日起保留 $days 天可恢复快照',
              selected: selected,
              enabled: !_updating,
              onTap: () => unawaited(_selectRetentionDays(days)),
            );
          }).toList(growable: false),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
          child: Text(
            '恢复期限始终从记录的删除时间起算。缩短期限后将立即按新天数重算，已超出期限的恢复记录会即时失效，但原生专辑的纠错拦截规则仍持续生效。',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.48,
            ),
          ),
        ),
        if (_lastRecalcSummary != null)
          SuginaCardGroup.single(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                FideluneIcon(
                  FideluneIconId.check,
                  size: 17,
                  color: colors.tone,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _lastRecalcSummary!,
                    style: SuginaTypography.small.copyWith(
                      color: colors.text,
                      height: 1.48,
                    ),
                  ),
                ),
              ],
            ),
          ),
        _SettingsSectionLabel(
          title: '专辑展示与纠错入口',
          highlighted:
              widget.highlightItemId == 'library.album_display_and_categories',
        ),
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          children: <Widget>[
            const _PolicyInfoRow(
              icon: FideluneIconId.category,
              title: '封面墙密度与多维分类',
              detail: '在「资料库」与「本地音乐」封面墙中双指捏合即可切换 2 / 3 / 5 列展示；'
                  '多维分类（人物与团体、风格）与歌单均在「资料库」顶部快捷入口管理。',
            ),
            GestureDetector(
              key: const Key('library_guidance_recovery_row'),
              onTap: () {
                if (widget.onOpenCorrectionRecovery != null) {
                  widget.onOpenCorrectionRecovery!();
                  return;
                }
                ref.read(currentTabProvider.notifier).setTab(2);
                Navigator.of(context).pop();
                showToast(ref, '请点右上角「更多 → 纠错与恢复」');
              },
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 13),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Container(
                      width: 31,
                      height: 31,
                      decoration: BoxDecoration(
                        color: colors.tint,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: FideluneIcon(
                        FideluneIconId.history,
                        size: 16,
                        color: colors.tone,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '资料库 → 更多 → 纠错与恢复',
                            style: SuginaTypography.cardTitle.copyWith(
                              color: colors.ink,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '前往查看重复专辑清理建议、限期恢复已移除专辑与已隐藏分类。',
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: FideluneIcon(
                        FideluneIconId.right,
                        size: 15,
                        color: colors.gold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ============================================================================
// 4. 文件与存储 (FilesStorageSettingsPage)
// ============================================================================

/// Storage guide, manual scan trigger + last scan summary, visual stacked
/// storage breakdown bar, cache limit slider (256 MB – 8 GB), and double-confirmed
/// rebuildable cache clear button.
class FilesStorageSettingsPage extends ConsumerStatefulWidget {
  const FilesStorageSettingsPage({
    super.key,
    this.highlightItemId,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final double bottomReservedPadding;

  @override
  ConsumerState<FilesStorageSettingsPage> createState() =>
      _FilesStorageSettingsPageState();
}

class _FilesStorageSettingsPageState
    extends ConsumerState<FilesStorageSettingsPage> {
  StorageBreakdownInfo? _breakdown;
  bool _loadingBreakdown = true;
  ScanRunRow? _latestScanRun;
  double? _draggingCacheLimitMb;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refreshStorageAndScanSummary());
    });
  }

  Future<void> _refreshStorageAndScanSummary() async {
    final AppServices services = ref.read(appServicesProvider);
    try {
      final StorageBreakdownInfo info =
          await services.platform.sandbox.measureStorageBreakdown();
      final Map<String, Object?>? runRow = await services.database
          .selectSingleOrNullMap(
        'SELECT * FROM scan_runs ORDER BY finished_at_ms DESC LIMIT 1;',
      );
      if (!mounted) return;
      setState(() {
        _breakdown = info;
        _latestScanRun = runRow == null ? null : ScanRunRow.fromMap(runRow);
        _loadingBreakdown = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingBreakdown = false;
      });
    }
  }

  Future<void> _triggerManualScan() async {
    final AppServices services = ref.read(appServicesProvider);
    final ScanSummary? summary =
        await services.scanner.triggerScan(ScanTrigger.manual);
    if (!mounted) return;
    await _refreshStorageAndScanSummary();
    if (!mounted) return;
    if (summary != null) {
      showToast(
        ref,
        '扫描完成：新增 ${summary.filesAdded}，变更 ${summary.filesModified}，缺失 ${summary.filesMissing}',
      );
    } else {
      showToast(ref, '扫描已结束');
    }
  }

  Future<void> _commitCacheLimitMb(int mb) async {
    final int clamped = mb.clamp(kMinCacheLimitMb, kMaxCacheLimitMb);
    final AppServices services = ref.read(appServicesProvider);
    await services.database.setCacheLimitMb(clamped);
    await services.artworkCacheManager.enforceCacheLimit();
    await _refreshStorageAndScanSummary();
    if (!mounted) return;
    showToast(ref, '缓存上限已调整为 ${_formatCacheLimitMb(clamped)}');
  }

  Future<void> _confirmAndClearCache() async {
    if (_clearingCache) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final SuginaColors colors = dialogContext.sugina;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.dialog),
              ),
              border: Border.all(color: colors.thread, width: 1),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    FideluneIcon(
                      FideluneIconId.trash,
                      size: 20,
                      color: colors.gold,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '确认一键清理缓存？',
                        style: SuginaTypography.subhead.copyWith(
                          fontSize: 17,
                          color: colors.text,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '此操作仅清理可自动重建的封面缩略图缓存与孤立临时作业文件。\n\n'
                  '绝不会删除以下任何个人数据：\n'
                  '• Documents/Music/ 中的原始音乐文件\n'
                  '• 曲库数据库、收藏、自定义歌单、自定义专辑\n'
                  '• 多维分类、限期恢复记录与手动导入的歌词',
                  style: SuginaTypography.small.copyWith(
                    fontSize: 13.5,
                    height: 1.52,
                    color: colors.mut,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: GestureDetector(
                        onTap: () => Navigator.of(dialogContext).pop(false),
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          height: 44,
                          decoration: BoxDecoration(
                            color: colors.glass,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            border: Border.all(color: colors.line),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '取消',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              color: colors.text,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GestureDetector(
                        key: const Key('confirm_clear_cache_button'),
                        onTap: () => Navigator.of(dialogContext).pop(true),
                        behavior: HitTestBehavior.opaque,
                        child: const SizedBox(
                          height: 44,
                          child: SuginaNightSurface(
                            borderRadius: BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            doubleGoldBorder: true,
                            child: Center(
                              child: Text(
                                '确认清理',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFFFFF8E9),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

    if (confirmed != true || !mounted) return;
    setState(() {
      _clearingCache = true;
    });
    try {
      final AppServices services = ref.read(appServicesProvider);
      final FileOpResult result = await services.artworkCacheManager
          .clearRebuildableCache(const <String>[]);
      await _refreshStorageAndScanSummary();
      if (!mounted) return;
      if (result.success) {
        showToast(ref, '可清理缓存已清空，原件与曲库数据完好保留');
      } else {
        showToast(ref, '清理缓存未完成：${result.detail ?? result.errorCode.name}');
      }
    } finally {
      if (mounted) {
        setState(() {
          _clearingCache = false;
        });
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  String _formatCacheLimitMb(int mb) {
    if (mb < 1024) return '$mb MB';
    final double gb = mb / 1024.0;
    return gb == gb.roundToDouble()
        ? '${gb.toInt()} GB'
        : '${gb.toStringAsFixed(1)} GB';
  }

  String _formatTimestamp(int ms) {
    if (ms <= 0) return '尚未扫描';
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final String m = dt.month.toString().padLeft(2, '0');
    final String d = dt.day.toString().padLeft(2, '0');
    final String hh = dt.hour.toString().padLeft(2, '0');
    final String mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d $hh:$mm';
  }

  String _phaseLabel(ScanPhase phase) {
    switch (phase) {
      case ScanPhase.idle:
        return '空闲';
      case ScanPhase.coalescing:
        return '准备扫描…';
      case ScanPhase.waitingForLock:
        return '等待文件锁…';
      case ScanPhase.enumerating:
        return '正在枚举目录…';
      case ScanPhase.matching:
        return '正在增量比对…';
      case ScanPhase.parsing:
        return '正在解析曲目元数据…';
      case ScanPhase.finalizing:
        return '正在更新曲库索引…';
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final AppServices services = ref.watch(appServicesProvider);
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();
    final ScanProgressState scanProgress =
        ref.watch(scanProgressProvider).asData?.value ??
            services.scanner.currentProgress;

    final int effectiveCacheLimitMb =
        (_draggingCacheLimitMb?.round() ?? settings.cacheLimitMb)
            .clamp(kMinCacheLimitMb, kMaxCacheLimitMb);

    final StorageBreakdownInfo? breakdown = _breakdown;
    final int musicBytes = breakdown?.musicBytes ?? 0;
    final int dbOrgBytes = breakdown?.databaseAndOrgBytes ?? 0;
    final int cacheBytes =
        (breakdown?.artworkCacheBytes ?? 0) + (breakdown?.tmpWorkBytes ?? 0);
    final int availBytes = breakdown?.availableDiskBytes ?? 0;
    final int totalAppBytes = musicBytes + dbOrgBytes + cacheBytes;

    final ScanSummary? liveSummary = scanProgress.lastSummary;
    final int lastFinishedMs =
        liveSummary?.finishedAtMs ?? _latestScanRun?.finishedAtMs ?? 0;
    final int lastAdded =
        liveSummary?.filesAdded ?? _latestScanRun?.filesAdded ?? 0;
    final int lastRebound =
        liveSummary?.filesRebound ?? _latestScanRun?.filesRebound ?? 0;
    final int lastModified =
        liveSummary?.filesModified ?? _latestScanRun?.filesModified ?? 0;
    final int lastMissing =
        liveSummary?.filesMissing ?? _latestScanRun?.filesMissing ?? 0;
    final int lastErrors =
        liveSummary?.errorsCount ?? _latestScanRun?.errorsCount ?? 0;

    return _SettingsSubpageScaffold(
      title: '文件与存储',
      scene: SuginaPageScene.utility,
      bottomReservedPadding: widget.bottomReservedPadding,
      children: <Widget>[
        // 1. Documents/Music/ storage guide
        _SettingsSectionLabel(
          title: '本地音乐目录',
          highlighted: widget.highlightItemId == 'files_storage.music_directory',
        ),
        SuginaCardGroup.single(
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 31,
                    height: 31,
                    decoration: BoxDecoration(
                      color: colors.tint,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: FideluneIcon(
                      FideluneIconId.folder,
                      size: 16,
                      color: colors.tone,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Documents/Music/',
                          style: SuginaTypography.cardTitle.copyWith(
                            color: colors.text,
                          ),
                        ),
                        Text(
                          '我的 iPhone → Fidelune → Music',
                          style: SuginaTypography.small.copyWith(
                            color: colors.tone,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '将无损专辑或音频文件夹通过 iOS「文件」App 放入上述目录即可识别。'
                'Fidelune 对原始音频保持只读，原件随时可独立拷贝或备份。',
                style: SuginaTypography.small.copyWith(
                  color: colors.mut,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 10),
              GestureDetector(
                onTap: () => unawaited(showSuginaImportGuideModal(context)),
                behavior: HitTestBehavior.opaque,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 38),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '查看完整导入说明',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: colors.tone,
                        ),
                      ),
                      const SizedBox(width: 4),
                      FideluneIcon(
                        FideluneIconId.right,
                        size: 14,
                        color: colors.gold,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // 2. Manual scan & last scan summary
        _SettingsSectionLabel(
          title: '增量扫描',
          highlighted: widget.highlightItemId == 'files_storage.manual_scan',
        ),
        SuginaCardGroup.single(
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          scanProgress.isScanning
                              ? _phaseLabel(scanProgress.phase)
                              : '上次扫描：${_formatTimestamp(lastFinishedMs)}',
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          scanProgress.isScanning
                              ? '已检查 ${scanProgress.inspectedCount} 项'
                                  '${scanProgress.totalToParse > 0 ? ' · 已解析 ${scanProgress.parsedCount}/${scanProgress.totalToParse}' : ''}'
                              : (lastFinishedMs > 0
                                  ? '新增 $lastAdded · 移动重绑 $lastRebound · 变更 $lastModified · 缺失 $lastMissing'
                                      '${lastErrors > 0 ? ' · 异常 $lastErrors' : ''}'
                                  : '尚未执行过本地目录扫描'),
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  GestureDetector(
                    key: const Key('files_storage_manual_scan_button'),
                    onTap: scanProgress.isScanning
                        ? null
                        : () => unawaited(_triggerManualScan()),
                    behavior: HitTestBehavior.opaque,
                    child: Opacity(
                      opacity: scanProgress.isScanning
                          ? SuginaMotion.disabledOpacity
                          : 1.0,
                      child: SuginaNightSurface(
                        borderRadius: const BorderRadius.all(
                          Radius.circular(SuginaRadii.primaryBtn),
                        ),
                        doubleGoldBorder: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 10,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (scanProgress.isScanning) ...<Widget>[
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFFFFF8E9),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Text(
                              scanProgress.isScanning ? '扫描中' : '立即扫描',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFFFFF8E9),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // 3. Visual stacked storage breakdown bar
        _SettingsSectionLabel(
          title: '存储空间分布',
          highlighted:
              widget.highlightItemId == 'files_storage.cache_limit_and_clear',
        ),
        SuginaCardGroup.single(
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          padding: const EdgeInsets.all(15),
          child: _loadingBreakdown
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.tone,
                      ),
                    ),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          '应用总占用',
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: colors.text,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _formatBytes(totalAppBytes),
                          style: SuginaTypography.cardTitle.copyWith(
                            color: colors.ink,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _StackedStorageBar(
                      musicBytes: musicBytes,
                      dbOrgBytes: dbOrgBytes,
                      cacheBytes: cacheBytes,
                    ),
                    const SizedBox(height: 14),
                    _StorageLegendRow(
                      color: colors.ink,
                      label: '原始音乐',
                      value: _formatBytes(musicBytes),
                    ),
                    const SizedBox(height: 8),
                    _StorageLegendRow(
                      color: colors.tone,
                      label: '曲库与组织数据',
                      value: _formatBytes(dbOrgBytes),
                    ),
                    const SizedBox(height: 8),
                    _StorageLegendRow(
                      color: colors.gold,
                      label: '可清理缓存',
                      value: _formatBytes(cacheBytes),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: SuginaRuleDivider(),
                    ),
                    Row(
                      children: <Widget>[
                        Text(
                          '设备可用空间',
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _formatBytes(availBytes),
                          style: SuginaTypography.small.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colors.text,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
        ),

        // 4. Cache capacity slider + One-click clear
        _SettingsSectionLabel(
          title: '可清理缓存管理',
          highlighted:
              widget.highlightItemId == 'files_storage.cache_limit_and_clear',
        ),
        SuginaCardGroup.single(
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '缓存容量上限',
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15,
                      color: colors.text,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _formatCacheLimitMb(effectiveCacheLimitMb),
                    key: const Key('files_storage_cache_limit_value'),
                    style: SuginaTypography.cardTitle.copyWith(
                      color: colors.tone,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: colors.tone,
                  inactiveTrackColor: colors.line,
                  thumbColor: colors.ink,
                  overlayColor: colors.tint.withValues(alpha: 0.35),
                ),
                child: Slider(
                  key: const Key('files_storage_cache_slider'),
                  value: effectiveCacheLimitMb.toDouble(),
                  min: kMinCacheLimitMb.toDouble(),
                  max: kMaxCacheLimitMb.toDouble(),
                  divisions: (kMaxCacheLimitMb - kMinCacheLimitMb) ~/ 256,
                  label: _formatCacheLimitMb(effectiveCacheLimitMb),
                  onChanged: (double value) {
                    setState(() {
                      _draggingCacheLimitMb = value;
                    });
                  },
                  onChangeEnd: (double value) {
                    final int targetMb = value.round();
                    setState(() {
                      _draggingCacheLimitMb = null;
                    });
                    unawaited(_commitCacheLimitMb(targetMb));
                  },
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text(
                    '256 MB',
                    style: SuginaTypography.small.copyWith(color: colors.mut),
                  ),
                  Text(
                    '8 GB',
                    style: SuginaTypography.small.copyWith(color: colors.mut),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const SuginaRuleDivider(),
              const SizedBox(height: 14),
              Text(
                '一键清理仅释放可重建的封面缩略图缓存与孤立临时文件，绝不会影响您的原始音乐、曲库索引、收藏、歌单、自定义专辑、分类、恢复记录或手动导入歌词。',
                style: SuginaTypography.small.copyWith(
                  color: colors.mut,
                  height: 1.48,
                ),
              ),
              const SizedBox(height: 14),
              GestureDetector(
                key: const Key('files_storage_clear_cache_button'),
                onTap: _clearingCache
                    ? null
                    : () => unawaited(_confirmAndClearCache()),
                behavior: HitTestBehavior.opaque,
                child: Opacity(
                  opacity: _clearingCache ? SuginaMotion.disabledOpacity : 1.0,
                  child: Container(
                    height: 45,
                    decoration: BoxDecoration(
                      color: colors.petal,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.primaryBtn),
                      ),
                      border: Border.all(color: colors.thread, width: 1),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _clearingCache ? '正在清理缓存…' : '一键清理缓存',
                      style: SuginaTypography.body.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.gold,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StackedStorageBar extends StatelessWidget {
  const _StackedStorageBar({
    required this.musicBytes,
    required this.dbOrgBytes,
    required this.cacheBytes,
  });

  final int musicBytes;
  final int dbOrgBytes;
  final int cacheBytes;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final int total = musicBytes + dbOrgBytes + cacheBytes;

    if (total <= 0) {
      return Container(
        height: 12,
        decoration: BoxDecoration(
          color: colors.soft,
          borderRadius: const BorderRadius.all(Radius.circular(6)),
          border: Border.all(color: colors.line, width: 0.7),
        ),
      );
    }

    int flexFor(int bytes) {
      if (bytes <= 0) return 0;
      return math.max(1, ((bytes / total) * 1000).round());
    }

    final int musicFlex = flexFor(musicBytes);
    final int dbFlex = flexFor(dbOrgBytes);
    final int cacheFlex = flexFor(cacheBytes);

    return ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(6)),
      child: SizedBox(
        height: 12,
        child: Row(
          children: <Widget>[
            if (musicFlex > 0)
              Expanded(flex: musicFlex, child: ColoredBox(color: colors.ink)),
            if (dbFlex > 0)
              Expanded(flex: dbFlex, child: ColoredBox(color: colors.tone)),
            if (cacheFlex > 0)
              Expanded(flex: cacheFlex, child: ColoredBox(color: colors.gold)),
          ],
        ),
      ),
    );
  }
}

class _StorageLegendRow extends StatelessWidget {
  const _StorageLegendRow({
    required this.color,
    required this.label,
    required this.value,
  });

  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Row(
      children: <Widget>[
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            label,
            style: SuginaTypography.small.copyWith(
              fontSize: 13.5,
              color: colors.text,
            ),
          ),
        ),
        Text(
          value,
          style: SuginaTypography.small.copyWith(
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            color: colors.mut,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// 5. 外观与交互 (AppearanceSettingsPage)
// ============================================================================

/// Display mode selector (`跟随系统` / `浅色` / `深色`) updating [themeModeProvider]
/// immediately + read-only Sugina V3.2 theme card.
class AppearanceSettingsPage extends ConsumerWidget {
  const AppearanceSettingsPage({
    super.key,
    this.highlightItemId,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final double bottomReservedPadding;

  static const List<({String mode, String title, String subtitle})> _modes =
      <({String mode, String title, String subtitle})>[
    (
      mode: 'system',
      title: '跟随系统',
      subtitle: '随 iOS 外观设置自动切换宣纸浅色与夜蓝深色',
    ),
    (
      mode: 'light',
      title: '浅色',
      subtitle: '始终使用和纸浅色画卷与墨蓝配色',
    ),
    (
      mode: 'dark',
      title: '深色',
      subtitle: '始终使用静谧夜空深色与鎏金配色',
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SuginaColors colors = context.sugina;
    final AppSettingsSnapshot settings =
        ref.watch(appSettingsProvider).asData?.value ??
            const AppSettingsSnapshot();

    return _SettingsSubpageScaffold(
      title: '外观与交互',
      scene: SuginaPageScene.utility,
      bottomReservedPadding: bottomReservedPadding,
      children: <Widget>[
        _SettingsSectionLabel(
          title: '显示模式',
          highlighted: highlightItemId == 'appearance.theme_mode',
        ),
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(top: 6, bottom: 20),
          children: _modes.map((item) {
            final bool selected = settings.themeMode == item.mode;
            return _SettingsRadioRow(
              key: Key('appearance_theme_mode_${item.mode}'),
              title: item.title,
              subtitle: item.subtitle,
              selected: selected,
              onTap: () async {
                if (selected) return;
                await ref
                    .read(appServicesProvider)
                    .database
                    .setThemeMode(item.mode);
              },
            );
          }).toList(growable: false),
        ),
        _SettingsSectionLabel(
          title: '界面主题（只读）',
          highlighted: highlightItemId == 'appearance.visual_theme',
        ),
        SuginaCardGroup.single(
          margin: const EdgeInsets.only(top: 6, bottom: 18),
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 31,
                    height: 31,
                    decoration: BoxDecoration(
                      color: colors.petal,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: FideluneIcon(
                      FideluneIconId.moon,
                      size: 16,
                      color: colors.gold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '界面主题：杉菜水姬艺术版 V3.2',
                      style: SuginaTypography.cardTitle.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '以水彩纸纹、晨雾与夜樱层次构筑的 Fidelune V1.0 专属视觉体系，兼顾日间通透与夜间沉浸听感。',
                style: SuginaTypography.small.copyWith(
                  color: colors.mut,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Color>[
                  colors.bg,
                  colors.ink,
                  colors.tone,
                  colors.gold,
                  colors.star,
                  colors.petal,
                ].map((Color swatch) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: swatch,
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.line, width: 1),
                      ),
                    ),
                  );
                }).toList(growable: false),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// 6. 关于 Fidelune (AboutFidelunePage)
// ============================================================================

/// About Fidelune page (`SuginaPageScene.about`).
class AboutFidelunePage extends ConsumerWidget {
  const AboutFidelunePage({
    super.key,
    this.highlightItemId,
    this.bottomReservedPadding = 112,
  });

  final String? highlightItemId;
  final double bottomReservedPadding;

  static const List<({String name, String license, String note})> _licenses =
      <({String name, String license, String note})>[
    (
      name: 'libmpv',
      license: 'LGPL-2.1-or-later',
      note: '高保真音频播放核心引擎',
    ),
    (
      name: 'FFmpeg',
      license: 'LGPL-2.1-or-later',
      note: '多格式无损与有损音频解封装与解码支持',
    ),
    (
      name: 'libFLAC 1.5.0',
      license: 'BSD-3-Clause',
      note: '原生 FLAC 无损音频编码与校验支持',
    ),
    (
      name: 'TagLib 2.3.2',
      license: 'MPL-1.1 / LGPL-2.1',
      note: '音频文件标签与内嵌封面只读探测',
    ),
    (
      name: 'uchardet 0.0.8',
      license: 'MPL-1.1',
      note: 'CUE 与外挂歌词文本字符集自动检测',
    ),
    (
      name: 'charset 2.0.1',
      license: 'Apache-2.0',
      note: '多编码字符集解码转换库',
    ),
    (
      name: 'Flutter / Drift / Riverpod',
      license: 'MIT / BSD-3-Clause',
      note: '跨层 UI 渲染、本地 SQLite 数据访问与响应式状态管理',
    ),
  ];

  void _copyToClipboard(WidgetRef ref, String text, String toastMessage) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    showToast(ref, toastMessage);
  }

  Future<void> _showOpenSourceLicensesSheet(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final SuginaColors colors = sheetContext.sugina;
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 48, 12, math.max(12.0, bottomInset)),
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.72,
          ),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.dialog),
            ),
            border: Border.all(color: colors.thread, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.shadow,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '开源软件许可',
                        style: SuginaTypography.subhead.copyWith(
                          color: colors.ink,
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(sheetContext).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: FideluneIcon(
                            FideluneIconId.close,
                            size: 18,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SuginaRuleDivider(horizontalInset: 16),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
                  itemCount: _licenses.length,
                  separatorBuilder: (BuildContext _, int _) => Divider(
                    height: 1,
                    color: colors.line,
                  ),
                  itemBuilder: (BuildContext ctx, int idx) {
                    final item = _licenses[idx];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  item.name,
                                  style: SuginaTypography.cardTitle.copyWith(
                                    color: colors.text,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.tint,
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(4),
                                  ),
                                ),
                                child: Text(
                                  item.license,
                                  style: SuginaTypography.small.copyWith(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: colors.tone,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item.note,
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showSupportDeveloperDialog(
    BuildContext context,
    WidgetRef ref,
  ) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        final SuginaColors colors = dialogContext.sugina;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.dialog),
              ),
              border: Border.all(color: colors.thread, width: 1),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const SuginaLunaMark(size: 26),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        '支持开发者',
                        style: SuginaTypography.subhead.copyWith(
                          fontSize: 18,
                          color: colors.text,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '感谢您使用 Fidelune。本应用为纯本地开源音乐播放器，不设任何打赏或付费通道。\n\n'
                  '如果您在使用中遇到播放兼容、CUE 解析、标签识别或交互建议，欢迎前往 GitHub 仓库提交 Issue，并附上当前版本与构建号以便快速定位。',
                  style: SuginaTypography.small.copyWith(
                    fontSize: 13.5,
                    height: 1.54,
                    color: colors.mut,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: colors.glass,
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    border: Border.all(color: colors.line),
                  ),
                  child: Text(
                    FideluneBuildInfo.fullVersionLabel,
                    textAlign: TextAlign.center,
                    style: SuginaTypography.small.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: GestureDetector(
                        onTap: () => Navigator.of(dialogContext).pop(),
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          height: 44,
                          decoration: BoxDecoration(
                            color: colors.glass,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            border: Border.all(color: colors.line),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '关闭',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 14.5,
                              color: colors.text,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: GestureDetector(
                        key: const Key('about_copy_version_button'),
                        onTap: () {
                          _copyToClipboard(
                            ref,
                            FideluneBuildInfo.fullVersionLabel,
                            '已复制版本与构建号',
                          );
                          Navigator.of(dialogContext).pop();
                        },
                        behavior: HitTestBehavior.opaque,
                        child: const SizedBox(
                          height: 44,
                          child: SuginaNightSurface(
                            borderRadius: BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                            doubleGoldBorder: true,
                            child: Center(
                              child: Text(
                                '复制版本与构建号',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFFFFF8E9),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SuginaColors colors = context.sugina;

    return _SettingsSubpageScaffold(
      title: '关于 Fidelune',
      scene: SuginaPageScene.about,
      bottomReservedPadding: bottomReservedPadding,
      children: <Widget>[
        const SizedBox(height: 10),
        Column(
          children: <Widget>[
            const SuginaLunaMark(size: 87),
            const SizedBox(height: 12),
            Text(
              'Fidelune',
              style: SuginaTypography.brandWordmark.copyWith(
                color: colors.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Fidelity + Lune',
              style: SuginaTypography.playerWordmark.copyWith(
                fontSize: 15,
                color: colors.gold,
              ),
            ),
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => _copyToClipboard(
                ref,
                FideluneBuildInfo.fullVersionLabel,
                '已复制版本与构建号',
              ),
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colors.glass,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SuginaRadii.pill),
                  ),
                  border: Border.all(color: colors.line),
                ),
                child: Text(
                  '版本 ${FideluneBuildInfo.version} · Build ${FideluneBuildInfo.buildNumber}',
                  style: SuginaTypography.small.copyWith(
                    fontSize: 12.5,
                    color: colors.tone,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),

        // Project overview + GitHub
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(bottom: 16),
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '项目简介',
                    style: SuginaTypography.cardTitle.copyWith(
                      color: colors.text,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Fidelune 是一款面向 iOS 的纯本地高保真无损音乐播放器，专注于原盘专辑归档、整轨 CUE 解析、原生规格优先播放与清晰克制的本地曲库整理体验。',
                    style: SuginaTypography.small.copyWith(
                      color: colors.mut,
                      height: 1.52,
                    ),
                  ),
                ],
              ),
            ),
            GestureDetector(
              key: const Key('about_github_row'),
              onTap: () => _copyToClipboard(
                ref,
                FideluneBuildInfo.githubUrl,
                '已复制 GitHub 仓库地址',
              ),
              behavior: HitTestBehavior.opaque,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'GitHub 开源仓库',
                              style: SuginaTypography.body.copyWith(
                                fontSize: 15,
                                color: colors.text,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              FideluneBuildInfo.githubUrl,
                              style: SuginaTypography.small.copyWith(
                                color: colors.tone,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '复制',
                        style: SuginaTypography.small.copyWith(
                          color: colors.gold,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),

        // Open-Source Licenses & Privacy
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          margin: const EdgeInsets.only(bottom: 18),
          children: <Widget>[
            GestureDetector(
              key: const Key('about_licenses_row'),
              onTap: () => unawaited(_showOpenSourceLicensesSheet(context)),
              behavior: HitTestBehavior.opaque,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '开源许可',
                              style: SuginaTypography.body.copyWith(
                                fontSize: 15,
                                color: colors.text,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'libmpv、FFmpeg、libFLAC、TagLib、uchardet、charset 等',
                              style: SuginaTypography.small.copyWith(
                                color: colors.mut,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FideluneIcon(
                        FideluneIconId.right,
                        size: 15,
                        color: colors.gold,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '隐私与本地数据说明',
                    style: SuginaTypography.cardTitle.copyWith(
                      color: colors.text,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Fidelune 无需账号登录，不上传任何曲库信息、播放历史或使用统计。'
                    '所有原始音频均保存在设备本地 Documents/Music/ 中，曲库数据库与组织数据仅存储在应用本地沙盒。',
                    style: SuginaTypography.small.copyWith(
                      color: colors.mut,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),

        // Subtle bottom text button: 支持开发者 (NO payment/donation)
        Center(
          child: GestureDetector(
            key: const Key('about_support_developer_button'),
            onTap: () => unawaited(_showSupportDeveloperDialog(context, ref)),
            behavior: HitTestBehavior.opaque,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 100),
              child: Center(
                widthFactor: 1,
                child: Text(
                  '支持开发者',
                  style: SuginaTypography.small.copyWith(
                    fontSize: 13.5,
                    color: colors.tone,
                    decoration: TextDecoration.underline,
                    decorationColor: colors.thread,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

// ============================================================================
// Shared Sugina Settings Subpage Chrome
// ============================================================================

class _SettingsSubpageScaffold extends StatelessWidget {
  const _SettingsSubpageScaffold({
    required this.title,
    required this.scene,
    required this.children,
    required this.bottomReservedPadding,
  });

  final String title;
  final SuginaPageScene scene;
  final List<Widget> children;
  final double bottomReservedPadding;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: scene,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: topInset + 6),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
              child: Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.back,
                          size: 21,
                          color: colors.ink,
                          semanticLabel: '返回',
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.subhead.copyWith(
                        color: colors.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 44, height: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 16),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  18,
                  14,
                  18,
                  bottomReservedPadding,
                ),
                children: children,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSectionLabel extends StatelessWidget {
  const _SettingsSectionLabel({
    required this.title,
    this.highlighted = false,
  });

  final String title;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 2),
      child: Text(
        title,
        style: SuginaTypography.small.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: highlighted ? colors.gold : colors.tone,
        ),
      ),
    );
  }
}

class _SettingsRadioRow extends StatelessWidget {
  const _SettingsRadioRow({
    required this.title,
    required this.selected,
    required this.onTap,
    super.key,
    this.subtitle,
    this.icon,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final FideluneIconId? icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: Semantics(
        button: true,
        selected: selected,
        label: title,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          behavior: HitTestBehavior.opaque,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Container(
                      width: 31,
                      height: 31,
                      decoration: BoxDecoration(
                        color: selected ? colors.petal : colors.tint,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: FideluneIcon(
                        icon!,
                        size: 16,
                        color: selected ? colors.gold : colors.tone,
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          title,
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w400,
                            color: selected ? colors.ink : colors.text,
                          ),
                        ),
                        if (subtitle != null &&
                            subtitle!.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (selected)
                    FideluneIcon(
                      FideluneIconId.check,
                      size: 18,
                      color: colors.gold,
                    )
                  else
                    const SizedBox(width: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PolicyInfoRow extends StatelessWidget {
  const _PolicyInfoRow({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final FideluneIconId icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 31,
            height: 31,
            decoration: BoxDecoration(
              color: colors.tint,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: FideluneIcon(icon, size: 16, color: colors.tone),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: SuginaTypography.cardTitle.copyWith(
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail,
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.48,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
