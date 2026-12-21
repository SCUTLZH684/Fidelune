import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

/// Failure classification for invalid `Documents/Music/` relative paths.
enum SafePathFailureReason {
  emptyPath,
  absolutePath,
  forbiddenCharacter,
  volumePrefix,
  invalidSegment,
  escapesRoot,
}

/// Exception thrown when a path violates Fidelune's §2 relative path invariants.
@immutable
class SafePathException implements Exception {
  const SafePathException(this.reason, this.rawPath, this.message);

  final SafePathFailureReason reason;
  final String rawPath;
  final String message;

  @override
  String toString() => 'SafePathException($reason): $message ("$rawPath")';
}

/// Validated, NFC-normalized POSIX relative path under `Documents/Music/`.
@immutable
class NormalizedRelativePath {
  const NormalizedRelativePath({
    required this.rawSpelling,
    required this.normalizedPath,
    required this.segments,
    required this.isRoot,
  });

  /// Original spelling prior to NFC normalization (for `path_spelling`).
  final String rawSpelling;

  /// Canonical POSIX NFC path joined with `/`, or `''` when [isRoot] is true.
  final String normalizedPath;

  /// Non-empty validated NFC path segments (empty only when [isRoot] is true).
  final List<String> segments;

  /// True only for the `Music/` directory root anchor (`''`).
  final bool isRoot;

  /// Whether [rawSpelling] differs from [normalizedPath] (e.g. NFD vs NFC).
  bool get hasDistinctSpelling => rawSpelling != normalizedPath;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NormalizedRelativePath &&
            normalizedPath == other.normalizedPath &&
            isRoot == other.isRoot;
  }

  @override
  int get hashCode => Object.hash(normalizedPath, isRoot);

  @override
  String toString() =>
      'NormalizedRelativePath(normalized="$normalizedPath", isRoot=$isRoot)';
}

/// Pure-Dart validator and normalizer for POSIX relative paths anchored under
/// `Documents/Music/` (Architecture §2).
///
/// Mirrors `SafeRelativePath.swift` and rejects:
/// - empty paths (unless `allowRoot: true`, since root is only a directory anchor)
/// - absolute POSIX paths (`/...`) and trailing slashes (`.../`)
/// - empty segments (`a//b`), `.` and `..` segments
/// - NUL (`\u0000`), backslashes (`\`), CR (`\r`), and LF (`\n`)
/// - volume or URI prefixes (`C:`, `file://`, etc.)
abstract final class SafePathNormalizer {
  /// Validates and NFC-normalizes [raw] into a [NormalizedRelativePath].
  static NormalizedRelativePath parse(
    String raw, {
    bool allowRoot = false,
  }) {
    if (raw.isEmpty) {
      if (allowRoot) {
        return const NormalizedRelativePath(
          rawSpelling: '',
          normalizedPath: '',
          segments: <String>[],
          isRoot: true,
        );
      }
      throw SafePathException(
        SafePathFailureReason.emptyPath,
        raw,
        'Relative path must not be empty.',
      );
    }

    if (raw.contains('\u0000') ||
        raw.contains('\\') ||
        raw.contains('\r') ||
        raw.contains('\n')) {
      throw SafePathException(
        SafePathFailureReason.forbiddenCharacter,
        raw,
        'Path contains forbidden characters (NUL, backslash, CR, or LF).',
      );
    }

    if (raw.startsWith('/') || raw.endsWith('/')) {
      throw SafePathException(
        SafePathFailureReason.absolutePath,
        raw,
        'Leading or trailing "/" is forbidden in Music relative paths.',
      );
    }

    final rawSegments = raw.split('/');
    if (rawSegments.first.contains(':')) {
      throw SafePathException(
        SafePathFailureReason.volumePrefix,
        raw,
        'Volume or URI prefix is forbidden in Music relative paths.',
      );
    }

    final normalizedSegments = <String>[];
    for (final seg in rawSegments) {
      if (seg.isEmpty || seg == '.' || seg == '..') {
        throw SafePathException(
          SafePathFailureReason.invalidSegment,
          raw,
          'Invalid path segment "$seg".',
        );
      }
      final nfc = nfcNormalize(seg);
      if (nfc.isEmpty ||
          nfc == '.' ||
          nfc == '..' ||
          nfc.contains('/') ||
          nfc.contains('\\') ||
          nfc.contains('\u0000')) {
        throw SafePathException(
          SafePathFailureReason.invalidSegment,
          raw,
          'Normalized path segment "$nfc" is invalid.',
        );
      }
      normalizedSegments.add(nfc);
    }

    return NormalizedRelativePath(
      rawSpelling: raw,
      normalizedPath: normalizedSegments.join('/'),
      segments: List<String>.unmodifiable(normalizedSegments),
      isRoot: false,
    );
  }

  /// Validates and returns the canonical NFC POSIX relative path string.
  static String normalize(String raw, {bool allowRoot = false}) =>
      parse(raw, allowRoot: allowRoot).normalizedPath;

  /// Non-throwing variant of [normalize]; returns `null` when invalid.
  static String? tryNormalize(String raw, {bool allowRoot = false}) {
    try {
      return normalize(raw, allowRoot: allowRoot);
    } on SafePathException {
      return null;
    }
  }

  /// Returns whether [raw] is a valid relative path under `Documents/Music/`.
  static bool isValid(String raw, {bool allowRoot = false}) =>
      tryNormalize(raw, allowRoot: allowRoot) != null;

  /// Validates a single safe filename or identifier segment (e.g. `opId`,
  /// `entryId`, `manual_imported_filename`).
  static String validateSingleSegment(String segment) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\\') ||
        segment.contains(':') ||
        segment.contains('\u0000') ||
        segment.contains('\r') ||
        segment.contains('\n')) {
      throw SafePathException(
        SafePathFailureReason.invalidSegment,
        segment,
        'Invalid single path segment.',
      );
    }
    final nfc = nfcNormalize(segment);
    if (nfc.isEmpty ||
        nfc == '.' ||
        nfc == '..' ||
        nfc.contains('/') ||
        nfc.contains('\\') ||
        nfc.contains(':')) {
      throw SafePathException(
        SafePathFailureReason.invalidSegment,
        segment,
        'Normalized single path segment is invalid.',
      );
    }
    return nfc;
  }

  /// Non-throwing check for [validateSingleSegment].
  static bool isValidSingleSegment(String segment) {
    try {
      validateSingleSegment(segment);
      return true;
    } on SafePathException {
      return false;
    }
  }

  /// Safely resolves a relative file reference [relativeRef] (such as a CUE
  /// `FILE "..."` target) against [baseDirRelPath] within `Documents/Music/`.
  ///
  /// Rejects absolute paths, backslashes, NUL/CR/LF, volume/URI prefixes,
  /// empty segments, `.` or `..` traversal segments, and root escapes.
  static String resolveRelative(
    String baseDirRelPath,
    String relativeRef,
  ) {
    final base = parse(baseDirRelPath, allowRoot: true);
    final ref = parse(relativeRef, allowRoot: false);
    if (base.isRoot) {
      return ref.normalizedPath;
    }
    return '${base.normalizedPath}/${ref.normalizedPath}';
  }

  /// Returns the parent directory relative path (`''` for top-level entries).
  static String parentFolder(String relPath) {
    final parsed = parse(relPath, allowRoot: true);
    if (parsed.isRoot || parsed.segments.length <= 1) {
      return '';
    }
    return parsed.segments.sublist(0, parsed.segments.length - 1).join('/');
  }

  /// Returns the final path segment (file or folder name) in NFC form.
  static String fileName(String relPath) {
    final parsed = parse(relPath, allowRoot: false);
    return parsed.segments.last;
  }

  /// Returns the file stem (basename without its final `.ext`).
  ///
  /// Preserves leading-dot filenames without another dot (e.g. `.hidden` ->
  /// `.hidden`) and keeps earlier dots (`01. Song.flac` -> `01. Song`).
  static String fileStem(String relPath) {
    final name = fileName(relPath);
    final dot = name.lastIndexOf('.');
    if (dot <= 0) {
      return name;
    }
    return name.substring(0, dot);
  }

  /// Returns the lowercase extension including leading `.` (e.g. `'.flac'`),
  /// or `''` if the filename has no extension.
  static String fileExtension(String relPath) {
    final name = fileName(relPath);
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) {
      return '';
    }
    return name.substring(dot).toLowerCase();
  }

  /// Returns the lowercase extension without leading `.` (e.g. `'flac'`),
  /// or `''` if the filename has no extension.
  static String fileExtensionWithoutDot(String relPath) {
    final ext = fileExtension(relPath);
    return ext.isEmpty ? '' : ext.substring(1);
  }

  /// Returns true if [candidateRelPath] is strictly inside [ancestorDirRelPath].
  static bool isDescendantOf(
    String candidateRelPath,
    String ancestorDirRelPath,
  ) {
    final candidate = parse(candidateRelPath, allowRoot: true);
    final ancestor = parse(ancestorDirRelPath, allowRoot: true);
    if (ancestor.isRoot) {
      return !candidate.isRoot;
    }
    if (candidate.segments.length <= ancestor.segments.length) {
      return false;
    }
    for (var i = 0; i < ancestor.segments.length; i++) {
      if (candidate.segments[i] != ancestor.segments[i]) {
        return false;
      }
    }
    return true;
  }

  /// Rewrites [relPath] from [oldDirRelPath] to [newDirRelPath] when [relPath]
  /// equals [oldDirRelPath] or is a strict descendant of it; otherwise returns
  /// `null`.
  static String? reparentPrefix(
    String relPath,
    String oldDirRelPath,
    String newDirRelPath,
  ) {
    final target = parse(relPath, allowRoot: true);
    final oldDir = parse(oldDirRelPath, allowRoot: false);
    final newDir = parse(newDirRelPath, allowRoot: false);

    if (target.normalizedPath == oldDir.normalizedPath) {
      return newDir.normalizedPath;
    }
    if (isDescendantOf(target.normalizedPath, oldDir.normalizedPath)) {
      final suffix = target.segments.sublist(oldDir.segments.length);
      return <String>[...newDir.segments, ...suffix].join('/');
    }
    return null;
  }

  /// Pure-Dart Unicode NFC normalizer covering:
  /// - Algorithmic Hangul Jamo composition (Unicode §3.12, all 11,172 syllables)
  /// - Canonical decomposition, Canonical Combining Class (CCC) ordering, and
  ///   canonical composition for Latin (Basic/Supplement/Extended-A/B/Additional),
  ///   Greek, Cyrillic, Japanese Kana (dakuten/handakuten), and canonical
  ///   singletons (e.g. `U+212B` Ångström -> `U+00C5`).
  ///
  /// Uses a zero-allocation fast path for ASCII-only strings.
  static String nfcNormalize(String input) {
    if (input.isEmpty) {
      return input;
    }
    var hasNonAscii = false;
    for (var i = 0; i < input.length; i++) {
      if (input.codeUnitAt(i) >= 0x80) {
        hasNonAscii = true;
        break;
      }
    }
    if (!hasNonAscii) {
      return input;
    }

    // Step 1: Canonical decomposition of covered precomposed characters and
    // Hangul syllables + canonical singletons.
    final decomposed = <int>[];
    for (final rune in input.runes) {
      _appendCanonicalDecomposition(rune, decomposed);
    }

    // Step 2: Canonical ordering of combining marks by non-zero CCC.
    var i = 0;
    while (i < decomposed.length) {
      final ccc = _combiningClassOf(decomposed[i]);
      if (ccc == 0) {
        i++;
        continue;
      }
      var j = i + 1;
      while (j < decomposed.length && _combiningClassOf(decomposed[j]) != 0) {
        j++;
      }
      // Stable insertion sort on [i, j) by CCC.
      for (var k = i + 1; k < j; k++) {
        final key = decomposed[k];
        final keyCcc = _combiningClassOf(key);
        var m = k - 1;
        while (m >= i && _combiningClassOf(decomposed[m]) > keyCcc) {
          decomposed[m + 1] = decomposed[m];
          m--;
        }
        decomposed[m + 1] = key;
      }
      i = j;
    }

    // Step 3: Canonical composition (Unicode UAX #15 + Hangul LV/LVT).
    final out = <int>[];
    var starterIndex = -1;
    var lastCcc = -1;

    for (final ch in decomposed) {
      final ccc = _combiningClassOf(ch);
      if (starterIndex >= 0 && (lastCcc < ccc || lastCcc == 0)) {
        final starter = out[starterIndex];
        final composed = _composePair(starter, ch);
        if (composed != null) {
          out[starterIndex] = composed;
          continue;
        }
      }
      if (ccc == 0) {
        starterIndex = out.length;
        lastCcc = 0;
      } else {
        lastCcc = ccc;
      }
      out.add(ch);
    }

    return String.fromCharCodes(out);
  }
}

/// Preserves original display text alongside its normalized comparison key.
@immutable
class NormalizedName {
  const NormalizedName({
    required this.display,
    required this.normalized,
  });

  factory NormalizedName.fromRaw(
    String raw, {
    bool collapseWhitespace = true,
  }) {
    return NormalizedName(
      display: raw,
      normalized: normalizeName(raw, collapseWhitespace: collapseWhitespace),
    );
  }

  /// Original unmodified string for UI display.
  final String display;

  /// Trimmed, whitespace-normalized, NFC + lowercase comparison key.
  final String normalized;

  bool get isEmpty => normalized.isEmpty;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NormalizedName &&
            display == other.display &&
            normalized == other.normalized;
  }

  @override
  int get hashCode => Object.hash(display, normalized);

  @override
  String toString() =>
      'NormalizedName(display="$display", normalized="$normalized")';
}

final RegExp _kWhitespaceRun = RegExp(r'\s+');

/// Normalizes a human-facing name for comparison (Architecture §2):
/// trims leading/trailing whitespace, optionally collapses internal whitespace
/// runs to a single space, applies NFC normalization, and performs lowercase
/// case-folding.
String normalizeName(
  String raw, {
  bool collapseWhitespace = true,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final spaced =
      collapseWhitespace ? trimmed.replaceAll(_kWhitespaceRun, ' ') : trimmed;
  return SafePathNormalizer.nfcNormalize(spaced).toLowerCase();
}

/// Typed origin key categories for `albums.origin_key` (Architecture §2 & §7).
enum OriginKeyKind {
  nativeDir('native_dir'),
  nativeCue('native_cue'),
  customFolder('custom_folder'),
  restoreAnchor('restore_anchor');

  const OriginKeyKind(this.wireTag);

  final String wireTag;

  static OriginKeyKind? fromWireTag(String tag) {
    for (final kind in OriginKeyKind.values) {
      if (kind.wireTag == tag) {
        return kind;
      }
    }
    return null;
  }
}

/// Parsed representation of a typed, segmented `albums.origin_key`.
@immutable
class ParsedOriginKey {
  const ParsedOriginKey({
    required this.kind,
    required this.fields,
    required this.rawKey,
  });

  final OriginKeyKind kind;
  final Map<String, String> fields;
  final String rawKey;

  String? get folderRelPath => fields['f'];
  String? get albumTagNorm => fields['a'];
  String? get cueRelPath => fields['c'];
  String? get discriminator => fields['d'];
  String? get groupId => fields['g'];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ParsedOriginKey && rawKey == other.rawKey;

  @override
  int get hashCode => rawKey.hashCode;

  @override
  String toString() => 'ParsedOriginKey($rawKey)';
}

/// Unambiguous, injective builder/parser for typed `albums.origin_key` values.
///
/// Every segment value is RFC 3986 percent-encoded (`Uri.encodeComponent`), so
/// delimiters (`|`, `=`, `:`) inside folder names, album tags, or
/// discriminators can never cause cross-segment collisions.
abstract final class OriginKeyBuilder {
  static const String _kVersion = 'v1';

  /// Origin key for a native directory-based album candidate.
  static String nativeDir(
    String folderRelPath,
    String albumTagNorm, [
    String discriminator = '',
  ]) {
    final normFolder =
        SafePathNormalizer.normalize(folderRelPath, allowRoot: true);
    final normTag = normalizeName(albumTagNorm);
    final normDisc = SafePathNormalizer.nfcNormalize(discriminator.trim());
    return '$_kVersion:${OriginKeyKind.nativeDir.wireTag}'
        '|f=${_enc(normFolder)}'
        '|a=${_enc(normTag)}'
        '|d=${_enc(normDisc)}';
  }

  /// Origin key for a native CUE-backed album candidate.
  static String nativeCue(
    String cueRelPath, [
    String discDiscriminator = '',
  ]) {
    final normCue = SafePathNormalizer.normalize(cueRelPath, allowRoot: false);
    final normDisc = SafePathNormalizer.nfcNormalize(discDiscriminator.trim());
    return '$_kVersion:${OriginKeyKind.nativeCue.wireTag}'
        '|c=${_enc(normCue)}'
        '|d=${_enc(normDisc)}';
  }

  /// Origin key for a user-created custom folder album anchored at an actual
  /// folder under `Documents/Music/`.
  static String customFolder(String folderRelPath) {
    final normFolder =
        SafePathNormalizer.normalize(folderRelPath, allowRoot: true);
    return '$_kVersion:${OriginKeyKind.customFolder.wireTag}'
        '|f=${_enc(normFolder)}';
  }

  /// Origin key for a temporary backup restore anchor (`status='restore_anchor'`).
  static String restoreAnchor(String groupId) {
    final trimmed = SafePathNormalizer.nfcNormalize(groupId.trim());
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        groupId,
        'groupId',
        'restoreAnchor groupId must not be empty.',
      );
    }
    return '$_kVersion:${OriginKeyKind.restoreAnchor.wireTag}'
        '|g=${_enc(trimmed)}';
  }

  /// Parses a structured origin key back into its typed fields, or `null` if
  /// malformed.
  static ParsedOriginKey? tryParse(String originKey) {
    final parts = originKey.split('|');
    if (parts.length < 2) {
      return null;
    }
    final header = parts.first;
    final colon = header.indexOf(':');
    if (colon <= 0) {
      return null;
    }
    final version = header.substring(0, colon);
    if (version != _kVersion) {
      return null;
    }
    final kind = OriginKeyKind.fromWireTag(header.substring(colon + 1));
    if (kind == null) {
      return null;
    }

    final fields = <String, String>{};
    for (var i = 1; i < parts.length; i++) {
      final eq = parts[i].indexOf('=');
      if (eq <= 0) {
        return null;
      }
      final k = parts[i].substring(0, eq);
      final encodedValue = parts[i].substring(eq + 1);
      try {
        fields[k] = Uri.decodeComponent(encodedValue);
      } on ArgumentError {
        return null;
      }
    }

    switch (kind) {
      case OriginKeyKind.nativeDir:
        if (!fields.containsKey('f') ||
            !fields.containsKey('a') ||
            !fields.containsKey('d')) {
          return null;
        }
      case OriginKeyKind.nativeCue:
        if (!fields.containsKey('c') || !fields.containsKey('d')) {
          return null;
        }
      case OriginKeyKind.customFolder:
        if (!fields.containsKey('f')) {
          return null;
        }
      case OriginKeyKind.restoreAnchor:
        if (!fields.containsKey('g') || fields['g']!.isEmpty) {
          return null;
        }
    }

    return ParsedOriginKey(
      kind: kind,
      fields: Map<String, String>.unmodifiable(fields),
      rawKey: originKey,
    );
  }

  /// Rewrites the path component of a directory- or CUE-based origin key when
  /// [oldDirRelPath] is moved/renamed to [newDirRelPath] (Architecture §4).
  /// Returns `null` if [originKey] is unaffected or unparseable.
  static String? reparentDirectoryPrefix(
    String originKey,
    String oldDirRelPath,
    String newDirRelPath,
  ) {
    final parsed = tryParse(originKey);
    if (parsed == null) {
      return null;
    }
    switch (parsed.kind) {
      case OriginKeyKind.nativeDir:
        final updated = SafePathNormalizer.reparentPrefix(
          parsed.folderRelPath!,
          oldDirRelPath,
          newDirRelPath,
        );
        if (updated == null) {
          return null;
        }
        return nativeDir(updated, parsed.albumTagNorm!, parsed.discriminator!);
      case OriginKeyKind.nativeCue:
        final updated = SafePathNormalizer.reparentPrefix(
          parsed.cueRelPath!,
          oldDirRelPath,
          newDirRelPath,
        );
        if (updated == null) {
          return null;
        }
        return nativeCue(updated, parsed.discriminator!);
      case OriginKeyKind.customFolder:
        final updated = SafePathNormalizer.reparentPrefix(
          parsed.folderRelPath!,
          oldDirRelPath,
          newDirRelPath,
        );
        if (updated == null) {
          return null;
        }
        return customFolder(updated);
      case OriginKeyKind.restoreAnchor:
        return null;
    }
  }

  static String _enc(String value) => Uri.encodeComponent(value);
}

/// Exact implementation of product rules `P2 A` & `P7 A` for source audio
/// badges and album-level badge bitmask aggregation.
abstract final class AudioBadgeClassifier {
  static const String badgeNone = 'none';
  static const String badgeCd = 'cd';
  static const String badgeHiRes = 'hi_res';

  static const int flagNone = 0;
  static const int flagCd = 1;
  static const int flagHiRes = 2;
  static const int flagBoth = flagCd | flagHiRes;

  static const int cdSampleRateHz = 44100;
  static const int cdBitDepth = 16;

  /// Classifies a single track's source audio badge (`P2 A`):
  /// - ONLY lossless, non-DSD PCM with explicit `sampleRate > 0` and
  ///   `bitDepth != null && bitDepth > 0` qualifies.
  /// - `sampleRate == 44100 && bitDepth == 16` -> `'cd'`.
  /// - `sampleRate > 44100 || bitDepth > 16` -> `'hi_res'`.
  /// - All other cases (lossy, DSD, unknown bit depth / sample rate, sub-CD
  ///   specifications such as 22.05 kHz / 16-bit or 44.1 kHz / 8-bit) ->
  ///   `'none'`.
  static String classifyTrack({
    required bool isLossless,
    required bool isDsd,
    required int sampleRate,
    required int? bitDepth,
  }) {
    if (!isLossless || isDsd) {
      return badgeNone;
    }
    if (sampleRate <= 0 || bitDepth == null || bitDepth <= 0) {
      return badgeNone;
    }
    if (sampleRate == cdSampleRateHz && bitDepth == cdBitDepth) {
      return badgeCd;
    }
    if (sampleRate > cdSampleRateHz || bitDepth > cdBitDepth) {
      return badgeHiRes;
    }
    return badgeNone;
  }

  /// Aggregates track badges into the `albums.badge_flags` bitmask (`P7 A`):
  /// `0` = none, `1` = CD only, `2` = Hi-Res only, `3` = both CD and Hi-Res.
  static int aggregateAlbumBadgeFlags(Iterable<String> trackBadges) {
    var flags = flagNone;
    for (final badge in trackBadges) {
      if (badge == badgeCd) {
        flags |= flagCd;
      } else if (badge == badgeHiRes) {
        flags |= flagHiRes;
      }
      if (flags == flagBoth) {
        break;
      }
    }
    return flags;
  }

  static bool hasCd(int badgeFlags) => (badgeFlags & flagCd) != 0;

  static bool hasHiRes(int badgeFlags) => (badgeFlags & flagHiRes) != 0;
}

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

/// Exact `4pt_192k_v1` quick content hash and streaming full SHA-256 helpers
/// (Architecture §2), aligned bit-for-bit with `MusicSnapshotEnumerator.swift`
/// and `local_desktop_gateways.dart`.
abstract final class ContentHashing {
  static const String quickHashAlgorithm = '4pt_192k_v1';
  static const int quickHashThresholdBytes = 196608; // 192 KiB
  static const int _edgeSliceBytes = 32768; // 32 KiB
  static const int _midSliceBytes = 65536; // 64 KiB
  static const int _streamChunkBytes = 65536; // 64 KiB

  /// Computes the exact integer `(offset, length)` slices read by `4pt_192k_v1`
  /// for a file of size [fileSizeBytes].
  ///
  /// - If `fileSizeBytes <= 196608`: single full-file slice `(0, fileSizeBytes)`.
  /// - Otherwise:
  ///   1. `(0, 32768)`
  ///   2. `(⌊0.33 * S⌋, 65536)` computed via `(S ~/ 100) * 33 + ((S % 100) * 33) ~/ 100`
  ///   3. `(⌊0.66 * S⌋, 65536)` computed via `(S ~/ 100) * 66 + ((S % 100) * 66) ~/ 100`
  ///   4. `(S - 32768, 32768)`
  static List<({int offset, int length})> quickHashSlices(int fileSizeBytes) {
    if (fileSizeBytes < 0) {
      throw RangeError.value(
        fileSizeBytes,
        'fileSizeBytes',
        'File size must be non-negative.',
      );
    }
    if (fileSizeBytes <= quickHashThresholdBytes) {
      return <({int offset, int length})>[
        (offset: 0, length: fileSizeBytes),
      ];
    }
    final q = fileSizeBytes ~/ 100;
    final r = fileSizeBytes % 100;
    final off33 = q * 33 + (r * 33) ~/ 100;
    final off66 = q * 66 + (r * 66) ~/ 100;
    final offTail = fileSizeBytes - _edgeSliceBytes;
    return <({int offset, int length})>[
      (offset: 0, length: _edgeSliceBytes),
      (offset: off33, length: _midSliceBytes),
      (offset: off66, length: _midSliceBytes),
      (offset: offTail, length: _edgeSliceBytes),
    ];
  }

  /// Computes lowercase 64-char hex SHA-256 over [bytes].
  static String computeSha256FromBytes(List<int> bytes) =>
      sha256.convert(bytes).toString();

  /// Computes the `4pt_192k_v1` quick hash directly from in-memory [bytes].
  static String computeQuickHash4pt192kFromBytes(Uint8List bytes) {
    final slices = quickHashSlices(bytes.length);
    if (slices.length == 1) {
      return sha256.convert(bytes).toString();
    }
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);
    for (final slice in slices) {
      input.add(
        Uint8List.sublistView(bytes, slice.offset, slice.offset + slice.length),
      );
    }
    input.close();
    return sink.value.toString();
  }

  /// Computes the `4pt_192k_v1` quick hash from an already-opened
  /// [RandomAccessFile] whose verified length is [fileSizeBytes].
  static Future<String> computeQuickHash4pt192kFromRaf(
    RandomAccessFile raf,
    int fileSizeBytes,
  ) async {
    final slices = quickHashSlices(fileSizeBytes);
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);
    for (final slice in slices) {
      if (slice.length == 0) {
        continue;
      }
      await raf.setPosition(slice.offset);
      final chunk = await raf.read(slice.length);
      if (chunk.length != slice.length) {
        input.close();
        throw FileSystemException(
          'Unexpected short read during $quickHashAlgorithm quick hash '
          '(expected ${slice.length} B at offset ${slice.offset}, got ${chunk.length} B).',
          raf.path,
        );
      }
      input.add(chunk);
    }
    input.close();
    return sink.value.toString();
  }

  /// Opens [file] once, verifies size/mtime stability before & after reading,
  /// and computes the `4pt_192k_v1` quick hash.
  static Future<String> computeQuickHash4pt192kFromFile(File file) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      final sizeBefore = await raf.length();
      final mtimeBefore = (await file.lastModified()).microsecondsSinceEpoch;
      final digest = await computeQuickHash4pt192kFromRaf(raf, sizeBefore);
      final sizeAfter = await raf.length();
      final mtimeAfter = (await file.lastModified()).microsecondsSinceEpoch;
      if (sizeAfter != sizeBefore || mtimeAfter != mtimeBefore) {
        throw FileSystemException(
          'File mutated concurrently during $quickHashAlgorithm quick hash.',
          file.path,
        );
      }
      return digest;
    } finally {
      await raf.close();
    }
  }

  /// Computes full streaming SHA-256 from an already-opened [RandomAccessFile].
  static Future<String> computeFullSha256FromRaf(
    RandomAccessFile raf, {
    int? expectedFileSizeBytes,
  }) async {
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);
    await raf.setPosition(0);
    var totalRead = 0;
    while (true) {
      final chunk = await raf.read(_streamChunkBytes);
      if (chunk.isEmpty) {
        break;
      }
      input.add(chunk);
      totalRead += chunk.length;
    }
    input.close();
    if (expectedFileSizeBytes != null && totalRead != expectedFileSizeBytes) {
      throw FileSystemException(
        'File size changed during full SHA-256 read '
        '(expected $expectedFileSizeBytes B, read $totalRead B).',
        raf.path,
      );
    }
    return sink.value.toString();
  }

  /// Opens [file] once, verifies size/mtime stability before & after reading,
  /// and computes the streaming full-file SHA-256.
  static Future<String> computeFullSha256FromFile(File file) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      final sizeBefore = await raf.length();
      final mtimeBefore = (await file.lastModified()).microsecondsSinceEpoch;
      final digest = await computeFullSha256FromRaf(
        raf,
        expectedFileSizeBytes: sizeBefore,
      );
      final sizeAfter = await raf.length();
      final mtimeAfter = (await file.lastModified()).microsecondsSinceEpoch;
      if (sizeAfter != sizeBefore || mtimeAfter != mtimeBefore) {
        throw FileSystemException(
          'File mutated concurrently during full SHA-256 computation.',
          file.path,
        );
      }
      return digest;
    } finally {
      await raf.close();
    }
  }

  /// Computes streaming SHA-256 from an arbitrary byte [stream].
  static Future<String> computeFullSha256FromStream(
    Stream<List<int>> stream,
  ) async {
    final sink = _SingleDigestSink();
    final input = sha256.startChunkedConversion(sink);
    await for (final chunk in stream) {
      if (chunk.isNotEmpty) {
        input.add(chunk);
      }
    }
    input.close();
    return sink.value.toString();
  }

  /// Computes both `4pt_192k_v1` quick hash and full SHA-256 from a single open
  /// handle with before/after size and mtime stability verification.
  static Future<
      ({
        String quickHash,
        String fullHash,
        int fileSizeBytes,
        int mtimeNs,
      })> computeFileHashesSafely(File file) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      final sizeBefore = await raf.length();
      final mtimeBeforeNs =
          (await file.lastModified()).microsecondsSinceEpoch * 1000;
      final String quickHash;
      final String fullHash;
      if (sizeBefore <= quickHashThresholdBytes) {
        fullHash = await computeFullSha256FromRaf(
          raf,
          expectedFileSizeBytes: sizeBefore,
        );
        quickHash = fullHash;
      } else {
        quickHash = await computeQuickHash4pt192kFromRaf(raf, sizeBefore);
        fullHash = await computeFullSha256FromRaf(
          raf,
          expectedFileSizeBytes: sizeBefore,
        );
      }
      final sizeAfter = await raf.length();
      final mtimeAfterNs =
          (await file.lastModified()).microsecondsSinceEpoch * 1000;
      if (sizeAfter != sizeBefore || mtimeAfterNs != mtimeBeforeNs) {
        throw FileSystemException(
          'File mutated concurrently during hash computation.',
          file.path,
        );
      }
      return (
        quickHash: quickHash,
        fullHash: fullHash,
        fileSizeBytes: sizeBefore,
        mtimeNs: mtimeBeforeNs,
      );
    } finally {
      await raf.close();
    }
  }
}

/// Result of matching a canonical sibling disc folder name (`P3 B`).
@immutable
class DiscFolderMatch {
  const DiscFolderMatch({
    required this.discNumber,
    this.discTotal,
    required this.prefix,
    required this.rawName,
  });

  /// Extracted positive disc number (`1..99`).
  final int discNumber;

  /// Optional total disc count when written like `CD 1 of 2` / `Disc 2 of 3`.
  final int? discTotal;

  /// Canonical lowercase prefix (`cd`, `disc`, or `disk`).
  final String prefix;

  /// Original folder name before trimming/lowercasing.
  final String rawName;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DiscFolderMatch &&
            discNumber == other.discNumber &&
            discTotal == other.discTotal &&
            prefix == other.prefix &&
            rawName == other.rawName;
  }

  @override
  int get hashCode => Object.hash(discNumber, discTotal, prefix, rawName);

  @override
  String toString() =>
      'DiscFolderMatch(disc=$discNumber${discTotal != null ? '/$discTotal' : ''}, prefix=$prefix, raw="$rawName")';
}

/// Detects canonical sibling multi-disc subfolders (`CD1`, `CD 1`, `CD01`,
/// `Disc 1`, `Disk 2`, `Disc 1 of 2`, etc.) for `P3 B` native multi-disc
/// grouping (Architecture §2, Product Rules M2.2).
abstract final class DiscFolderClassifier {
  static final RegExp _kCanonicalDiscFolder = RegExp(
    r'^(cd|disc|disk)[\s._-]*0*([1-9]\d?)(?:\s+of\s+0*([1-9]\d?))?$',
    caseSensitive: false,
  );

  /// Parses [folderName] as a canonical disc folder, or returns `null` if it
  /// does not match strict `CD` / `Disc` / `Disk` naming.
  static DiscFolderMatch? parse(String folderName) {
    final trimmed = SafePathNormalizer.nfcNormalize(folderName).trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final match = _kCanonicalDiscFolder.firstMatch(trimmed);
    if (match == null) {
      return null;
    }
    final prefix = match.group(1)!.toLowerCase();
    final discNumber = int.tryParse(match.group(2)!);
    if (discNumber == null || discNumber <= 0 || discNumber > 99) {
      return null;
    }
    final totalStr = match.group(3);
    int? discTotal;
    if (totalStr != null) {
      discTotal = int.tryParse(totalStr);
      if (discTotal == null || discTotal < discNumber || discTotal > 99) {
        return null;
      }
    }
    return DiscFolderMatch(
      discNumber: discNumber,
      discTotal: discTotal,
      prefix: prefix,
      rawName: folderName,
    );
  }

  /// Returns whether [folderName] is a canonical sibling disc folder name.
  static bool isCanonicalDiscFolder(String folderName) =>
      parse(folderName) != null;

  /// Extracts the positive disc number from [folderName], or `null`.
  static int? extractDiscNumber(String folderName) =>
      parse(folderName)?.discNumber;

  /// Given a non-root album directory path such as `Artist/Symphony/CD 1`,
  /// returns its non-root parent album directory (`Artist/Symphony`) and the
  /// parsed [DiscFolderMatch] when the leaf segment is a canonical disc folder.
  ///
  /// Per §2 ("同一非根专辑目录下 CD1 / Disc 2 等规范兄弟目录"), returns `null`
  /// if the disc folder sits directly under the `Music/` root (parent `''`).
  static ({String albumParentRelPath, DiscFolderMatch disc})?
      splitDiscFolderPath(String folderRelPath) {
    final normalized = SafePathNormalizer.tryNormalize(folderRelPath);
    if (normalized == null) {
      return null;
    }
    final parent = SafePathNormalizer.parentFolder(normalized);
    if (parent.isEmpty) {
      return null;
    }
    final leaf = SafePathNormalizer.fileName(normalized);
    final disc = parse(leaf);
    if (disc == null) {
      return null;
    }
    return (albumParentRelPath: parent, disc: disc);
  }
}

// ---------------------------------------------------------------------------
// Internal Unicode NFC tables & helpers (Hangul algorithmic + BMP Latin/Greek/
// Cyrillic/Kana canonical decomposition, CCC ordering, and composition).
// ---------------------------------------------------------------------------

const int _kHangulSBase = 0xAC00;
const int _kHangulLBase = 0x1100;
const int _kHangulVBase = 0x1161;
const int _kHangulTBase = 0x11A7;
const int _kHangulLCount = 19;
const int _kHangulVCount = 21;
const int _kHangulTCount = 28;
const int _kHangulNCount = _kHangulVCount * _kHangulTCount; // 588
const int _kHangulSCount = _kHangulLCount * _kHangulNCount; // 11172

const Map<int, int> _kCanonicalSingletons = {
  0x2126: 0x03A9, // OHM SIGN -> GREEK CAPITAL LETTER OMEGA
  0x212A: 0x004B, // KELVIN SIGN -> LATIN CAPITAL LETTER K
  0x212B: 0x00C5, // ANGSTROM SIGN -> LATIN CAPITAL LETTER A WITH RING ABOVE
};

final Map<int, int> _kComposeMap = _buildComposeMap();
final Map<int, (int, int)> _kDecomposeMap = _buildDecomposeMap();

Map<int, int> _buildComposeMap() {
  final map = <int, int>{};
  for (var i = 0; i < _kNfcTriples.length; i += 3) {
    final key = (_kNfcTriples[i] << 16) | _kNfcTriples[i + 1];
    map[key] = _kNfcTriples[i + 2];
  }
  return map;
}

Map<int, (int, int)> _buildDecomposeMap() {
  final map = <int, (int, int)>{};
  for (var i = 0; i < _kNfcTriples.length; i += 3) {
    map[_kNfcTriples[i + 2]] = (_kNfcTriples[i], _kNfcTriples[i + 1]);
  }
  return map;
}

int _combiningClassOf(int rune) => _kCombiningClass[rune] ?? 0;

void _appendCanonicalDecomposition(int rune, List<int> out) {
  final singleton = _kCanonicalSingletons[rune];
  if (singleton != null) {
    _appendCanonicalDecomposition(singleton, out);
    return;
  }
  // Hangul syllable canonical decomposition (Unicode §3.12).
  final sIndex = rune - _kHangulSBase;
  if (sIndex >= 0 && sIndex < _kHangulSCount) {
    final l = _kHangulLBase + sIndex ~/ _kHangulNCount;
    final v = _kHangulVBase + (sIndex % _kHangulNCount) ~/ _kHangulTCount;
    final t = _kHangulTBase + sIndex % _kHangulTCount;
    out.add(l);
    out.add(v);
    if (t != _kHangulTBase) {
      out.add(t);
    }
    return;
  }
  final pair = _kDecomposeMap[rune];
  if (pair != null) {
    _appendCanonicalDecomposition(pair.$1, out);
    _appendCanonicalDecomposition(pair.$2, out);
    return;
  }
  out.add(rune);
}

int? _composePair(int first, int second) {
  // Hangul L + V -> LV
  final lIndex = first - _kHangulLBase;
  if (lIndex >= 0 && lIndex < _kHangulLCount) {
    final vIndex = second - _kHangulVBase;
    if (vIndex >= 0 && vIndex < _kHangulVCount) {
      return _kHangulSBase + (lIndex * _kHangulVCount + vIndex) * _kHangulTCount;
    }
  }
  // Hangul LV + T -> LVT
  final sIndex = first - _kHangulSBase;
  if (sIndex >= 0 &&
      sIndex < _kHangulSCount &&
      (sIndex % _kHangulTCount) == 0) {
    final tIndex = second - _kHangulTBase;
    if (tIndex > 0 && tIndex < _kHangulTCount) {
      return first + tIndex;
    }
  }
  if (first <= 0xFFFF && second <= 0xFFFF) {
    return _kComposeMap[(first << 16) | second];
  }
  return null;
}

// Canonical Combining Classes (CCC > 0) for combining diacritics + Kana marks.
const Map<int, int> _kCombiningClass = {
  0x0300: 230, 0x0301: 230, 0x0302: 230, 0x0303: 230, 0x0304: 230, 0x0305: 230,
  0x0306: 230, 0x0307: 230, 0x0308: 230, 0x0309: 230, 0x030A: 230, 0x030B: 230,
  0x030C: 230, 0x030D: 230, 0x030E: 230, 0x030F: 230, 0x0310: 230, 0x0311: 230,
  0x0312: 230, 0x0313: 230, 0x0314: 230, 0x0315: 232, 0x0316: 220, 0x0317: 220,
  0x0318: 220, 0x0319: 220, 0x031A: 232, 0x031B: 216, 0x031C: 220, 0x031D: 220,
  0x031E: 220, 0x031F: 220, 0x0320: 220, 0x0321: 202, 0x0322: 202, 0x0323: 220,
  0x0324: 220, 0x0325: 220, 0x0326: 220, 0x0327: 202, 0x0328: 202, 0x0329: 220,
  0x032A: 220, 0x032B: 220, 0x032C: 220, 0x032D: 220, 0x032E: 220, 0x032F: 220,
  0x0330: 220, 0x0331: 220, 0x0332: 220, 0x0333: 220, 0x0334: 1, 0x0335: 1,
  0x0336: 1, 0x0337: 1, 0x0338: 1, 0x0339: 220, 0x033A: 220, 0x033B: 220,
  0x033C: 220, 0x033D: 230, 0x033E: 230, 0x033F: 230, 0x0340: 230, 0x0341: 230,
  0x0342: 230, 0x0343: 230, 0x0344: 230, 0x0345: 240, 0x0346: 230, 0x0347: 220,
  0x0348: 220, 0x0349: 220, 0x034A: 230, 0x034B: 230, 0x034C: 230, 0x034D: 220,
  0x034E: 220, 0x0350: 230, 0x0351: 230, 0x0352: 230, 0x0353: 220, 0x0354: 220,
  0x0355: 220, 0x0356: 220, 0x0357: 230, 0x0358: 232, 0x0359: 220, 0x035A: 220,
  0x035B: 230, 0x035C: 233, 0x035D: 234, 0x035E: 234, 0x035F: 233, 0x0360: 234,
  0x0361: 234, 0x0362: 233, 0x0363: 230, 0x0364: 230, 0x0365: 230, 0x0366: 230,
  0x0367: 230, 0x0368: 230, 0x0369: 230, 0x036A: 230, 0x036B: 230, 0x036C: 230,
  0x036D: 230, 0x036E: 230, 0x036F: 230, 0x3099: 8, 0x309A: 8,
};

// Unicode canonical composition triples (first, second, composed) covering
// Latin, Greek, Cyrillic, and Japanese Kana (839 entries).
const List<int> _kNfcTriples = [
  0x0041, 0x0300, 0x00C0, 0x0041, 0x0301, 0x00C1, 0x0041, 0x0302, 0x00C2, 0x0041, 0x0303, 0x00C3,
  0x0041, 0x0308, 0x00C4, 0x0041, 0x030A, 0x00C5, 0x0043, 0x0327, 0x00C7, 0x0045, 0x0300, 0x00C8,
  0x0045, 0x0301, 0x00C9, 0x0045, 0x0302, 0x00CA, 0x0045, 0x0308, 0x00CB, 0x0049, 0x0300, 0x00CC,
  0x0049, 0x0301, 0x00CD, 0x0049, 0x0302, 0x00CE, 0x0049, 0x0308, 0x00CF, 0x004E, 0x0303, 0x00D1,
  0x004F, 0x0300, 0x00D2, 0x004F, 0x0301, 0x00D3, 0x004F, 0x0302, 0x00D4, 0x004F, 0x0303, 0x00D5,
  0x004F, 0x0308, 0x00D6, 0x0055, 0x0300, 0x00D9, 0x0055, 0x0301, 0x00DA, 0x0055, 0x0302, 0x00DB,
  0x0055, 0x0308, 0x00DC, 0x0059, 0x0301, 0x00DD, 0x0061, 0x0300, 0x00E0, 0x0061, 0x0301, 0x00E1,
  0x0061, 0x0302, 0x00E2, 0x0061, 0x0303, 0x00E3, 0x0061, 0x0308, 0x00E4, 0x0061, 0x030A, 0x00E5,
  0x0063, 0x0327, 0x00E7, 0x0065, 0x0300, 0x00E8, 0x0065, 0x0301, 0x00E9, 0x0065, 0x0302, 0x00EA,
  0x0065, 0x0308, 0x00EB, 0x0069, 0x0300, 0x00EC, 0x0069, 0x0301, 0x00ED, 0x0069, 0x0302, 0x00EE,
  0x0069, 0x0308, 0x00EF, 0x006E, 0x0303, 0x00F1, 0x006F, 0x0300, 0x00F2, 0x006F, 0x0301, 0x00F3,
  0x006F, 0x0302, 0x00F4, 0x006F, 0x0303, 0x00F5, 0x006F, 0x0308, 0x00F6, 0x0075, 0x0300, 0x00F9,
  0x0075, 0x0301, 0x00FA, 0x0075, 0x0302, 0x00FB, 0x0075, 0x0308, 0x00FC, 0x0079, 0x0301, 0x00FD,
  0x0079, 0x0308, 0x00FF, 0x0041, 0x0304, 0x0100, 0x0061, 0x0304, 0x0101, 0x0041, 0x0306, 0x0102,
  0x0061, 0x0306, 0x0103, 0x0041, 0x0328, 0x0104, 0x0061, 0x0328, 0x0105, 0x0043, 0x0301, 0x0106,
  0x0063, 0x0301, 0x0107, 0x0043, 0x0302, 0x0108, 0x0063, 0x0302, 0x0109, 0x0043, 0x0307, 0x010A,
  0x0063, 0x0307, 0x010B, 0x0043, 0x030C, 0x010C, 0x0063, 0x030C, 0x010D, 0x0044, 0x030C, 0x010E,
  0x0064, 0x030C, 0x010F, 0x0045, 0x0304, 0x0112, 0x0065, 0x0304, 0x0113, 0x0045, 0x0306, 0x0114,
  0x0065, 0x0306, 0x0115, 0x0045, 0x0307, 0x0116, 0x0065, 0x0307, 0x0117, 0x0045, 0x0328, 0x0118,
  0x0065, 0x0328, 0x0119, 0x0045, 0x030C, 0x011A, 0x0065, 0x030C, 0x011B, 0x0047, 0x0302, 0x011C,
  0x0067, 0x0302, 0x011D, 0x0047, 0x0306, 0x011E, 0x0067, 0x0306, 0x011F, 0x0047, 0x0307, 0x0120,
  0x0067, 0x0307, 0x0121, 0x0047, 0x0327, 0x0122, 0x0067, 0x0327, 0x0123, 0x0048, 0x0302, 0x0124,
  0x0068, 0x0302, 0x0125, 0x0049, 0x0303, 0x0128, 0x0069, 0x0303, 0x0129, 0x0049, 0x0304, 0x012A,
  0x0069, 0x0304, 0x012B, 0x0049, 0x0306, 0x012C, 0x0069, 0x0306, 0x012D, 0x0049, 0x0328, 0x012E,
  0x0069, 0x0328, 0x012F, 0x0049, 0x0307, 0x0130, 0x004A, 0x0302, 0x0134, 0x006A, 0x0302, 0x0135,
  0x004B, 0x0327, 0x0136, 0x006B, 0x0327, 0x0137, 0x004C, 0x0301, 0x0139, 0x006C, 0x0301, 0x013A,
  0x004C, 0x0327, 0x013B, 0x006C, 0x0327, 0x013C, 0x004C, 0x030C, 0x013D, 0x006C, 0x030C, 0x013E,
  0x004E, 0x0301, 0x0143, 0x006E, 0x0301, 0x0144, 0x004E, 0x0327, 0x0145, 0x006E, 0x0327, 0x0146,
  0x004E, 0x030C, 0x0147, 0x006E, 0x030C, 0x0148, 0x004F, 0x0304, 0x014C, 0x006F, 0x0304, 0x014D,
  0x004F, 0x0306, 0x014E, 0x006F, 0x0306, 0x014F, 0x004F, 0x030B, 0x0150, 0x006F, 0x030B, 0x0151,
  0x0052, 0x0301, 0x0154, 0x0072, 0x0301, 0x0155, 0x0052, 0x0327, 0x0156, 0x0072, 0x0327, 0x0157,
  0x0052, 0x030C, 0x0158, 0x0072, 0x030C, 0x0159, 0x0053, 0x0301, 0x015A, 0x0073, 0x0301, 0x015B,
  0x0053, 0x0302, 0x015C, 0x0073, 0x0302, 0x015D, 0x0053, 0x0327, 0x015E, 0x0073, 0x0327, 0x015F,
  0x0053, 0x030C, 0x0160, 0x0073, 0x030C, 0x0161, 0x0054, 0x0327, 0x0162, 0x0074, 0x0327, 0x0163,
  0x0054, 0x030C, 0x0164, 0x0074, 0x030C, 0x0165, 0x0055, 0x0303, 0x0168, 0x0075, 0x0303, 0x0169,
  0x0055, 0x0304, 0x016A, 0x0075, 0x0304, 0x016B, 0x0055, 0x0306, 0x016C, 0x0075, 0x0306, 0x016D,
  0x0055, 0x030A, 0x016E, 0x0075, 0x030A, 0x016F, 0x0055, 0x030B, 0x0170, 0x0075, 0x030B, 0x0171,
  0x0055, 0x0328, 0x0172, 0x0075, 0x0328, 0x0173, 0x0057, 0x0302, 0x0174, 0x0077, 0x0302, 0x0175,
  0x0059, 0x0302, 0x0176, 0x0079, 0x0302, 0x0177, 0x0059, 0x0308, 0x0178, 0x005A, 0x0301, 0x0179,
  0x007A, 0x0301, 0x017A, 0x005A, 0x0307, 0x017B, 0x007A, 0x0307, 0x017C, 0x005A, 0x030C, 0x017D,
  0x007A, 0x030C, 0x017E, 0x004F, 0x031B, 0x01A0, 0x006F, 0x031B, 0x01A1, 0x0055, 0x031B, 0x01AF,
  0x0075, 0x031B, 0x01B0, 0x0041, 0x030C, 0x01CD, 0x0061, 0x030C, 0x01CE, 0x0049, 0x030C, 0x01CF,
  0x0069, 0x030C, 0x01D0, 0x004F, 0x030C, 0x01D1, 0x006F, 0x030C, 0x01D2, 0x0055, 0x030C, 0x01D3,
  0x0075, 0x030C, 0x01D4, 0x00DC, 0x0304, 0x01D5, 0x00FC, 0x0304, 0x01D6, 0x00DC, 0x0301, 0x01D7,
  0x00FC, 0x0301, 0x01D8, 0x00DC, 0x030C, 0x01D9, 0x00FC, 0x030C, 0x01DA, 0x00DC, 0x0300, 0x01DB,
  0x00FC, 0x0300, 0x01DC, 0x00C4, 0x0304, 0x01DE, 0x00E4, 0x0304, 0x01DF, 0x0226, 0x0304, 0x01E0,
  0x0227, 0x0304, 0x01E1, 0x00C6, 0x0304, 0x01E2, 0x00E6, 0x0304, 0x01E3, 0x0047, 0x030C, 0x01E6,
  0x0067, 0x030C, 0x01E7, 0x004B, 0x030C, 0x01E8, 0x006B, 0x030C, 0x01E9, 0x004F, 0x0328, 0x01EA,
  0x006F, 0x0328, 0x01EB, 0x01EA, 0x0304, 0x01EC, 0x01EB, 0x0304, 0x01ED, 0x01B7, 0x030C, 0x01EE,
  0x0292, 0x030C, 0x01EF, 0x006A, 0x030C, 0x01F0, 0x0047, 0x0301, 0x01F4, 0x0067, 0x0301, 0x01F5,
  0x004E, 0x0300, 0x01F8, 0x006E, 0x0300, 0x01F9, 0x00C5, 0x0301, 0x01FA, 0x00E5, 0x0301, 0x01FB,
  0x00C6, 0x0301, 0x01FC, 0x00E6, 0x0301, 0x01FD, 0x00D8, 0x0301, 0x01FE, 0x00F8, 0x0301, 0x01FF,
  0x0041, 0x030F, 0x0200, 0x0061, 0x030F, 0x0201, 0x0041, 0x0311, 0x0202, 0x0061, 0x0311, 0x0203,
  0x0045, 0x030F, 0x0204, 0x0065, 0x030F, 0x0205, 0x0045, 0x0311, 0x0206, 0x0065, 0x0311, 0x0207,
  0x0049, 0x030F, 0x0208, 0x0069, 0x030F, 0x0209, 0x0049, 0x0311, 0x020A, 0x0069, 0x0311, 0x020B,
  0x004F, 0x030F, 0x020C, 0x006F, 0x030F, 0x020D, 0x004F, 0x0311, 0x020E, 0x006F, 0x0311, 0x020F,
  0x0052, 0x030F, 0x0210, 0x0072, 0x030F, 0x0211, 0x0052, 0x0311, 0x0212, 0x0072, 0x0311, 0x0213,
  0x0055, 0x030F, 0x0214, 0x0075, 0x030F, 0x0215, 0x0055, 0x0311, 0x0216, 0x0075, 0x0311, 0x0217,
  0x0053, 0x0326, 0x0218, 0x0073, 0x0326, 0x0219, 0x0054, 0x0326, 0x021A, 0x0074, 0x0326, 0x021B,
  0x0048, 0x030C, 0x021E, 0x0068, 0x030C, 0x021F, 0x0041, 0x0307, 0x0226, 0x0061, 0x0307, 0x0227,
  0x0045, 0x0327, 0x0228, 0x0065, 0x0327, 0x0229, 0x00D6, 0x0304, 0x022A, 0x00F6, 0x0304, 0x022B,
  0x00D5, 0x0304, 0x022C, 0x00F5, 0x0304, 0x022D, 0x004F, 0x0307, 0x022E, 0x006F, 0x0307, 0x022F,
  0x022E, 0x0304, 0x0230, 0x022F, 0x0304, 0x0231, 0x0059, 0x0304, 0x0232, 0x0079, 0x0304, 0x0233,
  0x00A8, 0x0301, 0x0385, 0x0391, 0x0301, 0x0386, 0x0395, 0x0301, 0x0388, 0x0397, 0x0301, 0x0389,
  0x0399, 0x0301, 0x038A, 0x039F, 0x0301, 0x038C, 0x03A5, 0x0301, 0x038E, 0x03A9, 0x0301, 0x038F,
  0x03CA, 0x0301, 0x0390, 0x0399, 0x0308, 0x03AA, 0x03A5, 0x0308, 0x03AB, 0x03B1, 0x0301, 0x03AC,
  0x03B5, 0x0301, 0x03AD, 0x03B7, 0x0301, 0x03AE, 0x03B9, 0x0301, 0x03AF, 0x03CB, 0x0301, 0x03B0,
  0x03B9, 0x0308, 0x03CA, 0x03C5, 0x0308, 0x03CB, 0x03BF, 0x0301, 0x03CC, 0x03C5, 0x0301, 0x03CD,
  0x03C9, 0x0301, 0x03CE, 0x03D2, 0x0301, 0x03D3, 0x03D2, 0x0308, 0x03D4, 0x0415, 0x0300, 0x0400,
  0x0415, 0x0308, 0x0401, 0x0413, 0x0301, 0x0403, 0x0406, 0x0308, 0x0407, 0x041A, 0x0301, 0x040C,
  0x0418, 0x0300, 0x040D, 0x0423, 0x0306, 0x040E, 0x0418, 0x0306, 0x0419, 0x0438, 0x0306, 0x0439,
  0x0435, 0x0300, 0x0450, 0x0435, 0x0308, 0x0451, 0x0433, 0x0301, 0x0453, 0x0456, 0x0308, 0x0457,
  0x043A, 0x0301, 0x045C, 0x0438, 0x0300, 0x045D, 0x0443, 0x0306, 0x045E, 0x0474, 0x030F, 0x0476,
  0x0475, 0x030F, 0x0477, 0x0416, 0x0306, 0x04C1, 0x0436, 0x0306, 0x04C2, 0x0410, 0x0306, 0x04D0,
  0x0430, 0x0306, 0x04D1, 0x0410, 0x0308, 0x04D2, 0x0430, 0x0308, 0x04D3, 0x0415, 0x0306, 0x04D6,
  0x0435, 0x0306, 0x04D7, 0x04D8, 0x0308, 0x04DA, 0x04D9, 0x0308, 0x04DB, 0x0416, 0x0308, 0x04DC,
  0x0436, 0x0308, 0x04DD, 0x0417, 0x0308, 0x04DE, 0x0437, 0x0308, 0x04DF, 0x0418, 0x0304, 0x04E2,
  0x0438, 0x0304, 0x04E3, 0x0418, 0x0308, 0x04E4, 0x0438, 0x0308, 0x04E5, 0x041E, 0x0308, 0x04E6,
  0x043E, 0x0308, 0x04E7, 0x04E8, 0x0308, 0x04EA, 0x04E9, 0x0308, 0x04EB, 0x042D, 0x0308, 0x04EC,
  0x044D, 0x0308, 0x04ED, 0x0423, 0x0304, 0x04EE, 0x0443, 0x0304, 0x04EF, 0x0423, 0x0308, 0x04F0,
  0x0443, 0x0308, 0x04F1, 0x0423, 0x030B, 0x04F2, 0x0443, 0x030B, 0x04F3, 0x0427, 0x0308, 0x04F4,
  0x0447, 0x0308, 0x04F5, 0x042B, 0x0308, 0x04F8, 0x044B, 0x0308, 0x04F9, 0x0041, 0x0325, 0x1E00,
  0x0061, 0x0325, 0x1E01, 0x0042, 0x0307, 0x1E02, 0x0062, 0x0307, 0x1E03, 0x0042, 0x0323, 0x1E04,
  0x0062, 0x0323, 0x1E05, 0x0042, 0x0331, 0x1E06, 0x0062, 0x0331, 0x1E07, 0x00C7, 0x0301, 0x1E08,
  0x00E7, 0x0301, 0x1E09, 0x0044, 0x0307, 0x1E0A, 0x0064, 0x0307, 0x1E0B, 0x0044, 0x0323, 0x1E0C,
  0x0064, 0x0323, 0x1E0D, 0x0044, 0x0331, 0x1E0E, 0x0064, 0x0331, 0x1E0F, 0x0044, 0x0327, 0x1E10,
  0x0064, 0x0327, 0x1E11, 0x0044, 0x032D, 0x1E12, 0x0064, 0x032D, 0x1E13, 0x0112, 0x0300, 0x1E14,
  0x0113, 0x0300, 0x1E15, 0x0112, 0x0301, 0x1E16, 0x0113, 0x0301, 0x1E17, 0x0045, 0x032D, 0x1E18,
  0x0065, 0x032D, 0x1E19, 0x0045, 0x0330, 0x1E1A, 0x0065, 0x0330, 0x1E1B, 0x0228, 0x0306, 0x1E1C,
  0x0229, 0x0306, 0x1E1D, 0x0046, 0x0307, 0x1E1E, 0x0066, 0x0307, 0x1E1F, 0x0047, 0x0304, 0x1E20,
  0x0067, 0x0304, 0x1E21, 0x0048, 0x0307, 0x1E22, 0x0068, 0x0307, 0x1E23, 0x0048, 0x0323, 0x1E24,
  0x0068, 0x0323, 0x1E25, 0x0048, 0x0308, 0x1E26, 0x0068, 0x0308, 0x1E27, 0x0048, 0x0327, 0x1E28,
  0x0068, 0x0327, 0x1E29, 0x0048, 0x032E, 0x1E2A, 0x0068, 0x032E, 0x1E2B, 0x0049, 0x0330, 0x1E2C,
  0x0069, 0x0330, 0x1E2D, 0x00CF, 0x0301, 0x1E2E, 0x00EF, 0x0301, 0x1E2F, 0x004B, 0x0301, 0x1E30,
  0x006B, 0x0301, 0x1E31, 0x004B, 0x0323, 0x1E32, 0x006B, 0x0323, 0x1E33, 0x004B, 0x0331, 0x1E34,
  0x006B, 0x0331, 0x1E35, 0x004C, 0x0323, 0x1E36, 0x006C, 0x0323, 0x1E37, 0x1E36, 0x0304, 0x1E38,
  0x1E37, 0x0304, 0x1E39, 0x004C, 0x0331, 0x1E3A, 0x006C, 0x0331, 0x1E3B, 0x004C, 0x032D, 0x1E3C,
  0x006C, 0x032D, 0x1E3D, 0x004D, 0x0301, 0x1E3E, 0x006D, 0x0301, 0x1E3F, 0x004D, 0x0307, 0x1E40,
  0x006D, 0x0307, 0x1E41, 0x004D, 0x0323, 0x1E42, 0x006D, 0x0323, 0x1E43, 0x004E, 0x0307, 0x1E44,
  0x006E, 0x0307, 0x1E45, 0x004E, 0x0323, 0x1E46, 0x006E, 0x0323, 0x1E47, 0x004E, 0x0331, 0x1E48,
  0x006E, 0x0331, 0x1E49, 0x004E, 0x032D, 0x1E4A, 0x006E, 0x032D, 0x1E4B, 0x00D5, 0x0301, 0x1E4C,
  0x00F5, 0x0301, 0x1E4D, 0x00D5, 0x0308, 0x1E4E, 0x00F5, 0x0308, 0x1E4F, 0x014C, 0x0300, 0x1E50,
  0x014D, 0x0300, 0x1E51, 0x014C, 0x0301, 0x1E52, 0x014D, 0x0301, 0x1E53, 0x0050, 0x0301, 0x1E54,
  0x0070, 0x0301, 0x1E55, 0x0050, 0x0307, 0x1E56, 0x0070, 0x0307, 0x1E57, 0x0052, 0x0307, 0x1E58,
  0x0072, 0x0307, 0x1E59, 0x0052, 0x0323, 0x1E5A, 0x0072, 0x0323, 0x1E5B, 0x1E5A, 0x0304, 0x1E5C,
  0x1E5B, 0x0304, 0x1E5D, 0x0052, 0x0331, 0x1E5E, 0x0072, 0x0331, 0x1E5F, 0x0053, 0x0307, 0x1E60,
  0x0073, 0x0307, 0x1E61, 0x0053, 0x0323, 0x1E62, 0x0073, 0x0323, 0x1E63, 0x015A, 0x0307, 0x1E64,
  0x015B, 0x0307, 0x1E65, 0x0160, 0x0307, 0x1E66, 0x0161, 0x0307, 0x1E67, 0x1E62, 0x0307, 0x1E68,
  0x1E63, 0x0307, 0x1E69, 0x0054, 0x0307, 0x1E6A, 0x0074, 0x0307, 0x1E6B, 0x0054, 0x0323, 0x1E6C,
  0x0074, 0x0323, 0x1E6D, 0x0054, 0x0331, 0x1E6E, 0x0074, 0x0331, 0x1E6F, 0x0054, 0x032D, 0x1E70,
  0x0074, 0x032D, 0x1E71, 0x0055, 0x0324, 0x1E72, 0x0075, 0x0324, 0x1E73, 0x0055, 0x0330, 0x1E74,
  0x0075, 0x0330, 0x1E75, 0x0055, 0x032D, 0x1E76, 0x0075, 0x032D, 0x1E77, 0x0168, 0x0301, 0x1E78,
  0x0169, 0x0301, 0x1E79, 0x016A, 0x0308, 0x1E7A, 0x016B, 0x0308, 0x1E7B, 0x0056, 0x0303, 0x1E7C,
  0x0076, 0x0303, 0x1E7D, 0x0056, 0x0323, 0x1E7E, 0x0076, 0x0323, 0x1E7F, 0x0057, 0x0300, 0x1E80,
  0x0077, 0x0300, 0x1E81, 0x0057, 0x0301, 0x1E82, 0x0077, 0x0301, 0x1E83, 0x0057, 0x0308, 0x1E84,
  0x0077, 0x0308, 0x1E85, 0x0057, 0x0307, 0x1E86, 0x0077, 0x0307, 0x1E87, 0x0057, 0x0323, 0x1E88,
  0x0077, 0x0323, 0x1E89, 0x0058, 0x0307, 0x1E8A, 0x0078, 0x0307, 0x1E8B, 0x0058, 0x0308, 0x1E8C,
  0x0078, 0x0308, 0x1E8D, 0x0059, 0x0307, 0x1E8E, 0x0079, 0x0307, 0x1E8F, 0x005A, 0x0302, 0x1E90,
  0x007A, 0x0302, 0x1E91, 0x005A, 0x0323, 0x1E92, 0x007A, 0x0323, 0x1E93, 0x005A, 0x0331, 0x1E94,
  0x007A, 0x0331, 0x1E95, 0x0068, 0x0331, 0x1E96, 0x0074, 0x0308, 0x1E97, 0x0077, 0x030A, 0x1E98,
  0x0079, 0x030A, 0x1E99, 0x017F, 0x0307, 0x1E9B, 0x0041, 0x0323, 0x1EA0, 0x0061, 0x0323, 0x1EA1,
  0x0041, 0x0309, 0x1EA2, 0x0061, 0x0309, 0x1EA3, 0x00C2, 0x0301, 0x1EA4, 0x00E2, 0x0301, 0x1EA5,
  0x00C2, 0x0300, 0x1EA6, 0x00E2, 0x0300, 0x1EA7, 0x00C2, 0x0309, 0x1EA8, 0x00E2, 0x0309, 0x1EA9,
  0x00C2, 0x0303, 0x1EAA, 0x00E2, 0x0303, 0x1EAB, 0x1EA0, 0x0302, 0x1EAC, 0x1EA1, 0x0302, 0x1EAD,
  0x0102, 0x0301, 0x1EAE, 0x0103, 0x0301, 0x1EAF, 0x0102, 0x0300, 0x1EB0, 0x0103, 0x0300, 0x1EB1,
  0x0102, 0x0309, 0x1EB2, 0x0103, 0x0309, 0x1EB3, 0x0102, 0x0303, 0x1EB4, 0x0103, 0x0303, 0x1EB5,
  0x1EA0, 0x0306, 0x1EB6, 0x1EA1, 0x0306, 0x1EB7, 0x0045, 0x0323, 0x1EB8, 0x0065, 0x0323, 0x1EB9,
  0x0045, 0x0309, 0x1EBA, 0x0065, 0x0309, 0x1EBB, 0x0045, 0x0303, 0x1EBC, 0x0065, 0x0303, 0x1EBD,
  0x00CA, 0x0301, 0x1EBE, 0x00EA, 0x0301, 0x1EBF, 0x00CA, 0x0300, 0x1EC0, 0x00EA, 0x0300, 0x1EC1,
  0x00CA, 0x0309, 0x1EC2, 0x00EA, 0x0309, 0x1EC3, 0x00CA, 0x0303, 0x1EC4, 0x00EA, 0x0303, 0x1EC5,
  0x1EB8, 0x0302, 0x1EC6, 0x1EB9, 0x0302, 0x1EC7, 0x0049, 0x0309, 0x1EC8, 0x0069, 0x0309, 0x1EC9,
  0x0049, 0x0323, 0x1ECA, 0x0069, 0x0323, 0x1ECB, 0x004F, 0x0323, 0x1ECC, 0x006F, 0x0323, 0x1ECD,
  0x004F, 0x0309, 0x1ECE, 0x006F, 0x0309, 0x1ECF, 0x00D4, 0x0301, 0x1ED0, 0x00F4, 0x0301, 0x1ED1,
  0x00D4, 0x0300, 0x1ED2, 0x00F4, 0x0300, 0x1ED3, 0x00D4, 0x0309, 0x1ED4, 0x00F4, 0x0309, 0x1ED5,
  0x00D4, 0x0303, 0x1ED6, 0x00F4, 0x0303, 0x1ED7, 0x1ECC, 0x0302, 0x1ED8, 0x1ECD, 0x0302, 0x1ED9,
  0x01A0, 0x0301, 0x1EDA, 0x01A1, 0x0301, 0x1EDB, 0x01A0, 0x0300, 0x1EDC, 0x01A1, 0x0300, 0x1EDD,
  0x01A0, 0x0309, 0x1EDE, 0x01A1, 0x0309, 0x1EDF, 0x01A0, 0x0303, 0x1EE0, 0x01A1, 0x0303, 0x1EE1,
  0x01A0, 0x0323, 0x1EE2, 0x01A1, 0x0323, 0x1EE3, 0x0055, 0x0323, 0x1EE4, 0x0075, 0x0323, 0x1EE5,
  0x0055, 0x0309, 0x1EE6, 0x0075, 0x0309, 0x1EE7, 0x01AF, 0x0301, 0x1EE8, 0x01B0, 0x0301, 0x1EE9,
  0x01AF, 0x0300, 0x1EEA, 0x01B0, 0x0300, 0x1EEB, 0x01AF, 0x0309, 0x1EEC, 0x01B0, 0x0309, 0x1EED,
  0x01AF, 0x0303, 0x1EEE, 0x01B0, 0x0303, 0x1EEF, 0x01AF, 0x0323, 0x1EF0, 0x01B0, 0x0323, 0x1EF1,
  0x0059, 0x0300, 0x1EF2, 0x0079, 0x0300, 0x1EF3, 0x0059, 0x0323, 0x1EF4, 0x0079, 0x0323, 0x1EF5,
  0x0059, 0x0309, 0x1EF6, 0x0079, 0x0309, 0x1EF7, 0x0059, 0x0303, 0x1EF8, 0x0079, 0x0303, 0x1EF9,
  0x03B1, 0x0313, 0x1F00, 0x03B1, 0x0314, 0x1F01, 0x1F00, 0x0300, 0x1F02, 0x1F01, 0x0300, 0x1F03,
  0x1F00, 0x0301, 0x1F04, 0x1F01, 0x0301, 0x1F05, 0x1F00, 0x0342, 0x1F06, 0x1F01, 0x0342, 0x1F07,
  0x0391, 0x0313, 0x1F08, 0x0391, 0x0314, 0x1F09, 0x1F08, 0x0300, 0x1F0A, 0x1F09, 0x0300, 0x1F0B,
  0x1F08, 0x0301, 0x1F0C, 0x1F09, 0x0301, 0x1F0D, 0x1F08, 0x0342, 0x1F0E, 0x1F09, 0x0342, 0x1F0F,
  0x03B5, 0x0313, 0x1F10, 0x03B5, 0x0314, 0x1F11, 0x1F10, 0x0300, 0x1F12, 0x1F11, 0x0300, 0x1F13,
  0x1F10, 0x0301, 0x1F14, 0x1F11, 0x0301, 0x1F15, 0x0395, 0x0313, 0x1F18, 0x0395, 0x0314, 0x1F19,
  0x1F18, 0x0300, 0x1F1A, 0x1F19, 0x0300, 0x1F1B, 0x1F18, 0x0301, 0x1F1C, 0x1F19, 0x0301, 0x1F1D,
  0x03B7, 0x0313, 0x1F20, 0x03B7, 0x0314, 0x1F21, 0x1F20, 0x0300, 0x1F22, 0x1F21, 0x0300, 0x1F23,
  0x1F20, 0x0301, 0x1F24, 0x1F21, 0x0301, 0x1F25, 0x1F20, 0x0342, 0x1F26, 0x1F21, 0x0342, 0x1F27,
  0x0397, 0x0313, 0x1F28, 0x0397, 0x0314, 0x1F29, 0x1F28, 0x0300, 0x1F2A, 0x1F29, 0x0300, 0x1F2B,
  0x1F28, 0x0301, 0x1F2C, 0x1F29, 0x0301, 0x1F2D, 0x1F28, 0x0342, 0x1F2E, 0x1F29, 0x0342, 0x1F2F,
  0x03B9, 0x0313, 0x1F30, 0x03B9, 0x0314, 0x1F31, 0x1F30, 0x0300, 0x1F32, 0x1F31, 0x0300, 0x1F33,
  0x1F30, 0x0301, 0x1F34, 0x1F31, 0x0301, 0x1F35, 0x1F30, 0x0342, 0x1F36, 0x1F31, 0x0342, 0x1F37,
  0x0399, 0x0313, 0x1F38, 0x0399, 0x0314, 0x1F39, 0x1F38, 0x0300, 0x1F3A, 0x1F39, 0x0300, 0x1F3B,
  0x1F38, 0x0301, 0x1F3C, 0x1F39, 0x0301, 0x1F3D, 0x1F38, 0x0342, 0x1F3E, 0x1F39, 0x0342, 0x1F3F,
  0x03BF, 0x0313, 0x1F40, 0x03BF, 0x0314, 0x1F41, 0x1F40, 0x0300, 0x1F42, 0x1F41, 0x0300, 0x1F43,
  0x1F40, 0x0301, 0x1F44, 0x1F41, 0x0301, 0x1F45, 0x039F, 0x0313, 0x1F48, 0x039F, 0x0314, 0x1F49,
  0x1F48, 0x0300, 0x1F4A, 0x1F49, 0x0300, 0x1F4B, 0x1F48, 0x0301, 0x1F4C, 0x1F49, 0x0301, 0x1F4D,
  0x03C5, 0x0313, 0x1F50, 0x03C5, 0x0314, 0x1F51, 0x1F50, 0x0300, 0x1F52, 0x1F51, 0x0300, 0x1F53,
  0x1F50, 0x0301, 0x1F54, 0x1F51, 0x0301, 0x1F55, 0x1F50, 0x0342, 0x1F56, 0x1F51, 0x0342, 0x1F57,
  0x03A5, 0x0314, 0x1F59, 0x1F59, 0x0300, 0x1F5B, 0x1F59, 0x0301, 0x1F5D, 0x1F59, 0x0342, 0x1F5F,
  0x03C9, 0x0313, 0x1F60, 0x03C9, 0x0314, 0x1F61, 0x1F60, 0x0300, 0x1F62, 0x1F61, 0x0300, 0x1F63,
  0x1F60, 0x0301, 0x1F64, 0x1F61, 0x0301, 0x1F65, 0x1F60, 0x0342, 0x1F66, 0x1F61, 0x0342, 0x1F67,
  0x03A9, 0x0313, 0x1F68, 0x03A9, 0x0314, 0x1F69, 0x1F68, 0x0300, 0x1F6A, 0x1F69, 0x0300, 0x1F6B,
  0x1F68, 0x0301, 0x1F6C, 0x1F69, 0x0301, 0x1F6D, 0x1F68, 0x0342, 0x1F6E, 0x1F69, 0x0342, 0x1F6F,
  0x03B1, 0x0300, 0x1F70, 0x03B5, 0x0300, 0x1F72, 0x03B7, 0x0300, 0x1F74, 0x03B9, 0x0300, 0x1F76,
  0x03BF, 0x0300, 0x1F78, 0x03C5, 0x0300, 0x1F7A, 0x03C9, 0x0300, 0x1F7C, 0x1F00, 0x0345, 0x1F80,
  0x1F01, 0x0345, 0x1F81, 0x1F02, 0x0345, 0x1F82, 0x1F03, 0x0345, 0x1F83, 0x1F04, 0x0345, 0x1F84,
  0x1F05, 0x0345, 0x1F85, 0x1F06, 0x0345, 0x1F86, 0x1F07, 0x0345, 0x1F87, 0x1F08, 0x0345, 0x1F88,
  0x1F09, 0x0345, 0x1F89, 0x1F0A, 0x0345, 0x1F8A, 0x1F0B, 0x0345, 0x1F8B, 0x1F0C, 0x0345, 0x1F8C,
  0x1F0D, 0x0345, 0x1F8D, 0x1F0E, 0x0345, 0x1F8E, 0x1F0F, 0x0345, 0x1F8F, 0x1F20, 0x0345, 0x1F90,
  0x1F21, 0x0345, 0x1F91, 0x1F22, 0x0345, 0x1F92, 0x1F23, 0x0345, 0x1F93, 0x1F24, 0x0345, 0x1F94,
  0x1F25, 0x0345, 0x1F95, 0x1F26, 0x0345, 0x1F96, 0x1F27, 0x0345, 0x1F97, 0x1F28, 0x0345, 0x1F98,
  0x1F29, 0x0345, 0x1F99, 0x1F2A, 0x0345, 0x1F9A, 0x1F2B, 0x0345, 0x1F9B, 0x1F2C, 0x0345, 0x1F9C,
  0x1F2D, 0x0345, 0x1F9D, 0x1F2E, 0x0345, 0x1F9E, 0x1F2F, 0x0345, 0x1F9F, 0x1F60, 0x0345, 0x1FA0,
  0x1F61, 0x0345, 0x1FA1, 0x1F62, 0x0345, 0x1FA2, 0x1F63, 0x0345, 0x1FA3, 0x1F64, 0x0345, 0x1FA4,
  0x1F65, 0x0345, 0x1FA5, 0x1F66, 0x0345, 0x1FA6, 0x1F67, 0x0345, 0x1FA7, 0x1F68, 0x0345, 0x1FA8,
  0x1F69, 0x0345, 0x1FA9, 0x1F6A, 0x0345, 0x1FAA, 0x1F6B, 0x0345, 0x1FAB, 0x1F6C, 0x0345, 0x1FAC,
  0x1F6D, 0x0345, 0x1FAD, 0x1F6E, 0x0345, 0x1FAE, 0x1F6F, 0x0345, 0x1FAF, 0x03B1, 0x0306, 0x1FB0,
  0x03B1, 0x0304, 0x1FB1, 0x1F70, 0x0345, 0x1FB2, 0x03B1, 0x0345, 0x1FB3, 0x03AC, 0x0345, 0x1FB4,
  0x03B1, 0x0342, 0x1FB6, 0x1FB6, 0x0345, 0x1FB7, 0x0391, 0x0306, 0x1FB8, 0x0391, 0x0304, 0x1FB9,
  0x0391, 0x0300, 0x1FBA, 0x0391, 0x0345, 0x1FBC, 0x00A8, 0x0342, 0x1FC1, 0x1F74, 0x0345, 0x1FC2,
  0x03B7, 0x0345, 0x1FC3, 0x03AE, 0x0345, 0x1FC4, 0x03B7, 0x0342, 0x1FC6, 0x1FC6, 0x0345, 0x1FC7,
  0x0395, 0x0300, 0x1FC8, 0x0397, 0x0300, 0x1FCA, 0x0397, 0x0345, 0x1FCC, 0x1FBF, 0x0300, 0x1FCD,
  0x1FBF, 0x0301, 0x1FCE, 0x1FBF, 0x0342, 0x1FCF, 0x03B9, 0x0306, 0x1FD0, 0x03B9, 0x0304, 0x1FD1,
  0x03CA, 0x0300, 0x1FD2, 0x03B9, 0x0342, 0x1FD6, 0x03CA, 0x0342, 0x1FD7, 0x0399, 0x0306, 0x1FD8,
  0x0399, 0x0304, 0x1FD9, 0x0399, 0x0300, 0x1FDA, 0x1FFE, 0x0300, 0x1FDD, 0x1FFE, 0x0301, 0x1FDE,
  0x1FFE, 0x0342, 0x1FDF, 0x03C5, 0x0306, 0x1FE0, 0x03C5, 0x0304, 0x1FE1, 0x03CB, 0x0300, 0x1FE2,
  0x03C1, 0x0313, 0x1FE4, 0x03C1, 0x0314, 0x1FE5, 0x03C5, 0x0342, 0x1FE6, 0x03CB, 0x0342, 0x1FE7,
  0x03A5, 0x0306, 0x1FE8, 0x03A5, 0x0304, 0x1FE9, 0x03A5, 0x0300, 0x1FEA, 0x03A1, 0x0314, 0x1FEC,
  0x00A8, 0x0300, 0x1FED, 0x1F7C, 0x0345, 0x1FF2, 0x03C9, 0x0345, 0x1FF3, 0x03CE, 0x0345, 0x1FF4,
  0x03C9, 0x0342, 0x1FF6, 0x1FF6, 0x0345, 0x1FF7, 0x039F, 0x0300, 0x1FF8, 0x03A9, 0x0300, 0x1FFA,
  0x03A9, 0x0345, 0x1FFC, 0x304B, 0x3099, 0x304C, 0x304D, 0x3099, 0x304E, 0x304F, 0x3099, 0x3050,
  0x3051, 0x3099, 0x3052, 0x3053, 0x3099, 0x3054, 0x3055, 0x3099, 0x3056, 0x3057, 0x3099, 0x3058,
  0x3059, 0x3099, 0x305A, 0x305B, 0x3099, 0x305C, 0x305D, 0x3099, 0x305E, 0x305F, 0x3099, 0x3060,
  0x3061, 0x3099, 0x3062, 0x3064, 0x3099, 0x3065, 0x3066, 0x3099, 0x3067, 0x3068, 0x3099, 0x3069,
  0x306F, 0x3099, 0x3070, 0x306F, 0x309A, 0x3071, 0x3072, 0x3099, 0x3073, 0x3072, 0x309A, 0x3074,
  0x3075, 0x3099, 0x3076, 0x3075, 0x309A, 0x3077, 0x3078, 0x3099, 0x3079, 0x3078, 0x309A, 0x307A,
  0x307B, 0x3099, 0x307C, 0x307B, 0x309A, 0x307D, 0x3046, 0x3099, 0x3094, 0x309D, 0x3099, 0x309E,
  0x30AB, 0x3099, 0x30AC, 0x30AD, 0x3099, 0x30AE, 0x30AF, 0x3099, 0x30B0, 0x30B1, 0x3099, 0x30B2,
  0x30B3, 0x3099, 0x30B4, 0x30B5, 0x3099, 0x30B6, 0x30B7, 0x3099, 0x30B8, 0x30B9, 0x3099, 0x30BA,
  0x30BB, 0x3099, 0x30BC, 0x30BD, 0x3099, 0x30BE, 0x30BF, 0x3099, 0x30C0, 0x30C1, 0x3099, 0x30C2,
  0x30C4, 0x3099, 0x30C5, 0x30C6, 0x3099, 0x30C7, 0x30C8, 0x3099, 0x30C9, 0x30CF, 0x3099, 0x30D0,
  0x30CF, 0x309A, 0x30D1, 0x30D2, 0x3099, 0x30D3, 0x30D2, 0x309A, 0x30D4, 0x30D5, 0x3099, 0x30D6,
  0x30D5, 0x309A, 0x30D7, 0x30D8, 0x3099, 0x30D9, 0x30D8, 0x309A, 0x30DA, 0x30DB, 0x3099, 0x30DC,
  0x30DB, 0x309A, 0x30DD, 0x30A6, 0x3099, 0x30F4, 0x30EF, 0x3099, 0x30F7, 0x30F0, 0x3099, 0x30F8,
  0x30F1, 0x3099, 0x30F9, 0x30F2, 0x3099, 0x30FA, 0x30FD, 0x3099, 0x30FE,
];
