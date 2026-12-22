import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../domain/file_ops/file_management_service.dart';
import '../../domain/identity/path_and_identity.dart';
import '../../domain/library/correction_and_recovery_service.dart';
import '../../domain/library/library_service.dart';

const Set<String> _kLosslessCueCodecs = <String>{'wav', 'flac', 'alac'};

/// Formats a byte count into human-readable B / KB / MB / GB text.
String formatFileSizeBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Formats a millisecond duration as `m:ss`.
String formatTrackDurationMs(int durationMs) {
  if (durationMs <= 0) return '0:00';
  final int totalSec = (durationMs / 1000).floor();
  final int mins = totalSec ~/ 60;
  final int secs = totalSec % 60;
  return '$mins:${secs.toString().padLeft(2, '0')}';
}

/// Hierarchical folder picker modal scoped strictly inside `Documents/Music/`.
Future<String?> showMusicFolderPickerDialog(
  BuildContext context, {
  required LibraryService libraryService,
  required String title,
  String initialDirRelPath = '',
  String? forbiddenSubtreeRelPath,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => _MusicFolderPickerSheet(
      libraryService: libraryService,
      title: title,
      initialDirRelPath: initialDirRelPath,
      forbiddenSubtreeRelPath: forbiddenSubtreeRelPath,
    ),
  );
}

class _MusicFolderPickerSheet extends StatefulWidget {
  const _MusicFolderPickerSheet({
    required this.libraryService,
    required this.title,
    required this.initialDirRelPath,
    this.forbiddenSubtreeRelPath,
  });

  final LibraryService libraryService;
  final String title;
  final String initialDirRelPath;
  final String? forbiddenSubtreeRelPath;

  @override
  State<_MusicFolderPickerSheet> createState() =>
      _MusicFolderPickerSheetState();
}

class _MusicFolderPickerSheetState extends State<_MusicFolderPickerSheet> {
  late String _currentDir;
  List<MusicFolderEntry> _subfolders = const <MusicFolderEntry>[];
  bool _loading = true;
  final TextEditingController _newFolderCtrl = TextEditingController();
  bool _creatingNewSubfolder = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _currentDir =
        SafePathNormalizer.tryNormalize(widget.initialDirRelPath, allowRoot: true) ??
            '';
    unawaited(_loadDir(_currentDir));
  }

  @override
  void dispose() {
    _newFolderCtrl.dispose();
    super.dispose();
  }

  bool _isForbidden(String candidateRelPath) {
    final String? forbidden = widget.forbiddenSubtreeRelPath;
    if (forbidden == null || forbidden.isEmpty) return false;
    return candidateRelPath == forbidden ||
        SafePathNormalizer.isDescendantOf(candidateRelPath, forbidden);
  }

  Future<void> _loadDir(String dirRelPath) async {
    setState(() {
      _loading = true;
      _errorText = null;
    });
    final List<MusicFolderEntry> all =
        await widget.libraryService.listMusicFolder(dirRelPath);
    if (!mounted) return;
    setState(() {
      _currentDir = dirRelPath;
      _subfolders = all
          .where((MusicFolderEntry e) => e.isDirectory && !_isForbidden(e.relativePath))
          .toList(growable: false);
      _loading = false;
    });
  }

  void _navigateUp() {
    if (_currentDir.isEmpty) return;
    final String parent = SafePathNormalizer.parentFolder(_currentDir);
    unawaited(_loadDir(parent));
  }

  void _confirmSelection() {
    if (_creatingNewSubfolder && _newFolderCtrl.text.trim().isNotEmpty) {
      try {
        final String seg = SafePathNormalizer.validateSingleSegment(
          _newFolderCtrl.text.trim(),
        );
        final String joined = _currentDir.isEmpty ? seg : '$_currentDir/$seg';
        if (_isForbidden(joined)) {
          setState(() => _errorText = '不能选择原目录或其子目录。');
          return;
        }
        Navigator.of(context).pop(joined);
        return;
      } on SafePathException catch (e) {
        setState(() => _errorText = e.message);
        return;
      }
    }
    if (_isForbidden(_currentDir)) {
      setState(() => _errorText = '不能选择原目录或其子目录。');
      return;
    }
    Navigator.of(context).pop(_currentDir);
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom +
        MediaQuery.paddingOf(context).bottom;

    return Container(
      margin: EdgeInsets.fromLTRB(12, 48, 12, math.max(12.0, bottomInset)),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.72,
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
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    widget.title,
                    style: SuginaTypography.subhead.copyWith(color: colors.ink),
                  ),
                ),
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: <Widget>[
                if (_currentDir.isNotEmpty) ...<Widget>[
                  GestureDetector(
                    onTap: _navigateUp,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FideluneIcon(
                        FideluneIconId.back,
                        size: 16,
                        color: colors.tone,
                      ),
                    ),
                  ),
                ],
                Expanded(
                  child: Text(
                    _currentDir.isEmpty
                        ? 'Documents/Music/'
                        : 'Documents/Music/$_currentDir/',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.small.copyWith(
                      color: colors.tone,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SuginaRuleDivider(horizontalInset: 14),
          Flexible(
            child: _loading
                ? Padding(
                    padding: const EdgeInsets.all(28),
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
                : ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    children: <Widget>[
                      if (_subfolders.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Text(
                            '当前目录下没有更多子文件夹',
                            textAlign: TextAlign.center,
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                            ),
                          ),
                        )
                      else
                        ..._subfolders.map((MusicFolderEntry dir) {
                          return GestureDetector(
                            onTap: () => unawaited(_loadDir(dir.relativePath)),
                            behavior: HitTestBehavior.opaque,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 48),
                              child: Row(
                                children: <Widget>[
                                  FideluneIcon(
                                    FideluneIconId.folder,
                                    size: 19,
                                    color: colors.tone,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      dir.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: SuginaTypography.body.copyWith(
                                        fontSize: 15,
                                        color: colors.text,
                                      ),
                                    ),
                                  ),
                                  FideluneIcon(
                                    FideluneIconId.right,
                                    size: 15,
                                    color: colors.gold,
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                      const SizedBox(height: 6),
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _creatingNewSubfolder = !_creatingNewSubfolder;
                            _errorText = null;
                          });
                        },
                        behavior: HitTestBehavior.opaque,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Row(
                            children: <Widget>[
                              FideluneIcon(
                                FideluneIconId.plus,
                                size: 17,
                                color: colors.tone,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                _creatingNewSubfolder ? '收起新建子文件夹' : '在此新建子文件夹',
                                style: SuginaTypography.small.copyWith(
                                  fontSize: 14,
                                  color: colors.tone,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_creatingNewSubfolder) ...<Widget>[
                        const SizedBox(height: 6),
                        Container(
                          decoration: BoxDecoration(
                            color: colors.glass,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(8),
                            ),
                            border: Border.all(color: colors.line, width: 1),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: TextField(
                            controller: _newFolderCtrl,
                            style: SuginaTypography.body.copyWith(
                              fontSize: 14,
                              color: colors.text,
                            ),
                            decoration: InputDecoration(
                              border: InputBorder.none,
                              hintText: '输入新子文件夹名称',
                              hintStyle: SuginaTypography.small.copyWith(
                                color: colors.mut,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (_errorText != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          _errorText!,
                          style: SuginaTypography.small.copyWith(
                            color: colors.danger,
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            child: GestureDetector(
              onTap: _confirmSelection,
              behavior: HitTestBehavior.opaque,
              child: SuginaNightSurface(
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.primaryBtn),
                ),
                doubleGoldBorder: true,
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: Text(
                    '选择此目录',
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFFFFF8E9),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadedFileManagementState {
  const _LoadedFileManagementState({
    required this.file,
    required this.tracksOnFile,
    this.primaryTrack,
    this.nativeAlbum,
    this.albumActiveTracks = const <TrackWithFile>[],
    this.shareInfo,
    this.missingPreview,
  });

  final PhysicalFileRow file;
  final List<TrackRow> tracksOnFile;
  final TrackRow? primaryTrack;
  final AlbumRow? nativeAlbum;
  final List<TrackWithFile> albumActiveTracks;
  final WholeImageShareInfo? shareInfo;
  final MissingTrackCleanupPreview? missingPreview;

  bool get isCueWholeImage =>
      file.isCueImage || tracksOnFile.where((TrackRow t) => t.status == 'active').length > 1;

  bool get canMovePhysicalFile =>
      file.sourceType == 'local' &&
      (file.status == 'active' || file.status == 'corrupt_unreadable');

  bool get canRejoinNativeAlbum =>
      nativeAlbum != null &&
      nativeAlbum!.isNative &&
      (nativeAlbum!.status == 'removed_from_library' ||
          nativeAlbum!.status == 'suppressed_duplicate');

  bool get canShareOriginal => shareInfo != null;

  bool get canSplitCueLossless =>
      file.sourceType == 'local' &&
      file.isPlayableStatus &&
      file.isCueImage &&
      file.isLossless &&
      _kLosslessCueCodecs.contains(file.codec.toLowerCase()) &&
      tracksOnFile.any((TrackRow t) => t.status == 'active');

  bool get canMergeAlbumToCueLossless {
    if (nativeAlbum == null ||
        !nativeAlbum!.isNative ||
        nativeAlbum!.sourceType != 'local' ||
        nativeAlbum!.status != 'active') {
      return false;
    }
    if (albumActiveTracks.length < 2) return false;
    if (albumActiveTracks.any((TrackWithFile t) => t.file.isCueImage)) {
      return false;
    }
    final PhysicalFileRow first = albumActiveTracks.first.file;
    final String codecLower = first.codec.toLowerCase();
    if (!first.isLossless || !_kLosslessCueCodecs.contains(codecLower)) {
      return false;
    }
    return albumActiveTracks.every(
      (TrackWithFile t) =>
          t.file.isPlayableStatus &&
          t.file.isLossless &&
          t.file.codec.toLowerCase() == codecLower &&
          t.file.sampleRate == first.sampleRate &&
          t.file.bitDepth == first.bitDepth &&
          t.file.channels == first.channels,
    );
  }

  bool get isMissingFile => file.status == 'missing_file';

  bool get canDeleteOriginal =>
      file.sourceType == 'local' &&
      (file.status == 'active' || file.status == 'corrupt_unreadable');
}

/// Secondary File Management screen (`SuginaPageScene.utility`) for a track,
/// physical file, or native album.
///
/// Honors all Fidelune V1.0 safety boundaries (`UX_INTERACTION_SPEC.md` §文件管理与自设专辑,
/// audit 02 missing-index cleanup protection, audit 03 verified whole-image sharing,
/// and crash-journaled file/CUE operations).
class FileManagementPage extends StatefulWidget {
  const FileManagementPage({
    required this.database,
    required this.fileManagementService,
    required this.correctionService,
    required this.libraryService,
    super.key,
    this.trackId,
    this.fileId,
    this.albumId,
  }) : assert(
          trackId != null || fileId != null || albumId != null,
          'At least one of trackId, fileId, or albumId must be provided.',
        );

  final FideluneDatabase database;
  final FileManagementService fileManagementService;
  final CorrectionAndRecoveryService correctionService;
  final LibraryService libraryService;
  final String? trackId;
  final String? fileId;
  final String? albumId;

  @override
  State<FileManagementPage> createState() => _FileManagementPageState();
}

class _FileManagementPageState extends State<FileManagementPage> {
  _LoadedFileManagementState? _state;
  bool _loading = true;
  bool _busy = false;
  String? _statusBannerMessage;
  bool _statusBannerIsError = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    try {
      String? resolvedFileId = widget.fileId;
      String? resolvedTrackId = widget.trackId;
      String? resolvedAlbumId = widget.albumId;

      if (resolvedTrackId != null) {
        final Map<String, Object?>? tRow = await widget.database
            .selectSingleOrNullMap(
          'SELECT file_id, native_album_id FROM tracks WHERE track_id = ?;',
          <Object?>[resolvedTrackId],
        );
        if (tRow != null) {
          resolvedFileId ??= tRow['file_id'] as String?;
          resolvedAlbumId ??= tRow['native_album_id'] as String?;
        }
      }

      if (resolvedFileId == null && resolvedAlbumId != null) {
        final Map<String, Object?>? tRow = await widget.database
            .selectSingleOrNullMap(
          '''
SELECT track_id, file_id FROM tracks
WHERE native_album_id = ? AND status <> 'deleted_physical'
ORDER BY disc_number ASC, track_number ASC, track_id ASC
LIMIT 1;''',
          <Object?>[resolvedAlbumId],
        );
        if (tRow != null) {
          resolvedTrackId ??= tRow['track_id'] as String?;
          resolvedFileId = tRow['file_id'] as String?;
        }
      }

      if (resolvedFileId == null) {
        if (!mounted) return;
        setState(() {
          _state = null;
          _loading = false;
        });
        return;
      }

      final Map<String, Object?>? pfMap = await widget.database
          .selectSingleOrNullMap(
        'SELECT * FROM physical_files WHERE file_id = ?;',
        <Object?>[resolvedFileId],
      );
      if (pfMap == null) {
        if (!mounted) return;
        setState(() {
          _state = null;
          _loading = false;
        });
        return;
      }
      final PhysicalFileRow pf = PhysicalFileRow.fromMap(pfMap);

      final List<Map<String, Object?>> trackRows = await widget.database
          .selectMaps(
        '''
SELECT * FROM tracks
WHERE file_id = ? AND status <> 'deleted_physical'
ORDER BY disc_number ASC, track_number ASC, cue_track_no ASC, track_id ASC;''',
        <Object?>[pf.fileId],
      );
      final List<TrackRow> tracksOnFile =
          trackRows.map(TrackRow.fromMap).toList(growable: false);

      TrackRow? primaryTrack;
      if (resolvedTrackId != null) {
        for (final TrackRow t in tracksOnFile) {
          if (t.trackId == resolvedTrackId) {
            primaryTrack = t;
            break;
          }
        }
      }
      primaryTrack ??= tracksOnFile.isNotEmpty ? tracksOnFile.first : null;
      resolvedAlbumId ??= primaryTrack?.nativeAlbumId;

      AlbumRow? nativeAlbum;
      List<TrackWithFile> albumActiveTracks = const <TrackWithFile>[];
      if (resolvedAlbumId != null) {
        final Map<String, Object?>? aMap = await widget.database
            .selectSingleOrNullMap(
          'SELECT * FROM albums WHERE album_id = ?;',
          <Object?>[resolvedAlbumId],
        );
        if (aMap != null) {
          nativeAlbum = AlbumRow.fromMap(aMap);
          final AlbumDetailView? detail = await widget.libraryService
              .getAlbumDetail(
            nativeAlbum.albumId,
            entryMode: AlbumEntryMode.sources,
          );
          if (detail != null) {
            albumActiveTracks = detail.allActiveTracks;
          }
        }
      }

      WholeImageShareInfo? shareInfo;
      MissingTrackCleanupPreview? missingPreview;
      if (primaryTrack != null) {
        shareInfo = await widget.fileManagementService
            .getWholeImageShareInfo(primaryTrack.trackId);
        if (pf.status == 'missing_file') {
          missingPreview = await widget.fileManagementService
              .previewMissingTrackCleanup(primaryTrack.trackId);
        }
      }

      if (!mounted) return;
      setState(() {
        _state = _LoadedFileManagementState(
          file: pf,
          tracksOnFile: tracksOnFile,
          primaryTrack: primaryTrack,
          nativeAlbum: nativeAlbum,
          albumActiveTracks: albumActiveTracks,
          shareInfo: shareInfo,
          missingPreview: missingPreview,
        );
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _statusBannerMessage = '读取文件状态失败：$e';
        _statusBannerIsError = true;
      });
    }
  }

  void _showBanner(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusBannerMessage = message;
      _statusBannerIsError = isError;
    });
  }

  String _statusDisplayName(String status, AlbumRow? nativeAlbum) {
    if (nativeAlbum != null &&
        (nativeAlbum.status == 'removed_from_library' ||
            nativeAlbum.status == 'suppressed_duplicate')) {
      return '已从曲库移除（原件保留）';
    }
    switch (status) {
      case 'active':
        return '正常可用';
      case 'missing_file':
        return '原始文件缺失';
      case 'replaced_conflict':
        return '文件替换冲突';
      case 'removed_from_library':
        return '已从曲库移除';
      case 'corrupt_unreadable':
        return '损坏或无法读取';
      case 'deleted_physical':
        return '原件已删除';
      default:
        return status;
    }
  }

  Color _statusColor(SuginaColors colors, String status, AlbumRow? album) {
    if (album != null &&
        (album.status == 'removed_from_library' ||
            album.status == 'suppressed_duplicate')) {
      return colors.gold;
    }
    switch (status) {
      case 'active':
        return colors.tone;
      case 'missing_file':
      case 'replaced_conflict':
      case 'corrupt_unreadable':
      case 'deleted_physical':
        return colors.danger;
      default:
        return colors.mut;
    }
  }

  Future<bool> _showSuginaConfirmDialog({
    required String title,
    required Widget content,
    required String confirmLabel,
    String cancelLabel = '取消',
    bool isDanger = false,
  }) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x550D1B2B),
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
              border: Border.all(
                color: isDanger ? colors.danger : colors.thread,
                width: 1,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: colors.shadow,
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  title,
                  style: SuginaTypography.subhead.copyWith(
                    color: isDanger ? colors.danger : colors.ink,
                  ),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.52,
                  ),
                  child: SingleChildScrollView(child: content),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    GestureDetector(
                      onTap: () => Navigator.of(dialogContext).pop(false),
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 64,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Text(
                            cancelLabel,
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              color: colors.mut,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    GestureDetector(
                      onTap: () => Navigator.of(dialogContext).pop(true),
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 84,
                          minHeight: 44,
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: isDanger ? colors.danger : colors.ink,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.primaryBtn),
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            child: Center(
                              widthFactor: 1,
                              child: Text(
                                confirmLabel,
                                style: SuginaTypography.body.copyWith(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: isDanger
                                      ? const Color(0xFFFFF9E9)
                                      : colors.ivory,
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
    return confirmed ?? false;
  }

  // ---------------------------------------------------------------------------
  // Action 1: 移动物理文件
  // ---------------------------------------------------------------------------
  Future<void> _handleMovePhysicalFile(_LoadedFileManagementState st) async {
    if (_busy || !st.canMovePhysicalFile) return;
    final String currentDir = SafePathNormalizer.parentFolder(st.file.sourceUri);
    final String fileName = SafePathNormalizer.fileName(st.file.sourceUri);

    final String? targetDir = await showMusicFolderPickerDialog(
      context,
      libraryService: widget.libraryService,
      title: '选择目标文件夹',
      initialDirRelPath: currentDir,
    );
    if (targetDir == null || !mounted) return;

    final String dstRelPath =
        targetDir.isEmpty ? fileName : '$targetDir/$fileName';
    if (dstRelPath == st.file.sourceUri) {
      _showBanner('目标路径与当前路径一致，无需移动。');
      return;
    }

    final SuginaColors colors = context.sugina;
    final bool ok = await _showSuginaConfirmDialog(
      title: '确认移动物理文件',
      confirmLabel: '确认移动',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '将物理音频文件移动至：',
            style: SuginaTypography.small.copyWith(color: colors.mut),
          ),
          const SizedBox(height: 6),
          Text(
            'Documents/Music/$dstRelPath',
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: colors.text,
            ),
          ),
          if (st.file.isCueImage) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              '该文件为 CUE 整轨镜像，独占关联的 .cue 文件将一并移动并保持引用。',
              style: SuginaTypography.small.copyWith(color: colors.tone),
            ),
          ],
        ],
      ),
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    try {
      final FileMutationResult res =
          await widget.fileManagementService.movePhysicalFile(
        st.file.fileId,
        dstRelPath,
        moveExclusiveCue: true,
      );
      if (res.success) {
        _showBanner('已移动物理文件至 Documents/Music/$dstRelPath');
      } else {
        _showBanner(
          res.detail ?? '移动失败（${res.errorCode.name}）',
          isError: true,
        );
      }
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Action 2: 重新加入曲库 (index-only restore, NEVER restores old favorites)
  // ---------------------------------------------------------------------------
  Future<void> _handleRejoinLibrary(_LoadedFileManagementState st) async {
    final AlbumRow? album = st.nativeAlbum;
    if (_busy || !st.canRejoinNativeAlbum || album == null) return;
    final SuginaColors colors = context.sugina;

    final bool ok = await _showSuginaConfirmDialog(
      title: '重新加入曲库',
      confirmLabel: '确认重新加入',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '专辑：${album.titleDisplay}',
            style: SuginaTypography.body.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: colors.text,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '此操作仅解除纠错移除标记并恢复本地曲库索引，期限内外均不会还原旧的整张收藏或单曲收藏。如需连同旧收藏一并恢复，请前往「资料库 → 更多 → 纠错与恢复」。',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    try {
      final RejoinAlbumResult res = await widget.correctionService
          .rejoinNativeAlbumFromFileManagement(album.albumId);
      if (res.isSuccess) {
        _showBanner('已重新加入曲库（恢复索引 ${res.restoredTrackCount} 首，未还原旧收藏）');
      } else {
        _showBanner(res.detail ?? '重新加入曲库失败（${res.status.name}）', isError: true);
      }
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Action 3: 分享整轨原件（含 N 首） / 分享原件 (Audit 03)
  // ---------------------------------------------------------------------------
  Future<void> _handleShareOriginal(_LoadedFileManagementState st) async {
    final WholeImageShareInfo? info = st.shareInfo;
    if (_busy || info == null) return;
    final SuginaColors colors = context.sugina;

    final bool ok = await _showSuginaConfirmDialog(
      title: info.menuLabel,
      confirmLabel: '确认分享音频原件',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '文件名：${info.fileName}',
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: colors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '大小：${formatFileSizeBytes(info.fileSizeBytes)}',
            style: SuginaTypography.small.copyWith(color: colors.mut),
          ),
          const SizedBox(height: 10),
          Text(
            info.isCueImage
                ? '该音频为整轨文件，实际包含全部 ${info.activeTrackCount} 首曲目。确认后仅通过系统分享交付该物理音频文件，不附带 .cue 或其他文件。如需单独分享其中一首，请先执行「无损拆分 CUE 整轨」。'
                : '确认后将校验文件版本，并仅通过系统分享交付该物理音频原件，不附带其他文件。',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    try {
      final result = await widget.fileManagementService.shareTrackFileVerified(
        info.trackId,
        expectedInfo: info,
      );
      if (result.success) {
        _showBanner('已调起系统分享：${info.fileName}');
      } else {
        _showBanner(
          result.detail ?? '分享校验失败（${result.errorCode.name}），请刷新后重试。',
          isError: true,
        );
      }
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Action 4: 无损拆分 CUE 整轨 (1 -> N, double confirmation)
  // ---------------------------------------------------------------------------
  Future<void> _handleSplitCueLossless(_LoadedFileManagementState st) async {
    if (_busy || !st.canSplitCueLossless) return;
    final SuginaColors colors = context.sugina;
    final List<TrackRow> activeTracks = st.tracksOnFile
        .where((TrackRow t) => t.status == 'active')
        .toList(growable: false);
    final String targetDir =
        SafePathNormalizer.parentFolder(st.file.sourceUri);

    // Step 1: Preview every output track & warn about replacing old image.
    final bool step1 = await _showSuginaConfirmDialog(
      title: '无损拆分 CUE 整轨（1 → ${activeTracks.length}）',
      confirmLabel: '继续确认',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '将在目标目录按无损 PCM 校验拆分以下 ${activeTracks.length} 首独立分轨，并保留全部收藏、歌单、分类与歌词关联：',
            style: SuginaTypography.small.copyWith(
              color: colors.mut,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '输出目录：Documents/Music/${targetDir.isEmpty ? '' : '$targetDir/'}',
            style: SuginaTypography.small.copyWith(
              color: colors.tone,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          ...activeTracks.map(
            (TrackRow t) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '${t.cueTrackNo > 0 ? t.cueTrackNo.toString().padLeft(2, '0') : '--'} · ${t.titleRaw}（${formatTrackDurationMs(t.durationMs)}）',
                style: SuginaTypography.small.copyWith(color: colors.text),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '警告：拆分且无损校验通过后，原整轨镜像文件将被替换为独立分轨文件。若存在引用不清或校验不通过，将自动回滚并保留原件。',
            style: SuginaTypography.small.copyWith(
              color: colors.danger,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
    if (!step1 || !mounted) return;

    // Step 2: Explicit double confirmation.
    final bool step2 = await _showSuginaConfirmDialog(
      title: '二次确认：开始无损拆分',
      confirmLabel: '确认执行无损拆分',
      isDanger: true,
      content: Text(
        '确认将「${SafePathNormalizer.fileName(st.file.sourceUri)}」无损拆分为 ${activeTracks.length} 个独立音频文件并替换原整轨镜像？',
        style: SuginaTypography.body.copyWith(
          fontSize: 14,
          color: colors.text,
          height: 1.5,
        ),
      ),
    );
    if (!step2 || !mounted) return;

    setState(() => _busy = true);
    try {
      final CueTransformOperationResult res =
          await widget.fileManagementService.splitCueImageLossless(
        st.file.fileId,
        targetDirRel: targetDir,
      );
      if (res.success) {
        _showBanner(
          '无损拆分完成：已生成 ${res.outputRelPaths.length} 个分轨文件并保留原组织关系。',
        );
      } else {
        _showBanner(
          res.detail ?? '无损拆分未执行，已保留原件（${res.errorCode.name}）。',
          isError: true,
        );
      }
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Action 5: 无损合并为 CUE 整轨 (N -> 1, double confirmation)
  // ---------------------------------------------------------------------------
  Future<void> _handleMergeAlbumToCue(_LoadedFileManagementState st) async {
    final AlbumRow? album = st.nativeAlbum;
    if (_busy || !st.canMergeAlbumToCueLossless || album == null) return;
    final SuginaColors colors = context.sugina;
    final String defaultBase =
        album.titleDisplay.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_').trim();
    final TextEditingController baseNameCtrl = TextEditingController(
      text: defaultBase.isEmpty ? 'Album_Image' : defaultBase,
    );

    try {
      // Step 1: Preview all source tracks & base filename.
      final bool step1 = await _showSuginaConfirmDialog(
        title: '无损合并为 CUE 整轨（${st.albumActiveTracks.length} → 1）',
        confirmLabel: '继续确认',
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '以下 ${st.albumActiveTracks.length} 首无损曲目将按碟号与曲号合并为一个整轨镜像与 .cue 索引文件，并保留所有收藏、歌单与分类关系：',
              style: SuginaTypography.small.copyWith(
                color: colors.mut,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: colors.glass,
                borderRadius: const BorderRadius.all(Radius.circular(8)),
                border: Border.all(color: colors.line, width: 1),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: TextField(
                controller: baseNameCtrl,
                style: SuginaTypography.body.copyWith(
                  fontSize: 14,
                  color: colors.text,
                ),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  labelText: '输出整轨文件名（不含扩展名）',
                  labelStyle: SuginaTypography.small.copyWith(
                    color: colors.mut,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            ...st.albumActiveTracks.map(
              (TrackWithFile t) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '${t.track.trackNumber > 0 ? t.track.trackNumber.toString().padLeft(2, '0') : '--'} · ${t.track.titleRaw}（${formatTrackDurationMs(t.track.durationMs)}）',
                  style: SuginaTypography.small.copyWith(color: colors.text),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '警告：合并且无损校验通过后，原分轨音频文件将被替换为单一整轨镜像与 .cue 文件。',
              style: SuginaTypography.small.copyWith(
                color: colors.danger,
                height: 1.45,
              ),
            ),
          ],
        ),
      );
      if (!step1 || !mounted) return;

      final String targetBase = baseNameCtrl.text.trim();
      if (targetBase.isEmpty) {
        _showBanner('请输入有效的输出整轨文件名。', isError: true);
        return;
      }

      // Step 2: Explicit double confirmation.
      final bool step2 = await _showSuginaConfirmDialog(
        title: '二次确认：开始无损合并',
        confirmLabel: '确认执行无损合并',
        isDanger: true,
        content: Text(
          '确认将「${album.titleDisplay}」的全部 ${st.albumActiveTracks.length} 首无损曲目合并为整轨镜像「$targetBase」并替换原分轨文件？',
          style: SuginaTypography.body.copyWith(
            fontSize: 14,
            color: colors.text,
            height: 1.5,
          ),
        ),
      );
      if (!step2 || !mounted) return;

      setState(() => _busy = true);
      try {
        final CueTransformOperationResult res =
            await widget.fileManagementService.mergeAlbumToCueLossless(
          album.albumId,
          targetBaseName: targetBase,
        );
        if (res.success) {
          _showBanner(
            '无损合并完成：已生成整轨镜像及 CUE 文件（${res.reboundTrackIds.length} 首曲目已无损重绑）。',
          );
        } else {
          _showBanner(
            res.detail ?? '无损合并未执行，已保留原分轨文件（${res.errorCode.name}）。',
            isError: true,
          );
        }
        await _reload();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    } finally {
      baseNameCtrl.dispose();
    }
  }

  // ---------------------------------------------------------------------------
  // Action 6: 清理缺失索引 (Audit 02: full impact preview + protection blocker + double confirm)
  // ---------------------------------------------------------------------------
  Future<void> _handleCleanupMissingIndex(_LoadedFileManagementState st) async {
    final TrackRow? track = st.primaryTrack;
    if (_busy || !st.isMissingFile || track == null) return;

    setState(() => _busy = true);
    MissingTrackCleanupPreview? preview;
    try {
      preview = await widget.fileManagementService
          .previewMissingTrackCleanup(track.trackId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    if (preview == null) {
      _showBanner('找不到该缺失曲目的索引记录，已刷新页面。', isError: true);
      await _reload();
      return;
    }

    final SuginaColors colors = context.sugina;

    // Case A: Protected or ineligible -> explain blocker clearly & stop.
    if (!preview.canCommit) {
      await showDialog<void>(
        context: context,
        barrierColor: const Color(0x550D1B2B),
        builder: (BuildContext dialogContext) {
          return Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(horizontal: 24),
            child: Container(
              decoration: BoxDecoration(
                gradient: colors.cardstockGradient,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.dialog),
                ),
                border: Border.all(color: colors.gold, width: 1),
              ),
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '当前受保护，无法清理缺失索引',
                    style: SuginaTypography.subhead.copyWith(color: colors.ink),
                  ),
                  const SizedBox(height: 10),
                  if (preview!.ineligibleReason != null)
                    Text(
                      preview.ineligibleReason!,
                      style: SuginaTypography.small.copyWith(
                        color: colors.danger,
                        height: 1.5,
                      ),
                    ),
                  if (preview.protectionReasons.isNotEmpty) ...<Widget>[
                    Text(
                      '为防止误删受保护的收藏或限期恢复锚点，以下关系正在保护该缺失记录：',
                      style: SuginaTypography.small.copyWith(
                        color: colors.mut,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...preview.protectionReasons.map(
                      (MissingCleanupProtectionReason r) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: colors.soft,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(8),
                            ),
                            border: Border.all(color: colors.line, width: 1),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '${_protectionKindLabel(r.kind)} · ${r.displayName}',
                                style: SuginaTypography.small.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: colors.text,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                r.detail,
                                style: SuginaTypography.small.copyWith(
                                  fontSize: 12,
                                  color: colors.mut,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: GestureDetector(
                      onTap: () => Navigator.of(dialogContext).pop(),
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 64,
                          minHeight: 44,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            '我知道了',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
      return;
    }

    // Case B: Eligible & unprotected -> Step 1 complete impact audit dialog.
    final bool step1 = await _showSuginaConfirmDialog(
      title: '清理缺失索引（影响范围预览）',
      confirmLabel: '继续二次确认',
      isDanger: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '曲目：${preview.trackTitle.isNotEmpty ? preview.trackTitle : preview.sourceUri}',
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: colors.text,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '将永久移除此缺失曲目的本地索引及以下全部关联记录（不可撤销，不会触碰磁盘文件）：',
            style: SuginaTypography.small.copyWith(
              color: colors.danger,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 10),
          _ImpactBullet(
            label: '单曲收藏',
            value: preview.isSingleTrackFavorited ? '将被移出「收藏」' : '无影响',
          ),
          _ImpactBullet(
            label: '受影响普通歌单（${preview.ordinaryPlaylists.length}）',
            value: preview.ordinaryPlaylists.isEmpty
                ? '无'
                : preview.ordinaryPlaylists
                    .map((MissingCleanupPlaylistImpact p) => p.playlistName)
                    .join('、'),
          ),
          _ImpactBullet(
            label: '受影响分类（${preview.categories.length}）',
            value: preview.categories.isEmpty
                ? '无'
                : preview.categories
                    .map((MissingCleanupCategoryImpact c) => c.nameDisplay)
                    .join('、'),
          ),
          _ImpactBullet(
            label: '播放历史记录',
            value: '${preview.playHistoryCount} 条将被移除',
          ),
          _ImpactBullet(
            label: '当前播放上下文位置',
            value: preview.playbackContextPositions.isEmpty
                ? '无'
                : '位置 ${preview.playbackContextPositions.join(', ')}'
                    '${preview.hitsCurrentPlaybackCursor ? '（含当前游标）' : ''}',
          ),
          _ImpactBullet(
            label: '备份恢复占位灰行',
            value: preview.isBackupPlaceholderGrayRow ? '是（将一并清理占位记录）' : '否',
          ),
          if (preview.hasTrackLyrics)
            const _ImpactBullet(
              label: '关联歌词记录',
              value: '将一并清除关联',
            ),
        ],
      ),
    );
    if (!step1 || !mounted) return;

    // Step 2: Explicit double confirmation.
    final bool step2 = await _showSuginaConfirmDialog(
      title: '二次确认：永久清理缺失索引',
      confirmLabel: '确认清理索引',
      isDanger: true,
      content: Text(
        '确认永久清理「${preview.trackTitle.isNotEmpty ? preview.trackTitle : preview.sourceUri}」的缺失索引与上述全部关联记录？此操作不可撤销。',
        style: SuginaTypography.body.copyWith(
          fontSize: 14,
          color: colors.text,
          height: 1.5,
        ),
      ),
    );
    if (!step2 || !mounted) return;

    setState(() => _busy = true);
    try {
      final MissingTrackCleanupResult res = await widget.fileManagementService
          .commitMissingTrackCleanup(preview);
      if (res.isSuccess) {
        _showBanner('已清理缺失索引及关联记录。');
      } else {
        _showBanner(
          res.detail ?? '清理未执行（${res.status.name}），状态已刷新。',
          isError: true,
        );
      }
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _protectionKindLabel(MissingCleanupProtectionKind kind) {
    switch (kind) {
      case MissingCleanupProtectionKind.activeWholeAlbumFavorite:
        return '整张专辑收藏保护';
      case MissingCleanupProtectionKind.unexpiredRecoverySnapshot:
        return '未过期恢复快照保护';
      case MissingCleanupProtectionKind.pendingAlbumFavoriteAnchor:
        return '待核对整张备份收藏保护';
      case MissingCleanupProtectionKind.unableToVerifyProtection:
        return '保护状态校验失败';
    }
  }

  // ---------------------------------------------------------------------------
  // Action 7: 删除原始文件 (Prominent --danger warning + explicit double confirmation)
  // ---------------------------------------------------------------------------
  Future<void> _handleDeleteOriginalFile(_LoadedFileManagementState st) async {
    if (_busy || !st.canDeleteOriginal) return;
    final SuginaColors colors = context.sugina;
    final String fileName = SafePathNormalizer.fileName(st.file.sourceUri);
    final int affectedTrackCount = st.tracksOnFile.length;

    // Step 1: Prominent red warning listing file & affected tracks.
    final bool step1 = await _showSuginaConfirmDialog(
      title: '警告：永久删除原始音频文件',
      confirmLabel: '继续二次确认',
      isDanger: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '此操作会从设备存储中永久删除原始音频文件，无法撤销，且不会进入「纠错与恢复」列表！',
            style: SuginaTypography.body.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: colors.danger,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '物理路径：Documents/Music/${st.file.sourceUri}',
            style: SuginaTypography.small.copyWith(color: colors.text),
          ),
          Text(
            '文件大小：${formatFileSizeBytes(st.file.fileSizeBytes)}',
            style: SuginaTypography.small.copyWith(color: colors.mut),
          ),
          if (st.isCueWholeImage) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              '注意：该文件为 CUE 整轨镜像，删除将同时移除该整轨涵盖的全部 $affectedTrackCount 首曲目及所有收藏/专辑/歌单条目！若只需删除其中一首，请先执行「无损拆分 CUE 整轨」。',
              style: SuginaTypography.small.copyWith(
                color: colors.danger,
                height: 1.45,
              ),
            ),
          ] else ...<Widget>[
            const SizedBox(height: 8),
            Text(
              '删除后，对应曲目将立即从资料库、收藏、常规专辑与歌单中永久消失。',
              style: SuginaTypography.small.copyWith(
                color: colors.mut,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
    if (!step1 || !mounted) return;

    // Step 2: Explicit double confirmation stating disk file permanent deletion.
    final bool step2 = await _showSuginaConfirmDialog(
      title: '最终确认：永久删除磁盘原件',
      confirmLabel: '永久删除原件',
      isDanger: true,
      content: Text(
        '确认永久删除磁盘上的原始音频文件「$fileName」？\n\n文件一经删除将无法通过 Fidelune 恢复，请确认已做好备份。',
        style: SuginaTypography.body.copyWith(
          fontSize: 14,
          color: colors.text,
          height: 1.55,
        ),
      ),
    );
    if (!step2 || !mounted) return;

    setState(() => _busy = true);
    try {
      final FileMutationResult res = await widget.fileManagementService
          .deletePhysicalFileExplicit(
        st.file.fileId,
        deleteExclusiveCue: st.file.isCueImage,
      );
      if (res.success) {
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } else {
        _showBanner(
          res.detail ?? '删除原件失败（${res.errorCode.name}），原件未被删除。',
          isError: true,
        );
        await _reload();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: topInset),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () => Navigator.of(context).maybePop(),
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.back,
                          size: 22,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        '文件管理',
                        style: SuginaTypography.subhead.copyWith(
                          color: colors.text,
                        ),
                      ),
                    ),
                  ),
                  if (_busy)
                    const SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 24),
            if (_statusBannerMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: _statusBannerIsError
                        ? colors.danger.withValues(alpha: 0.12)
                        : colors.tint,
                    borderRadius: const BorderRadius.all(Radius.circular(9)),
                    border: Border.all(
                      color:
                          _statusBannerIsError ? colors.danger : colors.thread,
                      width: 1,
                    ),
                  ),
                  child: Text(
                    _statusBannerMessage!,
                    style: SuginaTypography.small.copyWith(
                      color:
                          _statusBannerIsError ? colors.danger : colors.text,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _loading
                  ? Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.tone,
                        ),
                      ),
                    )
                  : _state == null
                      ? const Center(
                          child: SuginaEmptyState(
                            icon: FideluneIconId.folder,
                            title: '未找到文件记录',
                            message: '该文件可能已被删除或移除。',
                          ),
                        )
                      : _buildBody(colors, _state!, bottomInset),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    SuginaColors colors,
    _LoadedFileManagementState st,
    double bottomInset,
  ) {
    final PhysicalFileRow pf = st.file;
    final Color statusCol = _statusColor(colors, pf.status, st.nativeAlbum);
    final String statusLabel = _statusDisplayName(pf.status, st.nativeAlbum);

    final List<Widget> standardActions = <Widget>[];

    if (st.canMovePhysicalFile) {
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.folder,
          title: '移动物理文件',
          subtitle: st.file.isCueImage
              ? '在 Documents/Music/ 内更改路径，独占 CUE 文件将同步移动。'
              : '在 Documents/Music/ 内更改物理路径，可靠关联时保留组织关系。',
          onTap: () => unawaited(_handleMovePhysicalFile(st)),
        ),
      );
    }

    if (st.canRejoinNativeAlbum) {
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.plus,
          title: '重新加入曲库',
          subtitle: '仅恢复本地曲库索引，期限内外均不还原旧整张或单曲收藏。',
          onTap: () => unawaited(_handleRejoinLibrary(st)),
        ),
      );
    }

    if (st.canShareOriginal) {
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.share,
          title: st.shareInfo!.menuLabel,
          subtitle: st.shareInfo!.isCueImage
              ? '经版本校验后通过 iOS 原生分享交付整轨音频原件（不附带其他文件）。'
              : '经版本校验后通过 iOS 原生分享交付物理音频原件。',
          onTap: () => unawaited(_handleShareOriginal(st)),
        ),
      );
    }

    if (st.canSplitCueLossless) {
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.music,
          title: '无损拆分 CUE 整轨',
          subtitle:
              '将当前 ${pf.codec.toUpperCase()} 整轨无损拆分为 ${st.tracksOnFile.where((TrackRow t) => t.status == 'active').length} 个独立分轨，保留全部收藏与歌单。',
          onTap: () => unawaited(_handleSplitCueLossless(st)),
        ),
      );
    }

    if (st.canMergeAlbumToCueLossless) {
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.album,
          title: '无损合并为 CUE 整轨',
          subtitle:
              '将本专辑 ${st.albumActiveTracks.length} 首同规格无损分轨合并为单一整轨镜像与 .cue 文件。',
          onTap: () => unawaited(_handleMergeAlbumToCue(st)),
        ),
      );
    }

    if (st.isMissingFile && st.primaryTrack != null) {
      final bool isProtected = st.missingPreview?.isProtected ?? false;
      standardActions.add(
        _FileActionRow(
          icon: FideluneIconId.trash,
          title: '清理缺失索引',
          subtitle: isProtected
              ? '当前受整张收藏、未过期恢复快照或待核备份保护，点按查看阻止原因。'
              : '查看所有受影响的收藏、歌单、分类、历史与播放位置，经二次确认后清理。',
          isDanger: !isProtected,
          onTap: () => unawaited(_handleCleanupMissingIndex(st)),
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 14, 20, bottomInset + 36),
      children: <Widget>[
        // Summary card: path, size, status, CUE image info
        SuginaCardGroup(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
          margin: const EdgeInsets.only(bottom: 16),
          showDividers: false,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    SafePathNormalizer.fileName(pf.sourceUri),
                    style: SuginaTypography.subhead.copyWith(
                      fontSize: 17,
                      color: colors.text,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: statusCol.withValues(alpha: 0.14),
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.pill),
                    ),
                    border: Border.all(color: statusCol, width: 1),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    child: Text(
                      statusLabel,
                      style: SuginaTypography.small.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: statusCol,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _MetaInfoLine(
              label: '物理路径',
              value: 'Documents/Music/${pf.sourceUri}',
            ),
            const SizedBox(height: 6),
            _MetaInfoLine(
              label: '文件大小',
              value: formatFileSizeBytes(pf.fileSizeBytes),
            ),
            const SizedBox(height: 6),
            _MetaInfoLine(
              label: '音频规格',
              value: _formatAudioSpec(pf),
            ),
            const SizedBox(height: 6),
            _MetaInfoLine(
              label: 'CUE 整轨状态',
              value: pf.isCueImage
                  ? '整轨镜像（含 ${st.tracksOnFile.length} 首曲目）'
                      '${pf.cueRelativePath != null ? '\nCUE: ${pf.cueRelativePath}' : ''}'
                  : '单轨独立文件',
            ),
          ],
        ),

        if (standardActions.isNotEmpty) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 4),
            child: Text(
              '文件与索引操作',
              style: SuginaTypography.small.copyWith(
                fontSize: 14,
                color: colors.tone,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          SuginaCardGroup(
            padding: EdgeInsets.zero,
            margin: const EdgeInsets.only(top: 4, bottom: 18),
            children: standardActions,
          ),
        ],

        // Prominent --danger section for permanent physical file deletion
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 4),
          child: Text(
            '危险操作',
            style: SuginaTypography.small.copyWith(
              fontSize: 14,
              color: colors.danger,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        SuginaCardGroup(
          padding: EdgeInsets.zero,
          margin: const EdgeInsets.only(top: 4, bottom: 12),
          children: <Widget>[
            _FileActionRow(
              icon: FideluneIconId.trash,
              title: st.isCueWholeImage
                  ? '删除原始整轨文件（含 ${st.tracksOnFile.length} 首）'
                  : '删除原始文件',
              subtitle: st.canDeleteOriginal
                  ? '将从设备磁盘永久删除原始音频文件，并同步清除所有专辑、收藏及歌单条目，无法撤销。'
                  : '当前文件状态（$statusLabel）禁止执行磁盘删除操作。',
              isDanger: true,
              enabled: st.canDeleteOriginal,
              onTap: () => unawaited(_handleDeleteOriginalFile(st)),
            ),
          ],
        ),
        Text(
          '收藏、逻辑组织与文件管理彼此独立。仅当您在上方明确确认后，Fidelune 才会对 Documents/Music/ 中的物理文件执行移动、无损转换或删除。',
          style: SuginaTypography.small.copyWith(
            color: colors.mut,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  String _formatAudioSpec(PhysicalFileRow pf) {
    final List<String> parts = <String>[pf.codec.toUpperCase()];
    if (pf.bitDepth != null && pf.bitDepth! > 0) {
      parts.add('${pf.bitDepth}-bit');
    }
    if (pf.sampleRate > 0) {
      final double khz = pf.sampleRate / 1000.0;
      parts.add(
        khz == khz.roundToDouble()
            ? '${khz.toInt()} kHz'
            : '${khz.toStringAsFixed(1)} kHz',
      );
    }
    if (pf.channels > 0) {
      parts.add('${pf.channels}ch');
    }
    if (pf.bitrateKbps != null && pf.bitrateKbps! > 0) {
      parts.add('${pf.bitrateKbps} kbps');
    }
    return parts.join(' · ');
  }
}

class _MetaInfoLine extends StatelessWidget {
  const _MetaInfoLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 92,
          child: Text(
            label,
            style: SuginaTypography.small.copyWith(color: colors.mut),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: SuginaTypography.small.copyWith(
              color: colors.text,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}

class _ImpactBullet extends StatelessWidget {
  const _ImpactBullet({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '• ',
            style: SuginaTypography.small.copyWith(color: colors.gold),
          ),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: SuginaTypography.small.copyWith(
                  color: colors.text,
                  height: 1.4,
                ),
                children: <TextSpan>[
                  TextSpan(
                    text: '$label：',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: value),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FileActionRow extends StatelessWidget {
  const _FileActionRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.isDanger = false,
    this.enabled = true,
  });

  final FideluneIconId icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool isDanger;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final Color accent = isDanger ? colors.danger : colors.tone;
    final Color titleColor = isDanger ? colors.danger : colors.text;

    return Opacity(
      opacity: enabled ? 1.0 : SuginaMotion.disabledOpacity,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
            child: Row(
              children: <Widget>[
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: isDanger
                        ? colors.danger.withValues(alpha: 0.12)
                        : colors.tint,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: FideluneIcon(icon, size: 17, color: accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: titleColor,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FideluneIcon(
                  FideluneIconId.right,
                  size: 16,
                  color: isDanger
                      ? colors.danger.withValues(alpha: 0.75)
                      : colors.gold.withValues(alpha: 0.75),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
