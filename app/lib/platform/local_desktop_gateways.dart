import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'platform_gateways.dart';
import 'platform_models.dart';

/// Threshold for `4pt_192k_v1` quick hash: files <= 196,608 bytes are hashed in full.
const int kQuickHashThresholdBytes = 196608;
const String kQuickHashAlgorithm = '4pt_192k_v1';

const Set<String> _kAudioExtensions = {
  '.flac',
  '.alac',
  '.m4a',
  '.wav',
  '.wv',
  '.mp3',
  '.aac',
  '.opus',
  '.ogg',
  '.aiff',
  '.aif',
  '.ape',
  '.dsf',
  '.dff',
};

const Set<String> _kCoverExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.bmp',
  '.gif',
};

const Set<String> _kLyricExtensions = {
  '.lrc',
  '.txt',
};

class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get value => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}

/// Optional APFS metadata override for exercising Tier 1 fast-path tests on
/// non-APFS desktop filesystems.
class SimulatedApfsFileIdentity {
  const SimulatedApfsFileIdentity({
    required this.fsResourceKey,
    required this.generationId,
    this.documentId,
    this.volumeKey,
  });

  final String fsResourceKey;
  final String generationId;
  final int? documentId;
  final String? volumeKey;
}

/// Strict relative-path validator implementing §2 path invariants:
/// POSIX segments relative to `Documents/Music/`, rejecting absolute paths,
/// backslashes, NUL bytes, drive/volume prefixes, `.` / `..`, empty segments,
/// and symlink escapes.
abstract final class _SandboxPathGuard {
  static List<String>? validateRelativeSegments(
    String relativePath, {
    bool allowEmpty = false,
  }) {
    if (relativePath.isEmpty) {
      return allowEmpty ? const <String>[] : null;
    }
    if (relativePath.contains('\u0000') ||
        relativePath.contains('\\') ||
        relativePath.contains(':')) {
      return null;
    }
    if (relativePath.startsWith('/') || relativePath.endsWith('/')) {
      return null;
    }
    final segments = relativePath.split('/');
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.' || seg == '..') {
        return null;
      }
    }
    return segments;
  }

  static bool isValidSingleSegment(String value) {
    if (value.isEmpty || value == '.' || value == '..') {
      return false;
    }
    if (value.contains('/') ||
        value.contains('\\') ||
        value.contains(':') ||
        value.contains('\u0000')) {
      return false;
    }
    return true;
  }

  static File? resolveSafeFile(Directory rootDir, String relativePath) {
    final segments = validateRelativeSegments(relativePath);
    if (segments == null) {
      return null;
    }
    final resolvedPath = p.joinAll([rootDir.path, ...segments]);
    if (!_isContainedWithoutSymlinkEscape(rootDir, segments)) {
      return null;
    }
    return File(resolvedPath);
  }

  static Directory? resolveSafeDir(
    Directory rootDir,
    String relativePath, {
    bool allowEmpty = false,
  }) {
    final segments =
        validateRelativeSegments(relativePath, allowEmpty: allowEmpty);
    if (segments == null) {
      return null;
    }
    final resolvedPath =
        segments.isEmpty ? rootDir.path : p.joinAll([rootDir.path, ...segments]);
    if (!_isContainedWithoutSymlinkEscape(rootDir, segments)) {
      return null;
    }
    return Directory(resolvedPath);
  }

  static bool _isContainedWithoutSymlinkEscape(
    Directory rootDir,
    List<String> segments,
  ) {
    if (!rootDir.existsSync()) {
      return true;
    }
    final rootCanonical = p.canonicalize(rootDir.resolveSymbolicLinksSync());
    var current = rootDir.path;
    for (final seg in segments) {
      current = p.join(current, seg);
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (type == FileSystemEntityType.link) {
        return false;
      }
      if (type != FileSystemEntityType.notFound) {
        final resolved = p.canonicalize(
          File(current).resolveSymbolicLinksSync(),
        );
        if (!p.isWithin(rootCanonical, resolved) && resolved != rootCanonical) {
          return false;
        }
      }
    }
    return true;
  }
}

/// Exact `4pt_192k_v1` quick hash and streaming full SHA-256 computation from a
/// single opened [RandomAccessFile] with before/after stability verification.
class _FileHashComputation {
  const _FileHashComputation({
    required this.fileSizeBytes,
    required this.mtimeNs,
    this.quickContentHash,
    this.fullContentHash,
    this.errorCode = PlatformErrorCode.none,
    this.errorDetail,
  });

  final int fileSizeBytes;
  final int mtimeNs;
  final String? quickContentHash;
  final String? fullContentHash;
  final PlatformErrorCode errorCode;
  final String? errorDetail;

  bool get ok => errorCode == PlatformErrorCode.none;
}

Future<_FileHashComputation> _computeFileHashesSafely(
  File file, {
  required bool computeQuickHash,
  required bool computeFullHash,
  ExpectedFileVersion? expected,
  String? volumeKey,
  String? fsResourceKey,
  String? generationId,
}) async {
  RandomAccessFile? raf;
  try {
    final statBefore = await file.stat();
    if (statBefore.type != FileSystemEntityType.file) {
      return const _FileHashComputation(
        fileSizeBytes: 0,
        mtimeNs: 0,
        errorCode: PlatformErrorCode.notFound,
        errorDetail: 'Target is not a regular file.',
      );
    }

    raf = await file.open(mode: FileMode.read);
    final sizeBefore = await raf.length();
    final mtimeBeforeNs =
        statBefore.modified.microsecondsSinceEpoch * 1000;

    if (expected != null) {
      if (expected.fileSizeBytes != null &&
          expected.fileSizeBytes != sizeBefore) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail:
              'Size mismatch: expected ${expected.fileSizeBytes}, got $sizeBefore.',
        );
      }
      if (expected.mtimeNs != null && expected.mtimeNs != mtimeBeforeNs) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail:
              'mtime mismatch: expected ${expected.mtimeNs}, got $mtimeBeforeNs.',
        );
      }
      if (expected.volumeKey != null && expected.volumeKey != volumeKey) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'Volume key mismatch.',
        );
      }
      if (expected.fsResourceKey != null &&
          expected.fsResourceKey != fsResourceKey) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'FS resource key mismatch.',
        );
      }
      if (expected.generationId != null &&
          expected.generationId != generationId) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'Generation ID mismatch.',
        );
      }
    }

    final needQuick =
        computeQuickHash || expected?.quickContentHash != null;
    final needFull = computeFullHash || expected?.fullContentHash != null;

    String? quickHash;
    String? fullHash;

    if (sizeBefore <= kQuickHashThresholdBytes && (needQuick || needFull)) {
      await raf.setPosition(0);
      final bytes = await raf.read(sizeBefore);
      if (bytes.length != sizeBefore) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'Short read during small-file hash.',
        );
      }
      final digest = sha256.convert(bytes).toString();
      if (needQuick) {
        quickHash = digest;
      }
      if (needFull) {
        fullHash = digest;
      }
    } else {
      if (needQuick) {
        final sink = _SingleDigestSink();
        final input = sha256.startChunkedConversion(sink);
        final offsets = <(int, int)>[
          (0, 32768),
          ((sizeBefore * 33) ~/ 100, 65536),
          ((sizeBefore * 66) ~/ 100, 65536),
          (sizeBefore - 32768, 32768),
        ];
        for (final (offset, length) in offsets) {
          await raf.setPosition(offset);
          final chunk = await raf.read(length);
          if (chunk.length != length) {
            input.close();
            return _FileHashComputation(
              fileSizeBytes: sizeBefore,
              mtimeNs: mtimeBeforeNs,
              errorCode: PlatformErrorCode.versionMismatch,
              errorDetail: 'Short read during 4pt_192k_v1 quick hash.',
            );
          }
          input.add(chunk);
        }
        input.close();
        quickHash = sink.value.toString();
      }

      if (needFull) {
        final sink = _SingleDigestSink();
        final input = sha256.startChunkedConversion(sink);
        await raf.setPosition(0);
        const chunkSize = 65536;
        var totalRead = 0;
        while (true) {
          final chunk = await raf.read(chunkSize);
          if (chunk.isEmpty) {
            break;
          }
          input.add(chunk);
          totalRead += chunk.length;
        }
        input.close();
        if (totalRead != sizeBefore) {
          return _FileHashComputation(
            fileSizeBytes: sizeBefore,
            mtimeNs: mtimeBeforeNs,
            errorCode: PlatformErrorCode.versionMismatch,
            errorDetail: 'File size changed during full hash read.',
          );
        }
        fullHash = sink.value.toString();
      }
    }

    final sizeAfter = await raf.length();
    final statAfter = await file.stat();
    final mtimeAfterNs =
        statAfter.modified.microsecondsSinceEpoch * 1000;
    if (sizeAfter != sizeBefore || mtimeAfterNs != mtimeBeforeNs) {
      return _FileHashComputation(
        fileSizeBytes: sizeAfter,
        mtimeNs: mtimeAfterNs,
        errorCode: PlatformErrorCode.versionMismatch,
        errorDetail: 'File mutated concurrently during hash computation.',
      );
    }

    if (expected != null) {
      if (expected.quickContentHash != null &&
          expected.quickContentHash != quickHash) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          quickContentHash: quickHash,
          fullContentHash: fullHash,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'Quick content hash mismatch.',
        );
      }
      if (expected.fullContentHash != null &&
          expected.fullContentHash != fullHash) {
        return _FileHashComputation(
          fileSizeBytes: sizeBefore,
          mtimeNs: mtimeBeforeNs,
          quickContentHash: quickHash,
          fullContentHash: fullHash,
          errorCode: PlatformErrorCode.versionMismatch,
          errorDetail: 'Full content hash mismatch.',
        );
      }
    }

    return _FileHashComputation(
      fileSizeBytes: sizeBefore,
      mtimeNs: mtimeBeforeNs,
      quickContentHash: computeQuickHash ? quickHash : null,
      fullContentHash: computeFullHash ? fullHash : null,
    );
  } on FileSystemException catch (e) {
    return _FileHashComputation(
      fileSizeBytes: 0,
      mtimeNs: 0,
      errorCode: _classifyFsException(e),
      errorDetail: e.message,
    );
  } finally {
    await raf?.close();
  }
}

PlatformErrorCode _classifyFsException(FileSystemException e) {
  final code = e.osError?.errorCode;
  final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
  if (code == 2 || code == 3 || msg.contains('no such file') || msg.contains('cannot find')) {
    return PlatformErrorCode.notFound;
  }
  if (code == 5 || code == 13 || msg.contains('permission') || msg.contains('access is denied')) {
    return PlatformErrorCode.permissionDenied;
  }
  if (code == 17 || code == 183 || msg.contains('already exists')) {
    return PlatformErrorCode.alreadyExists;
  }
  if (code == 28 || code == 112 || msg.contains('no space') || msg.contains('disk full')) {
    return PlatformErrorCode.insufficientSpace;
  }
  return PlatformErrorCode.ioError;
}

class _SnapshotRunState {
  bool cancelled = false;
  int? awaitingChunkSeq;
  Completer<void>? ackCompleter;
}

/// Real local-filesystem implementation of [SandboxFileGateway] for desktop
/// previews and Phase 3 / Phase 4 automated tests on Windows/macOS/Linux.
class LocalSandboxFileGateway implements SandboxFileGateway {
  LocalSandboxFileGateway({
    required Directory sandboxRoot,
    String? identitySession,
    this.volumeKey = 'local-desktop-vol',
    bool initialProtectedDataAvailable = true,
    Directory? exportOutputDir,
    List<File>? queuedImportFiles,
  })  : _sandboxRoot = sandboxRoot,
        _identitySession = identitySession ?? const Uuid().v4(),
        _isProtectedDataAvailable = initialProtectedDataAvailable,
        _exportOutputDir = exportOutputDir,
        _queuedImportFiles = List<File>.from(queuedImportFiles ?? const []);

  final Directory _sandboxRoot;
  final String _identitySession;
  final String volumeKey;
  bool _isProtectedDataAvailable;
  final Directory? _exportOutputDir;
  final List<File> _queuedImportFiles;

  final StreamController<SnapshotChunk> _snapshotController =
      StreamController<SnapshotChunk>.broadcast();
  final Map<String, _SnapshotRunState> _activeSnapshots = {};

  /// Optional test hook to inject APFS resource/generation identifiers by
  /// normalized relative path.
  final Map<String, SimulatedApfsFileIdentity> simulatedApfsMetadata = {};

  /// Recorded share / export calls for test assertions.
  final List<String> sharedRelativePaths = [];
  final List<String> exportedFilePaths = [];

  Directory get sandboxRoot => _sandboxRoot;
  Directory get musicRootDir =>
      Directory(p.join(_sandboxRoot.path, 'Documents', 'Music'));
  Directory get appSupportDir => Directory(
        p.join(_sandboxRoot.path, 'Library', 'Application Support', 'Fidelune'),
      );
  File get databaseFile => File(p.join(appSupportDir.path, 'library.sqlite'));
  Directory get importedLyricsDir =>
      Directory(p.join(appSupportDir.path, 'imported_lyrics'));
  Directory get deleteStagingDir =>
      Directory(p.join(appSupportDir.path, 'delete_staging'));
  Directory get cueStagingDir =>
      Directory(p.join(appSupportDir.path, 'cue_staging'));
  Directory get migrationStagingDir =>
      Directory(p.join(appSupportDir.path, 'migration_staging'));
  Directory get artworkCacheDir =>
      Directory(p.join(_sandboxRoot.path, 'Library', 'Caches', 'Fidelune', 'artwork'));
  Directory get tmpWorkDir =>
      Directory(p.join(_sandboxRoot.path, 'tmp', 'fidelune-work', 'jobs'));

  String get identitySession => _identitySession;
  bool get isProtectedDataAvailable => _isProtectedDataAvailable;

  void setProtectedDataAvailable(bool available) {
    _isProtectedDataAvailable = available;
  }

  void enqueueImportFiles(Iterable<File> files) {
    _queuedImportFiles.addAll(files);
  }

  @override
  Stream<SnapshotChunk> get snapshotChunks => _snapshotController.stream;

  @override
  Future<SandboxLayoutInfo> initializeSandboxLayout() async {
    for (final dir in [
      musicRootDir,
      appSupportDir,
      importedLyricsDir,
      deleteStagingDir,
      cueStagingDir,
      migrationStagingDir,
      artworkCacheDir,
      tmpWorkDir,
    ]) {
      await dir.create(recursive: true);
    }
    return SandboxLayoutInfo(
      musicRootPath: musicRootDir.path,
      appSupportPath: appSupportDir.path,
      databasePath: databaseFile.path,
      importedLyricsPath: importedLyricsDir.path,
      deleteStagingPath: deleteStagingDir.path,
      cueStagingPath: cueStagingDir.path,
      migrationStagingPath: migrationStagingDir.path,
      artworkCachePath: artworkCacheDir.path,
      tmpWorkPath: tmpWorkDir.path,
      identitySession: _identitySession,
      isProtectedDataAvailable: _isProtectedDataAvailable,
    );
  }

  @override
  Future<FileOpResult> startMusicDirectorySnapshot({
    required String runId,
    int chunkSize = 200,
  }) async {
    if (!_isProtectedDataAvailable) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
        detail: 'Protected data is currently unavailable.',
      );
    }
    if (runId.isEmpty || chunkSize <= 0) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'runId must be non-empty and chunkSize must be > 0.',
      );
    }
    if (_activeSnapshots.containsKey(runId)) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.busy,
        retryable: true,
        detail: 'Snapshot run $runId is already active.',
      );
    }
    final state = _SnapshotRunState();
    _activeSnapshots[runId] = state;
    unawaited(_executeSnapshotRun(runId, chunkSize, state));
    return const FileOpResult.ok();
  }

  Future<void> _executeSnapshotRun(
    String runId,
    int chunkSize,
    _SnapshotRunState state,
  ) async {
    try {
      if (!await musicRootDir.exists()) {
        await musicRootDir.create(recursive: true);
      }
      final rootCanonical =
          p.canonicalize(musicRootDir.resolveSymbolicLinksSync());
      final entries = <SnapshotEntry>[];
      var encounteredFatalError = false;
      String? errorMessage;

      Future<void> walkDir(Directory dir, String relPrefix) async {
        if (state.cancelled) {
          return;
        }
        List<FileSystemEntity> children;
        try {
          children = await dir.list(recursive: false, followLinks: false).toList();
        } on FileSystemException catch (e) {
          encounteredFatalError = true;
          errorMessage = e.message;
          entries.add(
            SnapshotEntry(
              kind: SnapshotEntryKind.inaccessible,
              relativePath: relPrefix,
              pathSpelling: relPrefix,
              fileSizeBytes: 0,
              mtimeNs: 0,
              errorCode: _classifyFsException(e),
              errorDetail: e.message,
            ),
          );
          return;
        }
        children.sort(
          (a, b) => p.basename(a.path).compareTo(p.basename(b.path)),
        );
        for (final entity in children) {
          if (state.cancelled) {
            return;
          }
          final name = p.basename(entity.path);
          final relPath = relPrefix.isEmpty ? name : '$relPrefix/$name';
          final entityType =
              FileSystemEntity.typeSync(entity.path, followLinks: false);
          if (entityType == FileSystemEntityType.link) {
            entries.add(
              SnapshotEntry(
                kind: SnapshotEntryKind.inaccessible,
                relativePath: relPath,
                pathSpelling: relPath,
                fileSizeBytes: 0,
                mtimeNs: 0,
                errorCode: PlatformErrorCode.invalidPath,
                errorDetail: 'Symbolic links are not traversed inside Music root.',
              ),
            );
            continue;
          }
          try {
            final resolved =
                p.canonicalize(entity.resolveSymbolicLinksSync());
            if (!p.isWithin(rootCanonical, resolved)) {
              entries.add(
                SnapshotEntry(
                  kind: SnapshotEntryKind.inaccessible,
                  relativePath: relPath,
                  pathSpelling: relPath,
                  fileSizeBytes: 0,
                  mtimeNs: 0,
                  errorCode: PlatformErrorCode.invalidPath,
                  errorDetail: 'Resolved path escapes Music root.',
                ),
              );
              continue;
            }
            final stat = await entity.stat();
            final mtimeNs = stat.modified.microsecondsSinceEpoch * 1000;
            final sim = simulatedApfsMetadata[relPath];
            if (entity is Directory) {
              entries.add(
                SnapshotEntry(
                  kind: SnapshotEntryKind.directory,
                  relativePath: relPath,
                  pathSpelling: relPath,
                  fileSizeBytes: 0,
                  mtimeNs: mtimeNs,
                  volumeKey: sim?.volumeKey ?? volumeKey,
                  fsResourceKey: sim?.fsResourceKey,
                  documentId: sim?.documentId,
                  generationId: sim?.generationId,
                  fileProtection: 'completeUntilFirstUserAuthentication',
                ),
              );
              await walkDir(entity, relPath);
            } else if (entity is File) {
              entries.add(
                SnapshotEntry(
                  kind: _classifyEntryKind(name),
                  relativePath: relPath,
                  pathSpelling: relPath,
                  fileSizeBytes: stat.size,
                  mtimeNs: mtimeNs,
                  volumeKey: sim?.volumeKey ?? volumeKey,
                  fsResourceKey: sim?.fsResourceKey,
                  documentId: sim?.documentId,
                  generationId: sim?.generationId,
                  fileProtection: 'completeUntilFirstUserAuthentication',
                ),
              );
            }
          } on FileSystemException catch (e) {
            encounteredFatalError = true;
            errorMessage ??= e.message;
            entries.add(
              SnapshotEntry(
                kind: SnapshotEntryKind.inaccessible,
                relativePath: relPath,
                pathSpelling: relPath,
                fileSizeBytes: 0,
                mtimeNs: 0,
                errorCode: _classifyFsException(e),
                errorDetail: e.message,
              ),
            );
          }
        }
      }

      await walkDir(musicRootDir, '');

      if (state.cancelled) {
        _emitSnapshotChunk(
          SnapshotChunk(
            runId: runId,
            chunkSeq: 0,
            isLast: true,
            completedFullEnum: false,
            entries: const [],
            errorMessage: 'cancelled',
          ),
        );
        return;
      }

      if (entries.isEmpty) {
        _emitSnapshotChunk(
          SnapshotChunk(
            runId: runId,
            chunkSeq: 0,
            isLast: true,
            completedFullEnum: !encounteredFatalError,
            entries: const [],
            errorMessage: errorMessage,
          ),
        );
        return;
      }

      var chunkSeq = 0;
      for (var i = 0; i < entries.length; i += chunkSize) {
        if (state.cancelled) {
          _emitSnapshotChunk(
            SnapshotChunk(
              runId: runId,
              chunkSeq: chunkSeq,
              isLast: true,
              completedFullEnum: false,
              entries: const [],
              errorMessage: 'cancelled',
            ),
          );
          return;
        }
        final end = math.min(i + chunkSize, entries.length);
        final isLast = end >= entries.length;
        final chunkEntries = List<SnapshotEntry>.unmodifiable(
          entries.sublist(i, end),
        );

        Completer<void>? ackCompleter;
        if (!isLast) {
          ackCompleter = Completer<void>();
          state.awaitingChunkSeq = chunkSeq;
          state.ackCompleter = ackCompleter;
        }

        _emitSnapshotChunk(
          SnapshotChunk(
            runId: runId,
            chunkSeq: chunkSeq,
            isLast: isLast,
            completedFullEnum: isLast && !encounteredFatalError,
            entries: chunkEntries,
            errorMessage: isLast ? errorMessage : null,
          ),
        );

        if (ackCompleter != null) {
          await ackCompleter.future;
        }
        chunkSeq++;
      }
    } finally {
      _activeSnapshots.remove(runId);
    }
  }

  void _emitSnapshotChunk(SnapshotChunk chunk) {
    if (!_snapshotController.isClosed) {
      _snapshotController.add(chunk);
    }
  }

  SnapshotEntryKind _classifyEntryKind(String fileName) {
    final ext = p.extension(fileName).toLowerCase();
    if (_kAudioExtensions.contains(ext)) {
      return SnapshotEntryKind.audioFile;
    }
    if (ext == '.cue') {
      return SnapshotEntryKind.cueSheet;
    }
    if (_kLyricExtensions.contains(ext)) {
      return SnapshotEntryKind.lyricFile;
    }
    if (ext == '.log') {
      return SnapshotEntryKind.ripLog;
    }
    if (_kCoverExtensions.contains(ext)) {
      return SnapshotEntryKind.coverImage;
    }
    return SnapshotEntryKind.otherFile;
  }

  @override
  Future<void> ackSnapshotChunk({
    required String runId,
    required int chunkSeq,
  }) async {
    final state = _activeSnapshots[runId];
    if (state == null) {
      return;
    }
    if (state.awaitingChunkSeq == chunkSeq &&
        state.ackCompleter != null &&
        !state.ackCompleter!.isCompleted) {
      state.awaitingChunkSeq = null;
      state.ackCompleter!.complete();
      state.ackCompleter = null;
    }
  }

  @override
  Future<void> cancelMusicDirectorySnapshot({required String runId}) async {
    final state = _activeSnapshots[runId];
    if (state == null) {
      return;
    }
    state.cancelled = true;
    if (state.ackCompleter != null && !state.ackCompleter!.isCompleted) {
      state.ackCompleter!.complete();
      state.ackCompleter = null;
    }
  }

  @override
  Future<FileIdentityResult> inspectFileIdentity(String relativePath) async {
    if (!_isProtectedDataAvailable) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        errorDetail: 'Protected data unavailable.',
      );
    }
    final file = _SandboxPathGuard.resolveSafeFile(musicRootDir, relativePath);
    if (file == null) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: PlatformErrorCode.invalidPath,
        errorDetail: 'Invalid or unsafe relative path.',
      );
    }
    try {
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.notFound) {
        return FileIdentityResult(
          exists: false,
          relativePath: relativePath,
          errorCode: PlatformErrorCode.none,
        );
      }
      if (stat.type != FileSystemEntityType.file) {
        return FileIdentityResult(
          exists: false,
          relativePath: relativePath,
          errorCode: PlatformErrorCode.invalidPath,
          errorDetail: 'Path does not refer to a regular file.',
        );
      }
      final sim = simulatedApfsMetadata[relativePath];
      return FileIdentityResult(
        exists: true,
        relativePath: relativePath,
        pathSpelling: relativePath,
        fileSizeBytes: stat.size,
        mtimeNs: stat.modified.microsecondsSinceEpoch * 1000,
        volumeKey: sim?.volumeKey ?? volumeKey,
        fsResourceKey: sim?.fsResourceKey,
        documentId: sim?.documentId,
        generationId: sim?.generationId,
        fileProtection: 'completeUntilFirstUserAuthentication',
        errorCode: PlatformErrorCode.none,
      );
    } on FileSystemException catch (e) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: _classifyFsException(e),
        errorDetail: e.message,
      );
    }
  }

  @override
  Future<FileIdentityResult> computeHashes(
    String relativePath, {
    ExpectedFileVersion? expected,
    bool computeQuickHash = true,
    bool computeFullHash = false,
  }) async {
    if (!_isProtectedDataAvailable) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        errorDetail: 'Protected data unavailable.',
      );
    }
    final file = _SandboxPathGuard.resolveSafeFile(musicRootDir, relativePath);
    if (file == null) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: PlatformErrorCode.invalidPath,
        errorDetail: 'Invalid or unsafe relative path.',
      );
    }
    if (!await file.exists()) {
      return FileIdentityResult(
        exists: false,
        relativePath: relativePath,
        errorCode: PlatformErrorCode.notFound,
        errorDetail: 'File not found.',
      );
    }
    final sim = simulatedApfsMetadata[relativePath];
    final comp = await _computeFileHashesSafely(
      file,
      computeQuickHash: computeQuickHash,
      computeFullHash: computeFullHash,
      expected: expected,
      volumeKey: sim?.volumeKey ?? volumeKey,
      fsResourceKey: sim?.fsResourceKey,
      generationId: sim?.generationId,
    );
    return FileIdentityResult(
      exists: comp.errorCode != PlatformErrorCode.notFound,
      relativePath: relativePath,
      pathSpelling: relativePath,
      fileSizeBytes: comp.fileSizeBytes,
      mtimeNs: comp.mtimeNs,
      volumeKey: sim?.volumeKey ?? volumeKey,
      fsResourceKey: sim?.fsResourceKey,
      documentId: sim?.documentId,
      generationId: sim?.generationId,
      fileProtection: 'completeUntilFirstUserAuthentication',
      quickContentHash: comp.quickContentHash,
      fullContentHash: comp.fullContentHash,
      errorCode: comp.errorCode,
      errorDetail: comp.errorDetail,
    );
  }

  @override
  Future<FileOpResult> movePhysicalFile({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  }) async {
    if (!_isProtectedDataAvailable) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
        relativePath: srcRelPath,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(opId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId.',
      );
    }
    final srcFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, srcRelPath);
    final dstFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, dstRelPath);
    if (srcFile == null || dstFile == null) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidPath,
        relativePath: srcFile == null ? srcRelPath : dstRelPath,
        detail: 'Unsafe source or destination relative path.',
      );
    }
    if (srcRelPath == dstRelPath) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.conflict,
        relativePath: dstRelPath,
        detail: 'Source and destination paths are identical.',
      );
    }
    if (await dstFile.exists() || await Directory(dstFile.path).exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.alreadyExists,
        relativePath: dstRelPath,
        detail: 'Destination already exists; overwrite is forbidden.',
      );
    }
    final sim = simulatedApfsMetadata[srcRelPath];
    final verify = await _computeFileHashesSafely(
      srcFile,
      computeQuickHash: expected.quickContentHash != null,
      computeFullHash: expected.fullContentHash != null,
      expected: expected,
      volumeKey: sim?.volumeKey ?? volumeKey,
      fsResourceKey: sim?.fsResourceKey,
      generationId: sim?.generationId,
    );
    if (!verify.ok) {
      return FileOpResult.failure(
        errorCode: verify.errorCode,
        retryable: verify.errorCode == PlatformErrorCode.ioError,
        relativePath: srcRelPath,
        detail: verify.errorDetail,
      );
    }

    try {
      await dstFile.parent.create(recursive: true);
      await srcFile.rename(dstFile.path);
      if (sim != null) {
        simulatedApfsMetadata.remove(srcRelPath);
        simulatedApfsMetadata[dstRelPath] = sim;
      }
      return FileOpResult.ok(relativePath: dstRelPath);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: dstRelPath,
        detail: e.message,
      );
    }
  }

  @override
  Future<FileOpResult> moveOrRenameFolder({
    required String opId,
    required String srcRelPath,
    required String dstRelPath,
    required List<FolderMoveManifestItem> manifest,
  }) async {
    if (!_isProtectedDataAvailable) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
        relativePath: srcRelPath,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(opId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId.',
      );
    }
    final srcDir = _SandboxPathGuard.resolveSafeDir(musicRootDir, srcRelPath);
    final dstDir = _SandboxPathGuard.resolveSafeDir(musicRootDir, dstRelPath);
    if (srcDir == null || dstDir == null) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidPath,
        relativePath: srcDir == null ? srcRelPath : dstRelPath,
        detail: 'Root folder or unsafe folder paths are rejected.',
      );
    }
    if (srcRelPath == dstRelPath || dstRelPath.startsWith('$srcRelPath/')) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.conflict,
        relativePath: dstRelPath,
        detail: 'Cannot move a folder into itself or its subtree.',
      );
    }
    if (!await srcDir.exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.notFound,
        relativePath: srcRelPath,
        detail: 'Source folder does not exist.',
      );
    }
    if (await dstDir.exists() || await File(dstDir.path).exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.alreadyExists,
        relativePath: dstRelPath,
        detail: 'Destination folder already exists.',
      );
    }

    // Verify all manifest items before executing the folder move.
    for (final item in manifest) {
      final itemSrc =
          _SandboxPathGuard.resolveSafeFile(musicRootDir, item.srcRelPath);
      final itemDst =
          _SandboxPathGuard.resolveSafeFile(musicRootDir, item.dstRelPath);
      if (itemSrc == null || itemDst == null) {
        return FileOpResult.failure(
          errorCode: PlatformErrorCode.invalidPath,
          relativePath: item.srcRelPath,
          detail: 'Unsafe path in folder move manifest.',
        );
      }
      if (!item.srcRelPath.startsWith('$srcRelPath/') ||
          !item.dstRelPath.startsWith('$dstRelPath/')) {
        return FileOpResult.failure(
          errorCode: PlatformErrorCode.invalidArgument,
          relativePath: item.srcRelPath,
          detail: 'Manifest item outside source/destination folder scope.',
        );
      }
      final sim = simulatedApfsMetadata[item.srcRelPath];
      final verify = await _computeFileHashesSafely(
        itemSrc,
        computeQuickHash: item.expected.quickContentHash != null,
        computeFullHash: item.expected.fullContentHash != null,
        expected: item.expected,
        volumeKey: sim?.volumeKey ?? volumeKey,
        fsResourceKey: sim?.fsResourceKey,
        generationId: sim?.generationId,
      );
      if (!verify.ok) {
        return FileOpResult.failure(
          errorCode: verify.errorCode,
          relativePath: item.srcRelPath,
          detail: verify.errorDetail,
        );
      }
    }

    try {
      await dstDir.parent.create(recursive: true);
      await srcDir.rename(dstDir.path);
      for (final item in manifest) {
        final sim = simulatedApfsMetadata.remove(item.srcRelPath);
        if (sim != null) {
          simulatedApfsMetadata[item.dstRelPath] = sim;
        }
        final movedFile =
            _SandboxPathGuard.resolveSafeFile(musicRootDir, item.dstRelPath);
        if (movedFile == null || !await movedFile.exists()) {
          return FileOpResult.failure(
            errorCode: PlatformErrorCode.ioError,
            relativePath: item.dstRelPath,
            detail: 'Post-move verification failed for manifest item.',
          );
        }
      }
      return FileOpResult.ok(relativePath: dstRelPath);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: dstRelPath,
        detail: e.message,
      );
    }
  }

  File _stagedDeleteFile(String opId, String entryId) {
    return File(p.join(deleteStagingDir.path, opId, '$entryId.staged'));
  }

  @override
  Future<FileOpResult> stageDeleteToAppSupport({
    required String srcRelPath,
    required String opId,
    required String entryId,
    required ExpectedFileVersion expected,
  }) async {
    if (!_isProtectedDataAvailable) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
        relativePath: srcRelPath,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(opId) ||
        !_SandboxPathGuard.isValidSingleSegment(entryId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId or entryId.',
      );
    }
    final srcFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, srcRelPath);
    if (srcFile == null) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidPath,
        relativePath: srcRelPath,
      );
    }
    final stageFile = _stagedDeleteFile(opId, entryId);
    if (await stageFile.exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.alreadyExists,
        relativePath: srcRelPath,
        detail: 'Staged delete slot already occupied.',
      );
    }
    final sim = simulatedApfsMetadata[srcRelPath];
    final verify = await _computeFileHashesSafely(
      srcFile,
      computeQuickHash: expected.quickContentHash != null,
      computeFullHash: expected.fullContentHash != null,
      expected: expected,
      volumeKey: sim?.volumeKey ?? volumeKey,
      fsResourceKey: sim?.fsResourceKey,
      generationId: sim?.generationId,
    );
    if (!verify.ok) {
      return FileOpResult.failure(
        errorCode: verify.errorCode,
        relativePath: srcRelPath,
        detail: verify.errorDetail,
      );
    }
    try {
      await stageFile.parent.create(recursive: true);
      await srcFile.rename(stageFile.path);
      return FileOpResult.ok(relativePath: srcRelPath);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: srcRelPath,
        detail: e.message,
      );
    }
  }

  @override
  Future<FileOpResult> restoreStagedDelete({
    required String opId,
    required String entryId,
    required String dstRelPath,
    required ExpectedFileVersion expected,
  }) async {
    if (!_isProtectedDataAvailable) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
        relativePath: dstRelPath,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(opId) ||
        !_SandboxPathGuard.isValidSingleSegment(entryId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId or entryId.',
      );
    }
    final dstFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, dstRelPath);
    if (dstFile == null) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidPath,
        relativePath: dstRelPath,
      );
    }
    if (await dstFile.exists() || await Directory(dstFile.path).exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.alreadyExists,
        relativePath: dstRelPath,
        detail: 'Cannot restore staged delete over existing file.',
      );
    }
    final stageFile = _stagedDeleteFile(opId, entryId);
    if (!await stageFile.exists()) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.notFound,
        relativePath: dstRelPath,
        detail: 'Staged delete file not found.',
      );
    }
    final verify = await _computeFileHashesSafely(
      stageFile,
      computeQuickHash: expected.quickContentHash != null,
      computeFullHash: expected.fullContentHash != null,
      expected: ExpectedFileVersion(
        fileSizeBytes: expected.fileSizeBytes,
        quickContentHash: expected.quickContentHash,
        fullContentHash: expected.fullContentHash,
      ),
    );
    if (!verify.ok) {
      return FileOpResult.failure(
        errorCode: verify.errorCode,
        relativePath: dstRelPath,
        detail: verify.errorDetail,
      );
    }
    try {
      await dstFile.parent.create(recursive: true);
      await stageFile.rename(dstFile.path);
      await _deleteDirIfEmpty(stageFile.parent);
      return FileOpResult.ok(relativePath: dstRelPath);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: dstRelPath,
        detail: e.message,
      );
    }
  }

  @override
  Future<FileOpResult> unlinkVerifiedStage({
    required String opId,
    required String entryId,
    required int expectedSizeBytes,
    required String expectedFullHash,
  }) async {
    if (!_isProtectedDataAvailable) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        retryable: true,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(opId) ||
        !_SandboxPathGuard.isValidSingleSegment(entryId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId or entryId.',
      );
    }
    final stageFile = _stagedDeleteFile(opId, entryId);
    if (!await stageFile.exists()) {
      // Idempotent cleanup per §4.
      return const FileOpResult.ok(detail: 'Staged entry already unlinked.');
    }
    final verify = await _computeFileHashesSafely(
      stageFile,
      computeQuickHash: false,
      computeFullHash: true,
      expected: ExpectedFileVersion(
        fileSizeBytes: expectedSizeBytes,
        fullContentHash: expectedFullHash,
      ),
    );
    if (!verify.ok) {
      return FileOpResult.failure(
        errorCode: verify.errorCode,
        detail: verify.errorDetail,
      );
    }
    try {
      await stageFile.delete();
      await _deleteDirIfEmpty(stageFile.parent);
      return const FileOpResult.ok();
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        detail: e.message,
      );
    }
  }

  @override
  Future<ArtworkThumbResult> generateArtworkThumbnail({
    required String relativePath,
    required String artworkSha256,
    required int maxPx,
  }) async {
    if (!_SandboxPathGuard.isValidSingleSegment(artworkSha256) || maxPx <= 0) {
      return const ArtworkThumbResult(
        success: false,
        sizeBytes: 0,
        width: 0,
        height: 0,
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid artworkSha256 or maxPx.',
      );
    }
    final srcFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, relativePath);
    if (srcFile == null) {
      return const ArtworkThumbResult(
        success: false,
        sizeBytes: 0,
        width: 0,
        height: 0,
        errorCode: PlatformErrorCode.invalidPath,
        detail: 'Unsafe artwork source relative path.',
      );
    }
    if (!await srcFile.exists()) {
      return const ArtworkThumbResult(
        success: false,
        sizeBytes: 0,
        width: 0,
        height: 0,
        errorCode: PlatformErrorCode.notFound,
        detail: 'Artwork source file not found.',
      );
    }
    try {
      final rawBytes = await srcFile.readAsBytes();
      final ext = p.extension(relativePath).toLowerCase();
      Uint8List? imageBytes;
      if (_kCoverExtensions.contains(ext)) {
        imageBytes = rawBytes;
      } else {
        imageBytes = _extractEmbeddedArtworkBytes(rawBytes);
      }
      if (imageBytes == null || imageBytes.isEmpty) {
        return const ArtworkThumbResult(
          success: false,
          sizeBytes: 0,
          width: 0,
          height: 0,
          errorCode: PlatformErrorCode.notFound,
          detail: 'No artwork image found in source file.',
        );
      }
      final bucketDir = Directory(p.join(artworkCacheDir.path, '$maxPx'));
      await bucketDir.create(recursive: true);
      final outExt = _sniffImageExtension(imageBytes);
      final cacheRelPath = '$maxPx/$artworkSha256$outExt';
      final outFile = File(p.join(artworkCacheDir.path, '$maxPx', '$artworkSha256$outExt'));
      await outFile.writeAsBytes(imageBytes, flush: true);
      final (w, h) = _parseImageDimensions(imageBytes, maxPx);
      return ArtworkThumbResult(
        success: true,
        cacheRelPath: cacheRelPath,
        sizeBytes: imageBytes.length,
        width: w,
        height: h,
        errorCode: PlatformErrorCode.none,
      );
    } on FileSystemException catch (e) {
      return ArtworkThumbResult(
        success: false,
        sizeBytes: 0,
        width: 0,
        height: 0,
        errorCode: _classifyFsException(e),
        detail: e.message,
      );
    }
  }

  @override
  Future<FileOpResult> clearArtworkCacheAndOrphanJobs({
    required List<String> activeJobIds,
  }) async {
    try {
      // 1. Clear rebuildable artwork cache only.
      if (await artworkCacheDir.exists()) {
        await for (final entity in artworkCacheDir.list(followLinks: false)) {
          await entity.delete(recursive: true);
        }
      }
      // 2. Clear tmp/fidelune-work/jobs/<id> excluding active leases.
      final activeSet = activeJobIds.toSet();
      if (await tmpWorkDir.exists()) {
        await for (final entity in tmpWorkDir.list(followLinks: false)) {
          final id = p.basename(entity.path);
          if (!activeSet.contains(id)) {
            await entity.delete(recursive: true);
          }
        }
      }
      return const FileOpResult.ok();
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        detail: e.message,
      );
    }
  }

  @override
  Future<StorageBreakdownInfo> measureStorageBreakdown() async {
    final musicBytes = await _directorySizeBytes(musicRootDir);
    final dbAndOrgBytes = await _directorySizeBytes(appSupportDir);
    final artBytes = await _directorySizeBytes(artworkCacheDir);
    final tmpBytes = await _directorySizeBytes(tmpWorkDir);
    return StorageBreakdownInfo(
      musicBytes: musicBytes,
      databaseAndOrgBytes: dbAndOrgBytes,
      artworkCacheBytes: artBytes,
      tmpWorkBytes: tmpBytes,
      availableDiskBytes: 10 * 1024 * 1024 * 1024,
    );
  }

  @override
  Future<FileOpResult> shareFile({
    required String relativePath,
    required ExpectedFileVersion expected,
  }) async {
    final file = _SandboxPathGuard.resolveSafeFile(musicRootDir, relativePath);
    if (file == null) {
      return FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidPath,
        relativePath: relativePath,
      );
    }
    final sim = simulatedApfsMetadata[relativePath];
    final verify = await _computeFileHashesSafely(
      file,
      computeQuickHash: expected.quickContentHash != null,
      computeFullHash: expected.fullContentHash != null,
      expected: expected,
      volumeKey: sim?.volumeKey ?? volumeKey,
      fsResourceKey: sim?.fsResourceKey,
      generationId: sim?.generationId,
    );
    if (!verify.ok) {
      return FileOpResult.failure(
        errorCode: verify.errorCode,
        relativePath: relativePath,
        detail: verify.errorDetail,
      );
    }
    sharedRelativePaths.add(relativePath);
    return FileOpResult.ok(relativePath: relativePath);
  }

  @override
  Future<FileOpResult> exportFileViaPicker({
    required String tmpRelPath,
    required String suggestedName,
  }) async {
    if (!_SandboxPathGuard.isValidSingleSegment(suggestedName)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid suggestedName.',
      );
    }
    final srcFile = _SandboxPathGuard.resolveSafeFile(tmpWorkDir, tmpRelPath);
    if (srcFile == null || !await srcFile.exists()) {
      return FileOpResult.failure(
        errorCode: srcFile == null
            ? PlatformErrorCode.invalidPath
            : PlatformErrorCode.notFound,
        relativePath: tmpRelPath,
        detail: 'Temporary export file not found.',
      );
    }
    try {
      if (_exportOutputDir != null) {
        await _exportOutputDir.create(recursive: true);
        final target = File(p.join(_exportOutputDir.path, suggestedName));
        await srcFile.copy(target.path);
        exportedFilePaths.add(target.path);
      } else {
        exportedFilePaths.add(srcFile.path);
      }
      return FileOpResult.ok(relativePath: tmpRelPath);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: tmpRelPath,
        detail: e.message,
      );
    }
  }

  @override
  Future<List<String>> importFileViaPicker({
    required List<String> allowedUtis,
    String? targetSubdirRelPath,
  }) async {
    if (_queuedImportFiles.isEmpty) {
      return const [];
    }
    Directory targetDir = musicRootDir;
    var prefix = '';
    if (targetSubdirRelPath != null && targetSubdirRelPath.isNotEmpty) {
      final resolved =
          _SandboxPathGuard.resolveSafeDir(musicRootDir, targetSubdirRelPath);
      if (resolved == null) {
        return const [];
      }
      targetDir = resolved;
      prefix = '$targetSubdirRelPath/';
    }
    await targetDir.create(recursive: true);
    final imported = <String>[];
    while (_queuedImportFiles.isNotEmpty) {
      final src = _queuedImportFiles.removeAt(0);
      if (!await src.exists()) {
        continue;
      }
      final baseName = p.basename(src.path);
      if (!_SandboxPathGuard.isValidSingleSegment(baseName)) {
        continue;
      }
      final dst = File(p.join(targetDir.path, baseName));
      if (await dst.exists()) {
        continue;
      }
      await src.copy(dst.path);
      imported.add('$prefix$baseName');
    }
    return imported;
  }

  @override
  Future<FileOpResult> copyImportedLyric({
    required String externalTempUrl,
    required String destFileName,
  }) async {
    if (!_SandboxPathGuard.isValidSingleSegment(destFileName)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid destFileName.',
      );
    }
    final srcPath = externalTempUrl.startsWith('file://')
        ? Uri.parse(externalTempUrl).toFilePath()
        : externalTempUrl;
    final srcFile = File(srcPath);
    if (!await srcFile.exists()) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.notFound,
        detail: 'External lyric file does not exist.',
      );
    }
    try {
      await importedLyricsDir.create(recursive: true);
      final dstFile = File(p.join(importedLyricsDir.path, destFileName));
      final tmpFile = File(
        p.join(importedLyricsDir.path, '.$destFileName.${const Uuid().v4()}.tmp'),
      );
      await srcFile.copy(tmpFile.path);
      await tmpFile.rename(dstFile.path);
      return FileOpResult.ok(relativePath: destFileName);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: destFileName,
        detail: e.message,
      );
    }
  }

  @override
  Future<FileOpResult> deletePrivateLyric(String fileName) async {
    if (!_SandboxPathGuard.isValidSingleSegment(fileName)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid private lyric filename.',
      );
    }
    final file = File(p.join(importedLyricsDir.path, fileName));
    if (!await file.exists()) {
      return FileOpResult.ok(relativePath: fileName);
    }
    try {
      await file.delete();
      return FileOpResult.ok(relativePath: fileName);
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        relativePath: fileName,
        detail: e.message,
      );
    }
  }

  @override
  Future<CueTransformResult> startCueTransform(CueTransformTask task) async {
    if (!_isProtectedDataAvailable) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.protectedDataUnavailable,
        detail: 'Protected data unavailable.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    if (!_SandboxPathGuard.isValidSingleSegment(task.opId)) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    if (task.codec.toLowerCase() != 'wav') {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.unsupportedFormat,
        detail:
            'Desktop fallback supports lossless PCM WAV transforms; ${task.codec} requires native iOS codec bridge.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    if (task.sourceRelPaths.isEmpty || task.tracks.isEmpty) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'CUE transform requires non-empty inputs and track specs.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    final targetDir = _SandboxPathGuard.resolveSafeDir(
      musicRootDir,
      task.targetDirRelPath,
      allowEmpty: true,
    );
    if (targetDir == null) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.invalidPath,
        detail: 'Unsafe targetDirRelPath.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    // Verify all source audio inputs against expectedInputs.
    final resolvedInputs = <File>[];
    final inputHashes = <String>[];
    final inputSizes = <int>[];
    for (var i = 0; i < task.sourceRelPaths.length; i++) {
      final rel = task.sourceRelPaths[i];
      final file = _SandboxPathGuard.resolveSafeFile(musicRootDir, rel);
      if (file == null) {
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: 'Unsafe source path: $rel',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      final expected =
          i < task.expectedInputs.length ? task.expectedInputs[i] : null;
      final sim = simulatedApfsMetadata[rel];
      final comp = await _computeFileHashesSafely(
        file,
        computeQuickHash: expected?.quickContentHash != null,
        computeFullHash: true,
        expected: expected,
        volumeKey: sim?.volumeKey ?? volumeKey,
        fsResourceKey: sim?.fsResourceKey,
        generationId: sim?.generationId,
      );
      if (!comp.ok) {
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: comp.errorCode,
          detail: comp.errorDetail,
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      resolvedInputs.add(file);
      inputHashes.add(comp.fullContentHash!);
      inputSizes.add(comp.fileSizeBytes);
    }

    final opStagingDir = Directory(p.join(cueStagingDir.path, task.opId));
    final stagedOutputsDir = Directory(p.join(opStagingDir.path, 'outputs'));
    final stagedOldInputsDir = Directory(p.join(opStagingDir.path, 'old_inputs'));
    await stagedOutputsDir.create(recursive: true);
    await stagedOldInputsDir.create(recursive: true);

    try {
      if (task.kind == CueTransformKind.split1ToN) {
        return await _runWavSplit(
          task: task,
          inputFile: resolvedInputs.single,
          inputSize: inputSizes.single,
          inputHash: inputHashes.single,
          targetDir: targetDir,
          opStagingDir: opStagingDir,
          stagedOutputsDir: stagedOutputsDir,
          stagedOldInputsDir: stagedOldInputsDir,
        );
      } else {
        return await _runWavMerge(
          task: task,
          inputFiles: resolvedInputs,
          inputSizes: inputSizes,
          inputHashes: inputHashes,
          targetDir: targetDir,
          opStagingDir: opStagingDir,
          stagedOutputsDir: stagedOutputsDir,
          stagedOldInputsDir: stagedOldInputsDir,
        );
      }
    } on FileSystemException catch (e) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: _classifyFsException(e),
        detail: e.message,
        outputFiles: const [],
        pcmVerified: false,
      );
    }
  }

  Future<CueTransformResult> _runWavSplit({
    required CueTransformTask task,
    required File inputFile,
    required int inputSize,
    required String inputHash,
    required Directory targetDir,
    required Directory opStagingDir,
    required Directory stagedOutputsDir,
    required Directory stagedOldInputsDir,
  }) async {
    final parsed = _parseWavBytes(await inputFile.readAsBytes());
    if (parsed == null || parsed.audioFormat != 1) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.corruptFormat,
        detail: 'Input WAV is unreadable or not uncompressed PCM.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    final blockAlign = parsed.channels * (parsed.bitDepth ~/ 8);
    final stagedFiles = <({File stagedFile, String targetRelPath, int frames})>[];
    final targetPrefix =
        task.targetDirRelPath.isEmpty ? '' : '${task.targetDirRelPath}/';

    final expectedPcmSink = _SingleDigestSink();
    final expectedPcmHasher = sha256.startChunkedConversion(expectedPcmSink);

    var previousEnd = 0;
    for (final spec in task.tracks) {
      if (spec.startFrame < previousEnd ||
          spec.endFrame <= spec.startFrame ||
          spec.endFrame > parsed.totalPcmFrames) {
        expectedPcmHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.invalidArgument,
          detail:
              'Invalid or overlapping frame range [${spec.startFrame}, ${spec.endFrame}) for track ${spec.cueTrackNo}.',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      previousEnd = spec.endFrame;

      final fileName = spec.outputFileName ??
          '${spec.cueTrackNo.toString().padLeft(2, '0')} - ${task.targetBaseName}.wav';
      if (!_SandboxPathGuard.isValidSingleSegment(fileName)) {
        expectedPcmHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: 'Invalid output filename: $fileName',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      final targetRel = '$targetPrefix$fileName';
      final dstFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, targetRel);
      if (dstFile == null) {
        expectedPcmHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.invalidPath,
          detail: 'Unsafe destination path: $targetRel',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      if (await dstFile.exists()) {
        expectedPcmHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.alreadyExists,
          detail: 'Target output already exists: $targetRel',
          outputFiles: const [],
          pcmVerified: false,
        );
      }

      final startByte = parsed.dataOffset + spec.startFrame * blockAlign;
      final endByte = parsed.dataOffset + spec.endFrame * blockAlign;
      final slice = Uint8List.sublistView(parsed.rawBytes, startByte, endByte);
      expectedPcmHasher.add(slice);

      final wavBytes = _encodePcmWav(
        pcmBytes: slice,
        sampleRate: parsed.sampleRate,
        channels: parsed.channels,
        bitDepth: parsed.bitDepth,
      );
      final stagedFile = File(p.join(stagedOutputsDir.path, fileName));
      await stagedFile.writeAsBytes(wavBytes, flush: true);
      stagedFiles.add((
        stagedFile: stagedFile,
        targetRelPath: targetRel,
        frames: spec.endFrame - spec.startFrame,
      ));
    }
    expectedPcmHasher.close();
    final expectedDigest = expectedPcmSink.value.toString();

    // Independent PCM re-decode verification of all staged outputs.
    final verifiedSink = _SingleDigestSink();
    final verifiedHasher = sha256.startChunkedConversion(verifiedSink);
    final outputInfos = <CueTransformOutputFile>[];
    for (final item in stagedFiles) {
      final bytes = await item.stagedFile.readAsBytes();
      final redecoded = _parseWavBytes(bytes);
      if (redecoded == null ||
          redecoded.sampleRate != parsed.sampleRate ||
          redecoded.channels != parsed.channels ||
          redecoded.bitDepth != parsed.bitDepth ||
          redecoded.totalPcmFrames != item.frames) {
        verifiedHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.corruptFormat,
          detail: 'Independent PCM verification failed for ${item.targetRelPath}.',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      final pcmSlice = Uint8List.sublistView(
        redecoded.rawBytes,
        redecoded.dataOffset,
        redecoded.dataOffset + redecoded.dataSize,
      );
      verifiedHasher.add(pcmSlice);
      outputInfos.add(
        CueTransformOutputFile(
          relativePath: item.targetRelPath,
          fileSizeBytes: bytes.length,
          fullContentHash: sha256.convert(bytes).toString(),
          totalPcmFrames: redecoded.totalPcmFrames,
        ),
      );
    }
    verifiedHasher.close();
    final actualDigest = verifiedSink.value.toString();
    if (actualDigest != expectedDigest) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.corruptFormat,
        detail: 'PCM digest mismatch after WAV split re-decode.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    // Publish staged outputs exclusively to target directory.
    await targetDir.create(recursive: true);
    final publishedRelPaths = <String>[];
    for (final item in stagedFiles) {
      final dstFile =
          _SandboxPathGuard.resolveSafeFile(musicRootDir, item.targetRelPath)!;
      if (await dstFile.exists()) {
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.alreadyExists,
          detail: 'Concurrent target conflict: ${item.targetRelPath}',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      await item.stagedFile.rename(dstFile.path);
      publishedRelPaths.add(item.targetRelPath);
    }

    // Move original input audio (and source CUE if provided) reversibly into cue_staging.
    final movedInputs = <Map<String, Object?>>[];
    const stagedAudioName = 'input_0.staged';
    await inputFile.rename(p.join(stagedOldInputsDir.path, stagedAudioName));
    movedInputs.add({
      'origRelPath': task.sourceRelPaths.single,
      'stagedName': stagedAudioName,
      'sizeBytes': inputSize,
      'fullHash': inputHash,
    });

    if (task.sourceCueRelPath != null) {
      final cueFile =
          _SandboxPathGuard.resolveSafeFile(musicRootDir, task.sourceCueRelPath!);
      if (cueFile != null && await cueFile.exists()) {
        final cueBytes = await cueFile.readAsBytes();
        const stagedCueName = 'input_cue.staged';
        await cueFile.rename(p.join(stagedOldInputsDir.path, stagedCueName));
        movedInputs.add({
          'origRelPath': task.sourceCueRelPath,
          'stagedName': stagedCueName,
          'sizeBytes': cueBytes.length,
          'fullHash': sha256.convert(cueBytes).toString(),
        });
      }
    }

    final manifestFile = File(p.join(opStagingDir.path, 'manifest.json'));
    await manifestFile.writeAsString(
      jsonEncode({
        'opId': task.opId,
        'publishedRelPaths': publishedRelPaths,
        'movedInputs': movedInputs,
        'pcmDigestSha256': actualDigest,
      }),
      flush: true,
    );

    return CueTransformResult(
      success: true,
      opId: task.opId,
      errorCode: PlatformErrorCode.none,
      outputFiles: outputInfos,
      outputCueRelPath: null,
      pcmVerified: true,
      pcmDigestSha256: actualDigest,
    );
  }

  Future<CueTransformResult> _runWavMerge({
    required CueTransformTask task,
    required List<File> inputFiles,
    required List<int> inputSizes,
    required List<String> inputHashes,
    required Directory targetDir,
    required Directory opStagingDir,
    required Directory stagedOutputsDir,
    required Directory stagedOldInputsDir,
  }) async {
    if (!_SandboxPathGuard.isValidSingleSegment(task.targetBaseName)) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.invalidPath,
        detail: 'Invalid targetBaseName.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    final targetPrefix =
        task.targetDirRelPath.isEmpty ? '' : '${task.targetDirRelPath}/';
    final outWavName = '${task.targetBaseName}.wav';
    final outCueName = '${task.targetBaseName}.cue';
    final outWavRel = '$targetPrefix$outWavName';
    final outCueRel = '$targetPrefix$outCueName';

    final dstWav = _SandboxPathGuard.resolveSafeFile(musicRootDir, outWavRel);
    final dstCue = _SandboxPathGuard.resolveSafeFile(musicRootDir, outCueRel);
    if (dstWav == null || dstCue == null) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.invalidPath,
        detail: 'Unsafe merge destination path.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    if (await dstWav.exists() || await dstCue.exists()) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.alreadyExists,
        detail: 'Merge target WAV or CUE already exists.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    int? sampleRate;
    int? channels;
    int? bitDepth;
    final pcmBuilder = BytesBuilder(copy: false);
    final expectedSink = _SingleDigestSink();
    final expectedHasher = sha256.startChunkedConversion(expectedSink);
    final trackStartFrames = <int>[];
    var totalFrames = 0;

    for (final file in inputFiles) {
      final parsed = _parseWavBytes(await file.readAsBytes());
      if (parsed == null || parsed.audioFormat != 1) {
        expectedHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.corruptFormat,
          detail: 'One or more merge inputs are unreadable or non-PCM WAV.',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      sampleRate ??= parsed.sampleRate;
      channels ??= parsed.channels;
      bitDepth ??= parsed.bitDepth;
      if (parsed.sampleRate != sampleRate ||
          parsed.channels != channels ||
          parsed.bitDepth != bitDepth) {
        expectedHasher.close();
        return CueTransformResult(
          success: false,
          opId: task.opId,
          errorCode: PlatformErrorCode.conflict,
          detail: 'Merge inputs have incompatible PCM sample rate/bit depth/channels.',
          outputFiles: const [],
          pcmVerified: false,
        );
      }
      trackStartFrames.add(totalFrames);
      final pcmSlice = Uint8List.sublistView(
        parsed.rawBytes,
        parsed.dataOffset,
        parsed.dataOffset + parsed.dataSize,
      );
      expectedHasher.add(pcmSlice);
      pcmBuilder.add(pcmSlice);
      totalFrames += parsed.totalPcmFrames;
    }
    expectedHasher.close();
    final expectedDigest = expectedSink.value.toString();

    final mergedWavBytes = _encodePcmWav(
      pcmBytes: pcmBuilder.takeBytes(),
      sampleRate: sampleRate!,
      channels: channels!,
      bitDepth: bitDepth!,
    );
    final stagedWav = File(p.join(stagedOutputsDir.path, outWavName));
    await stagedWav.writeAsBytes(mergedWavBytes, flush: true);

    // Build standard UTF-8 CUE sheet.
    final cueBuf = StringBuffer();
    final firstTrack = task.tracks.first;
    cueBuf.writeln('PERFORMER "${_escapeCueString(firstTrack.artist)}"');
    cueBuf.writeln('TITLE "${_escapeCueString(firstTrack.album)}"');
    cueBuf.writeln('FILE "${_escapeCueString(outWavName)}" WAVE');
    for (var i = 0; i < task.tracks.length; i++) {
      final spec = task.tracks[i];
      final trackNo = spec.cueTrackNo.toString().padLeft(2, '0');
      final startFrame =
          i < trackStartFrames.length ? trackStartFrames[i] : spec.startFrame;
      cueBuf.writeln('  TRACK $trackNo AUDIO');
      cueBuf.writeln('    TITLE "${_escapeCueString(spec.title)}"');
      cueBuf.writeln('    PERFORMER "${_escapeCueString(spec.artist)}"');
      if (spec.pregapStartFrame != null &&
          spec.pregapStartFrame! >= 0 &&
          spec.pregapStartFrame! <= startFrame) {
        cueBuf.writeln(
          '    INDEX 00 ${_framesToCueTimestamp(spec.pregapStartFrame!, sampleRate)}',
        );
      }
      cueBuf.writeln(
        '    INDEX 01 ${_framesToCueTimestamp(startFrame, sampleRate)}',
      );
    }
    final cueBytes = utf8.encode(cueBuf.toString());
    final stagedCue = File(p.join(stagedOutputsDir.path, outCueName));
    await stagedCue.writeAsBytes(cueBytes, flush: true);

    // Independent PCM re-decode check on merged WAV.
    final rereadBytes = await stagedWav.readAsBytes();
    final redecoded = _parseWavBytes(rereadBytes);
    if (redecoded == null ||
        redecoded.sampleRate != sampleRate ||
        redecoded.channels != channels ||
        redecoded.bitDepth != bitDepth ||
        redecoded.totalPcmFrames != totalFrames) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.corruptFormat,
        detail: 'Merged WAV failed independent re-decode verification.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }
    final actualDigest = sha256
        .convert(
          Uint8List.sublistView(
            redecoded.rawBytes,
            redecoded.dataOffset,
            redecoded.dataOffset + redecoded.dataSize,
          ),
        )
        .toString();
    if (actualDigest != expectedDigest) {
      return CueTransformResult(
        success: false,
        opId: task.opId,
        errorCode: PlatformErrorCode.corruptFormat,
        detail: 'Merged WAV PCM digest mismatch.',
        outputFiles: const [],
        pcmVerified: false,
      );
    }

    await targetDir.create(recursive: true);
    await stagedWav.rename(dstWav.path);
    await stagedCue.rename(dstCue.path);

    final movedInputs = <Map<String, Object?>>[];
    for (var i = 0; i < inputFiles.length; i++) {
      final stagedName = 'input_$i.staged';
      await inputFiles[i].rename(p.join(stagedOldInputsDir.path, stagedName));
      movedInputs.add({
        'origRelPath': task.sourceRelPaths[i],
        'stagedName': stagedName,
        'sizeBytes': inputSizes[i],
        'fullHash': inputHashes[i],
      });
    }

    final manifestFile = File(p.join(opStagingDir.path, 'manifest.json'));
    await manifestFile.writeAsString(
      jsonEncode({
        'opId': task.opId,
        'publishedRelPaths': [outWavRel, outCueRel],
        'movedInputs': movedInputs,
        'pcmDigestSha256': actualDigest,
      }),
      flush: true,
    );

    return CueTransformResult(
      success: true,
      opId: task.opId,
      errorCode: PlatformErrorCode.none,
      outputFiles: [
        CueTransformOutputFile(
          relativePath: outWavRel,
          fileSizeBytes: rereadBytes.length,
          fullContentHash: sha256.convert(rereadBytes).toString(),
          totalPcmFrames: totalFrames,
        ),
        CueTransformOutputFile(
          relativePath: outCueRel,
          fileSizeBytes: cueBytes.length,
          fullContentHash: sha256.convert(cueBytes).toString(),
          totalPcmFrames: 0,
        ),
      ],
      outputCueRelPath: outCueRel,
      pcmVerified: true,
      pcmDigestSha256: actualDigest,
    );
  }

  @override
  Future<FileOpResult> verifyCueStagingAndCleanup({
    required String opId,
    required List<CueTransformOutputFile> expectedOutputs,
    required List<String> stagedInputEntryIds,
  }) async {
    if (!_SandboxPathGuard.isValidSingleSegment(opId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId.',
      );
    }
    // Check 1 & 2: Every published output (including CUE) exists with exact size & full SHA-256.
    for (final expected in expectedOutputs) {
      final outFile =
          _SandboxPathGuard.resolveSafeFile(musicRootDir, expected.relativePath);
      if (outFile == null || !await outFile.exists()) {
        return FileOpResult.failure(
          errorCode: PlatformErrorCode.notFound,
          relativePath: expected.relativePath,
          detail: 'Expected CUE transform output missing; staging preserved.',
        );
      }
      final verify = await _computeFileHashesSafely(
        outFile,
        computeQuickHash: false,
        computeFullHash: true,
        expected: ExpectedFileVersion(
          fileSizeBytes: expected.fileSizeBytes,
          fullContentHash: expected.fullContentHash,
        ),
      );
      if (!verify.ok) {
        return FileOpResult.failure(
          errorCode: verify.errorCode,
          relativePath: expected.relativePath,
          detail: verify.errorDetail,
        );
      }
    }

    final opStagingDir = Directory(p.join(cueStagingDir.path, opId));
    if (await opStagingDir.exists()) {
      await opStagingDir.delete(recursive: true);
    }
    return const FileOpResult.ok();
  }

  @override
  Future<FileOpResult> rollbackCueStaging(String opId) async {
    if (!_SandboxPathGuard.isValidSingleSegment(opId)) {
      return const FileOpResult.failure(
        errorCode: PlatformErrorCode.invalidArgument,
        detail: 'Invalid opId.',
      );
    }
    final opStagingDir = Directory(p.join(cueStagingDir.path, opId));
    if (!await opStagingDir.exists()) {
      return const FileOpResult.ok(detail: 'No staging directory to roll back.');
    }
    final manifestFile = File(p.join(opStagingDir.path, 'manifest.json'));
    if (!await manifestFile.exists()) {
      // Nothing published yet; safe to discard staging workdir.
      await opStagingDir.delete(recursive: true);
      return const FileOpResult.ok();
    }

    try {
      final manifest =
          jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
      final stagedOldInputsDir =
          Directory(p.join(opStagingDir.path, 'old_inputs'));
      final movedInputs =
          (manifest['movedInputs'] as List<dynamic>? ?? const [])
              .cast<Map<String, dynamic>>();

      // Phase 1: Restore all staged inputs non-overwriting and verify every original.
      for (final input in movedInputs) {
        final origRel = input['origRelPath'] as String;
        final stagedName = input['stagedName'] as String;
        final expectedSize = input['sizeBytes'] as int;
        final expectedHash = input['fullHash'] as String;

        final origFile =
            _SandboxPathGuard.resolveSafeFile(musicRootDir, origRel);
        if (origFile == null) {
          return FileOpResult.failure(
            errorCode: PlatformErrorCode.invalidPath,
            relativePath: origRel,
          );
        }
        final stagedFile = File(p.join(stagedOldInputsDir.path, stagedName));

        if (await stagedFile.exists()) {
          if (await origFile.exists()) {
            return FileOpResult.failure(
              errorCode: PlatformErrorCode.conflict,
              relativePath: origRel,
              detail: 'Both original and staged input exist; aborting rollback.',
            );
          }
          await origFile.parent.create(recursive: true);
          await stagedFile.rename(origFile.path);
        }

        // Verify original is intact before touching published outputs.
        final verify = await _computeFileHashesSafely(
          origFile,
          computeQuickHash: false,
          computeFullHash: true,
          expected: ExpectedFileVersion(
            fileSizeBytes: expectedSize,
            fullContentHash: expectedHash,
          ),
        );
        if (!verify.ok) {
          return FileOpResult.failure(
            errorCode: verify.errorCode,
            relativePath: origRel,
            detail: 'Restored original failed verification; keeping outputs intact.',
          );
        }
      }

      // Phase 2: All originals verified; now remove outputs owned by this opId.
      final publishedRelPaths =
          (manifest['publishedRelPaths'] as List<dynamic>? ?? const [])
              .cast<String>();
      for (final rel in publishedRelPaths) {
        final pubFile = _SandboxPathGuard.resolveSafeFile(musicRootDir, rel);
        if (pubFile != null && await pubFile.exists()) {
          await pubFile.delete();
        }
      }

      await opStagingDir.delete(recursive: true);
      return const FileOpResult.ok();
    } on FileSystemException catch (e) {
      return FileOpResult.failure(
        errorCode: _classifyFsException(e),
        retryable: true,
        detail: e.message,
      );
    }
  }

  Future<void> _deleteDirIfEmpty(Directory dir) async {
    if (!await dir.exists()) {
      return;
    }
    final isEmpty = await dir.list(followLinks: false).isEmpty;
    if (isEmpty) {
      await dir.delete();
    }
  }

  Future<int> _directorySizeBytes(Directory dir) async {
    if (!await dir.exists()) {
      return 0;
    }
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } on FileSystemException {
          // Ignore transient files during measurement.
        }
      }
    }
    return total;
  }

  @override
  Future<void> dispose() async {
    for (final state in _activeSnapshots.values) {
      state.cancelled = true;
      if (state.ackCompleter != null && !state.ackCompleter!.isCompleted) {
        state.ackCompleter!.complete();
      }
    }
    _activeSnapshots.clear();
    await _snapshotController.close();
  }
}

/// Real local desktop / test implementation of [AppLifecycleGateway].
class LocalAppLifecycleGateway implements AppLifecycleGateway {
  LocalAppLifecycleGateway({Directory? musicRootDir})
      : _musicRootDir = musicRootDir;

  final Directory? _musicRootDir;
  final Uuid _uuid = const Uuid();

  final StreamController<void> _foregroundController =
      StreamController<void>.broadcast();
  final StreamController<void> _backgroundController =
      StreamController<void>.broadcast();
  final StreamController<String> _drainExpiringController =
      StreamController<String>.broadcast();
  final StreamController<void> _dirtyHintController =
      StreamController<void>.broadcast();
  final StreamController<bool> _protectedDataController =
      StreamController<bool>.broadcast();

  final Map<String, String> _activeDrains = {};
  StreamSubscription<FileSystemEvent>? _fsWatchSub;
  bool _watcherEnabled = false;

  Map<String, String> get activeDrainTasks => Map.unmodifiable(_activeDrains);
  bool get isMusicRootWatcherEnabled => _watcherEnabled;

  @override
  Stream<void> get onForegroundResumed => _foregroundController.stream;

  @override
  Stream<void> get onWillEnterBackground => _backgroundController.stream;

  @override
  Stream<String> get onBackgroundDrainExpiring =>
      _drainExpiringController.stream;

  @override
  Stream<void> get onMusicDirDirtyHint => _dirtyHintController.stream;

  @override
  Stream<bool> get onProtectedDataAvailabilityChanged =>
      _protectedDataController.stream;

  @override
  Future<String> beginShortBackgroundDrain(String name) async {
    final taskId = 'drain_${_uuid.v4()}';
    _activeDrains[taskId] = name;
    return taskId;
  }

  @override
  Future<void> endShortBackgroundDrain(String taskId) async {
    _activeDrains.remove(taskId);
  }

  @override
  Future<void> setMusicRootWatcherEnabled(bool enabled) async {
    _watcherEnabled = enabled;
    await _fsWatchSub?.cancel();
    _fsWatchSub = null;
    if (enabled && _musicRootDir != null && await _musicRootDir.exists()) {
      try {
        _fsWatchSub = _musicRootDir.watch(recursive: true).listen(
          (_) {
            if (!_dirtyHintController.isClosed) {
              _dirtyHintController.add(null);
            }
          },
          onError: (_) {},
        );
      } on FileSystemException {
        // Directory watching may be unsupported on some virtual filesystems.
      }
    }
  }

  /// Deterministic test hooks to simulate iOS lifecycle transitions.
  void emitForegroundResumed() {
    if (!_foregroundController.isClosed) {
      _foregroundController.add(null);
    }
  }

  void emitWillEnterBackground() {
    if (!_backgroundController.isClosed) {
      _backgroundController.add(null);
    }
  }

  void emitBackgroundDrainExpiring(String taskId) {
    if (!_drainExpiringController.isClosed) {
      _drainExpiringController.add(taskId);
    }
  }

  void emitMusicDirDirtyHint() {
    if (!_dirtyHintController.isClosed) {
      _dirtyHintController.add(null);
    }
  }

  void emitProtectedDataAvailabilityChanged(bool isAvailable) {
    if (!_protectedDataController.isClosed) {
      _protectedDataController.add(isAvailable);
    }
  }

  @override
  Future<void> dispose() async {
    await _fsWatchSub?.cancel();
    _fsWatchSub = null;
    _activeDrains.clear();
    await _foregroundController.close();
    await _backgroundController.close();
    await _drainExpiringController.close();
    await _dirtyHintController.close();
    await _protectedDataController.close();
  }
}

/// Pure-Dart WAV / FLAC / MP3(ID3) / AIFF / DSD header & tag probe and charset
/// detector implementing [MetadataProbeGateway] for Windows tests & desktop
/// previews without native FFI/Swift dependencies.
class LocalMetadataProbeGateway implements MetadataProbeGateway {
  LocalMetadataProbeGateway({required Directory musicRootDir})
      : _musicRootDir = musicRootDir;

  factory LocalMetadataProbeGateway.fromSandbox(
    LocalSandboxFileGateway sandbox,
  ) {
    return LocalMetadataProbeGateway(musicRootDir: sandbox.musicRootDir);
  }

  final Directory _musicRootDir;

  @override
  Future<ProbedTrackMetadata> probeAudioFile(
    String relativePath, {
    bool computeAudioDigest = false,
  }) async {
    final file = _SandboxPathGuard.resolveSafeFile(_musicRootDir, relativePath);
    if (file == null) {
      return const ProbedTrackMetadata.unreadable(
        errorCode: PlatformErrorCode.invalidPath,
        description: 'Unsafe relative path.',
      );
    }
    if (!await file.exists()) {
      return const ProbedTrackMetadata.unreadable(
        errorCode: PlatformErrorCode.notFound,
        description: 'Audio file not found.',
      );
    }
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length < 12) {
        return const ProbedTrackMetadata.unreadable(
          errorCode: PlatformErrorCode.corruptFormat,
          description: 'Audio file is truncated.',
        );
      }

      if (_matchesAscii(bytes, 0, 'RIFF') && _matchesAscii(bytes, 8, 'WAVE')) {
        return _probeWav(bytes, computeAudioDigest: computeAudioDigest);
      }
      if (_matchesAscii(bytes, 0, 'fLaC')) {
        return _probeFlac(bytes, computeAudioDigest: computeAudioDigest);
      }
      if (_matchesAscii(bytes, 0, 'FORM') &&
          (_matchesAscii(bytes, 8, 'AIFF') || _matchesAscii(bytes, 8, 'AIFC'))) {
        return _probeAiff(bytes);
      }
      if (_matchesAscii(bytes, 0, 'DSD ')) {
        return _probeDsf(bytes);
      }
      if (_matchesAscii(bytes, 0, 'FRM8') && _matchesAscii(bytes, 12, 'DSD ')) {
        return _probeDff(bytes);
      }
      if (_matchesAscii(bytes, 0, 'ID3') ||
          _findMpegFrameSync(bytes, 0) >= 0) {
        return _probeMp3(bytes);
      }

      return const ProbedTrackMetadata.unreadable(
        errorCode: PlatformErrorCode.corruptFormat,
        description: 'Unrecognized or corrupt audio container.',
      );
    } on FileSystemException catch (e) {
      return ProbedTrackMetadata.unreadable(
        errorCode: _classifyFsException(e),
        description: e.message,
      );
    }
  }

  @override
  Future<String?> computeAudioDigest(
    String relativePath, {
    ExpectedFileVersion? expected,
  }) async {
    final file = _SandboxPathGuard.resolveSafeFile(_musicRootDir, relativePath);
    if (file == null || !await file.exists()) {
      return null;
    }
    if (expected != null) {
      final verify = await _computeFileHashesSafely(
        file,
        computeQuickHash: expected.quickContentHash != null,
        computeFullHash: expected.fullContentHash != null,
        expected: expected,
      );
      if (!verify.ok) {
        return null;
      }
    }
    final probed = await probeAudioFile(relativePath, computeAudioDigest: true);
    if (!probed.success || !probed.isLossless) {
      return null;
    }
    return probed.audioDigestV1;
  }

  @override
  Future<CharsetDetectionResult> detectCharset(String relativePath) async {
    final file = _SandboxPathGuard.resolveSafeFile(_musicRootDir, relativePath);
    if (file == null || !await file.exists()) {
      return const CharsetDetectionResult(encoding: 'UTF-8', confidence: 0.0);
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return const CharsetDetectionResult(encoding: 'UTF-8', confidence: 1.0);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return const CharsetDetectionResult(encoding: 'UTF-8', confidence: 1.0);
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xFE &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00) {
      return const CharsetDetectionResult(encoding: 'UTF-32LE', confidence: 1.0);
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0xFE &&
        bytes[3] == 0xFF) {
      return const CharsetDetectionResult(encoding: 'UTF-32BE', confidence: 1.0);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return const CharsetDetectionResult(encoding: 'UTF-16LE', confidence: 1.0);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return const CharsetDetectionResult(encoding: 'UTF-16BE', confidence: 1.0);
    }

    // Strict UTF-8 check (no BOM).
    try {
      utf8.decode(bytes, allowMalformed: false);
      final hasNonAscii = bytes.any((b) => b >= 0x80);
      return CharsetDetectionResult(
        encoding: 'UTF-8',
        confidence: hasNonAscii ? 0.99 : 0.95,
      );
    } on FormatException {
      // Not valid UTF-8; score legacy East Asian & Western encodings.
    }

    final gbScore = _scoreGb18030(bytes);
    final sjisScore = _scoreShiftJis(bytes);
    final big5Score = _scoreBig5(bytes);

    if (gbScore >= sjisScore && gbScore >= big5Score && gbScore >= 0.7) {
      return CharsetDetectionResult(
        encoding: 'GB18030',
        confidence: gbScore,
      );
    }
    if (sjisScore >= big5Score && sjisScore >= 0.7) {
      return CharsetDetectionResult(
        encoding: 'Shift_JIS',
        confidence: sjisScore,
      );
    }
    if (big5Score >= 0.7) {
      return CharsetDetectionResult(
        encoding: 'Big5',
        confidence: big5Score,
      );
    }
    return const CharsetDetectionResult(
      encoding: 'ISO-8859-1',
      confidence: 0.5,
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Deterministic in-memory [PlaybackGateway] implementing the §1 and §6
/// `loadSeq` control-gating and `playbackToken` fact-receipt state machines.
class FakePlaybackGateway implements PlaybackGateway {
  FakePlaybackGateway({
    SandboxFileGateway? sandboxGateway,
    OutputRouteInfo initialRoute = OutputRouteInfo.defaultBuiltIn,
    this.autoConfirmRenderOnPlay = true,
    this.defaultTrackDurationMs = 180000,
    Map<String, int>? trackDurationsMs,
    int Function()? clockMs,
  })  : _sandboxGateway = sandboxGateway,
        _route = initialRoute,
        _trackDurationsMs = Map<String, int>.from(trackDurationsMs ?? const {}),
        _clockMs = clockMs ??
            (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  final SandboxFileGateway? _sandboxGateway;
  final bool autoConfirmRenderOnPlay;
  final int defaultTrackDurationMs;
  final Map<String, int> _trackDurationsMs;
  final int Function() _clockMs;

  final StreamController<PlaybackControlEvent> _controlController =
      StreamController<PlaybackControlEvent>.broadcast();
  final StreamController<PlaybackFactEvent> _factController =
      StreamController<PlaybackFactEvent>.broadcast();

  int _eventSeq = 0;
  PlayRequest? _activeRequest;
  PlayRequest? _queuedRequest;
  PlaybackStateCode _state = PlaybackStateCode.idle;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _isMuted = true;
  bool _renderConfirmedForActive = false;
  bool _completed80ForActive = false;
  OutputRouteInfo _route;

  NowPlayingMeta? _lastNowPlayingMeta;
  String? _lastOutputPolicyJson;
  bool _resumeCheckpointEnabled = true;
  int _foregroundCheckpointIntervalMs = 5000;
  int _backgroundCheckpointIntervalMs = 15000;
  int _lastCheckpointPositionMs = 0;
  int _systemOutputPickerPresentedCount = 0;

  final Map<String, PlaybackFactEvent> _pendingUnackedFacts = {};
  final Set<String> _ackedFactKeys = {};
  final List<String> _commandLog = [];

  /// Inspection accessors for tests.
  NowPlayingMeta? get lastNowPlayingMeta => _lastNowPlayingMeta;
  String? get lastOutputPolicyJson => _lastOutputPolicyJson;
  bool get resumeCheckpointEnabled => _resumeCheckpointEnabled;
  int get foregroundCheckpointIntervalMs => _foregroundCheckpointIntervalMs;
  int get backgroundCheckpointIntervalMs => _backgroundCheckpointIntervalMs;
  int get systemOutputPickerPresentedCount => _systemOutputPickerPresentedCount;
  List<PlaybackFactEvent> get pendingUnackedFacts =>
      List.unmodifiable(_pendingUnackedFacts.values);
  Set<String> get ackedFactKeys => Set.unmodifiable(_ackedFactKeys);
  List<String> get commandLog => List.unmodifiable(_commandLog);

  void setTrackDurationMs(String trackId, int durationMs) {
    _trackDurationsMs[trackId] = durationMs;
  }

  @override
  Stream<PlaybackControlEvent> get controlEvents => _controlController.stream;

  @override
  Stream<PlaybackFactEvent> get factEvents => _factController.stream;

  int _nextEventSeq() => ++_eventSeq;

  int _resolveDurationMs(PlayRequest request) {
    final override = _trackDurationsMs[request.trackId];
    if (override != null && override > 0) {
      return override;
    }
    if (request.endFrame != null &&
        request.endFrame! > request.startFrame &&
        request.sampleRate > 0) {
      return ((request.endFrame! - request.startFrame) * 1000) ~/
          request.sampleRate;
    }
    return defaultTrackDurationMs;
  }

  PlaybackSnapshot _buildSnapshot() {
    return PlaybackSnapshot(
      eventSeq: _eventSeq,
      activeLoadSeq: _activeRequest?.loadSeq,
      activeToken: _activeRequest?.playbackToken,
      activeTrackId: _activeRequest?.trackId,
      queuedLoadSeq: _queuedRequest?.loadSeq,
      queuedToken: _queuedRequest?.playbackToken,
      queuedTrackId: _queuedRequest?.trackId,
      state: _state,
      positionMs: _positionMs,
      durationMs: _durationMs,
      isMuted: _isMuted,
      renderConfirmedForActive: _renderConfirmedForActive,
      completed80ForActive: _completed80ForActive,
      route: _route,
    );
  }

  void _emitControl(PlaybackControlEvent event) {
    if (!_controlController.isClosed) {
      _controlController.add(event);
    }
  }

  void _emitFact(PlaybackFactEvent event) {
    final key = '${event.token}:${event.kind.name}';
    _pendingUnackedFacts[key] = event;
    if (!_factController.isClosed) {
      _factController.add(event);
    }
  }

  void _closeActiveTokenIfAny() {
    final active = _activeRequest;
    if (active == null) {
      return;
    }
    final seq = _nextEventSeq();
    _emitFact(
      PlaybackFactEvent(
        eventSeq: seq,
        kind: PlaybackFactKind.tokenClosed,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        occurredAtMs: _clockMs(),
        finalRendered: _renderConfirmedForActive,
        finalCompleted80: _completed80ForActive,
      ),
    );
  }

  void _checkCompletion80() {
    final active = _activeRequest;
    if (active == null || _completed80ForActive || _durationMs <= 0) {
      return;
    }
    if (_positionMs * 100 >= _durationMs * 80) {
      _completed80ForActive = true;
      final seq = _nextEventSeq();
      _emitFact(
        PlaybackFactEvent(
          eventSeq: seq,
          kind: PlaybackFactKind.completion80Reached,
          loadSeq: active.loadSeq,
          token: active.playbackToken,
          trackId: active.trackId,
          occurredAtMs: _clockMs(),
        ),
      );
    }
  }

  @override
  Future<PlaybackSnapshot> loadTrack(PlayRequest request) async {
    _commandLog.add('loadTrack:${request.requestId}:${request.loadSeq}');

    if (_sandboxGateway != null) {
      final identity =
          await _sandboxGateway.inspectFileIdentity(request.relativePath);
      if (!identity.exists ||
          identity.errorCode != PlatformErrorCode.none ||
          identity.fileSizeBytes != request.expectedFileSize ||
          identity.mtimeNs != request.expectedMtimeNs) {
        final seq = _nextEventSeq();
        _emitControl(
          PlaybackControlEvent(
            eventSeq: seq,
            eventType: PlaybackControlEventType.playbackError,
            loadSeq: request.loadSeq,
            token: request.playbackToken,
            trackId: request.trackId,
            errorCode: !identity.exists
                ? PlatformErrorCode.notFound
                : PlatformErrorCode.versionMismatch,
            errorDetail:
                'Pre-load file identity verification failed for ${request.relativePath}.',
          ),
        );
        return _buildSnapshot();
      }
    }

    _closeActiveTokenIfAny();
    _activeRequest = request;
    _queuedRequest = null;
    _durationMs = _resolveDurationMs(request);
    _positionMs = request.initialPositionMs.clamp(0, _durationMs);
    _lastCheckpointPositionMs = _positionMs;
    _renderConfirmedForActive = false;
    _completed80ForActive = false;
    _isMuted = true;
    _state = PlaybackStateCode.loading;

    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.playbackStateChanged,
        loadSeq: request.loadSeq,
        token: request.playbackToken,
        trackId: request.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
        state: _state,
      ),
    );
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> enqueueGaplessNext(PlayRequest request) async {
    _commandLog
        .add('enqueueGaplessNext:${request.requestId}:${request.loadSeq}');
    _queuedRequest = request;
    _nextEventSeq();
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> clearGaplessNext({
    required String requestId,
    required String expectedToken,
  }) async {
    _commandLog.add('clearGaplessNext:$requestId:$expectedToken');
    // Strictly cancel only if queued token matches expectedToken (§6).
    if (_queuedRequest?.playbackToken == expectedToken) {
      _queuedRequest = null;
    }
    _nextEventSeq();
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> play({required String requestId}) async {
    _commandLog.add('play:$requestId');
    final active = _activeRequest;
    if (active == null) {
      return _buildSnapshot();
    }
    if (_state == PlaybackStateCode.mismatchProtected) {
      return _buildSnapshot();
    }
    _state = PlaybackStateCode.playing;
    _isMuted = false;

    final stateSeq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: stateSeq,
        eventType: PlaybackControlEventType.playbackStateChanged,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
        state: _state,
      ),
    );

    if (autoConfirmRenderOnPlay && !_renderConfirmedForActive) {
      simulateRenderConfirmed();
    }
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> pause({required String requestId}) async {
    _commandLog.add('pause:$requestId');
    final active = _activeRequest;
    if (active == null) {
      return _buildSnapshot();
    }
    _state = PlaybackStateCode.paused;
    _isMuted = true;
    final stateSeq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: stateSeq,
        eventType: PlaybackControlEventType.playbackStateChanged,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
        state: _state,
      ),
    );
    if (_resumeCheckpointEnabled) {
      _emitProgressCheckpoint();
    }
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> seek({
    required String requestId,
    required int positionMs,
  }) async {
    _commandLog.add('seek:$requestId:$positionMs');
    final active = _activeRequest;
    if (active == null) {
      return _buildSnapshot();
    }
    _positionMs = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
    final tickSeq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: tickSeq,
        eventType: PlaybackControlEventType.uiPositionTick,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
      ),
    );
    _checkCompletion80();
    if (_resumeCheckpointEnabled) {
      _emitProgressCheckpoint();
    }
    return _buildSnapshot();
  }

  @override
  Future<PlaybackSnapshot> stop({
    required String requestId,
    int? expectedSeq,
    String? expectedToken,
  }) async {
    _commandLog.add('stop:$requestId:$expectedSeq:$expectedToken');
    final active = _activeRequest;
    if (active == null) {
      _state = PlaybackStateCode.stopped;
      _isMuted = true;
      _nextEventSeq();
      return _buildSnapshot();
    }
    // §6: Reject stop if expectedSeq or expectedToken does not match active.
    if (expectedSeq != null && active.loadSeq != expectedSeq) {
      return _buildSnapshot();
    }
    if (expectedToken != null && active.playbackToken != expectedToken) {
      return _buildSnapshot();
    }

    _closeActiveTokenIfAny();
    final stoppedSeq = active.loadSeq;
    final stoppedToken = active.playbackToken;
    final stoppedTrackId = active.trackId;

    _activeRequest = null;
    _queuedRequest = null;
    _state = PlaybackStateCode.stopped;
    _positionMs = 0;
    _durationMs = 0;
    _isMuted = true;
    _renderConfirmedForActive = false;
    _completed80ForActive = false;

    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.playbackStateChanged,
        loadSeq: stoppedSeq,
        token: stoppedToken,
        trackId: stoppedTrackId,
        state: _state,
      ),
    );
    return _buildSnapshot();
  }

  @override
  Future<void> setOutputPolicy(String internalPolicyJson) async {
    _commandLog.add('setOutputPolicy');
    _lastOutputPolicyJson = internalPolicyJson;
  }

  @override
  Future<void> setResumeCheckpointConfig({
    required bool enabled,
    int foregroundIntervalMs = 5000,
    int backgroundIntervalMs = 15000,
  }) async {
    _commandLog.add('setResumeCheckpointConfig:$enabled');
    _resumeCheckpointEnabled = enabled;
    _foregroundCheckpointIntervalMs = foregroundIntervalMs;
    _backgroundCheckpointIntervalMs = backgroundIntervalMs;
  }

  @override
  Future<void> updateNowPlayingMeta(NowPlayingMeta meta) async {
    _commandLog.add('updateNowPlayingMeta:${meta.trackId}');
    _lastNowPlayingMeta = meta;
  }

  @override
  Future<void> presentSystemOutputPicker() async {
    _commandLog.add('presentSystemOutputPicker');
    _systemOutputPickerPresentedCount++;
  }

  @override
  Future<PlaybackSnapshot> getPlaybackSnapshot() async {
    return _buildSnapshot();
  }

  @override
  Future<void> ackFact({
    required String token,
    required PlaybackFactKind kind,
  }) async {
    final key = '$token:${kind.name}';
    _pendingUnackedFacts.remove(key);
    _ackedFactKeys.add(key);
  }

  void _emitProgressCheckpoint() {
    final active = _activeRequest;
    if (active == null) {
      return;
    }
    _lastCheckpointPositionMs = _positionMs;
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.progressCheckpoint,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
      ),
    );
  }

  /// Deterministically advances playback position while playing.
  void advancePosition(int deltaMs, {bool isBackground = false}) {
    final active = _activeRequest;
    if (active == null || _state != PlaybackStateCode.playing || deltaMs <= 0) {
      return;
    }
    _positionMs = math.min(_positionMs + deltaMs, _durationMs);
    final tickSeq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: tickSeq,
        eventType: PlaybackControlEventType.uiPositionTick,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
      ),
    );

    _checkCompletion80();

    final interval = isBackground
        ? _backgroundCheckpointIntervalMs
        : _foregroundCheckpointIntervalMs;
    if (_resumeCheckpointEnabled &&
        interval > 0 &&
        (_positionMs - _lastCheckpointPositionMs).abs() >= interval) {
      _emitProgressCheckpoint();
    }

    if (_durationMs > 0 && _positionMs >= _durationMs) {
      if (_queuedRequest != null) {
        simulateGaplessTransition();
      } else {
        simulateTrackEnded();
      }
    }
  }

  /// Manually confirms audio render for the active token (useful when
  /// `autoConfirmRenderOnPlay == false`).
  void simulateRenderConfirmed({int? occurredAtMs}) {
    final active = _activeRequest;
    if (active == null || _renderConfirmedForActive) {
      return;
    }
    _renderConfirmedForActive = true;
    final seq = _nextEventSeq();
    _emitFact(
      PlaybackFactEvent(
        eventSeq: seq,
        kind: PlaybackFactKind.renderConfirmed,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        occurredAtMs: occurredAtMs ?? _clockMs(),
      ),
    );
  }

  /// Atomically transitions from active track to queued gapless next track.
  PlaybackSnapshot simulateGaplessTransition() {
    final from = _activeRequest;
    final to = _queuedRequest;
    if (from == null || to == null) {
      return _buildSnapshot();
    }
    _closeActiveTokenIfAny();

    _activeRequest = to;
    _queuedRequest = null;
    _durationMs = _resolveDurationMs(to);
    _positionMs = to.initialPositionMs.clamp(0, _durationMs);
    _lastCheckpointPositionMs = _positionMs;
    _renderConfirmedForActive = false;
    _completed80ForActive = false;
    _state = PlaybackStateCode.playing;
    _isMuted = false;

    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.gaplessTransitioned,
        loadSeq: to.loadSeq,
        token: to.playbackToken,
        trackId: to.trackId,
        fromSeq: from.loadSeq,
        toSeq: to.loadSeq,
        toToken: to.playbackToken,
        positionMs: _positionMs,
        durationMs: _durationMs,
        state: _state,
      ),
    );

    if (autoConfirmRenderOnPlay) {
      simulateRenderConfirmed();
    }
    return _buildSnapshot();
  }

  void simulateTrackEnded({String reason = 'eof'}) {
    final active = _activeRequest;
    if (active == null) {
      return;
    }
    _checkCompletion80();
    _closeActiveTokenIfAny();
    _state = PlaybackStateCode.completed;
    _isMuted = true;
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.trackEnded,
        loadSeq: active.loadSeq,
        token: active.playbackToken,
        trackId: active.trackId,
        positionMs: _positionMs,
        durationMs: _durationMs,
        state: _state,
        reason: reason,
      ),
    );
  }

  void simulatePlaybackError({
    required PlatformErrorCode errorCode,
    String? detail,
  }) {
    final active = _activeRequest;
    _state = PlaybackStateCode.error;
    _isMuted = true;
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.playbackError,
        loadSeq: active?.loadSeq,
        token: active?.playbackToken,
        trackId: active?.trackId,
        state: _state,
        errorCode: errorCode,
        errorDetail: detail,
      ),
    );
  }

  void simulateRouteChange(OutputRouteInfo newRoute) {
    _route = newRoute;
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.routeChanged,
        loadSeq: _activeRequest?.loadSeq,
        token: _activeRequest?.playbackToken,
        trackId: _activeRequest?.trackId,
        route: newRoute,
      ),
    );
  }

  void simulateOutputMismatch({
    required OutputRouteInfo route,
    String? detail,
  }) {
    _route = route;
    _state = PlaybackStateCode.mismatchProtected;
    _isMuted = true;
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.outputMismatchProtected,
        loadSeq: _activeRequest?.loadSeq,
        token: _activeRequest?.playbackToken,
        trackId: _activeRequest?.trackId,
        state: _state,
        errorCode: PlatformErrorCode.outputMismatch,
        errorDetail: detail ?? 'USB DAC sample-rate mismatch protection paused playback.',
        route: route,
      ),
    );
  }

  void simulateRemoteCommand(RemoteCommandKind command, {int? positionMs}) {
    final seq = _nextEventSeq();
    _emitControl(
      PlaybackControlEvent(
        eventSeq: seq,
        eventType: PlaybackControlEventType.remoteCommand,
        loadSeq: _activeRequest?.loadSeq,
        token: _activeRequest?.playbackToken,
        trackId: _activeRequest?.trackId,
        positionMs: positionMs,
        remoteCommand: command,
      ),
    );
  }

  /// Re-emits all unacknowledged facts to exercise durable retry & idempotency.
  void redeliverPendingFacts() {
    for (final fact in List<PlaybackFactEvent>.from(_pendingUnackedFacts.values)) {
      if (!_factController.isClosed) {
        _factController.add(fact);
      }
    }
  }

  /// Direct fault-injection hooks for testing stale `loadSeq` rejection and
  /// late-arriving facts from previous tokens.
  void emitStaleControlEvent(PlaybackControlEvent event) {
    _emitControl(event);
  }

  void emitLateFactEvent(PlaybackFactEvent event) {
    _emitFact(event);
  }

  @override
  Future<void> dispose() async {
    await _controlController.close();
    await _factController.close();
  }
}

// =============================================================================
// Pure-Dart Audio Container, Tag, Artwork, and Charset Parsers
// =============================================================================

class _ParsedWav {
  const _ParsedWav({
    required this.rawBytes,
    required this.audioFormat,
    required this.channels,
    required this.sampleRate,
    required this.bitDepth,
    required this.dataOffset,
    required this.dataSize,
    required this.totalPcmFrames,
    required this.tags,
    required this.id3Bytes,
  });

  final Uint8List rawBytes;
  final int audioFormat;
  final int channels;
  final int sampleRate;
  final int bitDepth;
  final int dataOffset;
  final int dataSize;
  final int totalPcmFrames;
  final Map<String, String> tags;
  final Uint8List? id3Bytes;
}

bool _matchesAscii(Uint8List bytes, int offset, String ascii) {
  if (offset < 0 || offset + ascii.length > bytes.length) {
    return false;
  }
  for (var i = 0; i < ascii.length; i++) {
    if (bytes[offset + i] != ascii.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

_ParsedWav? _parseWavBytes(Uint8List bytes) {
  if (bytes.length < 44 ||
      !_matchesAscii(bytes, 0, 'RIFF') ||
      !_matchesAscii(bytes, 8, 'WAVE')) {
    return null;
  }
  final bd = ByteData.sublistView(bytes);
  var offset = 12;
  int? audioFormat;
  int? channels;
  int? sampleRate;
  int? bitDepth;
  int? dataOffset;
  int? dataSize;
  final tags = <String, String>{};
  Uint8List? id3Bytes;

  while (offset + 8 <= bytes.length) {
    final id = ascii.decode(bytes.sublist(offset, offset + 4), allowInvalid: true);
    final chunkSize = bd.getUint32(offset + 4, Endian.little);
    final payloadStart = offset + 8;
    if (payloadStart + chunkSize > bytes.length) {
      break;
    }

    if (id == 'fmt ' && chunkSize >= 16) {
      var fmt = bd.getUint16(payloadStart, Endian.little);
      channels = bd.getUint16(payloadStart + 2, Endian.little);
      sampleRate = bd.getUint32(payloadStart + 4, Endian.little);
      bitDepth = bd.getUint16(payloadStart + 14, Endian.little);
      if (fmt == 0xFFFE && chunkSize >= 40) {
        final validBits = bd.getUint16(payloadStart + 18, Endian.little);
        if (validBits > 0) {
          bitDepth = validBits;
        }
        fmt = bd.getUint16(payloadStart + 24, Endian.little);
      }
      audioFormat = fmt;
    } else if (id == 'data') {
      dataOffset = payloadStart;
      dataSize = chunkSize;
    } else if (id == 'LIST' &&
        chunkSize >= 4 &&
        _matchesAscii(bytes, payloadStart, 'INFO')) {
      var infoOff = payloadStart + 4;
      final infoEnd = payloadStart + chunkSize;
      while (infoOff + 8 <= infoEnd) {
        final subId =
            ascii.decode(bytes.sublist(infoOff, infoOff + 4), allowInvalid: true);
        final subLen = bd.getUint32(infoOff + 4, Endian.little);
        final subStart = infoOff + 8;
        if (subStart + subLen > infoEnd) {
          break;
        }
        final rawStr = bytes.sublist(subStart, subStart + subLen);
        final decoded = _decodeNullTrimmedString(rawStr);
        if (decoded.isNotEmpty) {
          tags[subId] = decoded;
        }
        infoOff = subStart + subLen + (subLen.isOdd ? 1 : 0);
      }
    } else if (id == 'id3 ' || id == 'ID3 ') {
      id3Bytes = Uint8List.sublistView(bytes, payloadStart, payloadStart + chunkSize);
    }

    offset = payloadStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
  }

  if (audioFormat == null ||
      channels == null ||
      sampleRate == null ||
      bitDepth == null ||
      dataOffset == null ||
      dataSize == null ||
      channels <= 0 ||
      sampleRate <= 0 ||
      bitDepth <= 0) {
    return null;
  }

  final bytesPerSample = (bitDepth + 7) ~/ 8;
  final blockAlign = channels * bytesPerSample;
  if (blockAlign <= 0) {
    return null;
  }
  final totalFrames = dataSize ~/ blockAlign;
  return _ParsedWav(
    rawBytes: bytes,
    audioFormat: audioFormat,
    channels: channels,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    dataOffset: dataOffset,
    dataSize: dataSize,
    totalPcmFrames: totalFrames,
    tags: tags,
    id3Bytes: id3Bytes,
  );
}

Uint8List _encodePcmWav({
  required Uint8List pcmBytes,
  required int sampleRate,
  required int channels,
  required int bitDepth,
}) {
  final bytesPerSample = bitDepth ~/ 8;
  final blockAlign = channels * bytesPerSample;
  final byteRate = sampleRate * blockAlign;
  final totalSize = 44 + pcmBytes.length;
  final out = Uint8List(totalSize);
  final bd = ByteData.sublistView(out);

  out.setRange(0, 4, ascii.encode('RIFF'));
  bd.setUint32(4, 36 + pcmBytes.length, Endian.little);
  out.setRange(8, 12, ascii.encode('WAVE'));
  out.setRange(12, 16, ascii.encode('fmt '));
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, byteRate, Endian.little);
  bd.setUint16(32, blockAlign, Endian.little);
  bd.setUint16(34, bitDepth, Endian.little);
  out.setRange(36, 40, ascii.encode('data'));
  bd.setUint32(40, pcmBytes.length, Endian.little);
  out.setRange(44, totalSize, pcmBytes);
  return out;
}

String _escapeCueString(String value) => value.replaceAll('"', "'");

String _framesToCueTimestamp(int pcmFrames, int sampleRate) {
  // Exact rational conversion: 75 CUE frames per second.
  final totalCueFrames = (pcmFrames * 75) ~/ sampleRate;
  final ff = totalCueFrames % 75;
  final totalSeconds = totalCueFrames ~/ 75;
  final ss = totalSeconds % 60;
  final mm = totalSeconds ~/ 60;
  return '${mm.toString().padLeft(2, '0')}:'
      '${ss.toString().padLeft(2, '0')}:'
      '${ff.toString().padLeft(2, '0')}';
}

ProbedTrackMetadata _probeWav(
  Uint8List bytes, {
  required bool computeAudioDigest,
}) {
  final parsed = _parseWavBytes(bytes);
  if (parsed == null) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Malformed WAV header or missing fmt/data chunks.',
    );
  }
  final isLossless = parsed.audioFormat == 1 || parsed.audioFormat == 3;
  final durationMs = parsed.sampleRate > 0
      ? (parsed.totalPcmFrames * 1000) ~/ parsed.sampleRate
      : 0;
  final bitrateKbps =
      (parsed.sampleRate * parsed.channels * parsed.bitDepth) ~/ 1000;

  final id3Tags =
      parsed.id3Bytes != null ? _parseId3v2Tag(parsed.id3Bytes!) : null;
  final rawMap = <String, dynamic>{
    ...parsed.tags,
    if (id3Tags != null) ...id3Tags.rawMap,
  };

  String? audioDigest;
  if (computeAudioDigest && parsed.audioFormat == 1) {
    final sink = _SingleDigestSink();
    final hasher = sha256.startChunkedConversion(sink);
    final layout = parsed.channels == 1
        ? 4
        : parsed.channels == 2
            ? 3
            : 0;
    hasher.add(
      utf8.encode(
        'audio_digest_v1|sr=${parsed.sampleRate}|bd=${parsed.bitDepth}|'
        'ch=${parsed.channels}|layout=$layout|frames=${parsed.totalPcmFrames}|',
      ),
    );
    final pcmSlice = Uint8List.sublistView(
      parsed.rawBytes,
      parsed.dataOffset,
      parsed.dataOffset + parsed.dataSize,
    );
    if (parsed.bitDepth == 8) {
      // Convert unsigned 8-bit WAV PCM to canonical signed 8-bit.
      final signed = Uint8List(pcmSlice.length);
      for (var i = 0; i < pcmSlice.length; i++) {
        signed[i] = (pcmSlice[i] - 128) & 0xFF;
      }
      hasher.add(signed);
    } else {
      hasher.add(pcmSlice);
    }
    hasher.close();
    audioDigest = sink.value.toString();
  }

  final trackInfo = _parseSlashPair(parsed.tags['ITRK']);
  final yearStr = parsed.tags['ICRD'];

  return ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'wav',
    isLossless: isLossless,
    isDsd: false,
    sampleRate: parsed.sampleRate,
    bitDepth: isLossless ? parsed.bitDepth : null,
    channels: parsed.channels,
    bitrateKbps: bitrateKbps > 0 ? bitrateKbps : null,
    totalPcmFrames: parsed.totalPcmFrames,
    durationMs: durationMs,
    title: id3Tags?.title ?? parsed.tags['INAM'],
    artist: id3Tags?.artist ?? parsed.tags['IART'],
    album: id3Tags?.album ?? parsed.tags['IPRD'],
    albumArtist: id3Tags?.albumArtist,
    composer: id3Tags?.composer,
    genre: id3Tags?.genre ?? parsed.tags['IGNR'],
    year: id3Tags?.year ?? _extractYear(yearStr),
    discNumber: id3Tags?.discNumber,
    discTotal: id3Tags?.discTotal,
    trackNumber: id3Tags?.trackNumber ?? trackInfo.$1,
    trackTotal: id3Tags?.trackTotal ?? trackInfo.$2,
    releaseDate: id3Tags?.releaseDate ?? yearStr,
    recordLabel: id3Tags?.recordLabel,
    copyright: id3Tags?.copyright ?? parsed.tags['ICOP'],
    description: id3Tags?.description ?? parsed.tags['ICMT'],
    embeddedLyrics: id3Tags?.embeddedLyrics,
    artworkSha256: id3Tags?.artworkSha256,
    rawTagsJson: rawMap.isEmpty ? null : jsonEncode(rawMap),
    audioDigestV1: audioDigest,
  );
}

ProbedTrackMetadata _probeFlac(
  Uint8List bytes, {
  required bool computeAudioDigest,
}) {
  if (bytes.length < 42 || !_matchesAscii(bytes, 0, 'fLaC')) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Malformed FLAC header.',
    );
  }
  var offset = 4;
  int? sampleRate;
  int? channels;
  int? bitDepth;
  int? totalFrames;
  Uint8List? streaminfoMd5;
  final vorbisTags = <String, List<String>>{};
  String? artworkSha256;

  while (offset + 4 <= bytes.length) {
    final headerByte = bytes[offset];
    final isLast = (headerByte & 0x80) != 0;
    final blockType = headerByte & 0x7F;
    final length =
        (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3];
    final blockStart = offset + 4;
    if (blockStart + length > bytes.length) {
      return const ProbedTrackMetadata.unreadable(
        errorCode: PlatformErrorCode.corruptFormat,
        description: 'Truncated FLAC metadata block.',
      );
    }

    if (blockType == 0 && length >= 34) {
      // STREAMINFO: bytes 10..17 hold sampleRate(20b), channels-1(3b), bps-1(5b), totalSamples(36b).
      final b10 = bytes[blockStart + 10];
      final b11 = bytes[blockStart + 11];
      final b12 = bytes[blockStart + 12];
      final b13 = bytes[blockStart + 13];
      final b14 = bytes[blockStart + 14];
      final b15 = bytes[blockStart + 15];
      final b16 = bytes[blockStart + 16];
      final b17 = bytes[blockStart + 17];

      sampleRate = (b10 << 12) | (b11 << 4) | (b12 >> 4);
      channels = ((b12 >> 1) & 0x07) + 1;
      bitDepth = (((b12 & 0x01) << 4) | (b13 >> 4)) + 1;
      totalFrames = ((b13 & 0x0F) << 32) |
          (b14 << 24) |
          (b15 << 16) |
          (b16 << 8) |
          b17;
      streaminfoMd5 = Uint8List.sublistView(
        bytes,
        blockStart + 18,
        blockStart + 34,
      );
    } else if (blockType == 4 && length >= 8) {
      // VORBIS_COMMENT
      final bd = ByteData.sublistView(bytes, blockStart, blockStart + length);
      var pos = 0;
      final vendorLen = bd.getUint32(pos, Endian.little);
      pos += 4 + vendorLen;
      if (pos + 4 <= length) {
        final commentCount = bd.getUint32(pos, Endian.little);
        pos += 4;
        for (var i = 0; i < commentCount && pos + 4 <= length; i++) {
          final len = bd.getUint32(pos, Endian.little);
          pos += 4;
          if (pos + len > length) {
            break;
          }
          final entry = utf8.decode(
            bytes.sublist(blockStart + pos, blockStart + pos + len),
            allowMalformed: true,
          );
          pos += len;
          final eq = entry.indexOf('=');
          if (eq > 0) {
            final key = entry.substring(0, eq).toUpperCase();
            final val = entry.substring(eq + 1);
            vorbisTags.putIfAbsent(key, () => <String>[]).add(val);
          }
        }
      }
    } else if (blockType == 6 && length >= 32 && artworkSha256 == null) {
      // PICTURE block
      final picBytes = _extractFlacPicturePayload(
        Uint8List.sublistView(bytes, blockStart, blockStart + length),
      );
      if (picBytes != null && picBytes.isNotEmpty) {
        artworkSha256 = sha256.convert(picBytes).toString();
      }
    }

    offset = blockStart + length;
    if (isLast) {
      break;
    }
  }

  if (sampleRate == null ||
      channels == null ||
      bitDepth == null ||
      totalFrames == null ||
      sampleRate <= 0 ||
      channels <= 0) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'FLAC STREAMINFO missing or invalid.',
    );
  }

  final durationMs = (totalFrames * 1000) ~/ sampleRate;
  final bitrateKbps =
      durationMs > 0 ? ((bytes.length * 8) ~/ durationMs) : null;

  String? tag(List<String> keys) {
    for (final key in keys) {
      final list = vorbisTags[key];
      if (list != null && list.isNotEmpty) {
        return list.join('; ');
      }
    }
    return null;
  }

  final trackPair = _parseSlashPair(tag(const ['TRACKNUMBER']));
  final discPair = _parseSlashPair(tag(const ['DISCNUMBER']));
  final dateStr = tag(const ['DATE', 'YEAR']);

  String? audioDigest;
  if (computeAudioDigest &&
      streaminfoMd5 != null &&
      streaminfoMd5.any((b) => b != 0)) {
    final md5Hex = streaminfoMd5
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    audioDigest = sha256
        .convert(
          utf8.encode(
            'audio_digest_v1|flac_md5|sr=$sampleRate|bd=$bitDepth|'
            'ch=$channels|frames=$totalFrames|md5=$md5Hex',
          ),
        )
        .toString();
  }

  return ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'flac',
    isLossless: true,
    isDsd: false,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    channels: channels,
    bitrateKbps: bitrateKbps,
    totalPcmFrames: totalFrames,
    durationMs: durationMs,
    title: tag(const ['TITLE']),
    artist: tag(const ['ARTIST']),
    album: tag(const ['ALBUM']),
    albumArtist: tag(const ['ALBUMARTIST', 'ALBUM ARTIST']),
    composer: tag(const ['COMPOSER']),
    genre: tag(const ['GENRE']),
    year: _extractYear(dateStr),
    discNumber: discPair.$1,
    discTotal:
        int.tryParse(tag(const ['DISCTOTAL', 'TOTALDISCS']) ?? '') ??
            discPair.$2,
    trackNumber: trackPair.$1,
    trackTotal:
        int.tryParse(tag(const ['TRACKTOTAL', 'TOTALTRACKS']) ?? '') ??
            trackPair.$2,
    releaseDate: dateStr,
    recordLabel: tag(const ['LABEL', 'ORGANIZATION', 'PUBLISHER']),
    copyright: tag(const ['COPYRIGHT']),
    description: tag(const ['DESCRIPTION', 'COMMENT']),
    embeddedLyrics: tag(const ['LYRICS', 'UNSYNCEDLYRICS']),
    artworkSha256: artworkSha256,
    rawTagsJson: vorbisTags.isEmpty ? null : jsonEncode(vorbisTags),
    audioDigestV1: audioDigest,
  );
}

Uint8List? _extractFlacPicturePayload(Uint8List block) {
  if (block.length < 32) {
    return null;
  }
  final bd = ByteData.sublistView(block);
  var pos = 4; // skip picture type
  if (pos + 4 > block.length) {
    return null;
  }
  final mimeLen = bd.getUint32(pos, Endian.big);
  pos += 4 + mimeLen;
  if (pos + 4 > block.length) {
    return null;
  }
  final descLen = bd.getUint32(pos, Endian.big);
  pos += 4 + descLen;
  pos += 16; // width, height, depth, colors
  if (pos + 4 > block.length) {
    return null;
  }
  final dataLen = bd.getUint32(pos, Endian.big);
  pos += 4;
  if (pos + dataLen > block.length) {
    return null;
  }
  return Uint8List.sublistView(block, pos, pos + dataLen);
}

class _ParsedId3Tags {
  const _ParsedId3Tags({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.composer,
    this.genre,
    this.year,
    this.discNumber,
    this.discTotal,
    this.trackNumber,
    this.trackTotal,
    this.releaseDate,
    this.recordLabel,
    this.copyright,
    this.description,
    this.embeddedLyrics,
    this.artworkSha256,
    this.artworkBytes,
    required this.rawMap,
    required this.tagEndOffset,
  });

  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final String? composer;
  final String? genre;
  final int? year;
  final int? discNumber;
  final int? discTotal;
  final int? trackNumber;
  final int? trackTotal;
  final String? releaseDate;
  final String? recordLabel;
  final String? copyright;
  final String? description;
  final String? embeddedLyrics;
  final String? artworkSha256;
  final Uint8List? artworkBytes;
  final Map<String, String> rawMap;
  final int tagEndOffset;
}

_ParsedId3Tags? _parseId3v2Tag(Uint8List bytes) {
  if (bytes.length < 10 || !_matchesAscii(bytes, 0, 'ID3')) {
    return null;
  }
  final majorVersion = bytes[3];
  if (majorVersion < 2 || majorVersion > 4) {
    return null;
  }
  final flags = bytes[5];
  final tagSize = ((bytes[6] & 0x7F) << 21) |
      ((bytes[7] & 0x7F) << 14) |
      ((bytes[8] & 0x7F) << 7) |
      (bytes[9] & 0x7F);
  final tagEnd = math.min(10 + tagSize, bytes.length);

  var pos = 10;
  // Skip extended header if present.
  if ((flags & 0x40) != 0 && pos + 4 <= tagEnd) {
    final extSize = majorVersion == 4
        ? (((bytes[pos] & 0x7F) << 21) |
            ((bytes[pos + 1] & 0x7F) << 14) |
            ((bytes[pos + 2] & 0x7F) << 7) |
            (bytes[pos + 3] & 0x7F))
        : ByteData.sublistView(bytes, pos, pos + 4).getUint32(0, Endian.big);
    pos += extSize;
  }

  final rawMap = <String, String>{};
  String? title;
  String? artist;
  String? album;
  String? albumArtist;
  String? composer;
  String? genre;
  String? releaseDate;
  String? recordLabel;
  String? copyright;
  String? description;
  String? embeddedLyrics;
  (int?, int?) trackPair = (null, null);
  (int?, int?) discPair = (null, null);
  Uint8List? artworkBytes;

  final headerSize = majorVersion == 2 ? 6 : 10;
  while (pos + headerSize <= tagEnd) {
    if (bytes[pos] == 0) {
      break;
    }
    final frameId = majorVersion == 2
        ? ascii.decode(bytes.sublist(pos, pos + 3), allowInvalid: true)
        : ascii.decode(bytes.sublist(pos, pos + 4), allowInvalid: true);
    int frameSize;
    if (majorVersion == 2) {
      frameSize =
          (bytes[pos + 3] << 16) | (bytes[pos + 4] << 8) | bytes[pos + 5];
    } else if (majorVersion == 4) {
      frameSize = ((bytes[pos + 4] & 0x7F) << 21) |
          ((bytes[pos + 5] & 0x7F) << 14) |
          ((bytes[pos + 6] & 0x7F) << 7) |
          (bytes[pos + 7] & 0x7F);
    } else {
      frameSize =
          ByteData.sublistView(bytes, pos + 4, pos + 8).getUint32(0, Endian.big);
    }
    final payloadStart = pos + headerSize;
    if (frameSize <= 0 || payloadStart + frameSize > tagEnd) {
      break;
    }
    final payload =
        Uint8List.sublistView(bytes, payloadStart, payloadStart + frameSize);

    if (frameId.startsWith('T') && frameId != 'TXXX') {
      final text = _decodeId3TextPayload(payload);
      if (text.isNotEmpty) {
        rawMap[frameId] = text;
        switch (frameId) {
          case 'TIT2':
          case 'TT2':
            title = text;
          case 'TPE1':
          case 'TP1':
            artist = text;
          case 'TALB':
          case 'TAL':
            album = text;
          case 'TPE2':
          case 'TP2':
            albumArtist = text;
          case 'TCOM':
          case 'TCM':
            composer = text;
          case 'TCON':
          case 'TCO':
            genre = text;
          case 'TYER':
          case 'TDRC':
          case 'TYE':
            releaseDate ??= text;
          case 'TPUB':
          case 'TPB':
            recordLabel = text;
          case 'TCOP':
          case 'TCR':
            copyright = text;
          case 'TRCK':
          case 'TRK':
            trackPair = _parseSlashPair(text);
          case 'TPOS':
          case 'TPA':
            discPair = _parseSlashPair(text);
        }
      }
    } else if ((frameId == 'COMM' || frameId == 'USLT') && payload.length > 4) {
      final text = _decodeId3LangTextPayload(payload);
      if (text.isNotEmpty) {
        rawMap[frameId] = text;
        if (frameId == 'COMM') {
          description ??= text;
        } else {
          embeddedLyrics ??= text;
        }
      }
    } else if (frameId == 'APIC' && artworkBytes == null && payload.length > 4) {
      artworkBytes = _extractId3ApicImage(payload);
    }

    pos = payloadStart + frameSize;
  }

  return _ParsedId3Tags(
    title: title,
    artist: artist,
    album: album,
    albumArtist: albumArtist,
    composer: composer,
    genre: genre,
    year: _extractYear(releaseDate),
    discNumber: discPair.$1,
    discTotal: discPair.$2,
    trackNumber: trackPair.$1,
    trackTotal: trackPair.$2,
    releaseDate: releaseDate,
    recordLabel: recordLabel,
    copyright: copyright,
    description: description,
    embeddedLyrics: embeddedLyrics,
    artworkSha256:
        artworkBytes != null ? sha256.convert(artworkBytes).toString() : null,
    artworkBytes: artworkBytes,
    rawMap: rawMap,
    tagEndOffset: tagEnd,
  );
}

String _decodeId3TextPayload(Uint8List payload) {
  if (payload.isEmpty) {
    return '';
  }
  final encoding = payload[0];
  final body = Uint8List.sublistView(payload, 1);
  return _decodeId3String(encoding, body).trim();
}

String _decodeId3LangTextPayload(Uint8List payload) {
  if (payload.length <= 4) {
    return '';
  }
  final encoding = payload[0];
  // Skip 3-byte language code + null-terminated content descriptor.
  var i = 4;
  if (encoding == 1 || encoding == 2) {
    while (i + 1 < payload.length) {
      if (payload[i] == 0 && payload[i + 1] == 0) {
        i += 2;
        break;
      }
      i += 2;
    }
  } else {
    while (i < payload.length && payload[i] != 0) {
      i++;
    }
    if (i < payload.length) {
      i++;
    }
  }
  if (i >= payload.length) {
    return '';
  }
  return _decodeId3String(encoding, Uint8List.sublistView(payload, i)).trim();
}

Uint8List? _extractId3ApicImage(Uint8List payload) {
  final encoding = payload[0];
  var i = 1;
  while (i < payload.length && payload[i] != 0) {
    i++;
  }
  i++; // skip NUL after MIME
  if (i >= payload.length) {
    return null;
  }
  i++; // skip picture type byte
  if (encoding == 1 || encoding == 2) {
    while (i + 1 < payload.length) {
      if (payload[i] == 0 && payload[i + 1] == 0) {
        i += 2;
        break;
      }
      i += 2;
    }
  } else {
    while (i < payload.length && payload[i] != 0) {
      i++;
    }
    if (i < payload.length) {
      i++;
    }
  }
  if (i >= payload.length) {
    return null;
  }
  return Uint8List.sublistView(payload, i);
}

String _decodeId3String(int encoding, Uint8List body) {
  if (body.isEmpty) {
    return '';
  }
  switch (encoding) {
    case 0: // ISO-8859-1
      return _decodeNullTrimmedLatin1(body);
    case 1: // UTF-16 with BOM
      if (body.length >= 2 && body[0] == 0xFE && body[1] == 0xFF) {
        return _decodeUtf16(Uint8List.sublistView(body, 2), Endian.big);
      }
      if (body.length >= 2 && body[0] == 0xFF && body[1] == 0xFE) {
        return _decodeUtf16(Uint8List.sublistView(body, 2), Endian.little);
      }
      return _decodeUtf16(body, Endian.little);
    case 2: // UTF-16BE
      return _decodeUtf16(body, Endian.big);
    case 3: // UTF-8
      return _decodeNullTrimmedString(body);
    default:
      return _decodeNullTrimmedString(body);
  }
}

String _decodeUtf16(Uint8List bytes, Endian endian) {
  final units = <int>[];
  final bd = ByteData.sublistView(bytes);
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    final unit = bd.getUint16(i, endian);
    if (unit == 0) {
      break;
    }
    units.add(unit);
  }
  return String.fromCharCodes(units);
}

String _decodeNullTrimmedString(Uint8List bytes) {
  var end = bytes.length;
  while (end > 0 && bytes[end - 1] == 0) {
    end--;
  }
  return utf8.decode(bytes.sublist(0, end), allowMalformed: true).trim();
}

String _decodeNullTrimmedLatin1(Uint8List bytes) {
  var end = bytes.length;
  while (end > 0 && bytes[end - 1] == 0) {
    end--;
  }
  return latin1.decode(bytes.sublist(0, end)).trim();
}

int _findMpegFrameSync(Uint8List bytes, int startOffset) {
  final limit = math.min(bytes.length - 4, startOffset + 65536);
  for (var i = startOffset; i <= limit; i++) {
    if (bytes[i] == 0xFF && (bytes[i + 1] & 0xE0) == 0xE0) {
      final versionBits = (bytes[i + 1] >> 3) & 0x03;
      final layerBits = (bytes[i + 1] >> 1) & 0x03;
      final bitrateIdx = (bytes[i + 2] >> 4) & 0x0F;
      final sampleRateIdx = (bytes[i + 2] >> 2) & 0x03;
      if (versionBits != 1 &&
          layerBits != 0 &&
          bitrateIdx != 0 &&
          bitrateIdx != 15 &&
          sampleRateIdx != 3) {
        return i;
      }
    }
  }
  return -1;
}

ProbedTrackMetadata _probeMp3(Uint8List bytes) {
  final id3v2 = _parseId3v2Tag(bytes);
  final audioStart = id3v2?.tagEndOffset ?? 0;
  final frameOff = _findMpegFrameSync(bytes, audioStart);
  if (frameOff < 0) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'No valid MPEG audio frame found.',
    );
  }

  final h1 = bytes[frameOff + 1];
  final h2 = bytes[frameOff + 2];
  final h3 = bytes[frameOff + 3];
  final versionBits = (h1 >> 3) & 0x03;
  final bitrateIdx = (h2 >> 4) & 0x0F;
  final sampleRateIdx = (h2 >> 2) & 0x03;
  final channelMode = (h3 >> 6) & 0x03;

  const mpeg1Rates = [44100, 48000, 32000];
  const mpeg2Rates = [22050, 24000, 16000];
  const mpeg25Rates = [11025, 12000, 8000];
  final sampleRate = versionBits == 3
      ? mpeg1Rates[sampleRateIdx]
      : versionBits == 2
          ? mpeg2Rates[sampleRateIdx]
          : mpeg25Rates[sampleRateIdx];

  const mpeg1L3Bitrates = [
    0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0,
  ];
  const mpeg2L3Bitrates = [
    0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0,
  ];
  final bitrateKbps = versionBits == 3
      ? mpeg1L3Bitrates[bitrateIdx]
      : mpeg2L3Bitrates[bitrateIdx];
  final channels = channelMode == 3 ? 1 : 2;
  final audioBytes = math.max(0, bytes.length - frameOff);
  final durationMs =
      bitrateKbps > 0 ? (audioBytes * 8) ~/ bitrateKbps : 0;

  // Fallback to ID3v1 if ID3v2 absent.
  String? v1Title;
  String? v1Artist;
  String? v1Album;
  String? v1Year;
  if (id3v2 == null &&
      bytes.length >= 128 &&
      _matchesAscii(bytes, bytes.length - 128, 'TAG')) {
    final base = bytes.length - 128;
    v1Title = _decodeNullTrimmedLatin1(bytes.sublist(base + 3, base + 33));
    v1Artist = _decodeNullTrimmedLatin1(bytes.sublist(base + 33, base + 63));
    v1Album = _decodeNullTrimmedLatin1(bytes.sublist(base + 63, base + 93));
    v1Year = _decodeNullTrimmedLatin1(bytes.sublist(base + 93, base + 97));
  }

  return ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'mp3',
    isLossless: false,
    isDsd: false,
    sampleRate: sampleRate,
    bitDepth: null,
    channels: channels,
    bitrateKbps: bitrateKbps > 0 ? bitrateKbps : null,
    totalPcmFrames: 0,
    durationMs: durationMs,
    title: id3v2?.title ?? (v1Title?.isNotEmpty == true ? v1Title : null),
    artist: id3v2?.artist ?? (v1Artist?.isNotEmpty == true ? v1Artist : null),
    album: id3v2?.album ?? (v1Album?.isNotEmpty == true ? v1Album : null),
    albumArtist: id3v2?.albumArtist,
    composer: id3v2?.composer,
    genre: id3v2?.genre,
    year: id3v2?.year ?? _extractYear(v1Year),
    discNumber: id3v2?.discNumber,
    discTotal: id3v2?.discTotal,
    trackNumber: id3v2?.trackNumber,
    trackTotal: id3v2?.trackTotal,
    releaseDate: id3v2?.releaseDate ?? v1Year,
    recordLabel: id3v2?.recordLabel,
    copyright: id3v2?.copyright,
    description: id3v2?.description,
    embeddedLyrics: id3v2?.embeddedLyrics,
    artworkSha256: id3v2?.artworkSha256,
    rawTagsJson:
        id3v2 != null && id3v2.rawMap.isNotEmpty ? jsonEncode(id3v2.rawMap) : null,
    audioDigestV1: null,
  );
}

ProbedTrackMetadata _probeAiff(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  var offset = 12;
  int? channels;
  int? totalFrames;
  int? bitDepth;
  int? sampleRate;
  Uint8List? id3Bytes;

  while (offset + 8 <= bytes.length) {
    final id = ascii.decode(bytes.sublist(offset, offset + 4), allowInvalid: true);
    final chunkSize = bd.getUint32(offset + 4, Endian.big);
    final payloadStart = offset + 8;
    if (payloadStart + chunkSize > bytes.length) {
      break;
    }
    if (id == 'COMM' && chunkSize >= 18) {
      channels = bd.getUint16(payloadStart, Endian.big);
      totalFrames = bd.getUint32(payloadStart + 2, Endian.big);
      bitDepth = bd.getUint16(payloadStart + 6, Endian.big);
      sampleRate = _decodeIeee80Extended(
        Uint8List.sublistView(bytes, payloadStart + 8, payloadStart + 18),
      ).round();
    } else if (id == 'ID3 ') {
      id3Bytes =
          Uint8List.sublistView(bytes, payloadStart, payloadStart + chunkSize);
    }
    offset = payloadStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
  }

  if (channels == null ||
      totalFrames == null ||
      bitDepth == null ||
      sampleRate == null ||
      sampleRate <= 0 ||
      channels <= 0) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Malformed AIFF COMM chunk.',
    );
  }
  final durationMs = (totalFrames * 1000) ~/ sampleRate;
  final id3 = id3Bytes != null ? _parseId3v2Tag(id3Bytes) : null;
  return ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'aiff',
    isLossless: true,
    isDsd: false,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    channels: channels,
    bitrateKbps: (sampleRate * channels * bitDepth) ~/ 1000,
    totalPcmFrames: totalFrames,
    durationMs: durationMs,
    title: id3?.title,
    artist: id3?.artist,
    album: id3?.album,
    albumArtist: id3?.albumArtist,
    composer: id3?.composer,
    genre: id3?.genre,
    year: id3?.year,
    discNumber: id3?.discNumber,
    discTotal: id3?.discTotal,
    trackNumber: id3?.trackNumber,
    trackTotal: id3?.trackTotal,
    releaseDate: id3?.releaseDate,
    recordLabel: id3?.recordLabel,
    copyright: id3?.copyright,
    description: id3?.description,
    embeddedLyrics: id3?.embeddedLyrics,
    artworkSha256: id3?.artworkSha256,
    rawTagsJson:
        id3 != null && id3.rawMap.isNotEmpty ? jsonEncode(id3.rawMap) : null,
    audioDigestV1: null,
  );
}

double _decodeIeee80Extended(Uint8List b) {
  final sign = (b[0] & 0x80) != 0 ? -1.0 : 1.0;
  final exponent = ((b[0] & 0x7F) << 8) | b[1];
  var mantissa = 0.0;
  for (var i = 2; i < 10; i++) {
    mantissa = mantissa * 256.0 + b[i];
  }
  if (exponent == 0 && mantissa == 0) {
    return 0.0;
  }
  return sign * mantissa * math.pow(2.0, exponent - 16383 - 63);
}

ProbedTrackMetadata _probeDsf(Uint8List bytes) {
  if (bytes.length < 80 || !_matchesAscii(bytes, 28, 'fmt ')) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Malformed DSF header.',
    );
  }
  final bd = ByteData.sublistView(bytes);
  final channels = bd.getUint32(52, Endian.little);
  final sampleRate = bd.getUint32(56, Endian.little);
  final bitDepth = bd.getUint32(60, Endian.little);
  final sampleCount = bd.getUint64(64, Endian.little);
  if (channels <= 0 || sampleRate <= 0) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Invalid DSF stream parameters.',
    );
  }
  final durationMs = (sampleCount * 1000) ~/ sampleRate;
  final metaPtr = bd.getUint64(20, Endian.little);
  _ParsedId3Tags? id3;
  if (metaPtr > 0 && metaPtr < bytes.length) {
    id3 = _parseId3v2Tag(Uint8List.sublistView(bytes, metaPtr));
  }
  return ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'dsf',
    isLossless: true,
    isDsd: true,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    channels: channels,
    bitrateKbps: (sampleRate * channels * bitDepth) ~/ 1000,
    totalPcmFrames: sampleCount,
    durationMs: durationMs,
    title: id3?.title,
    artist: id3?.artist,
    album: id3?.album,
    albumArtist: id3?.albumArtist,
    genre: id3?.genre,
    year: id3?.year,
    trackNumber: id3?.trackNumber,
    artworkSha256: id3?.artworkSha256,
    rawTagsJson:
        id3 != null && id3.rawMap.isNotEmpty ? jsonEncode(id3.rawMap) : null,
  );
}

ProbedTrackMetadata _probeDff(Uint8List bytes) {
  if (bytes.length < 16) {
    return const ProbedTrackMetadata.unreadable(
      errorCode: PlatformErrorCode.corruptFormat,
      description: 'Malformed DFF header.',
    );
  }
  return const ProbedTrackMetadata(
    success: true,
    errorCode: PlatformErrorCode.none,
    codec: 'dff',
    isLossless: true,
    isDsd: true,
    sampleRate: 2822400,
    bitDepth: 1,
    channels: 2,
    totalPcmFrames: 0,
    durationMs: 0,
  );
}

Uint8List? _extractEmbeddedArtworkBytes(Uint8List audioBytes) {
  if (_matchesAscii(audioBytes, 0, 'fLaC')) {
    var offset = 4;
    while (offset + 4 <= audioBytes.length) {
      final header = audioBytes[offset];
      final isLast = (header & 0x80) != 0;
      final blockType = header & 0x7F;
      final len = (audioBytes[offset + 1] << 16) |
          (audioBytes[offset + 2] << 8) |
          audioBytes[offset + 3];
      final start = offset + 4;
      if (start + len > audioBytes.length) {
        break;
      }
      if (blockType == 6) {
        return _extractFlacPicturePayload(
          Uint8List.sublistView(audioBytes, start, start + len),
        );
      }
      offset = start + len;
      if (isLast) {
        break;
      }
    }
    return null;
  }
  if (_matchesAscii(audioBytes, 0, 'ID3')) {
    return _parseId3v2Tag(audioBytes)?.artworkBytes;
  }
  if (_matchesAscii(audioBytes, 0, 'RIFF') &&
      _matchesAscii(audioBytes, 8, 'WAVE')) {
    final wav = _parseWavBytes(audioBytes);
    if (wav?.id3Bytes != null) {
      return _parseId3v2Tag(wav!.id3Bytes!)?.artworkBytes;
    }
  }
  return null;
}

String _sniffImageExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return '.png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return '.jpg';
  }
  if (bytes.length >= 12 &&
      _matchesAscii(bytes, 0, 'RIFF') &&
      _matchesAscii(bytes, 8, 'WEBP')) {
    return '.webp';
  }
  return '.img';
}

(int, int) _parseImageDimensions(Uint8List bytes, int fallbackMaxPx) {
  // PNG IHDR
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    final bd = ByteData.sublistView(bytes);
    return (bd.getUint32(16, Endian.big), bd.getUint32(20, Endian.big));
  }
  // JPEG SOF0/SOF2
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var i = 2;
    while (i + 9 < bytes.length) {
      if (bytes[i] != 0xFF) {
        break;
      }
      final marker = bytes[i + 1];
      if (marker == 0xD9 || marker == 0xDA) {
        break;
      }
      final segLen = (bytes[i + 2] << 8) | bytes[i + 3];
      if (marker == 0xC0 || marker == 0xC2) {
        final h = (bytes[i + 5] << 8) | bytes[i + 6];
        final w = (bytes[i + 7] << 8) | bytes[i + 8];
        return (w, h);
      }
      if (segLen < 2) {
        break;
      }
      i += 2 + segLen;
    }
  }
  return (fallbackMaxPx, fallbackMaxPx);
}

(int?, int?) _parseSlashPair(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return (null, null);
  }
  final parts = raw.trim().split('/');
  final first = int.tryParse(parts[0].trim());
  final second = parts.length > 1 ? int.tryParse(parts[1].trim()) : null;
  return (first, second);
}

int? _extractYear(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }
  final match = RegExp(r'\b(\d{4})\b').firstMatch(raw);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}

double _scoreGb18030(Uint8List bytes) {
  var i = 0;
  var validMulti = 0;
  var invalid = 0;
  var hasFourByte = false;
  while (i < bytes.length) {
    final b0 = bytes[i];
    if (b0 < 0x80) {
      i++;
      continue;
    }
    if (b0 >= 0x81 && b0 <= 0xFE) {
      if (i + 1 >= bytes.length) {
        invalid++;
        break;
      }
      final b1 = bytes[i + 1];
      if (b1 >= 0x40 && b1 <= 0xFE && b1 != 0x7F) {
        validMulti++;
        i += 2;
        continue;
      }
      if (b1 >= 0x30 && b1 <= 0x39 && i + 3 < bytes.length) {
        final b2 = bytes[i + 2];
        final b3 = bytes[i + 3];
        if (b2 >= 0x81 && b2 <= 0xFE && b3 >= 0x30 && b3 <= 0x39) {
          validMulti += 2;
          hasFourByte = true;
          i += 4;
          continue;
        }
      }
    }
    invalid++;
    i++;
  }
  if (validMulti == 0) {
    return 0.0;
  }
  final ratio = validMulti / (validMulti + invalid * 2);
  return hasFourByte ? math.min(0.98, ratio + 0.05) : math.min(0.92, ratio);
}

double _scoreShiftJis(Uint8List bytes) {
  var i = 0;
  var validMulti = 0;
  var invalid = 0;
  while (i < bytes.length) {
    final b0 = bytes[i];
    if (b0 < 0x80) {
      i++;
      continue;
    }
    if (b0 >= 0xA1 && b0 <= 0xDF) {
      // Half-width katakana
      validMulti++;
      i++;
      continue;
    }
    if ((b0 >= 0x81 && b0 <= 0x9F) || (b0 >= 0xE0 && b0 <= 0xFC)) {
      if (i + 1 >= bytes.length) {
        invalid++;
        break;
      }
      final b1 = bytes[i + 1];
      if ((b1 >= 0x40 && b1 <= 0x7E) || (b1 >= 0x80 && b1 <= 0xFC)) {
        validMulti++;
        i += 2;
        continue;
      }
    }
    invalid++;
    i++;
  }
  if (validMulti == 0) {
    return 0.0;
  }
  return math.min(0.90, validMulti / (validMulti + invalid * 2));
}

double _scoreBig5(Uint8List bytes) {
  var i = 0;
  var validMulti = 0;
  var invalid = 0;
  while (i < bytes.length) {
    final b0 = bytes[i];
    if (b0 < 0x80) {
      i++;
      continue;
    }
    if (b0 >= 0x81 && b0 <= 0xFE) {
      if (i + 1 >= bytes.length) {
        invalid++;
        break;
      }
      final b1 = bytes[i + 1];
      if ((b1 >= 0x40 && b1 <= 0x7E) || (b1 >= 0xA1 && b1 <= 0xFE)) {
        validMulti++;
        i += 2;
        continue;
      }
    }
    invalid++;
    i++;
  }
  if (validMulti == 0) {
    return 0.0;
  }
  return math.min(0.88, validMulti / (validMulti + invalid * 2));
}
