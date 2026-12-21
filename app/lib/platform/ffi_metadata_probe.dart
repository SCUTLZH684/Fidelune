import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'platform_gateways.dart';
import 'platform_models.dart';

/// Production iOS [MetadataProbeGateway] binding directly via `dart:ffi`
/// (`DynamicLibrary.process()`) inside `Isolate.run(...)` workers to:
/// - FFmpeg `fidelune_probe_track_ex` & `fidelune_compute_audio_digest_v1`
/// - TagLib 2.3.2 `fidelune_meta_probe_file` & `fidelune_meta_free_result`
/// - uchardet 0.0.8 `fidelune_detect_charset`
///
/// Automatically falls back to the injected [fallback] (typically
/// `PigeonMetadataProbeGateway`) per D1 when not running on iOS or when any
/// required FFI symbol is unavailable (e.g., simulator/test builds).
class FfiMetadataProbeGateway implements MetadataProbeGateway {
  FfiMetadataProbeGateway({
    required MetadataProbeGateway fallback,
    String? musicRootPath,
    Future<String> Function()? musicRootPathResolver,
    bool? enableFfiOverride,
  })  : _fallback = fallback,
        _musicRootPath = musicRootPath,
        _musicRootPathResolver = musicRootPathResolver,
        _enableFfi = enableFfiOverride ?? Platform.isIOS;

  final MetadataProbeGateway _fallback;
  final Future<String> Function()? _musicRootPathResolver;
  final bool _enableFfi;

  String? _musicRootPath;
  Future<String?>? _resolvingMusicRoot;
  bool _ffiUnavailable = false;

  /// Updates the cached `Documents/Music` root path directly once known.
  void setMusicRootPath(String path) {
    if (path.isNotEmpty) {
      _musicRootPath = path;
    }
  }

  Future<String?> _resolveMusicRootPath() async {
    final existing = _musicRootPath;
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final resolver = _musicRootPathResolver;
    if (resolver == null) {
      return null;
    }
    _resolvingMusicRoot ??= resolver().then<String?>(
      (resolved) {
        if (resolved.isNotEmpty) {
          _musicRootPath = resolved;
          return resolved;
        }
        return null;
      },
      onError: (_) => null,
    );
    final result = await _resolvingMusicRoot;
    if (result == null) {
      _resolvingMusicRoot = null;
    }
    return result;
  }

  bool get _canUseFfi => _enableFfi && !_ffiUnavailable;

  @override
  Future<ProbedTrackMetadata> probeAudioFile(
    String relativePath, {
    bool computeAudioDigest = false,
  }) async {
    if (!_canUseFfi) {
      return _fallback.probeAudioFile(
        relativePath,
        computeAudioDigest: computeAudioDigest,
      );
    }
    final musicRoot = await _resolveMusicRootPath();
    if (musicRoot == null || musicRoot.isEmpty) {
      return _fallback.probeAudioFile(
        relativePath,
        computeAudioDigest: computeAudioDigest,
      );
    }

    final outcome = await Isolate.run(
      () => _probeAudioFileInIsolate(
        musicRoot,
        relativePath,
        computeAudioDigest,
      ),
    );
    if (outcome.ffiUnavailable) {
      _ffiUnavailable = true;
      return _fallback.probeAudioFile(
        relativePath,
        computeAudioDigest: computeAudioDigest,
      );
    }
    return outcome.value!;
  }

  @override
  Future<CharsetDetectionResult> detectCharset(String relativePath) async {
    if (!_canUseFfi) {
      return _fallback.detectCharset(relativePath);
    }
    final musicRoot = await _resolveMusicRootPath();
    if (musicRoot == null || musicRoot.isEmpty) {
      return _fallback.detectCharset(relativePath);
    }

    final outcome = await Isolate.run(
      () => _detectCharsetInIsolate(musicRoot, relativePath),
    );
    if (outcome.ffiUnavailable) {
      _ffiUnavailable = true;
      return _fallback.detectCharset(relativePath);
    }
    return outcome.value!;
  }

  @override
  Future<String?> computeAudioDigest(
    String relativePath, {
    ExpectedFileVersion? expected,
  }) async {
    if (!_canUseFfi) {
      return _fallback.computeAudioDigest(relativePath, expected: expected);
    }
    final musicRoot = await _resolveMusicRootPath();
    if (musicRoot == null || musicRoot.isEmpty) {
      return _fallback.computeAudioDigest(relativePath, expected: expected);
    }

    final outcome = await Isolate.run(
      () => _computeAudioDigestInIsolate(
        musicRoot,
        relativePath,
        expected?.fileSizeBytes,
        expected?.mtimeNs,
      ),
    );
    if (outcome.ffiUnavailable) {
      _ffiUnavailable = true;
      return _fallback.computeAudioDigest(relativePath, expected: expected);
    }
    return outcome.value;
  }

  @override
  Future<void> dispose() async {
    await _fallback.dispose();
  }
}

// ---------------------------------------------------------------------------
// Isolate worker results & entrypoints
// ---------------------------------------------------------------------------

final class _FfiOutcome<T> {
  const _FfiOutcome.ok(this.value) : ffiUnavailable = false;
  const _FfiOutcome.unavailable()
      : value = null,
        ffiUnavailable = true;

  final T? value;
  final bool ffiUnavailable;
}

_FfiOutcome<ProbedTrackMetadata> _probeAudioFileInIsolate(
  String musicRootPath,
  String relativePath,
  bool computeAudioDigest,
) {
  final bindings = _NativeProbeBindings.tryOpen();
  if (bindings == null) {
    return const _FfiOutcome.unavailable();
  }

  final file = _resolveSafeExistingFile(musicRootPath, relativePath);
  if (file == null) {
    final code = _isValidRelativePath(relativePath)
        ? PlatformErrorCode.notFound
        : PlatformErrorCode.invalidPath;
    return _FfiOutcome.ok(ProbedTrackMetadata.unreadable(errorCode: code));
  }

  final alloc = bindings.allocator;
  final cPath = _allocUtf8(alloc, file.path);
  final trackEx = alloc<_FideluneTrackInfoEx>();
  try {
    final ffRc = bindings.probeTrackEx(cPath, trackEx);
    if (ffRc != 0) {
      return const _FfiOutcome.ok(
        ProbedTrackMetadata.unreadable(
          errorCode: PlatformErrorCode.corruptFormat,
        ),
      );
    }

    final base = trackEx.ref.base;
    final codecName = _readFixedCString(base.codec, 64);
    final isDsd = base.dsd != 0;
    final isLossless = trackEx.ref.isLossless != 0;
    final sampleRate = base.rate;
    final channels = base.channels;
    final bitDepth = (isLossless && base.bits > 0) ? base.bits : null;
    final bitrateKbps =
        trackEx.ref.bitrateKbps > 0 ? trackEx.ref.bitrateKbps : null;
    final totalPcmFrames =
        trackEx.ref.totalPcmFrames > 0 ? trackEx.ref.totalPcmFrames : 0;

    final int durationMs;
    if (totalPcmFrames > 0 && sampleRate > 0) {
      durationMs = (totalPcmFrames * 1000) ~/ sampleRate;
    } else if (base.duration.isFinite && base.duration > 0) {
      durationMs = (base.duration * 1000.0).round();
    } else {
      durationMs = 0;
    }

    String? title;
    String? artist;
    String? album;
    String? albumArtist;
    String? composer;
    String? genre;
    int? year;
    int? discNumber;
    int? discTotal;
    int? trackNumber;
    int? trackTotal;
    String? releaseDate;
    String? recordLabel;
    String? copyright;
    String? description;
    String? embeddedLyrics;
    String? artworkSha256;
    String? rawTagsJson;

    final meta = alloc<_FideluneMetaResult>();
    try {
      final metaRc = bindings.metaProbeFile(cPath, meta);
      if (metaRc == 0 && meta.ref.ok != 0) {
        final ref = meta.ref;
        title = _readOptionalCString(ref.title);
        artist = _readOptionalCString(ref.artist);
        album = _readOptionalCString(ref.album);
        albumArtist = _readOptionalCString(ref.albumArtist);
        composer = _readOptionalCString(ref.composer);
        genre = _readOptionalCString(ref.genre);
        releaseDate = _readOptionalCString(ref.releaseDate);
        recordLabel = _readOptionalCString(ref.recordLabel);
        copyright = _readOptionalCString(ref.copyrightText);
        description = _readOptionalCString(ref.description);
        embeddedLyrics = _readOptionalCString(ref.embeddedLyrics);
        rawTagsJson = _readOptionalCString(ref.rawTagsJson);

        if (ref.year > 0) year = ref.year;
        if (ref.discNumber > 0) discNumber = ref.discNumber;
        if (ref.discTotal > 0) discTotal = ref.discTotal;
        if (ref.trackNumber > 0) trackNumber = ref.trackNumber;
        if (ref.trackTotal > 0) trackTotal = ref.trackTotal;

        final sha = _readFixedCString(ref.artworkSha256, 65);
        if (sha.isNotEmpty) {
          artworkSha256 = sha;
        }
      }
    } finally {
      bindings.metaFreeResult(meta);
      alloc.free(meta);
    }

    String? audioDigest;
    if (computeAudioDigest && isLossless && !isDsd) {
      final hexBuf = alloc<ffi.Uint8>(65);
      final decodedFrames = alloc<ffi.Int64>();
      try {
        final drc = bindings.computeAudioDigestV1(cPath, hexBuf, decodedFrames);
        if (drc == 0) {
          final hex = _readCString(hexBuf, maxLen: 64);
          if (hex.isNotEmpty) {
            audioDigest = hex;
          }
        }
      } finally {
        alloc.free(decodedFrames);
        alloc.free(hexBuf);
      }
    }

    return _FfiOutcome.ok(
      ProbedTrackMetadata(
        success: true,
        errorCode: PlatformErrorCode.none,
        codec: codecName.isEmpty ? 'unreadable' : codecName,
        isLossless: isLossless,
        isDsd: isDsd,
        sampleRate: sampleRate,
        bitDepth: bitDepth,
        channels: channels,
        bitrateKbps: bitrateKbps,
        totalPcmFrames: totalPcmFrames,
        durationMs: durationMs,
        title: title,
        artist: artist,
        album: album,
        albumArtist: albumArtist,
        composer: composer,
        genre: genre,
        year: year,
        discNumber: discNumber,
        discTotal: discTotal,
        trackNumber: trackNumber,
        trackTotal: trackTotal,
        releaseDate: releaseDate,
        recordLabel: recordLabel,
        copyright: copyright,
        description: description,
        embeddedLyrics: embeddedLyrics,
        artworkSha256: artworkSha256,
        rawTagsJson: rawTagsJson,
        audioDigestV1: audioDigest,
      ),
    );
  } finally {
    alloc.free(trackEx);
    alloc.free(cPath);
  }
}

_FfiOutcome<CharsetDetectionResult> _detectCharsetInIsolate(
  String musicRootPath,
  String relativePath,
) {
  final bindings = _NativeProbeBindings.tryOpen();
  if (bindings == null) {
    return const _FfiOutcome.unavailable();
  }

  final file = _resolveSafeExistingFile(musicRootPath, relativePath);
  if (file == null) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: '', confidence: 0.0),
    );
  }

  Uint8List sample;
  RandomAccessFile? raf;
  try {
    raf = file.openSync(mode: FileMode.read);
    sample = raf.readSync(65536);
  } on FileSystemException {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: '', confidence: 0.0),
    );
  } finally {
    raf?.closeSync();
  }

  if (sample.isEmpty) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-8', confidence: 1.0),
    );
  }

  // Fast BOM detection
  if (sample.length >= 3 &&
      sample[0] == 0xEF &&
      sample[1] == 0xBB &&
      sample[2] == 0xBF) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-8', confidence: 1.0),
    );
  }
  if (sample.length >= 4 &&
      sample[0] == 0xFF &&
      sample[1] == 0xFE &&
      sample[2] == 0x00 &&
      sample[3] == 0x00) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-32LE', confidence: 1.0),
    );
  }
  if (sample.length >= 4 &&
      sample[0] == 0x00 &&
      sample[1] == 0x00 &&
      sample[2] == 0xFE &&
      sample[3] == 0xFF) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-32BE', confidence: 1.0),
    );
  }
  if (sample.length >= 2 && sample[0] == 0xFF && sample[1] == 0xFE) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-16LE', confidence: 1.0),
    );
  }
  if (sample.length >= 2 && sample[0] == 0xFE && sample[1] == 0xFF) {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-16BE', confidence: 1.0),
    );
  }

  final alloc = bindings.allocator;
  final inputBuf = alloc<ffi.Uint8>(sample.length);
  final outCharset = alloc<ffi.Uint8>(128);
  try {
    inputBuf.asTypedList(sample.length).setAll(0, sample);
    final rc = bindings.detectCharset(inputBuf, sample.length, outCharset, 128);
    if (rc == 0) {
      final detected = _readCString(outCharset, maxLen: 127);
      if (detected.isNotEmpty) {
        return _FfiOutcome.ok(
          CharsetDetectionResult(encoding: detected, confidence: 0.9),
        );
      }
    }
  } finally {
    alloc.free(outCharset);
    alloc.free(inputBuf);
  }

  try {
    utf8.decode(sample, allowMalformed: false);
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: 'UTF-8', confidence: 0.8),
    );
  } on FormatException {
    return const _FfiOutcome.ok(
      CharsetDetectionResult(encoding: '', confidence: 0.0),
    );
  }
}

_FfiOutcome<String?> _computeAudioDigestInIsolate(
  String musicRootPath,
  String relativePath,
  int? expectedFileSizeBytes,
  int? expectedMtimeNs,
) {
  final bindings = _NativeProbeBindings.tryOpen();
  if (bindings == null) {
    return const _FfiOutcome.unavailable();
  }

  final file = _resolveSafeExistingFile(musicRootPath, relativePath);
  if (file == null) {
    return const _FfiOutcome.ok(null);
  }

  final preStat = file.statSync();
  if (preStat.type != FileSystemEntityType.file) {
    return const _FfiOutcome.ok(null);
  }
  final preMtimeNs = preStat.modified.microsecondsSinceEpoch * 1000;
  if (expectedFileSizeBytes != null && expectedFileSizeBytes != preStat.size) {
    return const _FfiOutcome.ok(null);
  }
  if (expectedMtimeNs != null && expectedMtimeNs != preMtimeNs) {
    return const _FfiOutcome.ok(null);
  }

  final alloc = bindings.allocator;
  final cPath = _allocUtf8(alloc, file.path);
  final hexBuf = alloc<ffi.Uint8>(65);
  final decodedFrames = alloc<ffi.Int64>();
  try {
    final rc = bindings.computeAudioDigestV1(cPath, hexBuf, decodedFrames);
    if (rc != 0) {
      return const _FfiOutcome.ok(null);
    }

    final postStat = file.statSync();
    final postMtimeNs = postStat.modified.microsecondsSinceEpoch * 1000;
    if (postStat.type != FileSystemEntityType.file ||
        postStat.size != preStat.size ||
        postMtimeNs != preMtimeNs) {
      return const _FfiOutcome.ok(null);
    }

    final hex = _readCString(hexBuf, maxLen: 64);
    return _FfiOutcome.ok(hex.isEmpty ? null : hex);
  } finally {
    alloc.free(decodedFrames);
    alloc.free(hexBuf);
    alloc.free(cPath);
  }
}

// ---------------------------------------------------------------------------
// Safe POSIX relative-path validation (mirrors SafeRelativePath.swift)
// ---------------------------------------------------------------------------

bool _isValidRelativePath(String relativePath) {
  if (relativePath.isEmpty) {
    return false;
  }
  if (relativePath.contains('\u0000') ||
      relativePath.contains('\\') ||
      relativePath.contains(':')) {
    return false;
  }
  if (relativePath.startsWith('/') || relativePath.endsWith('/')) {
    return false;
  }
  for (final seg in relativePath.split('/')) {
    if (seg.isEmpty || seg == '.' || seg == '..') {
      return false;
    }
  }
  return true;
}

File? _resolveSafeExistingFile(String musicRootPath, String relativePath) {
  if (!_isValidRelativePath(relativePath)) {
    return null;
  }
  final rootDir = Directory(musicRootPath);
  if (!rootDir.existsSync()) {
    return null;
  }
  final segments = relativePath.split('/');
  final rootCanonical = p.canonicalize(rootDir.resolveSymbolicLinksSync());
  var current = rootDir.path;
  for (final seg in segments) {
    current = p.join(current, seg);
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type == FileSystemEntityType.link ||
        type == FileSystemEntityType.notFound) {
      return null;
    }
    final resolved = p.canonicalize(File(current).resolveSymbolicLinksSync());
    if (!p.isWithin(rootCanonical, resolved)) {
      return null;
    }
  }
  final file = File(current);
  final stat = file.statSync();
  if (stat.type != FileSystemEntityType.file) {
    return null;
  }
  return file;
}

// ---------------------------------------------------------------------------
// C ABI structs & bindings (fidelune_output.h + FideluneMetadataBridge.h)
// ---------------------------------------------------------------------------

final class _FideluneTrackInfo extends ffi.Struct {
  @ffi.Int()
  external int rate;

  @ffi.Int()
  external int channels;

  @ffi.Int()
  external int bits;

  @ffi.Int()
  external int floating;

  @ffi.Int()
  external int dsd;

  @ffi.Uint64()
  external int layout;

  @ffi.Double()
  external double duration;

  @ffi.Array<ffi.Uint8>(64)
  external ffi.Array<ffi.Uint8> codec;
}

final class _FideluneTrackInfoEx extends ffi.Struct {
  external _FideluneTrackInfo base;

  @ffi.Int64()
  external int totalPcmFrames;

  @ffi.Int32()
  external int bitrateKbps;

  @ffi.Int32()
  external int isLossless;
}

final class _FideluneMetaResult extends ffi.Struct {
  @ffi.Int32()
  external int ok;

  @ffi.Int32()
  external int errorCode;

  external ffi.Pointer<ffi.Uint8> errorMessage;

  external ffi.Pointer<ffi.Uint8> title;
  external ffi.Pointer<ffi.Uint8> artist;
  external ffi.Pointer<ffi.Uint8> album;
  external ffi.Pointer<ffi.Uint8> albumArtist;
  external ffi.Pointer<ffi.Uint8> composer;
  external ffi.Pointer<ffi.Uint8> genre;
  external ffi.Pointer<ffi.Uint8> releaseDate;
  external ffi.Pointer<ffi.Uint8> recordLabel;
  external ffi.Pointer<ffi.Uint8> copyrightText;
  external ffi.Pointer<ffi.Uint8> description;
  external ffi.Pointer<ffi.Uint8> embeddedLyrics;
  external ffi.Pointer<ffi.Uint8> rawTagsJson;

  @ffi.Int32()
  external int year;

  @ffi.Int32()
  external int discNumber;

  @ffi.Int32()
  external int discTotal;

  @ffi.Int32()
  external int trackNumber;

  @ffi.Int32()
  external int trackTotal;

  @ffi.Int32()
  external int durationMs;

  @ffi.Int32()
  external int bitrateKbps;

  @ffi.Int32()
  external int sampleRate;

  @ffi.Int32()
  external int channels;

  @ffi.Int32()
  external int hasArtwork;

  @ffi.Int32()
  external int hasEmbeddedLyrics;

  @ffi.Uint64()
  external int artworkBytes;

  external ffi.Pointer<ffi.Uint8> artworkMime;

  @ffi.Array<ffi.Uint8>(65)
  external ffi.Array<ffi.Uint8> artworkSha256;
}

typedef _CallocNative = ffi.Pointer<ffi.Void> Function(ffi.Size, ffi.Size);
typedef _CallocDart = ffi.Pointer<ffi.Void> Function(int, int);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Void>);

typedef _ProbeTrackExNative = ffi.Int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<_FideluneTrackInfoEx>,
);
typedef _ProbeTrackExDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<_FideluneTrackInfoEx>,
);

typedef _ComputeAudioDigestNative = ffi.Int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Int64>,
);
typedef _ComputeAudioDigestDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Int64>,
);

typedef _MetaProbeFileNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<_FideluneMetaResult>,
);
typedef _MetaProbeFileDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<_FideluneMetaResult>,
);

typedef _MetaFreeResultNative = ffi.Void Function(
  ffi.Pointer<_FideluneMetaResult>,
);
typedef _MetaFreeResultDart = void Function(ffi.Pointer<_FideluneMetaResult>);

typedef _DetectCharsetNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _DetectCharsetDart = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);

final class _ProcessAllocator implements ffi.Allocator {
  _ProcessAllocator(this._calloc, this._free);

  final _CallocDart _calloc;
  final _FreeDart _free;

  @override
  ffi.Pointer<T> allocate<T extends ffi.NativeType>(
    int byteCount, {
    int? alignment,
  }) {
    final size = byteCount > 0 ? byteCount : 1;
    final ptr = _calloc(1, size);
    if (ptr == ffi.nullptr) {
      throw StateError('Native calloc failed for $byteCount bytes.');
    }
    return ptr.cast<T>();
  }

  @override
  void free(ffi.Pointer<ffi.NativeType> pointer) {
    if (pointer != ffi.nullptr) {
      _free(pointer.cast<ffi.Void>());
    }
  }
}

final class _NativeProbeBindings {
  _NativeProbeBindings._({
    required this.allocator,
    required this.probeTrackEx,
    required this.computeAudioDigestV1,
    required this.metaProbeFile,
    required this.metaFreeResult,
    required this.detectCharset,
  });

  final _ProcessAllocator allocator;
  final _ProbeTrackExDart probeTrackEx;
  final _ComputeAudioDigestDart computeAudioDigestV1;
  final _MetaProbeFileDart metaProbeFile;
  final _MetaFreeResultDart metaFreeResult;
  final _DetectCharsetDart detectCharset;

  static _NativeProbeBindings? tryOpen() {
    try {
      final lib = ffi.DynamicLibrary.process();
      final callocFn =
          lib.lookupFunction<_CallocNative, _CallocDart>('calloc');
      final freeFn = lib.lookupFunction<_FreeNative, _FreeDart>('free');
      final probeTrackEx =
          lib.lookupFunction<_ProbeTrackExNative, _ProbeTrackExDart>(
        'fidelune_probe_track_ex',
      );
      final computeAudioDigestV1 = lib.lookupFunction<
          _ComputeAudioDigestNative, _ComputeAudioDigestDart>(
        'fidelune_compute_audio_digest_v1',
      );
      final metaProbeFile =
          lib.lookupFunction<_MetaProbeFileNative, _MetaProbeFileDart>(
        'fidelune_meta_probe_file',
      );
      final metaFreeResult =
          lib.lookupFunction<_MetaFreeResultNative, _MetaFreeResultDart>(
        'fidelune_meta_free_result',
      );
      final detectCharset =
          lib.lookupFunction<_DetectCharsetNative, _DetectCharsetDart>(
        'fidelune_detect_charset',
      );
      return _NativeProbeBindings._(
        allocator: _ProcessAllocator(callocFn, freeFn),
        probeTrackEx: probeTrackEx,
        computeAudioDigestV1: computeAudioDigestV1,
        metaProbeFile: metaProbeFile,
        metaFreeResult: metaFreeResult,
        detectCharset: detectCharset,
      );
    } on ArgumentError {
      return null;
    } on UnsupportedError {
      return null;
    }
  }
}

// ---------------------------------------------------------------------------
// Native UTF-8 string helpers
// ---------------------------------------------------------------------------

ffi.Pointer<ffi.Uint8> _allocUtf8(ffi.Allocator alloc, String value) {
  final units = utf8.encode(value);
  final ptr = alloc<ffi.Uint8>(units.length + 1);
  final view = ptr.asTypedList(units.length + 1);
  view.setRange(0, units.length, units);
  view[units.length] = 0;
  return ptr;
}

String? _readOptionalCString(ffi.Pointer<ffi.Uint8> ptr) {
  if (ptr == ffi.nullptr) {
    return null;
  }
  var len = 0;
  while (ptr[len] != 0) {
    len++;
  }
  if (len == 0) {
    return null;
  }
  final decoded = utf8.decode(ptr.asTypedList(len), allowMalformed: true);
  return decoded.isEmpty ? null : decoded;
}

String _readCString(ffi.Pointer<ffi.Uint8> ptr, {required int maxLen}) {
  if (ptr == ffi.nullptr || maxLen <= 0) {
    return '';
  }
  final view = ptr.asTypedList(maxLen);
  var len = 0;
  while (len < maxLen && view[len] != 0) {
    len++;
  }
  if (len == 0) {
    return '';
  }
  return utf8.decode(view.sublist(0, len), allowMalformed: true);
}

String _readFixedCString(ffi.Array<ffi.Uint8> array, int capacity) {
  final bytes = <int>[];
  for (var i = 0; i < capacity; i++) {
    final byte = array[i];
    if (byte == 0) {
      break;
    }
    bytes.add(byte);
  }
  if (bytes.isEmpty) {
    return '';
  }
  return utf8.decode(bytes, allowMalformed: true);
}
