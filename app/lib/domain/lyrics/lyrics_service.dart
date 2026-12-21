import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../identity/path_and_identity.dart';
import 'charset_and_lyrics.dart';

/// Resolved lyrics payload returned by [LyricsService.loadLyricsForTrack].
@immutable
class ResolvedLyrics {
  const ResolvedLyrics({
    required this.source,
    this.parsed,
    this.encoding,
    this.error,
    this.hasAmbiguousAutoFiles = false,
    this.manualImportedFilename,
    this.resolvedExternalRelPath,
    this.ambiguousExternalRelPaths = const <String>[],
  });

  final LyricsSourceKind source;
  final ParsedLyrics? parsed;
  final String? encoding;
  final String? error;
  final bool hasAmbiguousAutoFiles;
  final String? manualImportedFilename;
  final String? resolvedExternalRelPath;
  final List<String> ambiguousExternalRelPaths;

  bool get hasLyrics => parsed != null && parsed!.isNotEmpty && error == null;
  bool get hasError => error != null;

  static const _strListEq = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ResolvedLyrics &&
            source == other.source &&
            parsed == other.parsed &&
            encoding == other.encoding &&
            error == other.error &&
            hasAmbiguousAutoFiles == other.hasAmbiguousAutoFiles &&
            manualImportedFilename == other.manualImportedFilename &&
            resolvedExternalRelPath == other.resolvedExternalRelPath &&
            _strListEq.equals(
              ambiguousExternalRelPaths,
              other.ambiguousExternalRelPaths,
            );
  }

  @override
  int get hashCode => Object.hash(
        source,
        parsed,
        encoding,
        error,
        hasAmbiguousAutoFiles,
        manualImportedFilename,
        resolvedExternalRelPath,
        _strListEq.hash(ambiguousExternalRelPaths),
      );

  @override
  String toString() =>
      'ResolvedLyrics(source=$source, encoding=$encoding, hasLyrics=$hasLyrics, ambiguous=$hasAmbiguousAutoFiles, error=$error)';
}

/// Outcome of [LyricsService.importManualLyricForTrack].
@immutable
class ManualLyricImportResult {
  const ManualLyricImportResult({
    required this.success,
    this.cancelled = false,
    this.privateFileName,
    this.resolvedLyrics,
    this.error,
  });

  const ManualLyricImportResult.cancelled()
      : success = false,
        cancelled = true,
        privateFileName = null,
        resolvedLyrics = null,
        error = null;

  const ManualLyricImportResult.failure(String error)
      : success = false,
        cancelled = false,
        privateFileName = null,
        resolvedLyrics = null,
        error = error;

  final bool success;
  final bool cancelled;
  final String? privateFileName;
  final ResolvedLyrics? resolvedLyrics;
  final String? error;
}

/// Lyrics resolution and private manual-import service implementing
/// `DATA_AND_MODULE_DESIGN.md` §7 and `UX_INTERACTION_SPEC.md` §歌词.
///
/// Strict priority order:
/// 1. Manual private copy in `Application Support/Fidelune/imported_lyrics/`
/// 2. Embedded audio tag lyrics (read-only)
/// 3. Auto-matched same-directory, same-stem `.lrc` then `.txt` under
///    `Documents/Music/` (read-only; ambiguity is reported and never guessed).
class LyricsService {
  LyricsService({
    required FideluneDatabase db,
    required SandboxFileGateway sandboxGateway,
    required MetadataProbeGateway metadataProbeGateway,
    SandboxLayoutInfo? initialLayout,
    Uuid? uuid,
    int Function()? nowMsProvider,
  })  : _db = db,
        _sandboxGateway = sandboxGateway,
        _metadataProbeGateway = metadataProbeGateway,
        _cachedLayout = initialLayout,
        _uuid = uuid ?? const Uuid(),
        _nowMs = nowMsProvider ??
            (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  static const List<String> kAllowedLyricUtis = <String>[
    'public.plain-text',
    'public.text',
    'public.utf8-plain-text',
    'dyn.ah62d4rv4ge8026pc', // .lrc
  ];

  final FideluneDatabase _db;
  final SandboxFileGateway _sandboxGateway;
  final MetadataProbeGateway _metadataProbeGateway;
  SandboxLayoutInfo? _cachedLayout;
  final Uuid _uuid;
  final int Function() _nowMs;

  Future<SandboxLayoutInfo> _getLayout() async {
    return _cachedLayout ??= await _sandboxGateway.initializeSandboxLayout();
  }

  /// Resolves, decodes, and parses lyrics for [track] in strict priority order:
  /// `(1) manual private copy -> (2) embedded lyrics -> (3) auto external
  /// same-dir same-stem .lrc/.txt`.
  Future<ResolvedLyrics> loadLyricsForTrack(TrackWithFile track) async {
    final layout = await _getLayout();
    final row = await _readTrackLyricsRow(track.track.trackId);

    // -----------------------------------------------------------------------
    // Priority 1: Manual private copy in imported_lyrics/
    // -----------------------------------------------------------------------
    final manualName = row?.manualImportedFilename?.trim();
    if (manualName != null && manualName.isNotEmpty) {
      final String safeName;
      try {
        safeName = SafePathNormalizer.validateSingleSegment(manualName);
      } on SafePathException catch (e) {
        return ResolvedLyrics(
          source: LyricsSourceKind.manualImported,
          manualImportedFilename: manualName,
          error: '手动导入歌词文件名无效：${e.message}',
        );
      }

      final privateFile = File(p.join(layout.importedLyricsPath, safeName));
      if (!await privateFile.exists()) {
        const msg = '手动导入的歌词副本不存在或已被清理。';
        await _updateLyricsDiagnostics(
          trackId: track.track.trackId,
          detectedEncoding: null,
          lastParseError: msg,
        );
        return ResolvedLyrics(
          source: LyricsSourceKind.manualImported,
          manualImportedFilename: safeName,
          error: msg,
        );
      }

      try {
        final bytes = await privateFile.readAsBytes();
        final decoded = CharsetDecoderService.decode(bytes);
        if (!decoded.isSuccess) {
          final err = decoded.error ?? '无法识别手动导入歌词的文件编码。';
          await _updateLyricsDiagnostics(
            trackId: track.track.trackId,
            detectedEncoding: decoded.detectedEncoding,
            lastParseError: err,
          );
          return ResolvedLyrics(
            source: LyricsSourceKind.manualImported,
            encoding: decoded.detectedEncoding,
            error: err,
            manualImportedFilename: safeName,
          );
        }
        final parsed = LyricsParser.parse(
          decoded.text!,
          detectedEncoding: decoded.detectedEncoding,
        );
        await _updateLyricsDiagnostics(
          trackId: track.track.trackId,
          detectedEncoding: decoded.detectedEncoding,
          lastParseError: null,
        );
        return ResolvedLyrics(
          source: LyricsSourceKind.manualImported,
          parsed: parsed,
          encoding: decoded.detectedEncoding,
          manualImportedFilename: safeName,
        );
      } on FileSystemException catch (e) {
        final err = '读取手动导入歌词失败：${e.message}';
        await _updateLyricsDiagnostics(
          trackId: track.track.trackId,
          detectedEncoding: null,
          lastParseError: err,
        );
        return ResolvedLyrics(
          source: LyricsSourceKind.manualImported,
          error: err,
          manualImportedFilename: safeName,
        );
      }
    }

    // -----------------------------------------------------------------------
    // Priority 2: Embedded audio tag lyrics (read-only)
    // -----------------------------------------------------------------------
    if (track.track.hasEmbeddedLyrics) {
      final embeddedText = await _readEmbeddedLyrics(track);
      if (embeddedText != null && embeddedText.trim().isNotEmpty) {
        final parsed = LyricsParser.parse(
          embeddedText,
          detectedEncoding: 'utf-8',
        );
        return ResolvedLyrics(
          source: LyricsSourceKind.embedded,
          parsed: parsed,
          encoding: 'utf-8',
        );
      }
    }

    // -----------------------------------------------------------------------
    // Priority 3: Auto external same-dir same-stem .lrc / .txt (read-only)
    // -----------------------------------------------------------------------
    if (track.file.sourceType != 'local' ||
        track.file.status != 'active' ||
        !SafePathNormalizer.isValid(track.file.sourceUri)) {
      return const ResolvedLyrics(source: LyricsSourceKind.none);
    }

    final candidates = await _discoverSameDirectoryLyricCandidates(
      musicRootPath: layout.musicRootPath,
      audioRelPath: track.file.sourceUri,
      recordedAutoRelPath: row?.autoExternalRelpath,
    );

    final selection = LyricsResolver.selectSource(
      trackAudioRelPath: track.file.sourceUri,
      externalCandidateRelPaths: candidates,
    );

    if (selection.isAmbiguous) {
      const msg = '同目录存在多个同名外挂歌词文件，请手动导入指定歌词。';
      await _updateLyricsDiagnostics(
        trackId: track.track.trackId,
        detectedEncoding: null,
        lastParseError: msg,
      );
      return ResolvedLyrics(
        source: LyricsSourceKind.ambiguousExternal,
        error: msg,
        hasAmbiguousAutoFiles: true,
        ambiguousExternalRelPaths: selection.ambiguousExternalRelPaths,
      );
    }

    if (selection.sourceKind != LyricsSourceKind.externalAuto ||
        selection.resolvedExternalRelPath == null) {
      return const ResolvedLyrics(source: LyricsSourceKind.none);
    }

    final extRelPath = selection.resolvedExternalRelPath!;
    final extFile = _resolveSafeMusicFile(layout.musicRootPath, extRelPath);
    if (extFile == null || !await extFile.exists()) {
      return ResolvedLyrics(
        source: LyricsSourceKind.externalAuto,
        resolvedExternalRelPath: extRelPath,
        error: '自动匹配的外挂歌词文件不可读或已不存在。',
      );
    }

    try {
      final stat = await extFile.stat();
      final mtimeNs = stat.modified.microsecondsSinceEpoch * 1000;
      final bytes = await extFile.readAsBytes();

      final (:decoded, :parsed) = await _decodeAndParseExternalBytes(
        bytes: bytes,
        relativePath: extRelPath,
      );

      if (!decoded.isSuccess) {
        final err = decoded.error ?? '无法识别外挂歌词文件编码，请检查文件编码后重试。';
        await _updateLyricsDiagnostics(
          trackId: track.track.trackId,
          autoExternalRelPath: extRelPath,
          autoFileMtimeNs: mtimeNs,
          detectedEncoding: decoded.detectedEncoding,
          lastParseError: err,
        );
        return ResolvedLyrics(
          source: LyricsSourceKind.externalAuto,
          encoding: decoded.detectedEncoding,
          error: err,
          resolvedExternalRelPath: extRelPath,
        );
      }

      await _updateLyricsDiagnostics(
        trackId: track.track.trackId,
        autoExternalRelPath: extRelPath,
        autoFileMtimeNs: mtimeNs,
        detectedEncoding: decoded.detectedEncoding,
        lastParseError: null,
      );

      return ResolvedLyrics(
        source: LyricsSourceKind.externalAuto,
        parsed: parsed,
        encoding: decoded.detectedEncoding,
        resolvedExternalRelPath: extRelPath,
      );
    } on FileSystemException catch (e) {
      final err = '读取外挂歌词失败：${e.message}';
      await _updateLyricsDiagnostics(
        trackId: track.track.trackId,
        autoExternalRelPath: extRelPath,
        detectedEncoding: null,
        lastParseError: err,
      );
      return ResolvedLyrics(
        source: LyricsSourceKind.externalAuto,
        error: err,
        resolvedExternalRelPath: extRelPath,
      );
    }
  }

  /// Imports a manual lyric file for [trackId] via
  /// [SandboxFileGateway.importFileViaPicker], copies it atomically into
  /// `imported_lyrics/<uuid>.<ext>`, swaps `track_lyrics` in a single write
  /// transaction, and deletes the previously referenced private copy only if
  /// no other track references it (§7).
  Future<ManualLyricImportResult> importManualLyricForTrack(
    String trackId,
  ) async {
    final layout = await _getLayout();

    // Ensure the target track exists before presenting picker / copying.
    final trackExists = await _db.selectSingleOrNullMap(
      'SELECT track_id FROM tracks WHERE track_id = ?;',
      <Object?>[trackId],
    );
    if (trackExists == null) {
      return const ManualLyricImportResult.failure('目标曲目不存在，无法导入歌词。');
    }

    final picked = await _sandboxGateway.importFileViaPicker(
      allowedUtis: kAllowedLyricUtis,
    );
    if (picked.isEmpty) {
      return const ManualLyricImportResult.cancelled();
    }

    final rawSelected = picked.first.trim();
    if (rawSelected.isEmpty) {
      return const ManualLyricImportResult.cancelled();
    }

    // Resolve picker result: iOS picker may return a file:// URL or absolute
    // temp path; LocalSandboxFileGateway returns a Music-relative path.
    final String externalSourceUrl;
    if (rawSelected.startsWith('file://') || p.isAbsolute(rawSelected)) {
      externalSourceUrl = rawSelected;
    } else {
      final normalized = SafePathNormalizer.tryNormalize(rawSelected);
      if (normalized == null) {
        return const ManualLyricImportResult.failure('所选歌词文件路径不合法。');
      }
      externalSourceUrl = p.joinAll(<String>[
        layout.musicRootPath,
        ...normalized.split('/'),
      ]);
    }

    final ext = _sanitizeLyricExtension(rawSelected);
    final newFileName = '${_uuid.v4()}$ext';

    // Atomic copy into Application Support/Fidelune/imported_lyrics/<uuid>.<ext>
    final copyResult = await _sandboxGateway.copyImportedLyric(
      externalTempUrl: externalSourceUrl,
      destFileName: newFileName,
    );
    if (!copyResult.success) {
      return ManualLyricImportResult.failure(
        copyResult.detail ?? '复制手动导入歌词副本失败（${copyResult.errorCode.name}）。',
      );
    }

    // Decode & parse the newly copied private file before committing DB state.
    final copiedFile = File(p.join(layout.importedLyricsPath, newFileName));
    DecodedTextResult decoded;
    ParsedLyrics? parsed;
    try {
      final bytes = await copiedFile.readAsBytes();
      decoded = CharsetDecoderService.decode(bytes);
      if (decoded.isSuccess) {
        parsed = LyricsParser.parse(
          decoded.text!,
          detectedEncoding: decoded.detectedEncoding,
        );
      }
    } on FileSystemException catch (e) {
      await _sandboxGateway.deletePrivateLyric(newFileName);
      return ManualLyricImportResult.failure('读取已导入的歌词副本失败：${e.message}');
    }

    final nowMs = _nowMs();
    String? oldFileNameToDelete;

    try {
      await _db.runWriteTransaction<void>(
        (tx) async {
          final prevRows = await tx.select(
            'SELECT manual_imported_filename FROM track_lyrics '
            'WHERE track_id = ?;',
            <Object?>[trackId],
          );
          final prevName = prevRows.isEmpty
              ? null
              : (prevRows.first['manual_imported_filename'] as String?);

          await tx.execute(
            '''
INSERT INTO track_lyrics(
  track_id,
  manual_imported_filename,
  manual_imported_at_ms,
  detected_encoding,
  last_parse_error,
  updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(track_id) DO UPDATE SET
  manual_imported_filename = excluded.manual_imported_filename,
  manual_imported_at_ms = excluded.manual_imported_at_ms,
  detected_encoding = excluded.detected_encoding,
  last_parse_error = excluded.last_parse_error,
  updated_at_ms = excluded.updated_at_ms;''',
            <Object?>[
              trackId,
              newFileName,
              nowMs,
              decoded.detectedEncoding,
              decoded.error,
              nowMs,
            ],
          );
          tx.markTableChanged('track_lyrics');

          if (prevName != null &&
              prevName.trim().isNotEmpty &&
              prevName != newFileName) {
            final refRows = await tx.select(
              'SELECT COUNT(*) AS cnt FROM track_lyrics '
              'WHERE manual_imported_filename = ?;',
              <Object?>[prevName],
            );
            final refCount = (refRows.first['cnt'] as int?) ?? 0;
            if (refCount == 0) {
              oldFileNameToDelete = prevName;
            }
          }
        },
        fullSync: true,
      );
    } catch (e) {
      // Roll back the orphaned newly copied private file if DB commit failed.
      await _sandboxGateway.deletePrivateLyric(newFileName);
      rethrow;
    }

    // Delete the unreferenced old private copy strictly after DB commit.
    if (oldFileNameToDelete != null &&
        SafePathNormalizer.isValidSingleSegment(oldFileNameToDelete!)) {
      await _sandboxGateway.deletePrivateLyric(oldFileNameToDelete!);
    }

    return ManualLyricImportResult(
      success: true,
      privateFileName: newFileName,
      resolvedLyrics: ResolvedLyrics(
        source: LyricsSourceKind.manualImported,
        parsed: parsed,
        encoding: decoded.detectedEncoding,
        error: decoded.error,
        manualImportedFilename: newFileName,
      ),
    );
  }

  /// Clears `manual_imported_filename` for [trackId] in a single write
  /// transaction and removes the private copy from `imported_lyrics/` once
  /// confirmed unreferenced by all rows in `track_lyrics`.
  Future<bool> removeManualLyricForTrack(String trackId) async {
    final nowMs = _nowMs();
    String? oldFileNameToDelete;
    var removed = false;

    await _db.runWriteTransaction<void>(
      (tx) async {
        final rows = await tx.select(
          'SELECT manual_imported_filename FROM track_lyrics '
          'WHERE track_id = ?;',
          <Object?>[trackId],
        );
        if (rows.isEmpty) {
          return;
        }
        final prevName = rows.first['manual_imported_filename'] as String?;
        if (prevName == null || prevName.trim().isEmpty) {
          return;
        }

        await tx.update(
          '''
UPDATE track_lyrics
SET manual_imported_filename = NULL,
    manual_imported_at_ms = NULL,
    last_parse_error = NULL,
    updated_at_ms = ?
WHERE track_id = ?;''',
          <Object?>[nowMs, trackId],
        );
        tx.markTableChanged('track_lyrics');
        removed = true;

        final refRows = await tx.select(
          'SELECT COUNT(*) AS cnt FROM track_lyrics '
          'WHERE manual_imported_filename = ?;',
          <Object?>[prevName],
        );
        final refCount = (refRows.first['cnt'] as int?) ?? 0;
        if (refCount == 0) {
          oldFileNameToDelete = prevName;
        }
      },
      fullSync: true,
    );

    if (oldFileNameToDelete != null &&
        SafePathNormalizer.isValidSingleSegment(oldFileNameToDelete!)) {
      await _sandboxGateway.deletePrivateLyric(oldFileNameToDelete!);
    }

    return removed;
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Future<TrackLyricsRow?> _readTrackLyricsRow(String trackId) async {
    final map = await _db.selectSingleOrNullMap(
      'SELECT * FROM track_lyrics WHERE track_id = ?;',
      <Object?>[trackId],
    );
    return map == null ? null : TrackLyricsRow.fromMap(map);
  }

  Future<String?> _readEmbeddedLyrics(TrackWithFile track) async {
    if (track.file.sourceType == 'local' &&
        track.file.status == 'active' &&
        SafePathNormalizer.isValid(track.file.sourceUri)) {
      try {
        final probed =
            await _metadataProbeGateway.probeAudioFile(track.file.sourceUri);
        if (probed.success &&
            probed.embeddedLyrics != null &&
            probed.embeddedLyrics!.trim().isNotEmpty) {
          return probed.embeddedLyrics;
        }
      } catch (_) {
        // Fall through to rawTagsJson fallback if live probe failed.
      }
    }

    final rawJson = track.track.rawTagsJson;
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map<String, Object?>) {
          for (final key in const <String>[
            'lyrics',
            'LYRICS',
            'UNSYNCEDLYRICS',
            'USLT',
            '©lyr',
          ]) {
            final value = decoded[key];
            if (value is String && value.trim().isNotEmpty) {
              return value;
            }
          }
        }
      } catch (_) {
        // Ignore malformed rawTagsJson.
      }
    }
    return null;
  }

  Future<List<String>> _discoverSameDirectoryLyricCandidates({
    required String musicRootPath,
    required String audioRelPath,
    String? recordedAutoRelPath,
  }) async {
    final normAudio = SafePathNormalizer.normalize(audioRelPath);
    final parentRel = SafePathNormalizer.parentFolder(normAudio);
    final parentDir = parentRel.isEmpty
        ? Directory(musicRootPath)
        : Directory(
            p.joinAll(<String>[musicRootPath, ...parentRel.split('/')]),
          );

    final candidates = <String>{};
    if (await parentDir.exists()) {
      try {
        await for (final entity
            in parentDir.list(recursive: false, followLinks: false)) {
          final type = FileSystemEntity.typeSync(
            entity.path,
            followLinks: false,
          );
          if (type != FileSystemEntityType.file) {
            continue;
          }
          final name = p.basename(entity.path);
          final lowerExt = p.extension(name).toLowerCase();
          if (lowerExt != '.lrc' && lowerExt != '.txt') {
            continue;
          }
          final rel = parentRel.isEmpty ? name : '$parentRel/$name';
          final norm = SafePathNormalizer.tryNormalize(rel);
          if (norm != null) {
            candidates.add(norm);
          }
        }
      } on FileSystemException {
        // Fall back to recordedAutoRelPath if directory listing fails.
      }
    }

    if (recordedAutoRelPath != null && recordedAutoRelPath.trim().isNotEmpty) {
      final normRecorded = SafePathNormalizer.tryNormalize(recordedAutoRelPath);
      if (normRecorded != null) {
        final file = _resolveSafeMusicFile(musicRootPath, normRecorded);
        if (file != null && await file.exists()) {
          candidates.add(normRecorded);
        }
      }
    }

    final list = candidates.toList()..sort();
    return list;
  }

  Future<({DecodedTextResult decoded, ParsedLyrics? parsed})>
      _decodeAndParseExternalBytes({
    required Uint8List bytes,
    required String relativePath,
  }) async {
    // Fast-path: if bytes are empty, have an explicit BOM, or decode as strict
    // UTF-8, no native uchardet call is required.
    final needsHint = _needsCharsetHint(bytes);
    String? hintEncoding;
    double? hintConfidence;

    if (needsHint) {
      try {
        final detection =
            await _metadataProbeGateway.detectCharset(relativePath);
        if (detection.encoding.trim().isNotEmpty && detection.confidence > 0) {
          hintEncoding = detection.encoding;
          hintConfidence = detection.confidence;
        }
      } catch (_) {
        // Proceed with pure-Dart CharsetDecoderService fallback chain.
      }
    }

    final result = LyricsParser.parseBytes(
      bytes,
      uchardetHint: hintEncoding,
      uchardetConfidence: hintConfidence,
    );
    return (decoded: result.decoded, parsed: result.lyrics);
  }

  static bool _needsCharsetHint(Uint8List bytes) {
    if (bytes.isEmpty) return false;
    // Explicit UTF-32 / UTF-8 / UTF-16 BOMs are authoritative without hints.
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return false;
    }
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFE && bytes[1] == 0xFF) ||
            (bytes[0] == 0xFF && bytes[1] == 0xFE))) {
      return false;
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0xFE &&
        bytes[3] == 0xFF) {
      return false;
    }
    // Strict UTF-8 succeeds cleanly without needing uchardet.
    try {
      utf8.decode(bytes, allowMalformed: false);
      return false;
    } on FormatException {
      return true;
    }
  }

  static File? _resolveSafeMusicFile(String musicRootPath, String relPath) {
    final norm = SafePathNormalizer.tryNormalize(relPath);
    if (norm == null) {
      return null;
    }
    return File(p.joinAll(<String>[musicRootPath, ...norm.split('/')]));
  }

  static String _sanitizeLyricExtension(String rawPath) {
    final cleanPath = rawPath.startsWith('file://')
        ? Uri.parse(rawPath).path
        : rawPath;
    final ext = p.extension(cleanPath).toLowerCase();
    if (ext == '.lrc' || ext == '.txt') {
      return ext;
    }
    return '.lrc';
  }

  Future<void> _updateLyricsDiagnostics({
    required String trackId,
    String? autoExternalRelPath,
    int? autoFileMtimeNs,
    required String? detectedEncoding,
    required String? lastParseError,
  }) async {
    final nowMs = _nowMs();
    try {
      await _db.runWriteTransaction<void>(
        (tx) async {
          await tx.execute(
            '''
INSERT INTO track_lyrics(
  track_id,
  auto_external_relpath,
  auto_file_mtime_ns,
  detected_encoding,
  last_parse_error,
  updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?)
ON CONFLICT(track_id) DO UPDATE SET
  auto_external_relpath = COALESCE(excluded.auto_external_relpath, track_lyrics.auto_external_relpath),
  auto_file_mtime_ns = COALESCE(excluded.auto_file_mtime_ns, track_lyrics.auto_file_mtime_ns),
  detected_encoding = excluded.detected_encoding,
  last_parse_error = excluded.last_parse_error,
  updated_at_ms = excluded.updated_at_ms;''',
            <Object?>[
              trackId,
              autoExternalRelPath,
              autoFileMtimeNs,
              detectedEncoding,
              lastParseError,
              nowMs,
            ],
          );
          tx.markTableChanged('track_lyrics');
        },
        fullSync: false,
      );
    } catch (_) {
      // Diagnostic metadata updates are best-effort and must not block playback
      // or lyrics display if the track row was concurrently removed.
    }
  }
}
