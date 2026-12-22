import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../domain/cache/artwork_cache_manager.dart';
import '../../domain/log_parser/rip_log_parser.dart';
import '../../platform/platform_models.dart';
import '../shared/artwork_widget.dart';
import '../shared/track_row.dart';

/// Formats a byte count into a clean human-readable string (`B`, `KB`, `MB`, `GB`).
String formatFileSizeBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Formats a sample rate in Hz (e.g. `44100 -> 44.1 kHz`, `96000 -> 96 kHz`).
String formatSampleRateHz(int sampleRate) {
  if (sampleRate <= 0) return '未知';
  final double khz = sampleRate / 1000.0;
  final String formatted =
      khz == khz.roundToDouble() ? khz.toInt().toString() : khz.toStringAsFixed(1);
  return '$formatted kHz';
}

String _formatChannels(int channels) {
  if (channels <= 0) return '未知';
  if (channels == 1) return '单声道 (1 ch)';
  if (channels == 2) return '立体声 (2 ch)';
  return '$channels 声道';
}

String _formatFileStatus(String status) {
  switch (status) {
    case 'active':
      return '正常';
    case 'missing_file':
      return '原始文件缺失';
    case 'corrupt_unreadable':
      return '无法读取';
    case 'replaced_conflict':
      return '存在替换冲突';
    case 'deleted_physical':
      return '已物理删除';
    default:
      return status;
  }
}

/// Read-only single scrollable Track Info page:
/// - 基本信息
/// - 音源规格
/// - 文件信息
/// Strictly read-only (no metadata editor, no output-chain diagnostics).
class TrackInfoPage extends StatelessWidget {
  const TrackInfoPage({
    required this.trackWithFile,
    super.key,
  });

  final TrackWithFile trackWithFile;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final TrackRow track = trackWithFile.track;
    final PhysicalFileRow file = trackWithFile.file;
    final String? artSha = track.artworkSha256 ?? file.artworkSha256;
    final String albumDisplay = track.albumRaw.isNotEmpty
        ? track.albumRaw
        : (trackWithFile.nativeAlbumTitle ?? '');
    final String fileName = file.sourceUri.isNotEmpty
        ? p.posix.basename(file.sourceUri)
        : '未知文件';

    final String discText = track.discTotal != null && track.discTotal! > 0
        ? '${track.discNumber} / ${track.discTotal}'
        : '${track.discNumber}';
    final String trackNoText = track.trackNumber > 0
        ? (track.trackTotal != null && track.trackTotal! > 0
            ? '${track.trackNumber} / ${track.trackTotal}'
            : '${track.trackNumber}')
        : '—';

    final String qualityLabel;
    if (file.isDsd) {
      qualityLabel = 'DSD（当前版本不支持播放）';
    } else if (track.audioBadge == 'hi_res') {
      qualityLabel = 'Hi-Res 无损 PCM';
    } else if (track.audioBadge == 'cd') {
      qualityLabel = 'CD 品质无损 PCM';
    } else if (file.isLossless) {
      qualityLabel = '无损音频';
    } else {
      qualityLabel = '有损压缩音频';
    }

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          children: <Widget>[
            _InfoTopBar(title: '曲目信息', topPadding: safe.top),
            const SuginaRuleDivider(horizontalInset: 24),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(20, 16, 20, safe.bottom + 28),
                children: <Widget>[
                  // Cover & summary header
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      GestureDetector(
                        onTap: () => showFullscreenArtworkZoom(
                          context,
                          artworkSha256: artSha,
                          sourceRelPath: file.sourceUri,
                          title: track.titleRaw,
                        ),
                        child: FideluneArtwork(
                          artworkSha256: artSha,
                          sourceRelPath: file.sourceUri,
                          seedTitle: track.titleRaw,
                          size: 72,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.cover),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              track.titleRaw.isNotEmpty
                                  ? track.titleRaw
                                  : fileName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: SuginaTypography.subhead.copyWith(
                                color: colors.text,
                              ),
                            ),
                            if (track.artistRaw.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                track.artistRaw,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SuginaTypography.body.copyWith(
                                  fontSize: 14,
                                  color: colors.mut,
                                ),
                              ),
                            ],
                            if (track.audioBadge == 'cd' ||
                                track.audioBadge == 'hi_res') ...<Widget>[
                              const SizedBox(height: 6),
                              SuginaAudioBadge(
                                quality: track.audioBadge == 'hi_res'
                                    ? SuginaAudioQuality.hiRes
                                    : SuginaAudioQuality.cd,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Section 1: 基本信息
                  const _InfoSectionHeading(title: '基本信息'),
                  SuginaCardGroup(
                    children: <Widget>[
                      _InfoKeyValueRow(
                        label: '曲目名称',
                        value: track.titleRaw.isNotEmpty ? track.titleRaw : '—',
                      ),
                      _InfoKeyValueRow(
                        label: '艺术家',
                        value:
                            track.artistRaw.isNotEmpty ? track.artistRaw : '—',
                      ),
                      _InfoKeyValueRow(
                        label: '所属专辑',
                        value: albumDisplay.isNotEmpty ? albumDisplay : '—',
                      ),
                      if (track.albumArtistRaw.isNotEmpty)
                        _InfoKeyValueRow(
                          label: '专辑艺术家',
                          value: track.albumArtistRaw,
                        ),
                      if (track.composerRaw.isNotEmpty)
                        _InfoKeyValueRow(
                          label: '作曲',
                          value: track.composerRaw,
                        ),
                      if (track.genreRaw.isNotEmpty)
                        _InfoKeyValueRow(
                          label: '流派标签',
                          value: track.genreRaw,
                        ),
                      if (track.year != null)
                        _InfoKeyValueRow(
                          label: '年份',
                          value: '${track.year}',
                        ),
                      _InfoKeyValueRow(label: '碟号', value: discText),
                      _InfoKeyValueRow(label: '曲号', value: trackNoText),
                      _InfoKeyValueRow(
                        label: '时长',
                        value: formatTrackDurationMs(track.durationMs),
                      ),
                      _InfoKeyValueRow(
                        label: '内嵌歌词',
                        value: track.hasEmbeddedLyrics ? '有' : '无',
                      ),
                      _InfoKeyValueRow(
                        label: '已播次数',
                        value: '${track.playCount} 次',
                      ),
                    ],
                  ),

                  // Section 2: 音源规格
                  const _InfoSectionHeading(title: '音源规格'),
                  SuginaCardGroup(
                    children: <Widget>[
                      _InfoKeyValueRow(
                        label: '音频格式',
                        value: file.codec.isNotEmpty
                            ? file.codec.toUpperCase()
                            : '未知',
                      ),
                      _InfoKeyValueRow(
                        label: '品质归类',
                        value: qualityLabel,
                      ),
                      _InfoKeyValueRow(
                        label: '采样率',
                        value: formatSampleRateHz(file.sampleRate),
                      ),
                      _InfoKeyValueRow(
                        label: '位深',
                        value: file.bitDepth != null && file.bitDepth! > 0
                            ? '${file.bitDepth}-bit'
                            : '—',
                      ),
                      _InfoKeyValueRow(
                        label: '声道数',
                        value: _formatChannels(file.channels),
                      ),
                      if (file.bitrateKbps != null && file.bitrateKbps! > 0)
                        _InfoKeyValueRow(
                          label: '码率',
                          value: '${file.bitrateKbps} kbps',
                        ),
                      if (file.totalPcmFrames > 0)
                        _InfoKeyValueRow(
                          label: '总 PCM 帧数',
                          value: '${file.totalPcmFrames}',
                        ),
                      if (track.isCueTrack)
                        _InfoKeyValueRow(
                          label: 'CUE 分轨',
                          value: '第 ${track.cueTrackNo} 轨（帧 ${track.startFrame}'
                              '${track.endFrame != null ? ' – ${track.endFrame}' : ''}）',
                        ),
                    ],
                  ),

                  // Section 3: 文件信息
                  const _InfoSectionHeading(title: '文件信息'),
                  SuginaCardGroup(
                    children: <Widget>[
                      _InfoKeyValueRow(label: '文件名', value: fileName),
                      _InfoKeyValueRow(
                        label: '目录位置',
                        value: 'Documents/Music/${file.sourceUri}',
                      ),
                      _InfoKeyValueRow(
                        label: '文件大小',
                        value: formatFileSizeBytes(file.fileSizeBytes),
                      ),
                      _InfoKeyValueRow(
                        label: '索引状态',
                        value: _formatFileStatus(file.status),
                      ),
                      if (file.cueRelativePath != null &&
                          file.cueRelativePath!.isNotEmpty)
                        _InfoKeyValueRow(
                          label: '关联 CUE',
                          value: 'Documents/Music/${file.cueRelativePath}',
                        ),
                      if (file.fullContentHash != null &&
                          file.fullContentHash!.isNotEmpty)
                        _InfoKeyValueRow(
                          label: 'SHA-256',
                          value: file.fullContentHash!,
                          monospace: true,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Loaded read-only Rip LOG entry for [AlbumInfoPage].
class _LoadedRipLog {
  const _LoadedRipLog({
    required this.auxFile,
    required this.fileName,
    this.parsed,
    this.loadError,
  });

  final AlbumAuxFileRow auxFile;
  final String fileName;
  final RipLogParseResult? parsed;
  final String? loadError;
}

/// Read-only Album Info page displaying album metadata (`title`, `artist`,
/// `year`, `releaseDate`, `label`, `copyright`, `description`, `folderRelPath`)
/// plus an expandable read-only Rip LOG viewer (`RipLogParser`) whenever `.log`
/// auxiliary files exist for this album.
class AlbumInfoPage extends ConsumerStatefulWidget {
  const AlbumInfoPage({
    required this.album,
    super.key,
    this.trackCount,
    this.totalDurationMs,
  });

  final AlbumRow album;
  final int? trackCount;
  final int? totalDurationMs;

  @override
  ConsumerState<AlbumInfoPage> createState() => _AlbumInfoPageState();
}

class _AlbumInfoPageState extends ConsumerState<AlbumInfoPage> {
  List<_LoadedRipLog> _ripLogs = const <_LoadedRipLog>[];
  bool _loadingLogs = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRipLogs());
  }

  Future<void> _loadRipLogs() async {
    try {
      final AppServices services = ref.read(appServicesProvider);
      final List<Map<String, Object?>> rows = await services.database.selectMaps(
        'SELECT aux_id, album_id, aux_kind, relative_path, file_size_bytes, mtime_ns '
        'FROM album_aux_files '
        "WHERE album_id = ? AND aux_kind = 'rip_log' "
        'ORDER BY relative_path ASC;',
        <Object?>[widget.album.albumId],
      );

      if (rows.isEmpty) {
        if (!mounted) return;
        setState(() {
          _ripLogs = const <_LoadedRipLog>[];
          _loadingLogs = false;
        });
        return;
      }

      String? musicRoot = services.layout?.musicRootPath;
      if (musicRoot == null || musicRoot.isEmpty) {
        try {
          final SandboxLayoutInfo layout =
              await services.platform.sandbox.initializeSandboxLayout();
          musicRoot = layout.musicRootPath;
        } catch (_) {
          musicRoot = null;
        }
      }

      final List<_LoadedRipLog> loaded = <_LoadedRipLog>[];
      for (final Map<String, Object?> row in rows) {
        final AlbumAuxFileRow aux = AlbumAuxFileRow.fromMap(row);
        final String fileName = p.posix.basename(aux.relativePath);
        if (musicRoot == null || musicRoot.isEmpty) {
          loaded.add(
            _LoadedRipLog(
              auxFile: aux,
              fileName: fileName,
              loadError: '无法定位本地音乐目录，暂无法读取日志文件内容。',
            ),
          );
          continue;
        }

        final File logFile = File(
          p.joinAll(<String>[musicRoot, ...aux.relativePath.split('/')]),
        );
        if (!await logFile.exists()) {
          loaded.add(
            _LoadedRipLog(
              auxFile: aux,
              fileName: fileName,
              loadError: '日志文件已不存在或被移出目录。',
            ),
          );
          continue;
        }

        try {
          final Uint8List bytes = await logFile.readAsBytes();
          String? hintEncoding;
          double? hintConfidence;
          try {
            final CharsetDetectionResult det = await services.platform.metadata
                .detectCharset(aux.relativePath);
            if (det.encoding.trim().isNotEmpty && det.confidence > 0) {
              hintEncoding = det.encoding;
              hintConfidence = det.confidence;
            }
          } catch (_) {
            // Pure-Dart decoder fallback handles common encodings cleanly.
          }
          final RipLogParseResult parsed = RipLogParser.parseBytes(
            bytes,
            uchardetHint: hintEncoding,
            uchardetConfidence: hintConfidence,
          );
          loaded.add(
            _LoadedRipLog(
              auxFile: aux,
              fileName: fileName,
              parsed: parsed,
            ),
          );
        } catch (e) {
          loaded.add(
            _LoadedRipLog(
              auxFile: aux,
              fileName: fileName,
              loadError: '读取日志失败：$e',
            ),
          );
        }
      }

      if (!mounted) return;
      setState(() {
        _ripLogs = List<_LoadedRipLog>.unmodifiable(loaded);
        _loadingLogs = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _ripLogs = const <_LoadedRipLog>[];
        _loadingLogs = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final AlbumRow album = widget.album;
    final String title =
        album.titleDisplay.isNotEmpty ? album.titleDisplay : album.titleRaw;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          children: <Widget>[
            _InfoTopBar(title: '专辑信息', topPadding: safe.top),
            const SuginaRuleDivider(horizontalInset: 24),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(20, 16, 20, safe.bottom + 28),
                children: <Widget>[
                  // Album header card
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      GestureDetector(
                        onTap: () => showFullscreenArtworkZoom(
                          context,
                          artworkSha256: album.coverArtworkSha256,
                          title: title,
                        ),
                        child: FideluneArtwork(
                          artworkSha256: album.coverArtworkSha256,
                          bucket: ArtworkCacheBucket.thumb512,
                          seedTitle: title,
                          size: 84,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.cover),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: SuginaTypography.subhead.copyWith(
                                color: colors.text,
                              ),
                            ),
                            if (album.artistDisplay.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                album.artistDisplay,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SuginaTypography.body.copyWith(
                                  fontSize: 14,
                                  color: colors.mut,
                                ),
                              ),
                            ],
                            if (album.hasCdBadge || album.hasHiResBadge) ...<Widget>[
                              const SizedBox(height: 7),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: <Widget>[
                                  if (album.hasHiResBadge)
                                    const SuginaAudioBadge(
                                      quality: SuginaAudioQuality.hiRes,
                                    ),
                                  if (album.hasCdBadge)
                                    const SuginaAudioBadge(
                                      quality: SuginaAudioQuality.cd,
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Album metadata section
                  const _InfoSectionHeading(title: '专辑元数据'),
                  SuginaCardGroup(
                    children: <Widget>[
                      _InfoKeyValueRow(label: '专辑名称', value: title),
                      _InfoKeyValueRow(
                        label: '艺术家',
                        value: album.artistDisplay.isNotEmpty
                            ? album.artistDisplay
                            : '—',
                      ),
                      _InfoKeyValueRow(
                        label: '专辑来源',
                        value: album.isCustomFolder ? '自设文件夹专辑' : '原生专辑',
                      ),
                      if (widget.trackCount != null && widget.trackCount! > 0)
                        _InfoKeyValueRow(
                          label: '曲目数量',
                          value: '${widget.trackCount} 首',
                        ),
                      if (widget.totalDurationMs != null &&
                          widget.totalDurationMs! > 0)
                        _InfoKeyValueRow(
                          label: '总时长',
                          value: formatTrackDurationMs(widget.totalDurationMs!),
                        ),
                      if (album.year != null)
                        _InfoKeyValueRow(
                          label: '发行年份',
                          value: '${album.year}',
                        ),
                      if (album.releaseDateRaw != null &&
                          album.releaseDateRaw!.trim().isNotEmpty)
                        _InfoKeyValueRow(
                          label: '发行日期',
                          value: album.releaseDateRaw!.trim(),
                        ),
                      if (album.recordLabelRaw != null &&
                          album.recordLabelRaw!.trim().isNotEmpty)
                        _InfoKeyValueRow(
                          label: '唱片厂牌',
                          value: album.recordLabelRaw!.trim(),
                        ),
                      if (album.copyrightRaw != null &&
                          album.copyrightRaw!.trim().isNotEmpty)
                        _InfoKeyValueRow(
                          label: '版权信息',
                          value: album.copyrightRaw!.trim(),
                        ),
                      _InfoKeyValueRow(
                        label: '音源文件夹',
                        value: album.folderRelPath.isEmpty
                            ? 'Documents/Music/'
                            : 'Documents/Music/${album.folderRelPath}',
                      ),
                    ],
                  ),

                  if (album.descriptionRaw != null &&
                      album.descriptionRaw!.trim().isNotEmpty) ...<Widget>[
                    const _InfoSectionHeading(title: '专辑说明'),
                    SuginaCardGroup.single(
                      padding: const EdgeInsets.all(15),
                      child: SelectableText(
                        album.descriptionRaw!.trim(),
                        style: SuginaTypography.body.copyWith(
                          fontSize: 14.5,
                          height: 1.58,
                          color: colors.text,
                        ),
                      ),
                    ),
                  ],

                  // Expandable read-only Rip LOG viewer when .log aux files exist
                  if (!_loadingLogs && _ripLogs.isNotEmpty) ...<Widget>[
                    const _InfoSectionHeading(title: '抓轨日志（Rip LOG · 只读）'),
                    for (final _LoadedRipLog log in _ripLogs)
                      _ExpandableRipLogCard(log: log),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExpandableRipLogCard extends StatefulWidget {
  const _ExpandableRipLogCard({required this.log});

  final _LoadedRipLog log;

  @override
  State<_ExpandableRipLogCard> createState() => _ExpandableRipLogCardState();
}

class _ExpandableRipLogCardState extends State<_ExpandableRipLogCard> {
  bool _expanded = false;
  bool _showRawLog = false;

  String _formatBadge(RipLogFormat format) {
    switch (format) {
      case RipLogFormat.eac:
        return 'EAC';
      case RipLogFormat.xld:
        return 'XLD';
      case RipLogFormat.unknown:
        return 'LOG';
    }
  }

  String _accurateRipText(AccurateRipSummary? summary) {
    if (summary == null) return '无 AccurateRip 信息';
    switch (summary.status) {
      case AccurateRipStatus.verified:
        return 'AccurateRip 全部验证通过';
      case AccurateRipStatus.partiallyVerified:
        return 'AccurateRip 部分验证通过';
      case AccurateRipStatus.notPresentInDatabase:
        return 'AccurateRip 数据库未收录';
      case AccurateRipStatus.mismatch:
        return 'AccurateRip 存在校验不匹配';
      case AccurateRipStatus.unknown:
        return summary.summaryText ?? 'AccurateRip 状态未知';
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final RipLogParseResult? parsed = widget.log.parsed;

    return SuginaCardGroup.single(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
              child: Row(
                children: <Widget>[
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.tint,
                      borderRadius: const BorderRadius.all(Radius.circular(3)),
                      border: Border.all(color: colors.line, width: 1),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Text(
                        parsed != null ? _formatBadge(parsed.format) : 'LOG',
                        style: SuginaTypography.small.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.log.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.body.copyWith(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.log.loadError ??
                              (parsed?.decodeError ??
                                  _accurateRipText(parsed?.accurateRipSummary)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.small.copyWith(
                            fontSize: 12,
                            color: (widget.log.loadError != null ||
                                    parsed?.hasErrors == true)
                                ? colors.danger
                                : colors.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Transform.rotate(
                    angle: _expanded ? 3.1415926 : 0,
                    child: FideluneIcon(
                      FideluneIconId.down,
                      size: 16,
                      color: colors.gold,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...<Widget>[
            Divider(height: 1, thickness: 1, color: colors.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(15, 10, 15, 14),
              child: widget.log.loadError != null
                  ? Text(
                      widget.log.loadError!,
                      style: SuginaTypography.small.copyWith(
                        color: colors.danger,
                      ),
                    )
                  : parsed == null
                      ? const SizedBox.shrink()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            if (parsed.softwareVersion != null)
                              _CompactLogMetaRow(
                                label: '抓轨软件',
                                value: parsed.softwareVersion!,
                              ),
                            if (parsed.ripDateRaw != null)
                              _CompactLogMetaRow(
                                label: '抓轨日期',
                                value: parsed.ripDateRaw!,
                              ),
                            if (parsed.drive != null)
                              _CompactLogMetaRow(
                                label: '光驱型号',
                                value: parsed.drive!,
                              ),
                            if (parsed.extractionMode != null)
                              _CompactLogMetaRow(
                                label: '抓取模式',
                                value: parsed.extractionMode!,
                              ),
                            if (parsed.readOffsetCorrection != null)
                              _CompactLogMetaRow(
                                label: '偏移校正',
                                value: parsed.readOffsetCorrection!,
                              ),
                            _CompactLogMetaRow(
                              label: '日志签名',
                              value: parsed.hasChecksumSignature ? '包含校验签名' : '无',
                            ),
                            if (parsed.detectedEncoding != null)
                              _CompactLogMetaRow(
                                label: '识别编码',
                                value: parsed.detectedEncoding!,
                              ),
                            if (parsed.tracks.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 10),
                              Text(
                                '分轨校验明细（${parsed.tracks.length} 轨）',
                                style: SuginaTypography.small.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              const SizedBox(height: 6),
                              for (final RipLogTrackEntry tr in parsed.tracks)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 3),
                                  child: Row(
                                    children: <Widget>[
                                      SizedBox(
                                        width: 40,
                                        child: Text(
                                          '#${tr.trackNumber.toString().padLeft(2, '0')}',
                                          style: SuginaTypography.small.copyWith(
                                            fontFamily:
                                                SuginaTypography.bookFamily,
                                            color: colors.mut,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: Text(
                                          <String>[
                                            if (tr.length != null) tr.length!,
                                            if (tr.copyCrc != null)
                                              'CRC ${tr.copyCrc}',
                                            if (tr.crcMatched == true) 'T&C一致',
                                            if (tr.crcMatched == false) 'CRC不一致',
                                          ].join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: SuginaTypography.small.copyWith(
                                            fontSize: 12,
                                            color: tr.crcMatched == false
                                                ? colors.danger
                                                : colors.text,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            if (parsed.rawText.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 10),
                              GestureDetector(
                                onTap: () =>
                                    setState(() => _showRawLog = !_showRawLog),
                                behavior: HitTestBehavior.opaque,
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  child: Text(
                                    _showRawLog ? '收起原始日志全文' : '查看原始日志全文',
                                    style: SuginaTypography.small.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colors.tone,
                                    ),
                                  ),
                                ),
                              ),
                              if (_showRawLog) ...<Widget>[
                                const SizedBox(height: 6),
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: colors.bg,
                                    borderRadius: const BorderRadius.all(
                                      Radius.circular(6),
                                    ),
                                    border: Border.all(
                                      color: colors.line,
                                      width: 1,
                                    ),
                                  ),
                                  child: SelectableText(
                                    parsed.rawText,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 11.5,
                                      height: 1.45,
                                      color: colors.text,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactLogMetaRow extends StatelessWidget {
  const _CompactLogMetaRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: SuginaTypography.small.copyWith(
                fontSize: 12.5,
                color: colors.mut,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: SuginaTypography.small.copyWith(
                fontSize: 12.5,
                color: colors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoTopBar extends StatelessWidget {
  const _InfoTopBar({
    required this.title,
    required this.topPadding,
  });

  final String title;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, topPadding + 6, 8, 8),
      child: Row(
        children: <Widget>[
          Semantics(
            button: true,
            label: '返回',
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.back,
                    size: 22,
                    color: colors.ink,
                  ),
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
          const SizedBox(width: 44),
        ],
      ),
    );
  }
}

class _InfoSectionHeading extends StatelessWidget {
  const _InfoSectionHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
      child: Text(
        title,
        style: SuginaTypography.small.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: colors.tone,
        ),
      ),
    );
  }
}

class _InfoKeyValueRow extends StatelessWidget {
  const _InfoKeyValueRow({
    required this.label,
    required this.value,
    this.monospace = false,
  });

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: SuginaTypography.small.copyWith(
                fontSize: 14,
                color: colors.mut,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              value,
              textAlign: TextAlign.right,
              style: SuginaTypography.body.copyWith(
                fontFamily: monospace ? 'monospace' : null,
                fontSize: monospace ? 12.5 : 14.5,
                color: colors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
