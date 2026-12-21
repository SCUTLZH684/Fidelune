import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart' as sq;
import 'package:uuid/uuid.dart';

import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/schema_v1_ddl.dart';
import '../../platform/platform_gateways.dart';
import '../../platform/platform_models.dart';
import '../identity/path_and_identity.dart';

const Uuid _uuid = Uuid();
const int _kSparseSortStep = 1024;

/// Portable backup wire contract constants (`DATA_AND_MODULE_DESIGN.md` §8).
const String kPortableBackupFormat = 'fidelune.portable_backup';
const int kPortableBackupSchemaVersion = 1;
const int kPortableBackupMinSupportedReaderVersion = 1;
const String kPortableBackupRootAnchor = 'Music/';
const String kPortableBackupQuickHashAlgo = '4pt_192k_v1';

/// System reserved normalized playlist names forbidden for user/imported playlists.
const Set<String> kReservedPlaylistNamesNorm = <String>{
  '收藏',
  '播放历史',
  '',
};

final RegExp _kLowercaseSha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// Export scope wire values (`DATA_AND_MODULE_DESIGN.md` §8).
enum BackupExportScope {
  favorites('favorites'),
  singlePlaylist('single_playlist'),
  playlists('playlists'),
  allPortable('all_portable');

  const BackupExportScope(this.wireValue);

  final String wireValue;

  bool get includesFavorites =>
      this == BackupExportScope.favorites ||
      this == BackupExportScope.allPortable;

  bool get includesPlaylists =>
      this == BackupExportScope.singlePlaylist ||
      this == BackupExportScope.playlists ||
      this == BackupExportScope.allPortable;

  static BackupExportScope? fromWireValue(String value) {
    for (final s in BackupExportScope.values) {
      if (s.wireValue == value) return s;
    }
    return null;
  }
}

/// Exception thrown by [CanonicalJson] on encoding or strict parsing violations.
@immutable
class CanonicalJsonException implements Exception {
  const CanonicalJsonException(this.message, {this.offset});

  final String message;
  final int? offset;

  @override
  String toString() => offset == null
      ? 'CanonicalJsonException: $message'
      : 'CanonicalJsonException at offset $offset: $message';
}

/// Strict canonical UTF-8 JSON encoder and parser for Fidelune §8 portable backups.
///
/// Encoding invariants:
/// - Object keys sorted ascending by **Unicode scalar code points** (`runes`).
/// - Zero insignificant whitespace.
/// - Numbers MUST be signed 64-bit integers (`int`); rejects `double`, `NaN`,
///   `Infinity`, leading zeros, and `-0`.
/// - Strings preserve raw Unicode scalar values verbatim, escaping ONLY `"`,
///   `\`, and control characters `U+0000..U+001F` as lowercase `\uXXXX`.
///
/// Parsing invariants:
/// - Rejects UTF-8 payload size > 32 MB ([maxSizeBytes]).
/// - Rejects nesting depth > 16 ([maxDepth]).
/// - Rejects duplicate keys in any JSON object.
/// - Rejects floating-point, exponential, `NaN`, `Infinity`, leading-zero, `-0`,
///   and out-of-range Int64 numbers.
abstract final class CanonicalJson {
  static const int maxSizeBytes = 32 * 1024 * 1024; // 32 MB
  static const int maxDepth = 16;

  /// Encodes [value] into strict canonical UTF-8 JSON with zero whitespace.
  static String encode(Object? value) {
    final buf = StringBuffer();
    _writeValue(buf, value, 0);
    return buf.toString();
  }

  /// Computes lowercase 64-hex SHA-256 of canonical UTF-8 JSON for [payload].
  static String computePayloadSha256(Map<String, Object?> payload) {
    final canonical = encode(payload);
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  /// Strictly parses [jsonText], enforcing size <= 32 MB, depth <= 16,
  /// Int64-only integers, and no duplicate object keys.
  static Object? parse(String jsonText) {
    // Fast lower-bound byte-length check before full UTF-8 encoding.
    if (jsonText.length > maxSizeBytes) {
      throw const CanonicalJsonException(
        'Backup JSON exceeds maximum allowed size of 32 MB.',
      );
    }
    final utf8Bytes = utf8.encode(jsonText);
    if (utf8Bytes.length > maxSizeBytes) {
      throw CanonicalJsonException(
        'Backup JSON UTF-8 size (${utf8Bytes.length} bytes) exceeds 32 MB limit.',
      );
    }
    final parser = _StrictJsonParser(jsonText);
    return parser.parseDocument();
  }

  static int compareKeysByUnicodeScalars(String a, String b) {
    final itA = a.runes.iterator;
    final itB = b.runes.iterator;
    while (true) {
      final hasA = itA.moveNext();
      final hasB = itB.moveNext();
      if (!hasA && !hasB) return 0;
      if (!hasA) return -1;
      if (!hasB) return 1;
      final diff = itA.current - itB.current;
      if (diff != 0) return diff;
    }
  }

  static void _writeValue(StringBuffer buf, Object? value, int depth) {
    if (value == null) {
      buf.write('null');
      return;
    }
    if (value is bool) {
      buf.write(value ? 'true' : 'false');
      return;
    }
    if (value is int) {
      buf.write(value.toString());
      return;
    }
    if (value is double) {
      throw CanonicalJsonException(
        'Floating-point value ($value) is forbidden in canonical JSON; only Int64 integers are permitted.',
      );
    }
    if (value is String) {
      _writeEscapedString(buf, value);
      return;
    }
    if (value is List) {
      if (depth + 1 > maxDepth) {
        throw const CanonicalJsonException(
          'Maximum canonical JSON nesting depth ($maxDepth) exceeded.',
        );
      }
      buf.write('[');
      for (var i = 0; i < value.length; i++) {
        if (i > 0) buf.write(',');
        _writeValue(buf, value[i], depth + 1);
      }
      buf.write(']');
      return;
    }
    if (value is Map) {
      if (depth + 1 > maxDepth) {
        throw const CanonicalJsonException(
          'Maximum canonical JSON nesting depth ($maxDepth) exceeded.',
        );
      }
      final keys = <String>[];
      for (final k in value.keys) {
        if (k is! String) {
          throw CanonicalJsonException(
            'Canonical JSON object keys must be strings (got ${k.runtimeType}).',
          );
        }
        keys.add(k);
      }
      keys.sort(compareKeysByUnicodeScalars);
      buf.write('{');
      for (var i = 0; i < keys.length; i++) {
        if (i > 0) buf.write(',');
        final k = keys[i];
        _writeEscapedString(buf, k);
        buf.write(':');
        _writeValue(buf, value[k], depth + 1);
      }
      buf.write('}');
      return;
    }
    throw CanonicalJsonException(
      'Unsupported value type in canonical JSON: ${value.runtimeType}.',
    );
  }

  static void _writeEscapedString(StringBuffer buf, String s) {
    buf.write('"');
    for (var i = 0; i < s.length; i++) {
      final cu = s.codeUnitAt(i);
      if (cu == 0x22) {
        buf.write(r'\"');
      } else if (cu == 0x5C) {
        buf.write(r'\\');
      } else if (cu < 0x20) {
        buf.write(r'\u');
        buf.write(cu.toRadixString(16).padLeft(4, '0'));
      } else if (cu >= 0xD800 && cu <= 0xDBFF) {
        // High surrogate must be followed by a valid low surrogate.
        if (i + 1 >= s.length) {
          throw const CanonicalJsonException(
            'Unpaired high UTF-16 surrogate in string.',
          );
        }
        final low = s.codeUnitAt(i + 1);
        if (low < 0xDC00 || low > 0xDFFF) {
          throw const CanonicalJsonException(
            'Invalid UTF-16 surrogate pair in string.',
          );
        }
        buf.writeCharCode(cu);
        buf.writeCharCode(low);
        i++;
      } else if (cu >= 0xDC00 && cu <= 0xDFFF) {
        throw const CanonicalJsonException(
          'Unpaired low UTF-16 surrogate in string.',
        );
      } else {
        buf.writeCharCode(cu);
      }
    }
    buf.write('"');
  }
}

class _StrictJsonParser {
  _StrictJsonParser(this._src);

  final String _src;
  int _pos = 0;

  static const String _kMaxInt64Digits = '9223372036854775807';
  static const String _kMinInt64AbsDigits = '9223372036854775808';

  Object? parseDocument() {
    _skipWs();
    if (_pos >= _src.length) {
      throw CanonicalJsonException('Empty JSON input.', offset: _pos);
    }
    final value = _parseValue(0);
    _skipWs();
    if (_pos != _src.length) {
      throw CanonicalJsonException(
        'Unexpected trailing content after top-level JSON value.',
        offset: _pos,
      );
    }
    return value;
  }

  Object? _parseValue(int depth) {
    _skipWs();
    if (_pos >= _src.length) {
      throw CanonicalJsonException('Unexpected end of JSON input.', offset: _pos);
    }
    final ch = _src.codeUnitAt(_pos);
    switch (ch) {
      case 0x7B: // '{'
        return _parseObject(depth + 1);
      case 0x5B: // '['
        return _parseArray(depth + 1);
      case 0x22: // '"'
        return _parseString();
      case 0x74: // 't'
        return _parseLiteral('true', true);
      case 0x66: // 'f'
        return _parseLiteral('false', false);
      case 0x6E: // 'n'
        return _parseLiteral('null', null);
      default:
        if (ch == 0x2D || (ch >= 0x30 && ch <= 0x39)) {
          return _parseInt64();
        }
        throw CanonicalJsonException(
          'Unexpected token "${_src[_pos]}".',
          offset: _pos,
        );
    }
  }

  Map<String, Object?> _parseObject(int depth) {
    if (depth > CanonicalJson.maxDepth) {
      throw CanonicalJsonException(
        'JSON nesting depth exceeds maximum (${CanonicalJson.maxDepth}).',
        offset: _pos,
      );
    }
    _pos++; // consume '{'
    _skipWs();
    final map = <String, Object?>{};
    if (_pos < _src.length && _src.codeUnitAt(_pos) == 0x7D) {
      _pos++;
      return map;
    }
    while (true) {
      _skipWs();
      if (_pos >= _src.length || _src.codeUnitAt(_pos) != 0x22) {
        throw CanonicalJsonException(
          'Expected string object key.',
          offset: _pos,
        );
      }
      final keyOffset = _pos;
      final key = _parseString();
      if (map.containsKey(key)) {
        throw CanonicalJsonException(
          'Duplicate JSON object key "$key".',
          offset: keyOffset,
        );
      }
      _skipWs();
      if (_pos >= _src.length || _src.codeUnitAt(_pos) != 0x3A) {
        throw CanonicalJsonException('Expected ":" after object key.', offset: _pos);
      }
      _pos++; // consume ':'
      final val = _parseValue(depth);
      map[key] = val;
      _skipWs();
      if (_pos >= _src.length) {
        throw CanonicalJsonException('Unterminated JSON object.', offset: _pos);
      }
      final next = _src.codeUnitAt(_pos);
      if (next == 0x7D) {
        _pos++;
        return map;
      }
      if (next == 0x2C) {
        _pos++;
        continue;
      }
      throw CanonicalJsonException(
        'Expected "," or "}" in JSON object.',
        offset: _pos,
      );
    }
  }

  List<Object?> _parseArray(int depth) {
    if (depth > CanonicalJson.maxDepth) {
      throw CanonicalJsonException(
        'JSON nesting depth exceeds maximum (${CanonicalJson.maxDepth}).',
        offset: _pos,
      );
    }
    _pos++; // consume '['
    _skipWs();
    final list = <Object?>[];
    if (_pos < _src.length && _src.codeUnitAt(_pos) == 0x5D) {
      _pos++;
      return list;
    }
    while (true) {
      final val = _parseValue(depth);
      list.add(val);
      _skipWs();
      if (_pos >= _src.length) {
        throw CanonicalJsonException('Unterminated JSON array.', offset: _pos);
      }
      final next = _src.codeUnitAt(_pos);
      if (next == 0x5D) {
        _pos++;
        return list;
      }
      if (next == 0x2C) {
        _pos++;
        continue;
      }
      throw CanonicalJsonException(
        'Expected "," or "]" in JSON array.',
        offset: _pos,
      );
    }
  }

  String _parseString() {
    final start = _pos;
    _pos++; // consume opening '"'
    final buf = StringBuffer();
    while (_pos < _src.length) {
      final cu = _src.codeUnitAt(_pos);
      if (cu == 0x22) {
        _pos++;
        return buf.toString();
      }
      if (cu < 0x20) {
        throw CanonicalJsonException(
          'Unescaped control character U+${cu.toRadixString(16).padLeft(4, '0')} in string.',
          offset: _pos,
        );
      }
      if (cu == 0x5C) {
        _pos++;
        if (_pos >= _src.length) {
          throw CanonicalJsonException(
            'Unterminated escape sequence in string.',
            offset: _pos,
          );
        }
        final esc = _src.codeUnitAt(_pos);
        _pos++;
        switch (esc) {
          case 0x22:
            buf.writeCharCode(0x22);
          case 0x5C:
            buf.writeCharCode(0x5C);
          case 0x2F:
            buf.writeCharCode(0x2F);
          case 0x62:
            buf.writeCharCode(0x08);
          case 0x66:
            buf.writeCharCode(0x0C);
          case 0x6E:
            buf.writeCharCode(0x0A);
          case 0x72:
            buf.writeCharCode(0x0D);
          case 0x74:
            buf.writeCharCode(0x09);
          case 0x75:
            final codeUnit = _parseHex4();
            if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF) {
              if (_pos + 6 > _src.length ||
                  _src.codeUnitAt(_pos) != 0x5C ||
                  _src.codeUnitAt(_pos + 1) != 0x75) {
                throw CanonicalJsonException(
                  'Unpaired high surrogate escape in string.',
                  offset: _pos,
                );
              }
              _pos += 2;
              final low = _parseHex4();
              if (low < 0xDC00 || low > 0xDFFF) {
                throw CanonicalJsonException(
                  'Invalid low surrogate escape in string.',
                  offset: _pos,
                );
              }
              buf.writeCharCode(codeUnit);
              buf.writeCharCode(low);
            } else if (codeUnit >= 0xDC00 && codeUnit <= 0xDFFF) {
              throw CanonicalJsonException(
                'Unpaired low surrogate escape in string.',
                offset: _pos,
              );
            } else {
              buf.writeCharCode(codeUnit);
            }
          default:
            throw CanonicalJsonException(
              'Invalid escape character "\\${String.fromCharCode(esc)}".',
              offset: _pos - 1,
            );
        }
      } else if (cu >= 0xD800 && cu <= 0xDBFF) {
        if (_pos + 1 >= _src.length) {
          throw CanonicalJsonException(
            'Unpaired high surrogate in string.',
            offset: _pos,
          );
        }
        final low = _src.codeUnitAt(_pos + 1);
        if (low < 0xDC00 || low > 0xDFFF) {
          throw CanonicalJsonException(
            'Invalid surrogate pair in string.',
            offset: _pos,
          );
        }
        buf.writeCharCode(cu);
        buf.writeCharCode(low);
        _pos += 2;
      } else if (cu >= 0xDC00 && cu <= 0xDFFF) {
        throw CanonicalJsonException(
          'Unpaired low surrogate in string.',
          offset: _pos,
        );
      } else {
        buf.writeCharCode(cu);
        _pos++;
      }
    }
    throw CanonicalJsonException('Unterminated JSON string.', offset: start);
  }

  int _parseHex4() {
    if (_pos + 4 > _src.length) {
      throw CanonicalJsonException(
        'Incomplete \\uXXXX escape sequence.',
        offset: _pos,
      );
    }
    var value = 0;
    for (var i = 0; i < 4; i++) {
      final cu = _src.codeUnitAt(_pos + i);
      final int digit;
      if (cu >= 0x30 && cu <= 0x39) {
        digit = cu - 0x30;
      } else if (cu >= 0x41 && cu <= 0x46) {
        digit = cu - 0x41 + 10;
      } else if (cu >= 0x61 && cu <= 0x66) {
        digit = cu - 0x61 + 10;
      } else {
        throw CanonicalJsonException(
          'Invalid hex digit in \\uXXXX escape.',
          offset: _pos + i,
        );
      }
      value = (value << 4) | digit;
    }
    _pos += 4;
    return value;
  }

  int _parseInt64() {
    final start = _pos;
    var negative = false;
    if (_src.codeUnitAt(_pos) == 0x2D) {
      negative = true;
      _pos++;
    }
    if (_pos >= _src.length) {
      throw CanonicalJsonException('Invalid number.', offset: start);
    }
    final digitsStart = _pos;
    final firstDigit = _src.codeUnitAt(_pos);
    if (firstDigit < 0x30 || firstDigit > 0x39) {
      throw CanonicalJsonException('Expected digit in number.', offset: _pos);
    }
    if (firstDigit == 0x30) {
      _pos++;
      if (_pos < _src.length) {
        final next = _src.codeUnitAt(_pos);
        if (next >= 0x30 && next <= 0x39) {
          throw CanonicalJsonException(
            'Leading zeros are forbidden in JSON numbers.',
            offset: start,
          );
        }
      }
      if (negative) {
        throw CanonicalJsonException(
          'Negative zero (-0) is forbidden in canonical JSON.',
          offset: start,
        );
      }
    } else {
      while (_pos < _src.length) {
        final cu = _src.codeUnitAt(_pos);
        if (cu >= 0x30 && cu <= 0x39) {
          _pos++;
        } else {
          break;
        }
      }
    }

    // Reject fractional or scientific notation (Int64 only per §8).
    if (_pos < _src.length) {
      final after = _src.codeUnitAt(_pos);
      if (after == 0x2E || after == 0x65 || after == 0x45) {
        throw CanonicalJsonException(
          'Floating-point / scientific numbers are forbidden; only Int64 integers are permitted.',
          offset: start,
        );
      }
    }

    final digits = _src.substring(digitsStart, _pos);
    final maxBound = negative ? _kMinInt64AbsDigits : _kMaxInt64Digits;
    if (digits.length > maxBound.length ||
        (digits.length == maxBound.length && digits.compareTo(maxBound) > 0)) {
      throw CanonicalJsonException(
        'Integer out of signed Int64 range: "${_src.substring(start, _pos)}".',
        offset: start,
      );
    }
    final raw = _src.substring(start, _pos);
    final parsed = int.tryParse(raw);
    if (parsed == null) {
      throw CanonicalJsonException('Invalid Int64 literal "$raw".', offset: start);
    }
    return parsed;
  }

  T _parseLiteral<T>(String literal, T value) {
    if (_pos + literal.length <= _src.length &&
        _src.startsWith(literal, _pos)) {
      _pos += literal.length;
      return value;
    }
    throw CanonicalJsonException(
      'Expected "$literal".',
      offset: _pos,
    );
  }

  void _skipWs() {
    while (_pos < _src.length) {
      final cu = _src.codeUnitAt(_pos);
      if (cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D) {
        _pos++;
      } else {
        break;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Portable Backup Domain Models
// ---------------------------------------------------------------------------

@immutable
class BackupTrackRef {
  const BackupTrackRef({
    required this.trackId,
    required this.relativePath,
    required this.fileSizeBytes,
    required this.quickContentHash,
    required this.fullContentHash,
    required this.isCueTrack,
    required this.cueTrackNo,
    required this.startFrame,
    required this.endFrame,
    required this.pregapStartFrame,
    required this.sampleRate,
    required this.durationMs,
    required this.titleRaw,
    required this.artistRaw,
    required this.albumRaw,
  });

  final String trackId;
  final String relativePath;
  final int fileSizeBytes;
  final String quickContentHash;
  final String fullContentHash;
  final bool isCueTrack;
  final int cueTrackNo;
  final int startFrame;
  final int? endFrame;
  final int? pregapStartFrame;
  final int sampleRate;
  final int durationMs;
  final String titleRaw;
  final String artistRaw;
  final String albumRaw;

  Map<String, Object?> toJsonMap() => <String, Object?>{
        'track_id': trackId,
        'relative_path': relativePath,
        'file_size_bytes': fileSizeBytes,
        'quick_content_hash': quickContentHash,
        'full_content_hash': fullContentHash,
        'is_cue_track': isCueTrack,
        'cue_track_no': cueTrackNo,
        'start_frame': startFrame,
        'end_frame': endFrame,
        'pregap_start_frame': pregapStartFrame,
        'sample_rate': sampleRate,
        'duration_ms': durationMs,
        'title_raw': titleRaw,
        'artist_raw': artistRaw,
        'album_raw': albumRaw,
      };

  /// Segment equality check matching §8 identity rules.
  bool matchesFileAndSegment({
    required String otherRelativePath,
    required int otherFileSizeBytes,
    required String? otherQuickHash,
    required String? otherFullHash,
    required bool otherIsCue,
    required int otherCueTrackNo,
    required int otherStartFrame,
    required int? otherEndFrame,
    required int? otherPregapStartFrame,
    required int otherSampleRate,
    bool requireSamePath = false,
  }) {
    if (requireSamePath && otherRelativePath != relativePath) return false;
    if (otherFileSizeBytes != fileSizeBytes) return false;
    if (otherFullHash == null || otherFullHash != fullContentHash) return false;
    if (otherQuickHash != null &&
        otherQuickHash.isNotEmpty &&
        otherQuickHash != quickContentHash) {
      return false;
    }
    if (sampleRate > 0 && otherSampleRate > 0 && otherSampleRate != sampleRate) {
      return false;
    }
    if (otherIsCue != isCueTrack) return false;
    if (!isCueTrack) {
      if (otherCueTrackNo != 0 || otherStartFrame != 0 || otherPregapStartFrame != null) {
        return false;
      }
      if (endFrame != null && otherEndFrame != null) {
        return endFrame == otherEndFrame;
      }
      return true;
    }
    return otherCueTrackNo == cueTrackNo &&
        otherStartFrame == startFrame &&
        otherEndFrame == endFrame &&
        otherPregapStartFrame == pregapStartFrame;
  }

  bool hasIdenticalEvidence(BackupTrackRef other) {
    return trackId == other.trackId &&
        relativePath == other.relativePath &&
        fileSizeBytes == other.fileSizeBytes &&
        quickContentHash == other.quickContentHash &&
        fullContentHash == other.fullContentHash &&
        isCueTrack == other.isCueTrack &&
        cueTrackNo == other.cueTrackNo &&
        startFrame == other.startFrame &&
        endFrame == other.endFrame &&
        pregapStartFrame == other.pregapStartFrame &&
        sampleRate == other.sampleRate;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BackupTrackRef &&
            trackId == other.trackId &&
            relativePath == other.relativePath &&
            fileSizeBytes == other.fileSizeBytes &&
            quickContentHash == other.quickContentHash &&
            fullContentHash == other.fullContentHash &&
            isCueTrack == other.isCueTrack &&
            cueTrackNo == other.cueTrackNo &&
            startFrame == other.startFrame &&
            endFrame == other.endFrame &&
            pregapStartFrame == other.pregapStartFrame &&
            sampleRate == other.sampleRate &&
            durationMs == other.durationMs &&
            titleRaw == other.titleRaw &&
            artistRaw == other.artistRaw &&
            albumRaw == other.albumRaw;
  }

  @override
  int get hashCode => Object.hash(
        trackId,
        relativePath,
        fileSizeBytes,
        quickContentHash,
        fullContentHash,
        isCueTrack,
        cueTrackNo,
        startFrame,
        endFrame,
        pregapStartFrame,
        sampleRate,
        durationMs,
        titleRaw,
        artistRaw,
        albumRaw,
      );
}

@immutable
class BackupFavoriteAlbum {
  const BackupFavoriteAlbum({
    required this.albumId,
    required this.originKey,
    required this.titleRaw,
    required this.favoritedAtMs,
    required this.anchorTracks,
  });

  final String albumId;
  final String originKey;
  final String titleRaw;
  final int favoritedAtMs;
  final List<BackupTrackRef> anchorTracks;

  Map<String, Object?> toJsonMap() => <String, Object?>{
        'album_id': albumId,
        'origin_key': originKey,
        'title_raw': titleRaw,
        'favorited_at_ms': favoritedAtMs,
        'anchor_tracks': anchorTracks
            .map((t) => t.toJsonMap())
            .toList(growable: false),
      };
}

@immutable
class BackupTrackListEntry {
  const BackupTrackListEntry({
    required this.trackRef,
    required this.position,
    required this.addedAtMs,
  });

  final BackupTrackRef trackRef;
  final int position;
  final int addedAtMs;

  Map<String, Object?> toJsonMap() {
    final map = trackRef.toJsonMap();
    map['position'] = position;
    map['added_at_ms'] = addedAtMs;
    return map;
  }
}

@immutable
class BackupPlaylist {
  const BackupPlaylist({
    required this.playlistId,
    required this.name,
    required this.createdAtMs,
    required this.items,
  });

  final String playlistId;
  final String name;
  final int createdAtMs;
  final List<BackupTrackListEntry> items;

  Map<String, Object?> toJsonMap() => <String, Object?>{
        'playlist_id': playlistId,
        'name': name,
        'created_at_ms': createdAtMs,
        'items': items.map((e) => e.toJsonMap()).toList(growable: false),
      };
}

@immutable
class ParsedPortableBackup {
  const ParsedPortableBackup({
    required this.format,
    required this.schemaVersion,
    required this.minSupportedReaderVersion,
    required this.backupId,
    required this.exportedAt,
    required this.appVersion,
    required this.exportScope,
    required this.rootAnchor,
    required this.quickHashAlgo,
    required this.contentSha256,
    required this.favoriteAlbums,
    required this.favoriteTracks,
    required this.playlists,
    required this.fileGroups,
  });

  final String format;
  final int schemaVersion;
  final int minSupportedReaderVersion;
  final String backupId;
  final String exportedAt;
  final String appVersion;
  final BackupExportScope exportScope;
  final String rootAnchor;
  final String quickHashAlgo;
  final String contentSha256;
  final List<BackupFavoriteAlbum> favoriteAlbums;
  final List<BackupTrackListEntry> favoriteTracks;
  final List<BackupPlaylist> playlists;
  final List<BackupFileGroup> fileGroups;
}

@immutable
class BackupFileGroup {
  const BackupFileGroup({
    required this.relativePath,
    required this.fileSizeBytes,
    required this.quickContentHash,
    required this.fullContentHash,
    required this.sampleRate,
    required this.isCueGroup,
    required this.tracks,
  });

  final String relativePath;
  final int fileSizeBytes;
  final String quickContentHash;
  final String fullContentHash;
  final int sampleRate;
  final bool isCueGroup;

  /// Deduplicated tracks backed by this physical file group.
  final List<BackupTrackRef> tracks;
}

enum BackupExportBlockReason {
  none,
  unpromotedPendingAlbumFavorites,
  missingHashEvidence,
  fileGroupConsistencyError,
  concurrentRevisionDrift,
  invalidScopeOrPlaylistNotFound,
  ioOrPickerFailure,
}

@immutable
class BackupExportResult {
  const BackupExportResult({
    required this.success,
    this.blockReason = BackupExportBlockReason.none,
    this.detail,
    this.pendingAlbumFavoriteCount = 0,
    this.missingEvidencePaths = const <String>[],
    this.backupId,
    this.contentSha256,
    this.canonicalJson,
    this.suggestedFileName,
    this.exportedTmpRelPath,
  });

  final bool success;
  final BackupExportBlockReason blockReason;
  final String? detail;
  final int pendingAlbumFavoriteCount;
  final List<String> missingEvidencePaths;
  final String? backupId;
  final String? contentSha256;
  final String? canonicalJson;
  final String? suggestedFileName;
  final String? exportedTmpRelPath;
}

enum BackupPreflightRejectCode {
  none,
  malformedJson,
  invalidEnvelope,
  checksumMismatch,
  unsupportedVersion,
  invalidFileGroupOrSegment,
  duplicateBackup,
  noOpFavoritesBackup,
}

enum FileGroupMatchKind {
  exactOriginalPath,
  movedCrossPath,
  reusableMissingPlaceholder,
  missing,
  ambiguousMultipleCopies,
  ambiguousManyToOne,
  suppressedByCorrectionRule,
}

@immutable
class LocalFileCandidate {
  const LocalFileCandidate({
    required this.fileId,
    required this.sourceUri,
    required this.revision,
    required this.fileSizeBytes,
    required this.mtimeNs,
    required this.status,
    required this.trackIdMap,
    this.computedFullHash,
  });

  final String fileId;
  final String sourceUri;
  final int revision;
  final int fileSizeBytes;
  final int mtimeNs;
  final String status;

  /// Maps backup `track_id` -> matched local `track_id`.
  final Map<String, String> trackIdMap;

  /// Non-null if computed in-memory during preflight (for conditional writeback
  /// on commit).
  final String? computedFullHash;
}

@immutable
class FileGroupMatchPlan {
  const FileGroupMatchPlan({
    required this.group,
    required this.matchKind,
    this.matchedCandidate,
    this.ambiguousCandidates = const <LocalFileCandidate>[],
    this.detail,
  });

  final BackupFileGroup group;
  final FileGroupMatchKind matchKind;
  final LocalFileCandidate? matchedCandidate;
  final List<LocalFileCandidate> ambiguousCandidates;
  final String? detail;

  bool get isResolvedActive =>
      matchKind == FileGroupMatchKind.exactOriginalPath ||
      matchKind == FileGroupMatchKind.movedCrossPath;

  bool get isAmbiguous =>
      matchKind == FileGroupMatchKind.ambiguousMultipleCopies ||
      matchKind == FileGroupMatchKind.ambiguousManyToOne ||
      matchKind == FileGroupMatchKind.suppressedByCorrectionRule;
}

@immutable
class FavoriteAlbumMatchPlan {
  const FavoriteAlbumMatchPlan({
    required this.backupAlbum,
    required this.isCompleteMatch,
    this.matchedLocalAlbumId,
    this.alreadyFavorited = false,
    this.reason,
  });

  final BackupFavoriteAlbum backupAlbum;
  final bool isCompleteMatch;
  final String? matchedLocalAlbumId;
  final bool alreadyFavorited;
  final String? reason;
}

enum PlaylistConflictKind {
  reservedSystemName,
  localNameCollision,
  intraBackupDuplicate,
}

@immutable
class PlaylistNameConflict {
  const PlaylistNameConflict({
    required this.kind,
    required this.backupPlaylistId,
    required this.backupPlaylistName,
    required this.normalizedName,
    this.conflictingLocalPlaylistId,
    this.conflictingLocalPlaylistName,
    this.conflictingBackupPlaylistId,
    required this.detail,
  });

  final PlaylistConflictKind kind;
  final String backupPlaylistId;
  final String backupPlaylistName;
  final String normalizedName;
  final String? conflictingLocalPlaylistId;
  final String? conflictingLocalPlaylistName;
  final String? conflictingBackupPlaylistId;
  final String detail;
}

/// Complete read-only preflight plan returned by [PortableBackupService.preflightBackup].
@immutable
class BackupPreflightPlan {
  const BackupPreflightPlan({
    required this.isValid,
    this.rejectCode = BackupPreflightRejectCode.none,
    this.rejectReason,
    this.warnings = const <String>[],
    this.parsedBackup,
    this.fileGroupMatches = const <FileGroupMatchPlan>[],
    this.favoriteAlbumMatches = const <FavoriteAlbumMatchPlan>[],
    this.playlistConflicts = const <PlaylistNameConflict>[],
    this.existingFavoriteTrackIds = const <String>{},
    this.hasEffectiveChanges = false,
  });

  final bool isValid;
  final BackupPreflightRejectCode rejectCode;
  final String? rejectReason;
  final List<String> warnings;
  final ParsedPortableBackup? parsedBackup;
  final List<FileGroupMatchPlan> fileGroupMatches;
  final List<FavoriteAlbumMatchPlan> favoriteAlbumMatches;
  final List<PlaylistNameConflict> playlistConflicts;

  /// Matched local `track_id`s that are already present in `sys_favorites`.
  final Set<String> existingFavoriteTrackIds;
  final bool hasEffectiveChanges;

  List<FileGroupMatchPlan> get ambiguities => fileGroupMatches
      .where((m) => m.isAmbiguous)
      .toList(growable: false);

  List<BackupTrackRef> get missingTrackRefs => <BackupTrackRef>[
        for (final m in fileGroupMatches)
          if (m.matchKind == FileGroupMatchKind.missing ||
              m.matchKind == FileGroupMatchKind.reusableMissingPlaceholder)
            ...m.group.tracks,
      ];

  List<FavoriteAlbumMatchPlan> get incompleteAlbumAnchors =>
      favoriteAlbumMatches
          .where((a) => !a.isCompleteMatch)
          .toList(growable: false);

  bool get hasUnresolvedConflictsOrAmbiguities =>
      playlistConflicts.isNotEmpty || ambiguities.isNotEmpty;
}

/// User-supplied conflict & disambiguation resolutions passed to [PortableBackupService.commitRestore].
@immutable
class BackupUserResolutions {
  const BackupUserResolutions({
    this.backupPlaylistRenames = const <String, String>{},
    this.localPlaylistRenames = const <String, String>{},
    this.cancelledBackupPlaylistIds = const <String>{},
    this.disambiguatedFileGroupTargets = const <String, String>{},
    this.keepMissingAsPlaceholders = true,
  });

  /// Maps `backupPlaylistId` -> new display name.
  final Map<String, String> backupPlaylistRenames;

  /// Maps existing local `playlistId` -> new display name (cannot rename system).
  final Map<String, String> localPlaylistRenames;

  /// Backup playlist IDs the user chose to skip/cancel.
  final Set<String> cancelledBackupPlaylistIds;

  /// Maps backup file group `relativePath` -> chosen verified local `file_id`.
  final Map<String, String> disambiguatedFileGroupTargets;

  /// Whether unmatched tracks are preserved as gray `missing_file` placeholders.
  final bool keepMissingAsPlaceholders;
}

enum BackupRestoreStatus {
  restored,
  rejectedInvalidPlan,
  rejectedDuplicateBackup,
  rejectedUnresolvedConflicts,
  rejectedStaleFileVersion,
  rejectedNoEffectiveChanges,
  failedRolledBack,
}

@immutable
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.status,
    this.restoreId,
    this.backupId,
    this.contentSha256,
    this.detail,
    this.albumsFavorited = 0,
    this.pendingAlbumsCreated = 0,
    this.tracksFavoritedAdded = 0,
    this.playlistsCreated = 0,
    this.placeholdersCreated = 0,
    this.placeholdersReused = 0,
  });

  final BackupRestoreStatus status;
  final String? restoreId;
  final String? backupId;
  final String? contentSha256;
  final String? detail;
  final int albumsFavorited;
  final int pendingAlbumsCreated;
  final int tracksFavoritedAdded;
  final int playlistsCreated;
  final int placeholdersCreated;
  final int placeholdersReused;

  bool get isSuccess => status == BackupRestoreStatus.restored;
}

/// Result of [PortableBackupService.tryPromotePlaceholdersForFile].
@immutable
class PlaceholderPromotionResult {
  const PlaceholderPromotionResult({
    this.promotedFileCount = 0,
    this.promotedTrackCount = 0,
    this.promotedPendingAlbumCount = 0,
    this.skippedConflictFileCount = 0,
    this.touchedTables = const <String>{},
  });

  final int promotedFileCount;
  final int promotedTrackCount;
  final int promotedPendingAlbumCount;
  final int skippedConflictFileCount;
  final Set<String> touchedTables;

  bool get didPromoteAnything =>
      promotedFileCount > 0 ||
      promotedTrackCount > 0 ||
      promotedPendingAlbumCount > 0;
}

/// Local portable backup export, read-only preflight, atomic commit restore,
/// and placeholder group promotion service (`DATA_AND_MODULE_DESIGN.md` §8,
/// audit 07).
class PortableBackupService {
  PortableBackupService({
    required FideluneDatabase db,
    SandboxFileGateway? fileGateway,
    int Function()? nowMsProvider,
    String Function()? idGenerator,
  })  : _db = db,
        _fileGateway = fileGateway,
        _nowMs = nowMsProvider ?? _defaultNowMs,
        _nextId = idGenerator ?? _defaultUuid;

  final FideluneDatabase _db;
  final SandboxFileGateway? _fileGateway;
  final int Function() _nowMs;
  final String Function() _nextId;

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;
  static String _defaultUuid() => _uuid.v4();

  // -------------------------------------------------------------------------
  // §8 Export Portable Backup
  // -------------------------------------------------------------------------

  /// Exports favorites and/or custom playlists to a canonical UTF-8
  /// `.fidelune-backup.json` file.
  ///
  /// - Blocks if exporting favorites while unpromoted `pending_album_favorites`
  ///   exist (§8).
  /// - Backfills missing full SHA-256 hashes for active files with revision
  ///   rechecks.
  /// - Validates file-group consistency & deduplicated CUE segment non-overlap.
  /// - Writes & verifies temp file before exporting via
  ///   [SandboxFileGateway.exportFileViaPicker].
  Future<BackupExportResult> exportBackup({
    required BackupExportScope scope,
    String? singlePlaylistId,
    String appVersion = '1.0.0-beta.1',
    String? suggestedFileName,
    int? nowMs,
  }) async {
    final effectiveNowMs = nowMs ?? _nowMs();

    if (scope == BackupExportScope.singlePlaylist) {
      if (singlePlaylistId == null ||
          singlePlaylistId.trim().isEmpty ||
          singlePlaylistId == kSystemFavoritesPlaylistId) {
        return const BackupExportResult(
          success: false,
          blockReason: BackupExportBlockReason.invalidScopeOrPlaylistNotFound,
          detail:
              'single_playlist export requires a non-system custom playlistId.',
        );
      }
    }

    // Step 1: Block favorites export if unpromoted pending_album_favorites exist.
    if (scope.includesFavorites) {
      final pendingCountRow = await _db.selectSingleOrNullMap(
        'SELECT COUNT(*) AS cnt FROM pending_album_favorites;',
      );
      final pendingCount = (pendingCountRow?['cnt'] as int?) ?? 0;
      if (pendingCount > 0) {
        return BackupExportResult(
          success: false,
          blockReason: BackupExportBlockReason.unpromotedPendingAlbumFavorites,
          pendingAlbumFavoriteCount: pendingCount,
          detail:
              'Cannot export favorites while $pendingCount unpromoted pending '
              'whole-album favorite(s) exist (§8). Resolve or clear pending '
              'album favorites first.',
        );
      }
    }

    // Step 2: Freeze selection (albums, favorite tracks, playlists).
    final frozenAlbums = <({
      AlbumRow album,
      int favoritedAtMs,
      List<({TrackRow track, PhysicalFileRow file})> tracks,
    })>[];
    final frozenFavTracks =
        <({TrackRow track, PhysicalFileRow file, int addedAtMs})>[];
    final frozenPlaylists = <({
      PlaylistRow playlist,
      List<({TrackRow track, PhysicalFileRow file, int addedAtMs})> items,
    })>[];

    final filesNeedingHash = <String, PhysicalFileRow>{};
    final allFrozenFilesById = <String, PhysicalFileRow>{};

    if (scope.includesFavorites) {
      // Native favorited albums only (custom_folder & restore_anchor excluded).
      final favAlbumRows = await _db.selectMaps('''
SELECT a.*, af.favorited_at_ms
FROM album_favorites af
JOIN albums a ON a.album_id = af.album_id
WHERE a.source_type = 'local'
  AND a.album_kind = 'native'
  AND a.status IN ('active', 'missing_folder')
ORDER BY a.album_id ASC;''');

      for (final r in favAlbumRows) {
        final album = AlbumRow.fromMap(r);
        final favAt = r['favorited_at_ms']! as int;
        final tRows = await _selectTracksWithFilesForAlbum(album.albumId);
        if (tRows.isEmpty) {
          return BackupExportResult(
            success: false,
            blockReason: BackupExportBlockReason.fileGroupConsistencyError,
            detail:
                'Favorited native album "${album.titleRaw}" has no exportable tracks.',
          );
        }
        for (final pair in tRows) {
          allFrozenFilesById[pair.file.fileId] = pair.file;
          if (_needsHashBackfill(pair.file)) {
            filesNeedingHash[pair.file.fileId] = pair.file;
          }
        }
        frozenAlbums.add((album: album, favoritedAtMs: favAt, tracks: tRows));
      }

      final favTrackRows =
          await _selectPlaylistTrackRows(kSystemFavoritesPlaylistId);
      for (final item in favTrackRows) {
        allFrozenFilesById[item.file.fileId] = item.file;
        if (_needsHashBackfill(item.file)) {
          filesNeedingHash[item.file.fileId] = item.file;
        }
        frozenFavTracks.add(item);
      }
    }

    if (scope.includesPlaylists) {
      final playlistRows = scope == BackupExportScope.singlePlaylist
          ? await _db.selectMaps(
              'SELECT * FROM playlists WHERE playlist_id = ? AND is_system = 0;',
              <Object?>[singlePlaylistId],
            )
          : await _db.selectMaps(
              'SELECT * FROM playlists WHERE is_system = 0 '
              'ORDER BY playlist_id ASC;',
            );

      if (scope == BackupExportScope.singlePlaylist && playlistRows.isEmpty) {
        return BackupExportResult(
          success: false,
          blockReason: BackupExportBlockReason.invalidScopeOrPlaylistNotFound,
          detail: 'Custom playlist "$singlePlaylistId" not found.',
        );
      }

      for (final r in playlistRows) {
        final pl = PlaylistRow.fromMap(r);
        final items = await _selectPlaylistTrackRows(pl.playlistId);
        for (final item in items) {
          allFrozenFilesById[item.file.fileId] = item.file;
          if (_needsHashBackfill(item.file)) {
            filesNeedingHash[item.file.fileId] = item.file;
          }
        }
        frozenPlaylists.add((playlist: pl, items: items));
      }
    }

    // Step 3: Backfill missing full/quick SHA-256 hashes for active files,
    // refusing missing/conflict files that lack trusted old hashes!
    final missingEvidencePaths = <String>[];
    final resolvedHashesByFileId = <String, ({String quick, String full})>{};

    for (final pf in allFrozenFilesById.values) {
      if (!_needsHashBackfill(pf)) {
        resolvedHashesByFileId[pf.fileId] = (
          quick: pf.quickContentHash!,
          full: pf.fullContentHash!,
        );
        continue;
      }

      if (!pf.isPlayableStatus) {
        missingEvidencePaths.add(pf.sourceUri);
        continue;
      }

      if (_fileGateway == null) {
        missingEvidencePaths.add(pf.sourceUri);
        continue;
      }

      final hashRes = await _fileGateway.computeHashes(
        pf.sourceUri,
        expected: ExpectedFileVersion(
          fileSizeBytes: pf.fileSizeBytes,
          mtimeNs: pf.mtimeNs,
        ),
        computeQuickHash: true,
        computeFullHash: true,
      );
      if (!hashRes.exists ||
          hashRes.errorCode != PlatformErrorCode.none ||
          hashRes.quickContentHash == null ||
          hashRes.fullContentHash == null) {
        missingEvidencePaths.add(pf.sourceUri);
        continue;
      }

      // Conditional writeback gated by exact (file_id, revision, size, mtime).
      final updated = await _db.runWriteTransaction<int>(
        (tx) async {
          final cnt = await tx.update(
            '''
UPDATE physical_files
SET quick_hash_algo = ?,
    quick_content_hash = ?,
    full_content_hash = ?,
    updated_at_ms = ?
WHERE file_id = ?
  AND revision = ?
  AND file_size_bytes = ?
  AND mtime_ns = ?;''',
            <Object?>[
              kPortableBackupQuickHashAlgo,
              hashRes.quickContentHash,
              hashRes.fullContentHash,
              effectiveNowMs,
              pf.fileId,
              pf.revision,
              pf.fileSizeBytes,
              pf.mtimeNs,
            ],
          );
          if (cnt > 0) tx.markTableChanged('physical_files');
          return cnt;
        },
        fullSync: false,
      );

      if (updated == 0) {
        return BackupExportResult(
          success: false,
          blockReason: BackupExportBlockReason.concurrentRevisionDrift,
          detail:
              'File "${pf.sourceUri}" changed concurrently during hash backfill; please retry export.',
        );
      }

      resolvedHashesByFileId[pf.fileId] = (
        quick: hashRes.quickContentHash!,
        full: hashRes.fullContentHash!,
      );
    }

    if (missingEvidencePaths.isNotEmpty) {
      return BackupExportResult(
        success: false,
        blockReason: BackupExportBlockReason.missingHashEvidence,
        missingEvidencePaths: List<String>.unmodifiable(missingEvidencePaths),
        detail:
            'Missing verifiable full/quick content hashes for ${missingEvidencePaths.length} file(s).',
      );
    }

    // Re-check all frozen file revisions have not drifted.
    for (final pf in allFrozenFilesById.values) {
      final cur = await _db.selectSingleOrNullMap(
        'SELECT revision, status FROM physical_files WHERE file_id = ?;',
        <Object?>[pf.fileId],
      );
      if (cur == null || cur['revision'] != pf.revision) {
        return BackupExportResult(
          success: false,
          blockReason: BackupExportBlockReason.concurrentRevisionDrift,
          detail:
              'File "${pf.sourceUri}" revision changed before finalizing export.',
        );
      }
    }

    // Step 4: Construct BackupTrackRef objects & validate file-group consistency.
    BackupTrackRef buildRef(TrackRow t, PhysicalFileRow pf) {
      final hashes = resolvedHashesByFileId[pf.fileId]!;
      final normPath = SafePathNormalizer.normalize(pf.sourceUri);
      final int? endFrame;
      final int? pregap;
      final int cueTrackNo;
      final int startFrame;
      if (!t.isCueTrack) {
        cueTrackNo = 0;
        startFrame = 0;
        pregap = null;
        if (t.endFrame != null && t.endFrame! > 0) {
          endFrame = t.endFrame;
        } else if (pf.totalPcmFrames > 0) {
          endFrame = pf.totalPcmFrames;
        } else {
          endFrame = null;
        }
      } else {
        cueTrackNo = t.cueTrackNo;
        startFrame = t.startFrame;
        endFrame = t.endFrame;
        pregap = t.pregapStartFrame;
      }

      return BackupTrackRef(
        trackId: t.trackId,
        relativePath: normPath,
        fileSizeBytes: pf.fileSizeBytes,
        quickContentHash: hashes.quick,
        fullContentHash: hashes.full,
        isCueTrack: t.isCueTrack,
        cueTrackNo: cueTrackNo,
        startFrame: startFrame,
        endFrame: endFrame,
        pregapStartFrame: pregap,
        sampleRate: pf.sampleRate,
        durationMs: t.durationMs,
        titleRaw: t.titleRaw,
        artistRaw: t.artistRaw,
        albumRaw: t.albumRaw,
      );
    }

    final backupFavAlbums = <BackupFavoriteAlbum>[];
    for (final entry in frozenAlbums) {
      backupFavAlbums.add(
        BackupFavoriteAlbum(
          albumId: entry.album.albumId,
          originKey: entry.album.originKey,
          titleRaw: entry.album.titleRaw,
          favoritedAtMs: entry.favoritedAtMs,
          anchorTracks: entry.tracks
              .map((p) => buildRef(p.track, p.file))
              .toList(growable: false),
        ),
      );
    }

    final backupFavTracks = <BackupTrackListEntry>[];
    for (var i = 0; i < frozenFavTracks.length; i++) {
      final item = frozenFavTracks[i];
      backupFavTracks.add(
        BackupTrackListEntry(
          trackRef: buildRef(item.track, item.file),
          position: i,
          addedAtMs: item.addedAtMs,
        ),
      );
    }

    final backupPlaylists = <BackupPlaylist>[];
    for (final entry in frozenPlaylists) {
      final items = <BackupTrackListEntry>[];
      for (var i = 0; i < entry.items.length; i++) {
        final it = entry.items[i];
        items.add(
          BackupTrackListEntry(
            trackRef: buildRef(it.track, it.file),
            position: i,
            addedAtMs: it.addedAtMs,
          ),
        );
      }
      backupPlaylists.add(
        BackupPlaylist(
          playlistId: entry.playlist.playlistId,
          name: entry.playlist.name,
          createdAtMs: entry.playlist.createdAtMs,
          items: items,
        ),
      );
    }

    final allRefs = <BackupTrackRef>[
      for (final a in backupFavAlbums) ...a.anchorTracks,
      for (final ft in backupFavTracks) ft.trackRef,
      for (final pl in backupPlaylists)
        for (final it in pl.items) it.trackRef,
    ];

    final groupValidation = _validateAndGroupTrackRefs(allRefs);
    if (groupValidation.error != null) {
      return BackupExportResult(
        success: false,
        blockReason: BackupExportBlockReason.fileGroupConsistencyError,
        detail: groupValidation.error,
      );
    }

    // Step 5: Assemble payload, compute canonical SHA-256, and encode envelope.
    final payloadMap = <String, Object?>{
      'favorite_albums': backupFavAlbums
          .map((a) => a.toJsonMap())
          .toList(growable: false),
      'favorite_tracks': backupFavTracks
          .map((t) => t.toJsonMap())
          .toList(growable: false),
      'playlists': backupPlaylists
          .map((pl) => pl.toJsonMap())
          .toList(growable: false),
    };

    final contentSha256 = CanonicalJson.computePayloadSha256(payloadMap);
    final backupId = _nextId();
    final exportedAtIso = DateTime.fromMillisecondsSinceEpoch(
      effectiveNowMs,
      isUtc: true,
    ).toIso8601String();

    final envelope = <String, Object?>{
      'format': kPortableBackupFormat,
      'schema_version': kPortableBackupSchemaVersion,
      'min_supported_reader_version': kPortableBackupMinSupportedReaderVersion,
      'backup_id': backupId,
      'exported_at': exportedAtIso,
      'app_version': appVersion,
      'export_scope': scope.wireValue,
      'root_anchor': kPortableBackupRootAnchor,
      'quick_hash_algo': kPortableBackupQuickHashAlgo,
      'content_sha256': contentSha256,
      'payload': payloadMap,
    };

    final canonicalJson = CanonicalJson.encode(envelope);
    final fileName = suggestedFileName != null &&
            SafePathNormalizer.isValidSingleSegment(suggestedFileName)
        ? suggestedFileName
        : 'fidelune-${scope.wireValue}-$effectiveNowMs.fidelune-backup.json';

    // Step 6: Write verified temp file & export via SandboxFileGateway if wired.
    String? exportedTmpRel;
    if (_fileGateway != null) {
      final layout = await _fileGateway.initializeSandboxLayout();
      final jobId = 'backup_export_${_nextId()}';
      final jobDir = Directory(p.join(layout.tmpWorkPath, jobId));
      await jobDir.create(recursive: true);
      final tmpFile = File(p.join(jobDir.path, fileName));
      final bytes = utf8.encode(canonicalJson);
      final expectedFileSha = sha256.convert(bytes).toString();
      try {
        await tmpFile.writeAsBytes(bytes, flush: true);
        // Verify temp file integrity before presenting picker.
        final readBack = await tmpFile.readAsBytes();
        if (sha256.convert(readBack).toString() != expectedFileSha) {
          return const BackupExportResult(
            success: false,
            blockReason: BackupExportBlockReason.ioOrPickerFailure,
            detail: 'Temporary export file failed integrity check.',
          );
        }
        final tmpRelPath = '$jobId/$fileName';
        final exportRes = await _fileGateway.exportFileViaPicker(
          tmpRelPath: tmpRelPath,
          suggestedName: fileName,
        );
        if (!exportRes.success) {
          return BackupExportResult(
            success: false,
            blockReason: BackupExportBlockReason.ioOrPickerFailure,
            detail:
                'Export picker failed: ${exportRes.errorCode} ${exportRes.detail ?? ''}',
          );
        }
        exportedTmpRel = tmpRelPath;
      } finally {
        // Leave no orphan temp directory if export completed or failed
        // (note: LocalSandboxFileGateway records exported path; if exportOutputDir
        // was configured it already copied the file).
        try {
          if (await jobDir.exists() && exportedTmpRel == null) {
            await jobDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    }

    return BackupExportResult(
      success: true,
      backupId: backupId,
      contentSha256: contentSha256,
      canonicalJson: canonicalJson,
      suggestedFileName: fileName,
      exportedTmpRelPath: exportedTmpRel,
    );
  }

  // -------------------------------------------------------------------------
  // §8 Read-Only Preflight (ZERO DB Writes!)
  // -------------------------------------------------------------------------

  /// Performs complete read-only validation, deduplication check, file-group
  /// matching, playlist conflict analysis, and whole-album anchor verification.
  ///
  /// Strictly ZERO DB writes! Any full SHA-256 computed for local files stays
  /// purely in-memory on the returned [BackupPreflightPlan].
  Future<BackupPreflightPlan> preflightBackup(String jsonText) async {
    // 1. Strict CanonicalJson parse (size <= 32MB, depth <= 16, Int64, no dup keys).
    final Object? decoded;
    try {
      decoded = CanonicalJson.parse(jsonText);
    } on CanonicalJsonException catch (e) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.malformedJson,
        rejectReason: e.message,
      );
    }

    if (decoded is! Map<String, Object?>) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'Top-level backup JSON must be an object.',
      );
    }

    // 2. Envelope, version, format & checksum validation.
    final format = decoded['format'];
    if (format != kPortableBackupFormat) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason:
            'Unsupported backup format "$format" (expected "$kPortableBackupFormat").',
      );
    }

    final schemaVersion = decoded['schema_version'];
    final minReaderVersion = decoded['min_supported_reader_version'];
    if (schemaVersion is! int ||
        schemaVersion < 1 ||
        minReaderVersion is! int ||
        minReaderVersion < 1) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason:
            'schema_version and min_supported_reader_version must be positive integers.',
      );
    }
    if (minReaderVersion > kPortableBackupSchemaVersion) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.unsupportedVersion,
        rejectReason:
            'Backup requires reader version $minReaderVersion (this app supports v$kPortableBackupSchemaVersion).',
      );
    }
    final warnings = <String>[];
    if (schemaVersion > kPortableBackupSchemaVersion) {
      warnings.add(
        'Backup schema_version=$schemaVersion is newer than v$kPortableBackupSchemaVersion; '
        'reading compatible v1 fields.',
      );
    }

    final backupId = decoded['backup_id'];
    final exportedAt = decoded['exported_at'];
    final appVersion = decoded['app_version'];
    final exportScopeRaw = decoded['export_scope'];
    final rootAnchor = decoded['root_anchor'];
    final quickHashAlgo = decoded['quick_hash_algo'];
    final declaredSha = decoded['content_sha256'];
    final payloadRaw = decoded['payload'];

    if (backupId is! String || backupId.trim().isEmpty) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'backup_id must be a non-empty string.',
      );
    }
    if (exportedAt is! String || exportedAt.trim().isEmpty) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'exported_at must be a non-empty ISO 8601 string.',
      );
    }
    if (appVersion is! String) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'app_version must be a string.',
      );
    }
    final scope =
        exportScopeRaw is String ? BackupExportScope.fromWireValue(exportScopeRaw) : null;
    if (scope == null) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'Invalid export_scope "$exportScopeRaw".',
      );
    }
    if (rootAnchor != kPortableBackupRootAnchor) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason:
            'Invalid root_anchor "$rootAnchor" (expected "$kPortableBackupRootAnchor").',
      );
    }
    if (quickHashAlgo != kPortableBackupQuickHashAlgo) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason:
            'Unsupported quick_hash_algo "$quickHashAlgo" (expected "$kPortableBackupQuickHashAlgo").',
      );
    }
    if (declaredSha is! String || !_kLowercaseSha256Hex.hasMatch(declaredSha)) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.checksumMismatch,
        rejectReason: 'content_sha256 must be a lowercase 64-character hex string.',
      );
    }
    if (payloadRaw is! Map<String, Object?>) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason: 'payload must be a JSON object.',
      );
    }

    // Verify canonical SHA-256 over payload BEFORE further processing.
    final computedSha = CanonicalJson.computePayloadSha256(payloadRaw);
    if (computedSha != declaredSha) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.checksumMismatch,
        rejectReason:
            'Backup content_sha256 mismatch (declared=$declaredSha, actual=$computedSha).',
      );
    }

    // 3. Validate required payload arrays & parse entities.
    final rawFavAlbums = payloadRaw['favorite_albums'];
    final rawFavTracks = payloadRaw['favorite_tracks'];
    final rawPlaylists = payloadRaw['playlists'];
    if (rawFavAlbums is! List ||
        rawFavTracks is! List ||
        rawPlaylists is! List) {
      return const BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidEnvelope,
        rejectReason:
            'payload must include favorite_albums[], favorite_tracks[], and playlists[] arrays.',
      );
    }

    final parsedAlbums = <BackupFavoriteAlbum>[];
    final parsedFavTracks = <BackupTrackListEntry>[];
    final parsedPlaylists = <BackupPlaylist>[];
    final allTrackRefs = <BackupTrackRef>[];

    try {
      final seenAlbumIds = <String>{};
      for (final raw in rawFavAlbums) {
        final album = _parseBackupFavoriteAlbum(raw);
        if (!seenAlbumIds.add(album.albumId)) {
          throw FormatException('Duplicate favorite_albums album_id "${album.albumId}".');
        }
        parsedAlbums.add(album);
        allTrackRefs.addAll(album.anchorTracks);
      }

      parsedFavTracks.addAll(_parseTrackListEntries(rawFavTracks, 'favorite_tracks'));
      for (final entry in parsedFavTracks) {
        allTrackRefs.add(entry.trackRef);
      }

      final seenPlaylistIds = <String>{};
      for (final raw in rawPlaylists) {
        final pl = _parseBackupPlaylist(raw);
        if (!seenPlaylistIds.add(pl.playlistId)) {
          throw FormatException('Duplicate playlists playlist_id "${pl.playlistId}".');
        }
        parsedPlaylists.add(pl);
        for (final entry in pl.items) {
          allTrackRefs.add(entry.trackRef);
        }
      }
    } on FormatException catch (e) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidFileGroupOrSegment,
        rejectReason: e.message,
      );
    }

    // Validate track-ref grouping & deduplicated segment non-overlap.
    final grouped = _validateAndGroupTrackRefs(allTrackRefs);
    if (grouped.error != null) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.invalidFileGroupOrSegment,
        rejectReason: grouped.error,
      );
    }

    // 4. Reject duplicate backup_id OR content_sha256 in backup_restore_history.
    final dupRows = await _db.selectMaps(
      'SELECT restore_id, backup_id, content_sha256 '
      'FROM backup_restore_history '
      'WHERE backup_id = ? OR content_sha256 = ?;',
      <Object?>[backupId, declaredSha],
    );
    if (dupRows.isNotEmpty) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.duplicateBackup,
        rejectReason:
            'This backup (backup_id=$backupId or content_sha256=$declaredSha) '
            'has already been restored.',
      );
    }

    final parsedBackup = ParsedPortableBackup(
      format: kPortableBackupFormat,
      schemaVersion: schemaVersion,
      minSupportedReaderVersion: minReaderVersion,
      backupId: backupId,
      exportedAt: exportedAt,
      appVersion: appVersion,
      exportScope: scope,
      rootAnchor: kPortableBackupRootAnchor,
      quickHashAlgo: kPortableBackupQuickHashAlgo,
      contentSha256: declaredSha,
      favoriteAlbums: List<BackupFavoriteAlbum>.unmodifiable(parsedAlbums),
      favoriteTracks: List<BackupTrackListEntry>.unmodifiable(parsedFavTracks),
      playlists: List<BackupPlaylist>.unmodifiable(parsedPlaylists),
      fileGroups: grouped.groups,
    );

    // 5. Match file groups (read-only, in-memory full hash only!).
    final rawGroupMatches = <FileGroupMatchPlan>[];
    for (final group in parsedBackup.fileGroups) {
      final match = await _matchBackupFileGroupReadOnly(group);
      rawGroupMatches.add(match);
    }

    // Detect many-to-one mapping where distinct backup file groups map to the
    // SAME local file_id (§8).
    final groupsByLocalFileId = <String, List<int>>{};
    for (var i = 0; i < rawGroupMatches.length; i++) {
      final m = rawGroupMatches[i];
      final cand = m.matchedCandidate;
      if (cand != null && m.isResolvedActive) {
        groupsByLocalFileId
            .putIfAbsent(cand.fileId, () => <int>[])
            .add(i);
      }
    }
    final fileGroupMatches = List<FileGroupMatchPlan>.of(rawGroupMatches);
    for (final entry in groupsByLocalFileId.entries) {
      if (entry.value.length > 1) {
        for (final idx in entry.value) {
          final orig = fileGroupMatches[idx];
          fileGroupMatches[idx] = FileGroupMatchPlan(
            group: orig.group,
            matchKind: FileGroupMatchKind.ambiguousManyToOne,
            ambiguousCandidates: orig.matchedCandidate != null
                ? <LocalFileCandidate>[orig.matchedCandidate!]
                : const <LocalFileCandidate>[],
            detail:
                'Multiple backup file groups map to the same local file "${entry.key}".',
          );
        }
      }
    }

    // Build backup trackId -> matched local trackId map for active matches.
    final resolvedLocalTrackByBackupId = <String, String>{};
    for (final m in fileGroupMatches) {
      if (m.isResolvedActive && m.matchedCandidate != null) {
        resolvedLocalTrackByBackupId.addAll(m.matchedCandidate!.trackIdMap);
      }
    }

    // 6. Match whole-album favorites (strict 1-to-1 complete native album match).
    final albumMatches = <FavoriteAlbumMatchPlan>[];
    for (final bAlbum in parsedBackup.favoriteAlbums) {
      final match = await _matchFavoriteAlbumReadOnly(
        bAlbum,
        resolvedLocalTrackByBackupId,
      );
      albumMatches.add(match);
    }

    // 7. Identify existing single-track favorites in sys_favorites.
    final existingFavRows = await _db.selectMaps(
      'SELECT track_id FROM playlist_items WHERE playlist_id = ?;',
      const <Object?>[kSystemFavoritesPlaylistId],
    );
    final existingLocalFavSet = <String>{
      for (final r in existingFavRows) r['track_id']! as String,
    };

    // 8. Check playlist name conflicts (reserved, local, intra-backup).
    final localPlaylists = await _db.selectMaps(
      'SELECT playlist_id, name, name_norm, is_system FROM playlists;',
    );
    final localByNorm = <String, Map<String, Object?>>{
      for (final r in localPlaylists) r['name_norm']! as String: r,
    };

    final playlistConflicts = <PlaylistNameConflict>[];
    final seenBackupPlNorm = <String, BackupPlaylist>{};

    for (final pl in parsedBackup.playlists) {
      final norm = normalizeName(pl.name);
      if (kReservedPlaylistNamesNorm.contains(norm)) {
        playlistConflicts.add(
          PlaylistNameConflict(
            kind: PlaylistConflictKind.reservedSystemName,
            backupPlaylistId: pl.playlistId,
            backupPlaylistName: pl.name,
            normalizedName: norm,
            detail: 'Playlist name "${pl.name}" conflicts with reserved system name.',
          ),
        );
      } else if (localByNorm.containsKey(norm)) {
        final local = localByNorm[norm]!;
        playlistConflicts.add(
          PlaylistNameConflict(
            kind: PlaylistConflictKind.localNameCollision,
            backupPlaylistId: pl.playlistId,
            backupPlaylistName: pl.name,
            normalizedName: norm,
            conflictingLocalPlaylistId: local['playlist_id']! as String,
            conflictingLocalPlaylistName: local['name']! as String,
            detail:
                'Playlist name "${pl.name}" conflicts with existing local playlist "${local['name']}".',
          ),
        );
      }

      final prevBackup = seenBackupPlNorm[norm];
      if (prevBackup != null) {
        playlistConflicts.add(
          PlaylistNameConflict(
            kind: PlaylistConflictKind.intraBackupDuplicate,
            backupPlaylistId: pl.playlistId,
            backupPlaylistName: pl.name,
            normalizedName: norm,
            conflictingBackupPlaylistId: prevBackup.playlistId,
            detail:
                'Multiple playlists in backup share normalized name "$norm".',
          ),
        );
      } else {
        seenBackupPlNorm[norm] = pl;
      }
    }

    // 9. Determine whether effective changes exist & reject no-op pure-favorites.
    final hasNewAlbumFavOrPending = albumMatches.any(
      (a) => !a.isCompleteMatch || !a.alreadyFavorited,
    );
    final hasNewFavTrackOrPlaceholder = parsedBackup.favoriteTracks.any((ft) {
      final localTid = resolvedLocalTrackByBackupId[ft.trackRef.trackId];
      if (localTid == null) return true; // missing/ambiguous
      return !existingLocalFavSet.contains(localTid);
    });
    final hasPlaylists = parsedBackup.playlists.isNotEmpty;
    final hasEffectiveChanges =
        hasPlaylists || hasNewAlbumFavOrPending || hasNewFavTrackOrPlaceholder;

    if (!hasPlaylists && !hasEffectiveChanges) {
      return BackupPreflightPlan(
        isValid: false,
        rejectCode: BackupPreflightRejectCode.noOpFavoritesBackup,
        rejectReason:
            'All albums and tracks in this favorites-only backup are already favorited.',
        parsedBackup: parsedBackup,
        fileGroupMatches: List<FileGroupMatchPlan>.unmodifiable(fileGroupMatches),
        favoriteAlbumMatches:
            List<FavoriteAlbumMatchPlan>.unmodifiable(albumMatches),
        playlistConflicts:
            List<PlaylistNameConflict>.unmodifiable(playlistConflicts),
        existingFavoriteTrackIds: Set<String>.unmodifiable(existingLocalFavSet),
        hasEffectiveChanges: false,
      );
    }

    return BackupPreflightPlan(
      isValid: true,
      warnings: List<String>.unmodifiable(warnings),
      parsedBackup: parsedBackup,
      fileGroupMatches: List<FileGroupMatchPlan>.unmodifiable(fileGroupMatches),
      favoriteAlbumMatches:
          List<FavoriteAlbumMatchPlan>.unmodifiable(albumMatches),
      playlistConflicts:
          List<PlaylistNameConflict>.unmodifiable(playlistConflicts),
      existingFavoriteTrackIds: Set<String>.unmodifiable(existingLocalFavSet),
      hasEffectiveChanges: hasEffectiveChanges,
    );
  }

  // -------------------------------------------------------------------------
  // §8 Atomic Commit Restore (FsMutationLock + Single BEGIN IMMEDIATE FULL)
  // -------------------------------------------------------------------------

  /// Commits a preflighted portable backup under `FsMutationLock` in a single
  /// `BEGIN IMMEDIATE` (`synchronous = FULL`) transaction.
  ///
  /// Rolls back EVERYTHING on any conflict, stale file version, or failure!
  Future<BackupRestoreResult> commitRestore(
    BackupPreflightPlan plan,
    BackupUserResolutions resolutions, {
    int? nowMs,
  }) {
    if (!plan.isValid || plan.parsedBackup == null) {
      return Future<BackupRestoreResult>.value(
        BackupRestoreResult(
          status: BackupRestoreStatus.rejectedInvalidPlan,
          detail: plan.rejectReason ?? 'Preflight plan is invalid.',
        ),
      );
    }

    return _db.runWithFsLock(() async {
      final effectiveNowMs = nowMs ?? _nowMs();
      final backup = plan.parsedBackup!;

      // 1. Validate user disambiguations & playlist rename resolutions outside tx.
      final resolvedGroupTargetByRelPath = <String, LocalFileCandidate>{};
      final usedLocalFileIds = <String>{};

      for (final match in plan.fileGroupMatches) {
        if (match.isResolvedActive && match.matchedCandidate != null) {
          resolvedGroupTargetByRelPath[match.group.relativePath] =
              match.matchedCandidate!;
          usedLocalFileIds.add(match.matchedCandidate!.fileId);
        } else if (match.isAmbiguous) {
          final chosenFileId =
              resolutions.disambiguatedFileGroupTargets[match.group.relativePath];
          if (chosenFileId == null) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail:
                  'Unresolved ambiguity for file group "${match.group.relativePath}" '
                  '(${match.matchKind}).',
            );
          }
          final chosen = match.ambiguousCandidates
              .firstWhereOrNull((c) => c.fileId == chosenFileId);
          if (chosen == null) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail:
                  'Chosen target "$chosenFileId" for "${match.group.relativePath}" '
                  'is not among verified candidates.',
            );
          }
          if (!usedLocalFileIds.add(chosen.fileId)) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail:
                  'Multiple backup file groups cannot both target local file "${chosen.fileId}".',
            );
          }
          resolvedGroupTargetByRelPath[match.group.relativePath] = chosen;
        }
      }

      // Verify playlist name resolutions (no reserved, no local, no intra-backup collisions).
      final localPlaylists = await _db.selectMaps(
        'SELECT playlist_id, name, name_norm, is_system FROM playlists;',
      );
      final localPlaylistById = <String, Map<String, Object?>>{
        for (final r in localPlaylists) r['playlist_id']! as String: r,
      };

      // Validate local playlist renames.
      final effectiveLocalNorms = <String, String>{};
      for (final r in localPlaylists) {
        final pid = r['playlist_id']! as String;
        final isSys = ((r['is_system'] as int?) ?? 0) != 0;
        final rename = resolutions.localPlaylistRenames[pid];
        if (rename != null) {
          if (isSys) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail: 'Cannot rename system playlist "$pid".',
            );
          }
          final newNorm = normalizeName(rename);
          if (kReservedPlaylistNamesNorm.contains(newNorm)) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail: 'Renamed local playlist name "$rename" is reserved or empty.',
            );
          }
          if (effectiveLocalNorms.containsKey(newNorm)) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedUnresolvedConflicts,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail: 'Renamed local playlist "$rename" collides with another playlist.',
            );
          }
          effectiveLocalNorms[newNorm] = pid;
        } else {
          final origNorm = r['name_norm']! as String;
          effectiveLocalNorms[origNorm] = pid;
        }
      }

      for (final localId in resolutions.localPlaylistRenames.keys) {
        if (!localPlaylistById.containsKey(localId)) {
          return BackupRestoreResult(
            status: BackupRestoreStatus.rejectedUnresolvedConflicts,
            backupId: backup.backupId,
            contentSha256: backup.contentSha256,
            detail: 'Local playlist "$localId" to rename does not exist.',
          );
        }
      }

      final keptBackupPlaylists = <({BackupPlaylist playlist, String finalName, String finalNorm})>[];
      final usedFinalNorms = Set<String>.of(effectiveLocalNorms.keys);

      for (final pl in backup.playlists) {
        if (resolutions.cancelledBackupPlaylistIds.contains(pl.playlistId)) {
          continue;
        }
        final effectiveName =
            resolutions.backupPlaylistRenames[pl.playlistId]?.trim() ?? pl.name;
        final effectiveNorm = normalizeName(effectiveName);
        if (kReservedPlaylistNamesNorm.contains(effectiveNorm)) {
          return BackupRestoreResult(
            status: BackupRestoreStatus.rejectedUnresolvedConflicts,
            backupId: backup.backupId,
            contentSha256: backup.contentSha256,
            detail:
                'Playlist "${pl.name}" effective name "$effectiveName" is reserved or empty.',
          );
        }
        if (!usedFinalNorms.add(effectiveNorm)) {
          return BackupRestoreResult(
            status: BackupRestoreStatus.rejectedUnresolvedConflicts,
            backupId: backup.backupId,
            contentSha256: backup.contentSha256,
            detail:
                'Unresolved playlist name conflict for "$effectiveName".',
          );
        }
        keptBackupPlaylists.add((
          playlist: pl,
          finalName: effectiveName,
          finalNorm: effectiveNorm,
        ));
      }

      // 2. Verify matched active local files still match disk & DB revision
      //    outside the write transaction (file I/O stays outside tx!).
      for (final cand in resolvedGroupTargetByRelPath.values) {
        final pfRow = await _db.selectSingleOrNullMap(
          'SELECT revision, status, file_size_bytes, mtime_ns, source_uri '
          'FROM physical_files WHERE file_id = ?;',
          <Object?>[cand.fileId],
        );
        if (pfRow == null ||
            pfRow['revision'] != cand.revision ||
            pfRow['status'] != 'active' ||
            pfRow['file_size_bytes'] != cand.fileSizeBytes ||
            pfRow['mtime_ns'] != cand.mtimeNs) {
          return BackupRestoreResult(
            status: BackupRestoreStatus.rejectedStaleFileVersion,
            backupId: backup.backupId,
            contentSha256: backup.contentSha256,
            detail:
                'Matched local file "${cand.sourceUri}" changed since preflight; re-run preflight.',
          );
        }
        if (_fileGateway != null) {
          final disk = await _fileGateway.inspectFileIdentity(cand.sourceUri);
          if (!disk.exists ||
              disk.errorCode != PlatformErrorCode.none ||
              disk.fileSizeBytes != cand.fileSizeBytes ||
              disk.mtimeNs != cand.mtimeNs) {
            return BackupRestoreResult(
              status: BackupRestoreStatus.rejectedStaleFileVersion,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              detail:
                  'Matched local file "${cand.sourceUri}" changed on disk since preflight.',
            );
          }
        }
      }

      // 3. Single BEGIN IMMEDIATE (`synchronous = FULL`) commit transaction.
      try {
        return await _db.runWriteTransaction<BackupRestoreResult>(
          (tx) async {
            // 3a. Recheck duplicate backup receipt inside tx.
            final dup = await tx.select(
              'SELECT 1 FROM backup_restore_history '
              'WHERE backup_id = ? OR content_sha256 = ? LIMIT 1;',
              <Object?>[backup.backupId, backup.contentSha256],
            );
            if (dup.isNotEmpty) {
              throw _RestoreAbortSignal(
                BackupRestoreResult(
                  status: BackupRestoreStatus.rejectedDuplicateBackup,
                  backupId: backup.backupId,
                  contentSha256: backup.contentSha256,
                  detail: 'Backup already restored.',
                ),
              );
            }

            // 3b. Recheck matched file revisions & conditionally write back
            //     verified in-memory full hashes.
            final backupTrackToLocalTrack = <String, String>{};
            for (final cand in resolvedGroupTargetByRelPath.values) {
              final cur = await tx.select(
                'SELECT revision, status, full_content_hash FROM physical_files '
                'WHERE file_id = ?;',
                <Object?>[cand.fileId],
              );
              if (cur.isEmpty ||
                  cur.first['revision'] != cand.revision ||
                  cur.first['status'] != 'active') {
                throw _RestoreAbortSignal(
                  BackupRestoreResult(
                    status: BackupRestoreStatus.rejectedStaleFileVersion,
                    backupId: backup.backupId,
                    contentSha256: backup.contentSha256,
                    detail: 'Local file "${cand.sourceUri}" changed inside tx.',
                  ),
                );
              }
              if (cand.computedFullHash != null &&
                  cur.first['full_content_hash'] == null) {
                await tx.update(
                  'UPDATE physical_files SET full_content_hash = ?, '
                  'updated_at_ms = ? WHERE file_id = ? AND revision = ?;',
                  <Object?>[
                    cand.computedFullHash,
                    effectiveNowMs,
                    cand.fileId,
                    cand.revision,
                  ],
                );
              }
              backupTrackToLocalTrack.addAll(cand.trackIdMap);
            }

            // 3c. Apply local playlist renames (if any).
            for (final entry in resolutions.localPlaylistRenames.entries) {
              final pid = entry.key;
              final newName = entry.value.trim();
              final newNorm = normalizeName(newName);
              await tx.update(
                'UPDATE playlists SET name = ?, name_norm = ?, '
                'updated_at_ms = ? WHERE playlist_id = ? AND is_system = 0;',
                <Object?>[newName, newNorm, effectiveNowMs, pid],
              );
              await _upsertPlaylistSearchDoc(tx, pid, newName);
            }

            // 3d. Determine which missing backup track_ids are actually needed
            //     by kept favorite_tracks or kept playlists (NEVER creating
            //     placeholders solely for favorite_albums anchors!).
            final neededTrackIds = <String>{
              for (final ft in backup.favoriteTracks) ft.trackRef.trackId,
              for (final pl in keptBackupPlaylists)
                for (final it in pl.playlist.items) it.trackRef.trackId,
            };

            var placeholdersCreated = 0;
            var placeholdersReused = 0;

            if (resolutions.keepMissingAsPlaceholders) {
              for (final match in plan.fileGroupMatches) {
                if (resolvedGroupTargetByRelPath
                    .containsKey(match.group.relativePath)) {
                  continue;
                }
                final neededGroupTracks = match.group.tracks
                    .where((t) => neededTrackIds.contains(t.trackId))
                    .toList(growable: false);
                if (neededGroupTracks.isEmpty) {
                  continue;
                }

                // Cross-backup safe reuse ONLY when file + segment proven!
                final reuseOutcome = await _resolveOrCreatePlaceholdersForGroup(
                  tx: tx,
                  group: match.group,
                  neededTracks: neededGroupTracks,
                  nowMs: effectiveNowMs,
                );
                backupTrackToLocalTrack.addAll(reuseOutcome.trackIdMap);
                placeholdersCreated += reuseOutcome.createdCount;
                placeholdersReused += reuseOutcome.reusedCount;
              }
            }

            final restoreId = _nextId();

            // 3e. Whole-album favorites & pending_album_favorites.
            var albumsFavorited = 0;
            var pendingAlbumsCreated = 0;

            for (final bAlbum in backup.favoriteAlbums) {
              final matchedAlbumId = await _resolveCompleteNativeAlbumInTx(
                tx,
                bAlbum,
                backupTrackToLocalTrack,
              );
              if (matchedAlbumId != null) {
                final existingFav = await tx.select(
                  'SELECT 1 FROM album_favorites WHERE album_id = ?;',
                  <Object?>[matchedAlbumId],
                );
                if (existingFav.isEmpty) {
                  await tx.insert(
                    'INSERT INTO album_favorites(album_id, favorited_at_ms) '
                    'VALUES (?, ?);',
                    <Object?>[matchedAlbumId, bAlbum.favoritedAtMs],
                  );
                  await tx.update(
                    'UPDATE albums SET favorite_rev = favorite_rev + 1, '
                    'updated_at_ms = ? WHERE album_id = ?;',
                    <Object?>[effectiveNowMs, matchedAlbumId],
                  );
                  albumsFavorited++;
                }
              } else {
                // Incomplete whole-album anchor -> pending_album_favorites
                // (NEVER star a partial match!).
                final pendingId = _nextId();
                final anchorJson = CanonicalJson.encode(<String, Object?>{
                  'album_id': bAlbum.albumId,
                  'origin_key': bAlbum.originKey,
                  'title_raw': bAlbum.titleRaw,
                  'favorited_at_ms': bAlbum.favoritedAtMs,
                  'anchor_tracks': bAlbum.anchorTracks
                      .map((t) => t.toJsonMap())
                      .toList(growable: false),
                });
                await tx.insert(
                  '''
INSERT INTO pending_album_favorites(
  pending_id, restore_id, anchor_json, favorited_at_ms
)
VALUES (?, ?, ?, ?);''',
                  <Object?>[
                    pendingId,
                    restoreId,
                    anchorJson,
                    bAlbum.favoritedAtMs,
                  ],
                );
                pendingAlbumsCreated++;
              }
            }

            // 3f. Single-track favorites (`sys_favorites`): append missing only,
            //     preserving existing timestamps & saved order!
            final curFavRows = await tx.select(
              'SELECT track_id, sort_order FROM playlist_items '
              'WHERE playlist_id = ? ORDER BY sort_order ASC, item_id ASC;',
              const <Object?>[kSystemFavoritesPlaylistId],
            );
            final existingFavTrackIds = <String>{
              for (final r in curFavRows) r['track_id']! as String,
            };
            var nextFavSortOrder = curFavRows.isEmpty
                ? _kSparseSortStep
                : ((curFavRows.last['sort_order']! as int) + _kSparseSortStep);

            var tracksFavoritedAdded = 0;
            for (final ft in backup.favoriteTracks) {
              final localTid = backupTrackToLocalTrack[ft.trackRef.trackId];
              if (localTid == null) continue;
              if (existingFavTrackIds.contains(localTid)) {
                // Keep existing timestamp and order untouched!
                continue;
              }
              await tx.insert(
                '''
INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
                <Object?>[
                  kSystemFavoritesPlaylistId,
                  localTid,
                  nextFavSortOrder,
                  ft.addedAtMs,
                ],
              );
              await tx.update(
                'UPDATE tracks SET favorite_rev = favorite_rev + 1, '
                'updated_at_ms = ? WHERE track_id = ?;',
                <Object?>[effectiveNowMs, localTid],
              );
              existingFavTrackIds.add(localTid);
              nextFavSortOrder += _kSparseSortStep;
              tracksFavoritedAdded++;
            }

            if (tracksFavoritedAdded > 0) {
              await tx.update(
                'UPDATE playlists SET updated_at_ms = ? WHERE playlist_id = ?;',
                <Object?>[effectiveNowMs, kSystemFavoritesPlaylistId],
              );
            }

            // 3g. Create custom playlists preserving timestamps & saved order.
            var playlistsCreated = 0;
            for (final entry in keptBackupPlaylists) {
              final newPlaylistId = _nextId();
              await tx.insert(
                '''
INSERT INTO playlists(
  playlist_id, name, name_norm, is_system, system_kind, created_at_ms, updated_at_ms
)
VALUES (?, ?, ?, 0, NULL, ?, ?);''',
                <Object?>[
                  newPlaylistId,
                  entry.finalName,
                  entry.finalNorm,
                  entry.playlist.createdAtMs,
                  effectiveNowMs,
                ],
              );

              final insertedTracksInPl = <String>{};
              var sortOrder = _kSparseSortStep;
              for (final it in entry.playlist.items) {
                final localTid = backupTrackToLocalTrack[it.trackRef.trackId];
                if (localTid == null) continue;
                if (!insertedTracksInPl.add(localTid)) continue;
                await tx.insert(
                  '''
INSERT INTO playlist_items(playlist_id, track_id, sort_order, added_at_ms)
VALUES (?, ?, ?, ?);''',
                  <Object?>[
                    newPlaylistId,
                    localTid,
                    sortOrder,
                    it.addedAtMs,
                  ],
                );
                sortOrder += _kSparseSortStep;
              }

              await _upsertPlaylistSearchDoc(tx, newPlaylistId, entry.finalName);
              playlistsCreated++;
            }

            // Reject if user cancellations left zero effective changes!
            if (albumsFavorited == 0 &&
                pendingAlbumsCreated == 0 &&
                tracksFavoritedAdded == 0 &&
                playlistsCreated == 0 &&
                resolutions.localPlaylistRenames.isEmpty) {
              throw _RestoreAbortSignal(
                BackupRestoreResult(
                  status: BackupRestoreStatus.rejectedNoEffectiveChanges,
                  backupId: backup.backupId,
                  contentSha256: backup.contentSha256,
                  detail: 'No effective changes to commit after resolutions.',
                ),
              );
            }

            // 3h. Insert backup_restore_history receipt last (pending_album_favorites
            //     FK is DEFERRABLE INITIALLY DEFERRED).
            final summaryJson = jsonEncode(<String, Object?>{
              'albums_favorited': albumsFavorited,
              'pending_albums_created': pendingAlbumsCreated,
              'tracks_favorited_added': tracksFavoritedAdded,
              'playlists_created': playlistsCreated,
              'placeholders_created': placeholdersCreated,
              'placeholders_reused': placeholdersReused,
            });
            await tx.insert(
              '''
INSERT INTO backup_restore_history(
  restore_id, backup_id, content_sha256, export_scope, restored_at_ms, summary_json
)
VALUES (?, ?, ?, ?, ?, ?);''',
              <Object?>[
                restoreId,
                backup.backupId,
                backup.contentSha256,
                backup.exportScope.wireValue,
                effectiveNowMs,
                summaryJson,
              ],
            );

            tx.markTablesChanged(
              const <String>[
                'physical_files',
                'albums',
                'tracks',
                'album_favorites',
                'playlists',
                'playlist_items',
                'pending_album_favorites',
                'backup_restore_history',
                'search_docs_meta',
              ],
            );

            return BackupRestoreResult(
              status: BackupRestoreStatus.restored,
              restoreId: restoreId,
              backupId: backup.backupId,
              contentSha256: backup.contentSha256,
              albumsFavorited: albumsFavorited,
              pendingAlbumsCreated: pendingAlbumsCreated,
              tracksFavoritedAdded: tracksFavoritedAdded,
              playlistsCreated: playlistsCreated,
              placeholdersCreated: placeholdersCreated,
              placeholdersReused: placeholdersReused,
            );
          },
          fullSync: true,
        );
      } on _RestoreAbortSignal catch (signal) {
        return signal.result;
      } catch (e) {
        return BackupRestoreResult(
          status: BackupRestoreStatus.failedRolledBack,
          backupId: backup.backupId,
          contentSha256: backup.contentSha256,
          detail: 'Restore transaction rolled back due to error: $e',
        );
      }
    });
  }

  // -------------------------------------------------------------------------
  // §8 Atomic Group Placeholder & Pending-Album-Favorite Promotion Helper
  // -------------------------------------------------------------------------

  /// Instance wrapper around [tryPromotePlaceholdersForFile] executing inside
  /// a FULL-sync transaction on this service's [FideluneDatabase].
  Future<PlaceholderPromotionResult> promotePlaceholdersForFile(
    String fileId, {
    int? nowMs,
  }) {
    final effectiveNowMs = nowMs ?? _nowMs();
    return _db.runWriteTransaction<PlaceholderPromotionResult>(
      (tx) async {
        final result = tryPromotePlaceholdersForFile(
          tx.rawDb,
          fileId,
          effectiveNowMs,
        );
        if (result.touchedTables.isNotEmpty) {
          tx.markTablesChanged(result.touchedTables);
        }
        return result;
      },
      fullSync: true,
    );
  }

  /// Atomic group promotion helper invoked when an active physical file
  /// [fileId] arrives (or gains a verified `full_content_hash`) inside an
  /// active `sqlite3` [sq.CommonDatabase] write transaction (§8).
  ///
  /// - Matches `missing_file` placeholders anchored on `restore_anchor` native
  ///   albums by exact `(file_size_bytes, full_content_hash, is_cue_image,
  ///   sample_rate)` and verifies EVERY still-referenced placeholder segment
  ///   maps unambiguously to an active real track on [fileId].
  /// - If ANY segment in a placeholder file group conflicts or fails to map,
  ///   skips the ENTIRE placeholder file group (never partially promotes!).
  /// - Migrates all playlist/favorite/category/lyrics/history/context relations
  ///   preserving existing timestamps and order, deletes duplicate relations,
  ///   cleans empty `restore_anchor` album shells and placeholder file rows.
  /// - Also evaluates all `pending_album_favorites` rows and promotes any whose
  ///   complete anchor set now matches a single active native album 1-to-1!
  static PlaceholderPromotionResult tryPromotePlaceholdersForFile(
    sq.CommonDatabase db,
    String fileId,
    int nowMs,
  ) {
    final arrivedRows = db.select(
      '''
SELECT file_id, source_type, source_uri, file_size_bytes, codec, sample_rate,
       quick_content_hash, full_content_hash, is_cue_image, status
FROM physical_files
WHERE file_id = ?;''',
      <Object?>[fileId],
    );
    if (arrivedRows.isEmpty) {
      return const PlaceholderPromotionResult();
    }
    final arrived = arrivedRows.first;
    final arrivedStatus = arrived['status'] as String?;
    final arrivedCodec = arrived['codec'] as String?;
    final arrivedSourceType = arrived['source_type'] as String?;
    final arrivedFullHash = arrived['full_content_hash'] as String?;
    if (arrivedSourceType != 'local' ||
        arrivedStatus != 'active' ||
        arrivedCodec == 'unreadable' ||
        arrivedFullHash == null ||
        arrivedFullHash.isEmpty) {
      return const PlaceholderPromotionResult();
    }

    final arrivedSize = (arrived['file_size_bytes'] as int?) ?? 0;
    final arrivedSampleRate = (arrived['sample_rate'] as int?) ?? 0;
    final arrivedIsCue = ((arrived['is_cue_image'] as int?) ?? 0) != 0;

    final realTracks = db.select(
      '''
SELECT t.track_id, t.native_album_id, t.is_cue_track, t.cue_track_no,
       t.start_frame, t.end_frame, t.pregap_start_frame
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.file_id = ?
  AND t.status = 'active'
  AND a.status = 'active';''',
      <Object?>[fileId],
    );
    if (realTracks.isEmpty) {
      return const PlaceholderPromotionResult();
    }

    // Find candidate missing_file placeholders backed by restore_anchor albums.
    final candidatePlaceholderFiles = db.select(
      '''
SELECT DISTINCT pf.file_id, pf.file_size_bytes, pf.sample_rate,
       pf.quick_content_hash, pf.full_content_hash, pf.is_cue_image
FROM physical_files pf
JOIN tracks t ON t.file_id = pf.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE pf.file_id <> ?
  AND pf.source_type = 'local'
  AND pf.status = 'missing_file'
  AND pf.file_size_bytes = ?
  AND pf.full_content_hash = ?
  AND a.status = 'restore_anchor';''',
      <Object?>[fileId, arrivedSize, arrivedFullHash],
    );

    final touchedTables = <String>{};
    var promotedFiles = 0;
    var promotedTracks = 0;
    var skippedConflicts = 0;

    for (final pFile in candidatePlaceholderFiles) {
      final pFileId = pFile['file_id']! as String;
      final pIsCue = ((pFile['is_cue_image'] as int?) ?? 0) != 0;
      final pSampleRate = (pFile['sample_rate'] as int?) ?? 0;

      if (pIsCue != arrivedIsCue) {
        skippedConflicts++;
        continue;
      }
      if (pSampleRate > 0 &&
          arrivedSampleRate > 0 &&
          pSampleRate != arrivedSampleRate) {
        skippedConflicts++;
        continue;
      }

      final pTracks = db.select(
        '''
SELECT t.track_id, t.native_album_id, t.is_cue_track, t.cue_track_no,
       t.start_frame, t.end_frame, t.pregap_start_frame
FROM tracks t
WHERE t.file_id = ? AND t.status = 'active';''',
        <Object?>[pFileId],
      );
      if (pTracks.isEmpty) continue;

      // Verify EVERY placeholder track maps unambiguously to a distinct real track!
      final mapping = <({String placeholderTrackId, String realTrackId, String anchorAlbumId})>[];
      final claimedRealTrackIds = <String>{};
      var groupValid = true;

      for (final pt in pTracks) {
        final ptId = pt['track_id']! as String;
        final anchorAlbumId = pt['native_album_id']! as String;
        final ptIsCue = ((pt['is_cue_track'] as int?) ?? 0) != 0;
        final ptCueNo = (pt['cue_track_no'] as int?) ?? 0;
        final ptStart = (pt['start_frame'] as int?) ?? 0;
        final ptEnd = pt['end_frame'] as int?;
        final ptPregap = pt['pregap_start_frame'] as int?;

        final matches = <String>[];
        for (final rt in realTracks) {
          final rtId = rt['track_id']! as String;
          final rtIsCue = ((rt['is_cue_track'] as int?) ?? 0) != 0;
          final rtCueNo = (rt['cue_track_no'] as int?) ?? 0;
          final rtStart = (rt['start_frame'] as int?) ?? 0;
          final rtEnd = rt['end_frame'] as int?;
          final rtPregap = rt['pregap_start_frame'] as int?;

          if (_segmentsMatchRaw(
            aIsCue: ptIsCue,
            aCueNo: ptCueNo,
            aStart: ptStart,
            aEnd: ptEnd,
            aPregap: ptPregap,
            bIsCue: rtIsCue,
            bCueNo: rtCueNo,
            bStart: rtStart,
            bEnd: rtEnd,
            bPregap: rtPregap,
          )) {
            matches.add(rtId);
          }
        }

        if (matches.length != 1 || !claimedRealTrackIds.add(matches.single)) {
          groupValid = false;
          break;
        }
        mapping.add((
          placeholderTrackId: ptId,
          realTrackId: matches.single,
          anchorAlbumId: anchorAlbumId,
        ));
      }

      if (!groupValid) {
        skippedConflicts++;
        continue;
      }

      // Atomic group migration: move all references from each placeholder track
      // to its proven real track, preserving existing rows & timestamps!
      final candidateAnchorAlbumIds = <String>{};
      for (final pair in mapping) {
        final oldTid = pair.placeholderTrackId;
        final newTid = pair.realTrackId;
        candidateAnchorAlbumIds.add(pair.anchorAlbumId);

        // 1. playlist_items (including sys_favorites).
        final plItems = db.select(
          'SELECT item_id, playlist_id FROM playlist_items WHERE track_id = ?;',
          <Object?>[oldTid],
        );
        for (final item in plItems) {
          final itemId = item['item_id']! as int;
          final plId = item['playlist_id']! as String;
          final existing = db.select(
            'SELECT 1 FROM playlist_items WHERE playlist_id = ? AND track_id = ?;',
            <Object?>[plId, newTid],
          );
          if (existing.isEmpty) {
            db.execute(
              'UPDATE playlist_items SET track_id = ? WHERE item_id = ?;',
              <Object?>[newTid, itemId],
            );
            if (plId == kSystemFavoritesPlaylistId) {
              db.execute(
                'UPDATE tracks SET favorite_rev = favorite_rev + 1, '
                'updated_at_ms = ? WHERE track_id = ?;',
                <Object?>[nowMs, newTid],
              );
            }
          } else {
            db.execute(
              'DELETE FROM playlist_items WHERE item_id = ?;',
              <Object?>[itemId],
            );
          }
          touchedTables.add('playlist_items');
        }

        // 2. track_categories.
        final catRows = db.select(
          'SELECT category_id, source, is_excluded, updated_at_ms '
          'FROM track_categories WHERE track_id = ?;',
          <Object?>[oldTid],
        );
        for (final c in catRows) {
          db.execute(
            'INSERT OR IGNORE INTO track_categories('
            'track_id, category_id, source, is_excluded, updated_at_ms'
            ') VALUES (?, ?, ?, ?, ?);',
            <Object?>[
              newTid,
              c['category_id'],
              c['source'],
              c['is_excluded'],
              c['updated_at_ms'],
            ],
          );
          touchedTables.add('track_categories');
        }
        db.execute(
          'DELETE FROM track_categories WHERE track_id = ?;',
          <Object?>[oldTid],
        );

        // 3. track_lyrics.
        final hasRealLyrics = db.select(
          'SELECT 1 FROM track_lyrics WHERE track_id = ?;',
          <Object?>[newTid],
        );
        if (hasRealLyrics.isEmpty) {
          db.execute(
            'UPDATE track_lyrics SET track_id = ? WHERE track_id = ?;',
            <Object?>[newTid, oldTid],
          );
        } else {
          db.execute(
            'DELETE FROM track_lyrics WHERE track_id = ?;',
            <Object?>[oldTid],
          );
        }

        // 4. play_history, playback_receipts, playback_context_items, playback_state.
        db.execute(
          'UPDATE play_history SET track_id = ? WHERE track_id = ?;',
          <Object?>[newTid, oldTid],
        );
        db.execute(
          'UPDATE playback_receipts SET track_id = ? WHERE track_id = ?;',
          <Object?>[newTid, oldTid],
        );
        db.execute(
          'UPDATE playback_context_items SET track_id = ? WHERE track_id = ?;',
          <Object?>[newTid, oldTid],
        );
        db.execute(
          'UPDATE playback_state SET current_track_id = ? '
          'WHERE singleton_id = 1 AND current_track_id = ?;',
          <Object?>[newTid, oldTid],
        );
        db.execute(
          'DELETE FROM album_links WHERE track_id = ?;',
          <Object?>[oldTid],
        );
        db.execute(
          "DELETE FROM search_docs_meta WHERE entity_type = 'track' "
          'AND entity_id = ?;',
          <Object?>[oldTid],
        );

        // Delete migrated placeholder track row.
        db.execute('DELETE FROM tracks WHERE track_id = ?;', <Object?>[oldTid]);
        promotedTracks++;
        touchedTables.addAll(const <String>['tracks', 'search_docs_meta']);
      }

      // Clean up empty unreferenced placeholder physical_files & restore_anchor shells.
      final remOnFile = db.select(
        'SELECT COUNT(*) AS cnt FROM tracks WHERE file_id = ?;',
        <Object?>[pFileId],
      );
      if (((remOnFile.first['cnt'] as int?) ?? 0) == 0) {
        db.execute(
          'DELETE FROM physical_files WHERE file_id = ?;',
          <Object?>[pFileId],
        );
        touchedTables.add('physical_files');
      }

      for (final anchorAid in candidateAnchorAlbumIds) {
        final remOnAlbum = db.select(
          'SELECT COUNT(*) AS cnt FROM tracks WHERE native_album_id = ?;',
          <Object?>[anchorAid],
        );
        if (((remOnAlbum.first['cnt'] as int?) ?? 0) == 0) {
          db.execute(
            "DELETE FROM search_docs_meta WHERE entity_type = 'album' "
            'AND entity_id = ?;',
            <Object?>[anchorAid],
          );
          db.execute(
            "DELETE FROM albums WHERE album_id = ? AND status = 'restore_anchor';",
            <Object?>[anchorAid],
          );
          touchedTables.add('albums');
        }
      }

      promotedFiles++;
    }

    // Evaluate all pending_album_favorites for complete 1-to-1 promotion!
    final promotedPending = _tryPromotePendingAlbumFavoritesRaw(
      db,
      nowMs,
      touchedTables,
    );

    return PlaceholderPromotionResult(
      promotedFileCount: promotedFiles,
      promotedTrackCount: promotedTracks,
      promotedPendingAlbumCount: promotedPending,
      skippedConflictFileCount: skippedConflicts,
      touchedTables: Set<String>.unmodifiable(touchedTables),
    );
  }

  static int _tryPromotePendingAlbumFavoritesRaw(
    sq.CommonDatabase db,
    int nowMs,
    Set<String> touchedTables,
  ) {
    final pendingRows = db.select(
      'SELECT pending_id, anchor_json, favorited_at_ms '
      'FROM pending_album_favorites;',
    );
    if (pendingRows.isEmpty) return 0;

    var promotedCount = 0;

    for (final row in pendingRows) {
      final pendingId = row['pending_id']! as String;
      final rawJson = row['anchor_json']! as String;
      final favAtMs = row['favorited_at_ms']! as int;

      Map<String, dynamic> anchor;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map<String, dynamic>) continue;
        anchor = decoded;
      } catch (_) {
        continue;
      }

      final rawTracks = anchor['anchor_tracks'];
      if (rawTracks is! List || rawTracks.isEmpty) continue;
      final anchorTrackMaps =
          rawTracks.whereType<Map<String, dynamic>>().toList(growable: false);
      if (anchorTrackMaps.length != rawTracks.length) continue;

      // Match EVERY anchor track to an active local track on an active native album.
      // All anchor tracks must resolve to the SAME active native album AND cover
      // that album's complete active track set 1-to-1!
      final candidateAlbumsByAnchor = <Set<String>>[];
      final matchedTrackCandidatesByAnchor = <List<({String albumId, String trackId})>>[];
      var possible = true;

      for (final at in anchorTrackMaps) {
        final fullHash = at['full_content_hash'] as String?;
        final sizeBytes = at['file_size_bytes'] as int?;
        final isCue = at['is_cue_track'] == true;
        final cueNo = (at['cue_track_no'] as int?) ?? 0;
        final startFrame = (at['start_frame'] as int?) ?? 0;
        final endFrame = at['end_frame'] as int?;
        final pregap = at['pregap_start_frame'] as int?;
        final sampleRate = (at['sample_rate'] as int?) ?? 0;

        if (fullHash == null || fullHash.isEmpty || sizeBytes == null) {
          possible = false;
          break;
        }

        final rows = db.select(
          '''
SELECT t.track_id, t.native_album_id, t.is_cue_track, t.cue_track_no,
       t.start_frame, t.end_frame, t.pregap_start_frame, pf.sample_rate
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.status = 'active'
  AND pf.status = 'active'
  AND pf.codec <> 'unreadable'
  AND pf.file_size_bytes = ?
  AND pf.full_content_hash = ?
  AND a.album_kind = 'native'
  AND a.status = 'active';''',
          <Object?>[sizeBytes, fullHash],
        );

        final matched = <({String albumId, String trackId})>[];
        for (final r in rows) {
          final sr = (r['sample_rate'] as int?) ?? 0;
          if (sampleRate > 0 && sr > 0 && sr != sampleRate) continue;
          if (_segmentsMatchRaw(
            aIsCue: isCue,
            aCueNo: cueNo,
            aStart: startFrame,
            aEnd: endFrame,
            aPregap: pregap,
            bIsCue: ((r['is_cue_track'] as int?) ?? 0) != 0,
            bCueNo: (r['cue_track_no'] as int?) ?? 0,
            bStart: (r['start_frame'] as int?) ?? 0,
            bEnd: r['end_frame'] as int?,
            bPregap: r['pregap_start_frame'] as int?,
          )) {
            matched.add((
              albumId: r['native_album_id']! as String,
              trackId: r['track_id']! as String,
            ));
          }
        }
        if (matched.isEmpty) {
          possible = false;
          break;
        }
        matchedTrackCandidatesByAnchor.add(matched);
        candidateAlbumsByAnchor.add(matched.map((m) => m.albumId).toSet());
      }

      if (!possible || candidateAlbumsByAnchor.isEmpty) continue;

      // Intersect candidate native album IDs across all anchor tracks.
      var commonAlbums = Set<String>.of(candidateAlbumsByAnchor.first);
      for (var i = 1; i < candidateAlbumsByAnchor.length; i++) {
        commonAlbums = commonAlbums.intersection(candidateAlbumsByAnchor[i]);
      }

      // Filter common albums where anchor tracks map 1-to-1 to the album's
      // COMPLETE active track set!
      final qualifyingAlbums = <String>[];
      for (final aid in commonAlbums) {
        final albumActiveTracks = db.select(
          "SELECT track_id FROM tracks WHERE native_album_id = ? AND status = 'active';",
          <Object?>[aid],
        );
        if (albumActiveTracks.length != anchorTrackMaps.length) continue;

        final usedInAlbum = <String>{};
        var bijective = true;
        for (final candList in matchedTrackCandidatesByAnchor) {
          final inThisAlbum = candList
              .where((c) => c.albumId == aid)
              .map((c) => c.trackId)
              .where((tid) => !usedInAlbum.contains(tid))
              .toList(growable: false);
          if (inThisAlbum.isEmpty) {
            bijective = false;
            break;
          }
          usedInAlbum.add(inThisAlbum.first);
        }
        if (bijective && usedInAlbum.length == albumActiveTracks.length) {
          qualifyingAlbums.add(aid);
        }
      }

      // Promote ONLY when unambiguous (exactly 1 qualifying native album).
      if (qualifyingAlbums.length != 1) continue;
      final targetAlbumId = qualifyingAlbums.single;

      final existingFav = db.select(
        'SELECT 1 FROM album_favorites WHERE album_id = ?;',
        <Object?>[targetAlbumId],
      );
      if (existingFav.isEmpty) {
        db.execute(
          'INSERT INTO album_favorites(album_id, favorited_at_ms) VALUES (?, ?);',
          <Object?>[targetAlbumId, favAtMs],
        );
        db.execute(
          'UPDATE albums SET favorite_rev = favorite_rev + 1, updated_at_ms = ? '
          'WHERE album_id = ?;',
          <Object?>[nowMs, targetAlbumId],
        );
        touchedTables.addAll(const <String>['album_favorites', 'albums']);
      }
      db.execute(
        'DELETE FROM pending_album_favorites WHERE pending_id = ?;',
        <Object?>[pendingId],
      );
      touchedTables.add('pending_album_favorites');
      promotedCount++;
    }

    return promotedCount;
  }

  // -------------------------------------------------------------------------
  // Internal Parsing, Validation & Matching Helpers
  // -------------------------------------------------------------------------

  static bool _needsHashBackfill(PhysicalFileRow pf) {
    return pf.fullContentHash == null ||
        pf.fullContentHash!.isEmpty ||
        pf.quickContentHash == null ||
        pf.quickContentHash!.isEmpty ||
        pf.quickHashAlgo != kPortableBackupQuickHashAlgo;
  }

  Future<List<({TrackRow track, PhysicalFileRow file})>>
      _selectTracksWithFilesForAlbum(String albumId) async {
    final rows = await _db.selectMaps(
      '''
SELECT $_kTrackFileSelectColumns
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.native_album_id = ?
  AND t.status = 'active'
  AND pf.status <> 'deleted_physical'
ORDER BY t.disc_number ASC, t.track_number ASC, t.track_id ASC;''',
      <Object?>[albumId],
    );
    return <({TrackRow track, PhysicalFileRow file})>[
      for (final r in rows)
        (
          track: TrackRow.fromMap(r, prefix: 't_'),
          file: PhysicalFileRow.fromMap(r, prefix: 'pf_'),
        ),
    ];
  }

  Future<List<({TrackRow track, PhysicalFileRow file, int addedAtMs})>>
      _selectPlaylistTrackRows(String playlistId) async {
    final rows = await _db.selectMaps(
      '''
SELECT pi.added_at_ms AS pi_added_at_ms,
       $_kTrackFileSelectColumns
FROM playlist_items pi
JOIN tracks t ON t.track_id = pi.track_id
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE pi.playlist_id = ?
  AND t.status NOT IN ('deleted_physical', 'retired')
  AND pf.status <> 'deleted_physical'
ORDER BY pi.sort_order ASC, pi.item_id ASC;''',
      <Object?>[playlistId],
    );
    return <({TrackRow track, PhysicalFileRow file, int addedAtMs})>[
      for (final r in rows)
        (
          track: TrackRow.fromMap(r, prefix: 't_'),
          file: PhysicalFileRow.fromMap(r, prefix: 'pf_'),
          addedAtMs: r['pi_added_at_ms']! as int,
        ),
    ];
  }

  static BackupFavoriteAlbum _parseBackupFavoriteAlbum(Object? raw) {
    if (raw is! Map<String, Object?>) {
      throw const FormatException('favorite_albums element must be an object.');
    }
    final albumId = _reqNonEmptyString(raw, 'album_id');
    final originKey = _reqString(raw, 'origin_key');
    final titleRaw = _reqString(raw, 'title_raw');
    final favoritedAtMs = _reqInt(raw, 'favorited_at_ms');
    final rawAnchors = raw['anchor_tracks'];
    if (rawAnchors is! List || rawAnchors.isEmpty) {
      throw FormatException(
        'favorite_albums["$albumId"].anchor_tracks must be a non-empty array.',
      );
    }
    final anchors = <BackupTrackRef>[
      for (final item in rawAnchors) _parseBackupTrackRef(item),
    ];
    return BackupFavoriteAlbum(
      albumId: albumId,
      originKey: originKey,
      titleRaw: titleRaw,
      favoritedAtMs: favoritedAtMs,
      anchorTracks: List<BackupTrackRef>.unmodifiable(anchors),
    );
  }

  static BackupPlaylist _parseBackupPlaylist(Object? raw) {
    if (raw is! Map<String, Object?>) {
      throw const FormatException('playlists element must be an object.');
    }
    final playlistId = _reqNonEmptyString(raw, 'playlist_id');
    final name = _reqString(raw, 'name');
    final createdAtMs = _reqInt(raw, 'created_at_ms');
    final rawItems = raw['items'];
    if (rawItems is! List) {
      throw FormatException('playlists["$playlistId"].items must be an array.');
    }
    final items = _parseTrackListEntries(rawItems, 'playlists["$playlistId"].items');
    return BackupPlaylist(
      playlistId: playlistId,
      name: name,
      createdAtMs: createdAtMs,
      items: items,
    );
  }

  static List<BackupTrackListEntry> _parseTrackListEntries(
    List<Object?> rawList,
    String fieldName,
  ) {
    final entries = <BackupTrackListEntry>[];
    for (var i = 0; i < rawList.length; i++) {
      final raw = rawList[i];
      if (raw is! Map<String, Object?>) {
        throw FormatException('$fieldName[$i] must be an object.');
      }
      final ref = _parseBackupTrackRef(raw);
      final pos = _reqInt(raw, 'position');
      if (pos != i) {
        throw FormatException(
          '$fieldName[$i].position must be contiguous starting at 0 (expected $i, got $pos).',
        );
      }
      final addedAtMs = _reqInt(raw, 'added_at_ms');
      entries.add(
        BackupTrackListEntry(
          trackRef: ref,
          position: pos,
          addedAtMs: addedAtMs,
        ),
      );
    }
    return List<BackupTrackListEntry>.unmodifiable(entries);
  }

  static BackupTrackRef _parseBackupTrackRef(Object? raw) {
    if (raw is! Map<String, Object?>) {
      throw const FormatException('Track reference must be an object.');
    }
    final trackId = _reqNonEmptyString(raw, 'track_id');
    final rawPath = _reqNonEmptyString(raw, 'relative_path');
    final String normPath;
    try {
      normPath = SafePathNormalizer.normalize(rawPath, allowRoot: false);
    } on SafePathException catch (e) {
      throw FormatException('Invalid relative_path "$rawPath": ${e.message}');
    }
    final fileSizeBytes = _reqInt(raw, 'file_size_bytes');
    if (fileSizeBytes < 0) {
      throw FormatException('file_size_bytes must be >= 0 for track "$trackId".');
    }
    final quickHash = _reqNonEmptyString(raw, 'quick_content_hash');
    final fullHash = _reqNonEmptyString(raw, 'full_content_hash');
    if (!_kLowercaseSha256Hex.hasMatch(quickHash) ||
        !_kLowercaseSha256Hex.hasMatch(fullHash)) {
      throw FormatException(
        'quick_content_hash and full_content_hash must be lowercase 64-hex SHA-256 strings for track "$trackId".',
      );
    }

    final isCueTrack = raw['is_cue_track'];
    if (isCueTrack is! bool) {
      throw FormatException('is_cue_track must be a boolean for track "$trackId".');
    }
    final cueTrackNo = _reqInt(raw, 'cue_track_no');
    final startFrame = _reqInt(raw, 'start_frame');
    final endFrameRaw = raw['end_frame'];
    if (endFrameRaw != null && endFrameRaw is! int) {
      throw FormatException('end_frame must be int or null for track "$trackId".');
    }
    final endFrame = endFrameRaw as int?;

    final pregapRaw = raw['pregap_start_frame'];
    if (pregapRaw != null && pregapRaw is! int) {
      throw FormatException(
        'pregap_start_frame must be int or null for track "$trackId".',
      );
    }
    final pregapStartFrame = pregapRaw as int?;

    final sampleRate = _reqInt(raw, 'sample_rate');
    final durationMs = _reqInt(raw, 'duration_ms');
    if (sampleRate < 0 || durationMs < 0) {
      throw FormatException(
        'sample_rate and duration_ms must be non-negative for track "$trackId".',
      );
    }

    // Strict §8 ordinary vs CUE segment bounds check!
    if (!isCueTrack) {
      if (cueTrackNo != 0 || startFrame != 0 || pregapStartFrame != null) {
        throw FormatException(
          'Ordinary track "$trackId" must have cue_track_no=0, start_frame=0, pregap_start_frame=null.',
        );
      }
      if (endFrame != null && endFrame <= 0) {
        throw FormatException(
          'Ordinary track "$trackId" end_frame must be null or positive (got $endFrame).',
        );
      }
    } else {
      if (cueTrackNo <= 0) {
        throw FormatException(
          'CUE track "$trackId" must have positive cue_track_no (got $cueTrackNo).',
        );
      }
      if (startFrame < 0 || endFrame == null || endFrame <= startFrame) {
        throw FormatException(
          'CUE track "$trackId" must have valid [start_frame, end_frame) with end_frame > start_frame.',
        );
      }
      if (pregapStartFrame != null &&
          (pregapStartFrame < 0 || pregapStartFrame > startFrame)) {
        throw FormatException(
          'CUE track "$trackId" pregap_start_frame ($pregapStartFrame) must satisfy 0 <= pregap <= start_frame ($startFrame).',
        );
      }
    }

    return BackupTrackRef(
      trackId: trackId,
      relativePath: normPath,
      fileSizeBytes: fileSizeBytes,
      quickContentHash: quickHash,
      fullContentHash: fullHash,
      isCueTrack: isCueTrack,
      cueTrackNo: cueTrackNo,
      startFrame: startFrame,
      endFrame: endFrame,
      pregapStartFrame: pregapStartFrame,
      sampleRate: sampleRate,
      durationMs: durationMs,
      titleRaw: _reqString(raw, 'title_raw'),
      artistRaw: _reqString(raw, 'artist_raw'),
      albumRaw: _reqString(raw, 'album_raw'),
    );
  }

  static ({List<BackupFileGroup> groups, String? error})
      _validateAndGroupTrackRefs(List<BackupTrackRef> allRefs) {
    // 1. Deduplicate by track_id and reject conflicting definitions for same track_id.
    final dedupByTrackId = <String, BackupTrackRef>{};
    for (final ref in allRefs) {
      final existing = dedupByTrackId[ref.trackId];
      if (existing != null) {
        if (!existing.hasIdenticalEvidence(ref)) {
          return (
            groups: const <BackupFileGroup>[],
            error:
                'Conflicting file or segment evidence for duplicate track_id "${ref.trackId}".',
          );
        }
      } else {
        dedupByTrackId[ref.trackId] = ref;
      }
    }

    // 2. Group deduplicated tracks by normalized relative_path.
    final refsByPath = <String, List<BackupTrackRef>>{};
    for (final ref in dedupByTrackId.values) {
      refsByPath
          .putIfAbsent(ref.relativePath, () => <BackupTrackRef>[])
          .add(ref);
    }

    final sortedPaths = refsByPath.keys.toList()
      ..sort(CanonicalJson.compareKeysByUnicodeScalars);
    final groups = <BackupFileGroup>[];

    for (final relPath in sortedPaths) {
      final refs = refsByPath[relPath]!;
      final first = refs.first;

      for (final r in refs) {
        // Every track sharing a relative_path must agree on file evidence & type!
        if (r.fileSizeBytes != first.fileSizeBytes ||
            r.quickContentHash != first.quickContentHash ||
            r.fullContentHash != first.fullContentHash ||
            r.sampleRate != first.sampleRate) {
          return (
            groups: const <BackupFileGroup>[],
            error:
                'Conflicting file size, hash, or sample_rate on relative_path "$relPath".',
          );
        }
        if (r.isCueTrack != first.isCueTrack) {
          return (
            groups: const <BackupFileGroup>[],
            error:
                'File "$relPath" mixes ordinary track and CUE track declarations.',
          );
        }
      }

      if (!first.isCueTrack) {
        // Ordinary file: cannot have multiple distinct track_ids claiming the same file!
        if (refs.length > 1) {
          return (
            groups: const <BackupFileGroup>[],
            error:
                'Ordinary file "$relPath" cannot be claimed by multiple distinct track_ids.',
          );
        }
      } else {
        // CUE file: check distinct cue_track_no and non-overlapping [start, end)
        // AFTER deduplicating by track_id!
        final sorted = List<BackupTrackRef>.of(refs)
          ..sort((a, b) {
            final sCmp = a.startFrame.compareTo(b.startFrame);
            if (sCmp != 0) return sCmp;
            return a.cueTrackNo.compareTo(b.cueTrackNo);
          });

        final seenCueNos = <int>{};
        var prevEnd = 0;
        for (final r in sorted) {
          if (!seenCueNos.add(r.cueTrackNo)) {
            return (
              groups: const <BackupFileGroup>[],
              error:
                  'Duplicate cue_track_no ${r.cueTrackNo} on CUE file "$relPath".',
            );
          }
          if (r.startFrame < prevEnd) {
            return (
              groups: const <BackupFileGroup>[],
              error:
                  'Overlapping CUE segments on "$relPath" (track ${r.cueTrackNo} starts at ${r.startFrame} < previous end $prevEnd).',
            );
          }
          prevEnd = r.endFrame!;
        }
      }

      groups.add(
        BackupFileGroup(
          relativePath: relPath,
          fileSizeBytes: first.fileSizeBytes,
          quickContentHash: first.quickContentHash,
          fullContentHash: first.fullContentHash,
          sampleRate: first.sampleRate,
          isCueGroup: first.isCueTrack,
          tracks: List<BackupTrackRef>.unmodifiable(refs),
        ),
      );
    }

    return (groups: List<BackupFileGroup>.unmodifiable(groups), error: null);
  }

  Future<FileGroupMatchPlan> _matchBackupFileGroupReadOnly(
    BackupFileGroup group,
  ) async {
    // 1. Try original path first (active local file).
    final origRows = await _db.selectMaps(
      '''
SELECT * FROM physical_files
WHERE source_type = 'local'
  AND source_uri = ?
  AND status = 'active'
  AND codec <> 'unreadable';''',
      <Object?>[group.relativePath],
    );

    if (origRows.isNotEmpty) {
      final pf = PhysicalFileRow.fromMap(origRows.first);
      final eval = await _evaluateLocalFileCandidate(group, pf);
      if (eval.suppressed) {
        return FileGroupMatchPlan(
          group: group,
          matchKind: FileGroupMatchKind.suppressedByCorrectionRule,
          ambiguousCandidates: eval.candidate != null
              ? <LocalFileCandidate>[eval.candidate!]
              : const <LocalFileCandidate>[],
          detail:
              'Matched file at "${pf.sourceUri}" belongs to a removed or suppressed album.',
        );
      }
      if (eval.candidate != null) {
        return FileGroupMatchPlan(
          group: group,
          matchKind: FileGroupMatchKind.exactOriginalPath,
          matchedCandidate: eval.candidate,
        );
      }
    }

    // 2. Cross-path search: active local files with matching exact byte size.
    final sizeRows = await _db.selectMaps(
      '''
SELECT * FROM physical_files
WHERE source_type = 'local'
  AND status = 'active'
  AND codec <> 'unreadable'
  AND file_size_bytes = ?
  AND source_uri <> ?;''',
      <Object?>[group.fileSizeBytes, group.relativePath],
    );

    final activeMatches = <LocalFileCandidate>[];
    final suppressedMatches = <LocalFileCandidate>[];

    for (final r in sizeRows) {
      final pf = PhysicalFileRow.fromMap(r);
      // Fast prefilter before any disk hashing: if quick hash is known with
      // same algorithm and differs, skip immediately!
      if (pf.quickContentHash != null &&
          pf.quickHashAlgo == kPortableBackupQuickHashAlgo &&
          pf.quickContentHash != group.quickContentHash) {
        continue;
      }
      if (pf.fullContentHash != null &&
          pf.fullContentHash != group.fullContentHash) {
        continue;
      }
      final eval = await _evaluateLocalFileCandidate(group, pf);
      if (eval.suppressed && eval.candidate != null) {
        suppressedMatches.add(eval.candidate!);
      } else if (eval.candidate != null) {
        activeMatches.add(eval.candidate!);
      }
    }

    if (activeMatches.length == 1) {
      return FileGroupMatchPlan(
        group: group,
        matchKind: FileGroupMatchKind.movedCrossPath,
        matchedCandidate: activeMatches.single,
      );
    }
    if (activeMatches.length > 1) {
      return FileGroupMatchPlan(
        group: group,
        matchKind: FileGroupMatchKind.ambiguousMultipleCopies,
        ambiguousCandidates: List<LocalFileCandidate>.unmodifiable(activeMatches),
        detail:
            '${activeMatches.length} identical local files match "${group.relativePath}".',
      );
    }
    if (suppressedMatches.isNotEmpty) {
      return FileGroupMatchPlan(
        group: group,
        matchKind: FileGroupMatchKind.suppressedByCorrectionRule,
        ambiguousCandidates:
            List<LocalFileCandidate>.unmodifiable(suppressedMatches),
        detail:
            'Matching file for "${group.relativePath}" is currently suppressed by a correction rule.',
      );
    }

    // 3. Check existing `missing_file` placeholders for proven cross-backup reuse.
    final missingRows = await _db.selectMaps(
      '''
SELECT * FROM physical_files
WHERE source_type = 'local'
  AND status = 'missing_file'
  AND file_size_bytes = ?
  AND full_content_hash = ?;''',
      <Object?>[group.fileSizeBytes, group.fullContentHash],
    );
    if (missingRows.isNotEmpty) {
      for (final r in missingRows) {
        final pf = PhysicalFileRow.fromMap(r);
        if (pf.isCueImage != group.isCueGroup) continue;
        if (group.sampleRate > 0 &&
            pf.sampleRate > 0 &&
            pf.sampleRate != group.sampleRate) {
          continue;
        }
        return FileGroupMatchPlan(
          group: group,
          matchKind: FileGroupMatchKind.reusableMissingPlaceholder,
          detail: 'Reusable missing placeholder file "${pf.fileId}" found.',
        );
      }
    }

    return FileGroupMatchPlan(
      group: group,
      matchKind: FileGroupMatchKind.missing,
      detail: 'No matching local file found; will create missing placeholder.',
    );
  }

  Future<({LocalFileCandidate? candidate, bool suppressed})>
      _evaluateLocalFileCandidate(
    BackupFileGroup group,
    PhysicalFileRow pf,
  ) async {
    if (pf.fileSizeBytes != group.fileSizeBytes) {
      return (candidate: null, suppressed: false);
    }
    if (pf.isCueImage != group.isCueGroup) {
      return (candidate: null, suppressed: false);
    }
    if (group.sampleRate > 0 &&
        pf.sampleRate > 0 &&
        pf.sampleRate != group.sampleRate) {
      return (candidate: null, suppressed: false);
    }

    String? fullHash = pf.fullContentHash;
    String? computedInMemoryFullHash;
    if (fullHash == null || fullHash.isEmpty) {
      if (_fileGateway == null) {
        return (candidate: null, suppressed: false);
      }
      final res = await _fileGateway.computeHashes(
        pf.sourceUri,
        expected: ExpectedFileVersion(
          fileSizeBytes: pf.fileSizeBytes,
          mtimeNs: pf.mtimeNs,
        ),
        computeQuickHash: false,
        computeFullHash: true,
      );
      if (!res.exists ||
          res.errorCode != PlatformErrorCode.none ||
          res.fullContentHash == null) {
        return (candidate: null, suppressed: false);
      }
      fullHash = res.fullContentHash;
      computedInMemoryFullHash = fullHash;
    }

    if (fullHash != group.fullContentHash) {
      return (candidate: null, suppressed: false);
    }

    // Load tracks on this physical file + native album status.
    final trackRows = await _db.selectMaps(
      '''
SELECT t.track_id, t.is_cue_track, t.cue_track_no, t.start_frame, t.end_frame,
       t.pregap_start_frame, t.status AS track_status,
       a.status AS album_status
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.file_id = ?
  AND t.status IN ('active', 'removed_from_library');''',
      <Object?>[pf.fileId],
    );
    if (trackRows.isEmpty) {
      return (candidate: null, suppressed: false);
    }

    final trackMap = <String, String>{};
    var anySuppressed = false;
    for (final bTrack in group.tracks) {
      final matching = <Map<String, Object?>>[];
      for (final tr in trackRows) {
        if (_segmentsMatchRaw(
          aIsCue: bTrack.isCueTrack,
          aCueNo: bTrack.cueTrackNo,
          aStart: bTrack.startFrame,
          aEnd: bTrack.endFrame,
          aPregap: bTrack.pregapStartFrame,
          bIsCue: ((tr['is_cue_track'] as int?) ?? 0) != 0,
          bCueNo: (tr['cue_track_no'] as int?) ?? 0,
          bStart: (tr['start_frame'] as int?) ?? 0,
          bEnd: tr['end_frame'] as int?,
          bPregap: tr['pregap_start_frame'] as int?,
        )) {
          matching.add(tr);
        }
      }
      if (matching.length != 1) {
        return (candidate: null, suppressed: false);
      }
      final hit = matching.single;
      if (hit['track_status'] != 'active' || hit['album_status'] != 'active') {
        anySuppressed = true;
      }
      trackMap[bTrack.trackId] = hit['track_id']! as String;
    }

    final cand = LocalFileCandidate(
      fileId: pf.fileId,
      sourceUri: pf.sourceUri,
      revision: pf.revision,
      fileSizeBytes: pf.fileSizeBytes,
      mtimeNs: pf.mtimeNs,
      status: pf.status,
      trackIdMap: Map<String, String>.unmodifiable(trackMap),
      computedFullHash: computedInMemoryFullHash,
    );
    return (candidate: cand, suppressed: anySuppressed);
  }

  Future<FavoriteAlbumMatchPlan> _matchFavoriteAlbumReadOnly(
    BackupFavoriteAlbum bAlbum,
    Map<String, String> resolvedLocalTrackByBackupId,
  ) async {
    final localTrackIds = <String>[];
    for (final anchor in bAlbum.anchorTracks) {
      final localTid = resolvedLocalTrackByBackupId[anchor.trackId];
      if (localTid == null) {
        return FavoriteAlbumMatchPlan(
          backupAlbum: bAlbum,
          isCompleteMatch: false,
          reason: 'One or more anchor tracks are missing or ambiguous.',
        );
      }
      localTrackIds.add(localTid);
    }

    final albumIds = <String>{};
    for (final tid in localTrackIds) {
      final r = await _db.selectSingleOrNullMap(
        '''
SELECT t.native_album_id, a.album_kind, a.status
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.track_id = ? AND t.status = 'active';''',
        <Object?>[tid],
      );
      if (r == null || r['album_kind'] != 'native' || r['status'] != 'active') {
        return FavoriteAlbumMatchPlan(
          backupAlbum: bAlbum,
          isCompleteMatch: false,
          reason: 'Anchor track does not belong to an active native album.',
        );
      }
      albumIds.add(r['native_album_id']! as String);
    }

    if (albumIds.length != 1) {
      return FavoriteAlbumMatchPlan(
        backupAlbum: bAlbum,
        isCompleteMatch: false,
        reason: 'Anchor tracks span multiple distinct native albums.',
      );
    }

    final targetAlbumId = albumIds.single;
    final albumActiveTracks = await _db.selectMaps(
      "SELECT track_id FROM tracks WHERE native_album_id = ? AND status = 'active';",
      <Object?>[targetAlbumId],
    );
    final actualSet = <String>{
      for (final r in albumActiveTracks) r['track_id']! as String,
    };
    final matchedSet = localTrackIds.toSet();
    if (actualSet.length != matchedSet.length ||
        !actualSet.containsAll(matchedSet)) {
      return FavoriteAlbumMatchPlan(
        backupAlbum: bAlbum,
        isCompleteMatch: false,
        reason:
            'Matched tracks are only a partial subset of native album "$targetAlbumId".',
      );
    }

    final favRow = await _db.selectSingleOrNullMap(
      'SELECT 1 FROM album_favorites WHERE album_id = ?;',
      <Object?>[targetAlbumId],
    );

    return FavoriteAlbumMatchPlan(
      backupAlbum: bAlbum,
      isCompleteMatch: true,
      matchedLocalAlbumId: targetAlbumId,
      alreadyFavorited: favRow != null,
    );
  }

  Future<String?> _resolveCompleteNativeAlbumInTx(
    FideluneWriteTx tx,
    BackupFavoriteAlbum bAlbum,
    Map<String, String> backupTrackToLocalTrack,
  ) async {
    final localTrackIds = <String>{};
    for (final anchor in bAlbum.anchorTracks) {
      final localTid = backupTrackToLocalTrack[anchor.trackId];
      if (localTid == null) return null;
      localTrackIds.add(localTid);
    }
    if (localTrackIds.length != bAlbum.anchorTracks.length) return null;

    final albumIds = <String>{};
    for (final tid in localTrackIds) {
      final rows = await tx.select(
        '''
SELECT t.native_album_id, a.album_kind, a.status, pf.status AS pf_status
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE t.track_id = ? AND t.status = 'active';''',
        <Object?>[tid],
      );
      if (rows.isEmpty ||
          rows.first['album_kind'] != 'native' ||
          rows.first['status'] != 'active' ||
          rows.first['pf_status'] != 'active') {
        return null;
      }
      albumIds.add(rows.first['native_album_id']! as String);
    }
    if (albumIds.length != 1) return null;

    final targetAlbumId = albumIds.single;
    final albumTracks = await tx.select(
      "SELECT track_id FROM tracks WHERE native_album_id = ? AND status = 'active';",
      <Object?>[targetAlbumId],
    );
    final actualSet = <String>{
      for (final r in albumTracks) r['track_id']! as String,
    };
    if (actualSet.length == localTrackIds.length &&
        actualSet.containsAll(localTrackIds)) {
      return targetAlbumId;
    }
    return null;
  }

  Future<({Map<String, String> trackIdMap, int createdCount, int reusedCount})>
      _resolveOrCreatePlaceholdersForGroup({
    required FideluneWriteTx tx,
    required BackupFileGroup group,
    required List<BackupTrackRef> neededTracks,
    required int nowMs,
  }) async {
    final trackIdMap = <String, String>{};
    var created = 0;
    var reused = 0;

    // Look for an existing proven `missing_file` placeholder with exact file
    // evidence & compatible type.
    final existingMissingFiles = await tx.select(
      '''
SELECT pf.file_id, pf.sample_rate, pf.is_cue_image, pf.quick_content_hash
FROM physical_files pf
WHERE pf.source_type = 'local'
  AND pf.status = 'missing_file'
  AND pf.file_size_bytes = ?
  AND pf.full_content_hash = ?
ORDER BY pf.created_at_ms ASC, pf.file_id ASC;''',
      <Object?>[group.fileSizeBytes, group.fullContentHash],
    );

    String? targetFileId;
    String? targetAnchorAlbumId;
    List<Map<String, Object?>> existingTracksOnFile = const <Map<String, Object?>>[];

    for (final pf in existingMissingFiles) {
      final isCue = ((pf['is_cue_image'] as int?) ?? 0) != 0;
      final sr = (pf['sample_rate'] as int?) ?? 0;
      final qh = pf['quick_content_hash'] as String?;
      if (isCue != group.isCueGroup) continue;
      if (group.sampleRate > 0 && sr > 0 && sr != group.sampleRate) continue;
      if (qh != null && qh.isNotEmpty && qh != group.quickContentHash) continue;

      final fid = pf['file_id']! as String;
      final tRows = await tx.select(
        '''
SELECT t.track_id, t.native_album_id, t.is_cue_track, t.cue_track_no,
       t.start_frame, t.end_frame, t.pregap_start_frame, a.status AS album_status
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
WHERE t.file_id = ? AND t.status = 'active';''',
        <Object?>[fid],
      );

      // Verify no segment conflict with any existing track on this missing_file.
      var compatible = true;
      for (final needed in neededTracks) {
        for (final ex in tRows) {
          final exact = _segmentsMatchRaw(
            aIsCue: needed.isCueTrack,
            aCueNo: needed.cueTrackNo,
            aStart: needed.startFrame,
            aEnd: needed.endFrame,
            aPregap: needed.pregapStartFrame,
            bIsCue: ((ex['is_cue_track'] as int?) ?? 0) != 0,
            bCueNo: (ex['cue_track_no'] as int?) ?? 0,
            bStart: (ex['start_frame'] as int?) ?? 0,
            bEnd: ex['end_frame'] as int?,
            bPregap: ex['pregap_start_frame'] as int?,
          );
          if (exact) continue;
          if (!needed.isCueTrack) {
            // Ordinary file already has a non-matching track.
            compatible = false;
            break;
          }
          final exStart = (ex['start_frame'] as int?) ?? 0;
          final exEnd = ex['end_frame'] as int?;
          final exCueNo = (ex['cue_track_no'] as int?) ?? 0;
          if (exCueNo == needed.cueTrackNo ||
              (exEnd != null &&
                  needed.endFrame != null &&
                  needed.startFrame < exEnd &&
                  exStart < needed.endFrame!)) {
            compatible = false;
            break;
          }
        }
        if (!compatible) break;
      }

      if (compatible) {
        targetFileId = fid;
        existingTracksOnFile = tRows;
        if (tRows.isNotEmpty) {
          targetAnchorAlbumId = tRows.first['native_album_id']! as String;
        }
        break;
      }
    }

    // Create a brand-new missing_file + restore_anchor native album shell if no
    // compatible placeholder exists.
    if (targetFileId == null) {
      targetFileId = _nextId();
      await tx.insert(
        '''
INSERT INTO physical_files(
  file_id, source_type, source_uri, path_spelling, file_size_bytes, mtime_ns,
  revision, codec, is_lossless, is_dsd, sample_rate, bit_depth, channels,
  total_pcm_frames, duration_ms, quick_hash_algo, quick_content_hash,
  full_content_hash, is_cue_image, status, created_at_ms, updated_at_ms
)
VALUES (
  ?, 'local', ?, ?, ?, 0, 1, 'unreadable', 0, 0, ?, NULL, 0,
  0, 0, ?, ?, ?, ?, 'missing_file', ?, ?
);''',
        <Object?>[
          targetFileId,
          group.relativePath,
          group.relativePath,
          group.fileSizeBytes,
          group.sampleRate,
          kPortableBackupQuickHashAlgo,
          group.quickContentHash,
          group.fullContentHash,
          group.isCueGroup ? 1 : 0,
          nowMs,
          nowMs,
        ],
      );
    }

    if (targetAnchorAlbumId == null) {
      targetAnchorAlbumId = _nextId();
      final repTrack = neededTracks.first;
      final albumTitle = repTrack.albumRaw.isNotEmpty
          ? repTrack.albumRaw
          : SafePathNormalizer.fileStem(group.relativePath);
      final folder = SafePathNormalizer.parentFolder(group.relativePath);
      final originKey = OriginKeyBuilder.restoreAnchor(_nextId());

      await tx.insert(
        '''
INSERT INTO albums(
  album_id, source_type, album_kind, origin_key, folder_rel_path,
  title_raw, title_display, artist_display, status, added_at_ms, updated_at_ms
)
VALUES (?, 'local', 'native', ?, ?, ?, ?, ?, 'restore_anchor', ?, ?);''',
        <Object?>[
          targetAnchorAlbumId,
          originKey,
          folder,
          albumTitle,
          albumTitle,
          repTrack.artistRaw,
          nowMs,
          nowMs,
        ],
      );
    }

    // Insert or reuse each needed track segment on targetFileId.
    for (final tr in neededTracks) {
      final existingHit = existingTracksOnFile.firstWhereOrNull(
        (ex) => _segmentsMatchRaw(
          aIsCue: tr.isCueTrack,
          aCueNo: tr.cueTrackNo,
          aStart: tr.startFrame,
          aEnd: tr.endFrame,
          aPregap: tr.pregapStartFrame,
          bIsCue: ((ex['is_cue_track'] as int?) ?? 0) != 0,
          bCueNo: (ex['cue_track_no'] as int?) ?? 0,
          bStart: (ex['start_frame'] as int?) ?? 0,
          bEnd: ex['end_frame'] as int?,
          bPregap: ex['pregap_start_frame'] as int?,
        ),
      );
      if (existingHit != null) {
        trackIdMap[tr.trackId] = existingHit['track_id']! as String;
        reused++;
        continue;
      }

      final newTrackId = _nextId();
      await tx.insert(
        '''
INSERT INTO tracks(
  track_id, file_id, native_album_id, is_cue_track, cue_track_no,
  start_frame, end_frame, pregap_start_frame,
  title_raw, artist_raw, album_raw, disc_number, track_number, duration_ms,
  audio_badge, status, added_at_ms, updated_at_ms
)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, 'none', 'active', ?, ?);''',
        <Object?>[
          newTrackId,
          targetFileId,
          targetAnchorAlbumId,
          tr.isCueTrack ? 1 : 0,
          tr.cueTrackNo,
          tr.startFrame,
          tr.endFrame,
          tr.pregapStartFrame,
          tr.titleRaw,
          tr.artistRaw,
          tr.albumRaw,
          tr.isCueTrack ? tr.cueTrackNo : 0,
          tr.durationMs,
          nowMs,
          nowMs,
        ],
      );
      trackIdMap[tr.trackId] = newTrackId;
      created++;
    }

    return (
      trackIdMap: trackIdMap,
      createdCount: created,
      reusedCount: reused,
    );
  }

  Future<void> _upsertPlaylistSearchDoc(
    FideluneWriteTx tx,
    String playlistId,
    String playlistName,
  ) async {
    await tx.execute(
      '''
INSERT INTO search_docs_meta(
  entity_type, entity_id, source_type, title_norm, subtitle_norm, extra_norm
)
VALUES ('playlist', ?, 'local', ?, '', '')
ON CONFLICT(entity_type, entity_id) DO UPDATE SET
  title_norm = excluded.title_norm;''',
      <Object?>[playlistId, normalizeName(playlistName)],
    );
  }

  static bool _segmentsMatchRaw({
    required bool aIsCue,
    required int aCueNo,
    required int aStart,
    required int? aEnd,
    required int? aPregap,
    required bool bIsCue,
    required int bCueNo,
    required int bStart,
    required int? bEnd,
    required int? bPregap,
  }) {
    if (aIsCue != bIsCue) return false;
    if (!aIsCue) {
      if (aCueNo != 0 || bCueNo != 0 || aStart != 0 || bStart != 0) {
        return false;
      }
      if (aPregap != null || bPregap != null) return false;
      if (aEnd != null && bEnd != null) {
        return aEnd == bEnd;
      }
      return true;
    }
    return aCueNo == bCueNo &&
        aStart == bStart &&
        aEnd == bEnd &&
        aPregap == bPregap;
  }

  static String _reqNonEmptyString(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is! String || v.trim().isEmpty) {
      throw FormatException('Required non-empty string field "$key" is missing.');
    }
    return v;
  }

  static String _reqString(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is! String) {
      throw FormatException('Required string field "$key" is missing.');
    }
    return v;
  }

  static int _reqInt(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is! int) {
      throw FormatException('Required integer field "$key" is missing.');
    }
    return v;
  }
}

class _RestoreAbortSignal implements Exception {
  const _RestoreAbortSignal(this.result);

  final BackupRestoreResult result;
}

const String _kTrackFileSelectColumns = '''
  t.track_id            AS t_track_id,
  t.file_id             AS t_file_id,
  t.native_album_id     AS t_native_album_id,
  t.is_cue_track        AS t_is_cue_track,
  t.cue_track_no        AS t_cue_track_no,
  t.start_frame         AS t_start_frame,
  t.end_frame           AS t_end_frame,
  t.pregap_start_frame  AS t_pregap_start_frame,
  t.title_raw           AS t_title_raw,
  t.artist_raw          AS t_artist_raw,
  t.album_raw           AS t_album_raw,
  t.album_artist_raw    AS t_album_artist_raw,
  t.composer_raw        AS t_composer_raw,
  t.genre_raw           AS t_genre_raw,
  t.year                AS t_year,
  t.disc_number         AS t_disc_number,
  t.disc_total          AS t_disc_total,
  t.track_number        AS t_track_number,
  t.track_total         AS t_track_total,
  t.duration_ms         AS t_duration_ms,
  t.audio_badge         AS t_audio_badge,
  t.artwork_sha256      AS t_artwork_sha256,
  t.has_embedded_lyrics AS t_has_embedded_lyrics,
  t.raw_tags_json       AS t_raw_tags_json,
  t.favorite_rev        AS t_favorite_rev,
  t.has_ever_played     AS t_has_ever_played,
  t.has_completed_80pct AS t_has_completed_80pct,
  t.play_count          AS t_play_count,
  t.first_played_at_ms  AS t_first_played_at_ms,
  t.last_played_at_ms   AS t_last_played_at_ms,
  t.status              AS t_status,
  t.added_at_ms         AS t_added_at_ms,
  t.updated_at_ms       AS t_updated_at_ms,
  pf.file_id            AS pf_file_id,
  pf.source_type        AS pf_source_type,
  pf.source_uri         AS pf_source_uri,
  pf.path_spelling      AS pf_path_spelling,
  pf.file_size_bytes    AS pf_file_size_bytes,
  pf.mtime_ns           AS pf_mtime_ns,
  pf.revision           AS pf_revision,
  pf.volume_key         AS pf_volume_key,
  pf.identity_session   AS pf_identity_session,
  pf.fs_resource_id     AS pf_fs_resource_id,
  pf.document_id        AS pf_document_id,
  pf.generation_id      AS pf_generation_id,
  pf.file_protection    AS pf_file_protection,
  pf.codec              AS pf_codec,
  pf.is_lossless        AS pf_is_lossless,
  pf.is_dsd             AS pf_is_dsd,
  pf.sample_rate        AS pf_sample_rate,
  pf.bit_depth          AS pf_bit_depth,
  pf.channels           AS pf_channels,
  pf.bitrate_kbps       AS pf_bitrate_kbps,
  pf.total_pcm_frames   AS pf_total_pcm_frames,
  pf.duration_ms        AS pf_duration_ms,
  pf.quick_hash_algo    AS pf_quick_hash_algo,
  pf.quick_content_hash AS pf_quick_content_hash,
  pf.full_content_hash  AS pf_full_content_hash,
  pf.audio_digest_v1    AS pf_audio_digest_v1,
  pf.artwork_sha256     AS pf_artwork_sha256,
  pf.is_cue_image       AS pf_is_cue_image,
  pf.cue_relative_path  AS pf_cue_relative_path,
  pf.cue_sha256         AS pf_cue_sha256,
  pf.cue_size_bytes     AS pf_cue_size_bytes,
  pf.cue_mtime_ns       AS pf_cue_mtime_ns,
  pf.status             AS pf_status,
  pf.created_at_ms      AS pf_created_at_ms,
  pf.updated_at_ms      AS pf_updated_at_ms
''';
