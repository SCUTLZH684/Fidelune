import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;
import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../identity/path_and_identity.dart';

/// Result of decoding raw text bytes via [CharsetDecoderService].
///
/// Explicitly distinguishes an empty file ([isEmpty] == true, [isSuccess] == true)
/// from an unreadable / unsupported encoding failure ([hasError] == true,
/// [text] == null).
@immutable
class DecodedTextResult {
  const DecodedTextResult({
    required this.text,
    required this.detectedEncoding,
    this.error,
    this.isEmpty = false,
  });

  const DecodedTextResult.empty({String detectedEncoding = 'utf-8'})
      : text = '',
        detectedEncoding = detectedEncoding,
        error = null,
        isEmpty = true;

  const DecodedTextResult.failure({
    required String error,
    String? detectedEncoding,
  })  : text = null,
        detectedEncoding = detectedEncoding,
        error = error,
        isEmpty = false;

  /// Decoded text on success, or `null` when decoding failed.
  final String? text;

  /// Canonical lowercase encoding identifier (e.g. `utf-8`, `utf-8-bom`,
  /// `utf-16le`, `gb18030`, `gbk`, `shift_jis`, `euc-jp`, `euc-kr`,
  /// `windows-1252`, `iso-8859-1`), or `null` if undecodable.
  final String? detectedEncoding;

  /// Human-readable diagnostic when decoding failed; `null` on success.
  final String? error;

  /// True when the input contained zero text characters (empty file or BOM only).
  final bool isEmpty;

  bool get isSuccess => error == null && text != null;

  bool get hasError => error != null;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DecodedTextResult &&
            text == other.text &&
            detectedEncoding == other.detectedEncoding &&
            error == other.error &&
            isEmpty == other.isEmpty;
  }

  @override
  int get hashCode => Object.hash(text, detectedEncoding, error, isEmpty);

  @override
  String toString() => isSuccess
      ? 'DecodedTextResult(ok, encoding=$detectedEncoding, empty=$isEmpty, len=${text!.length})'
      : 'DecodedTextResult(error="$error", encoding=$detectedEncoding)';
}

/// Pure-Dart text decoder implementing Fidelune's §7 & UX spec decoding chain:
/// 1. Empty byte check (returns empty success, distinct from decode failure)
/// 2. Explicit BOM detection: UTF-32BE, UTF-32LE, UTF-8, UTF-16BE, UTF-16LE
/// 3. BOM-less UTF-16LE/BE detection when alternating NUL bytes are present
/// 4. Strict UTF-8 (rejecting binary control bytes)
/// 5. Optional `uchardet` hint (honored when strict decode succeeds)
/// 6. Deterministic multi-byte CJK & Western fallback using `package:charset`
///    2.0.1 (`gbk`, `shiftJis`, `eucJp`, `eucKr`, `windows1252`, `latin1`) plus
///    full 4-byte GB18030 decoding (BMP + supplementary planes `U+10000..U+10FFFF`)
abstract final class CharsetDecoderService {
  static const int _kReplacementChar = 0xFFFD;

  /// Decodes raw [bytes] into Unicode text, optionally guided by a
  /// [uchardetHint] (e.g. `'GB18030'`, `'Shift_JIS'`, `'UTF-8'`, `'Windows-1252'`).
  static DecodedTextResult decode(
    Uint8List bytes, {
    String? uchardetHint,
    double? uchardetConfidence,
  }) {
    if (bytes.isEmpty) {
      return const DecodedTextResult.empty();
    }

    // 1. BOM detection (4-byte UTF-32 BOMs must be checked before 2-byte UTF-16).
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0xFE &&
        bytes[3] == 0xFF) {
      return _decodeStrictUtf32(bytes, start: 4, bigEndian: true, hasBom: true);
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xFE &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00) {
      return _decodeStrictUtf32(
        bytes,
        start: 4,
        bigEndian: false,
        hasBom: true,
      );
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      if (bytes.length == 3) {
        return const DecodedTextResult.empty(detectedEncoding: 'utf-8-bom');
      }
      final slice = Uint8List.sublistView(bytes, 3);
      try {
        final decoded = utf8.decode(slice, allowMalformed: false);
        if (_containsDisallowedControlChars(decoded)) {
          return const DecodedTextResult.failure(
            error: 'UTF-8 BOM file contains binary control bytes.',
            detectedEncoding: 'utf-8-bom',
          );
        }
        return DecodedTextResult(
          text: decoded,
          detectedEncoding: 'utf-8-bom',
          isEmpty: decoded.isEmpty,
        );
      } on FormatException catch (e) {
        return DecodedTextResult.failure(
          error: 'Malformed UTF-8 byte sequence after BOM: ${e.message}',
          detectedEncoding: 'utf-8-bom',
        );
      }
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeStrictUtf16(bytes, start: 2, bigEndian: true, hasBom: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeStrictUtf16(
        bytes,
        start: 2,
        bigEndian: false,
        hasBom: true,
      );
    }

    // 2. Check for BOM-less UTF-16LE / UTF-16BE when NUL bytes appear.
    final hasNul = bytes.contains(0x00);
    if (hasNul) {
      final bomlessUtf16 = _tryDecodeBomlessUtf16(bytes);
      if (bomlessUtf16 != null) {
        return bomlessUtf16;
      }
      if (uchardetHint != null && uchardetHint.trim().isNotEmpty) {
        final canonical = _canonicalizeEncodingName(uchardetHint);
        if (canonical != null &&
            (canonical == 'utf-16le' ||
                canonical == 'utf-16be' ||
                canonical == 'utf-32le' ||
                canonical == 'utf-32be')) {
          final hinted = _tryDecodeByName(bytes, canonical);
          if (hinted != null && hinted.isSuccess) {
            return hinted;
          }
        }
      }
      return const DecodedTextResult.failure(
        error: 'Binary NUL bytes detected; input is not valid readable text.',
      );
    }

    // 3. Strict UTF-8 (fastest and authoritative for ASCII & UTF-8 without BOM).
    try {
      final decoded = utf8.decode(bytes, allowMalformed: false);
      if (!_containsDisallowedControlChars(decoded)) {
        return DecodedTextResult(
          text: decoded,
          detectedEncoding: 'utf-8',
          isEmpty: decoded.isEmpty,
        );
      }
    } on FormatException {
      // Fall through to uchardet hint and legacy encodings.
    }

    // 4. Honor uchardet hint if provided and valid.
    if (uchardetHint != null && uchardetHint.trim().isNotEmpty) {
      final canonical = _canonicalizeEncodingName(uchardetHint);
      if (canonical != null) {
        final hinted = _tryDecodeByName(bytes, canonical);
        if (hinted != null &&
            hinted.isSuccess &&
            !_containsDisallowedControlChars(hinted.text!)) {
          return hinted;
        }
      }
    }

    // 5. Evaluate strict CJK multi-byte candidates and score by script affinity
    //    so overlapping Shift_JIS / GBK / EUC-JP / EUC-KR byte ranges resolve
    //    accurately even when no uchardet hint is available.
    final cjkCandidates = <({DecodedTextResult result, int score})>[];

    final gbResult = _tryDecodeGb18030(bytes);
    if (gbResult != null && !_containsDisallowedControlChars(gbResult.text!)) {
      cjkCandidates.add(
        (result: gbResult, score: _scoreDecodedText(gbResult.text!, 'gb18030')),
      );
    }

    final sjisResult = _tryDecodeShiftJis(bytes);
    if (sjisResult != null &&
        !_containsDisallowedControlChars(sjisResult.text!)) {
      cjkCandidates.add(
        (
          result: sjisResult,
          score: _scoreDecodedText(sjisResult.text!, 'shift_jis'),
        ),
      );
    }

    final eucJpResult = _tryDecodeEucJp(bytes);
    if (eucJpResult != null &&
        !_containsDisallowedControlChars(eucJpResult.text!)) {
      cjkCandidates.add(
        (
          result: eucJpResult,
          score: _scoreDecodedText(eucJpResult.text!, 'euc-jp'),
        ),
      );
    }

    final eucKrResult = _tryDecodeEucKr(bytes);
    if (eucKrResult != null &&
        !_containsDisallowedControlChars(eucKrResult.text!)) {
      cjkCandidates.add(
        (
          result: eucKrResult,
          score: _scoreDecodedText(eucKrResult.text!, 'euc-kr'),
        ),
      );
    }

    if (cjkCandidates.isNotEmpty) {
      cjkCandidates.sort((a, b) => b.score.compareTo(a.score));
      return cjkCandidates.first.result;
    }

    // 6. Western single-byte strict fallback: Windows-1252, then ISO-8859-1.
    final win1252 = _tryDecodeWindows1252(bytes);
    if (win1252 != null) {
      return win1252;
    }

    final isoLatin1 = _tryDecodeStrictLatin1(bytes);
    if (isoLatin1 != null) {
      return isoLatin1;
    }

    final hintNote = uchardetHint != null && uchardetHint.trim().isNotEmpty
        ? ' (hint="$uchardetHint")'
        : '';
    return DecodedTextResult.failure(
      error:
          'Unable to decode text bytes with any supported character encoding$hintNote.',
    );
  }

  /// Strict GB18030 decoder supporting 1-byte ASCII, 2-byte GBK (via
  /// `package:charset` 2.0.1), and full 4-byte GB18030 (all 39,420 BMP points
  /// + all 1,048,576 supplementary-plane points `U+10000..U+10FFFF`).
  static String decodeGb18030Strict(Uint8List bytes) {
    final decoded = _decodeGb18030Internal(bytes);
    if (decoded == null) {
      throw const FormatException('Invalid GB18030 byte sequence.');
    }
    return decoded.text;
  }

  static DecodedTextResult? _tryDecodeByName(
    Uint8List bytes,
    String canonicalName,
  ) {
    switch (canonicalName) {
      case 'utf-8':
        try {
          final text = utf8.decode(bytes, allowMalformed: false);
          return DecodedTextResult(
            text: text,
            detectedEncoding: 'utf-8',
            isEmpty: text.isEmpty,
          );
        } on FormatException {
          return null;
        }
      case 'utf-16le':
        return _decodeStrictUtf16(
          bytes,
          start: 0,
          bigEndian: false,
          hasBom: false,
        );
      case 'utf-16be':
        return _decodeStrictUtf16(
          bytes,
          start: 0,
          bigEndian: true,
          hasBom: false,
        );
      case 'utf-32le':
        return _decodeStrictUtf32(
          bytes,
          start: 0,
          bigEndian: false,
          hasBom: false,
        );
      case 'utf-32be':
        return _decodeStrictUtf32(
          bytes,
          start: 0,
          bigEndian: true,
          hasBom: false,
        );
      case 'gb18030':
        final r = _decodeGb18030Internal(bytes);
        if (r == null) {
          return null;
        }
        return DecodedTextResult(
          text: r.text,
          detectedEncoding: 'gb18030',
          isEmpty: r.text.isEmpty,
        );
      case 'gbk':
        final r = _decodeGb18030Internal(bytes);
        if (r == null) {
          return null;
        }
        return DecodedTextResult(
          text: r.text,
          detectedEncoding: r.usedFourByte ? 'gb18030' : 'gbk',
          isEmpty: r.text.isEmpty,
        );
      case 'shift_jis':
        return _tryDecodeShiftJis(bytes);
      case 'euc-jp':
        return _tryDecodeEucJp(bytes);
      case 'euc-kr':
        return _tryDecodeEucKr(bytes);
      case 'windows-1252':
        return _tryDecodeWindows1252(bytes);
      case 'iso-8859-1':
        return _tryDecodeStrictLatin1(bytes);
      default:
        final codec = cs.Charset.getByName(canonicalName);
        if (codec == null) {
          return null;
        }
        if (_hasDisallowedRawControlBytes(bytes)) {
          return null;
        }
        try {
          final text = codec.decode(bytes);
          if (text.contains('\uFFFD') || _containsDisallowedControlChars(text)) {
            return null;
          }
          return DecodedTextResult(
            text: text,
            detectedEncoding: canonicalName,
            isEmpty: text.isEmpty,
          );
        } on Object {
          return null;
        }
    }
  }

  static String? _canonicalizeEncodingName(String raw) {
    final norm = raw.trim().toLowerCase().replaceAll('_', '-');
    switch (norm) {
      case 'utf-8':
      case 'utf8':
      case 'ascii':
      case 'us-ascii':
        return 'utf-8';
      case 'utf-16le':
      case 'utf16le':
        return 'utf-16le';
      case 'utf-16be':
      case 'utf16be':
        return 'utf-16be';
      case 'utf-32le':
      case 'utf32le':
        return 'utf-32le';
      case 'utf-32be':
      case 'utf32be':
        return 'utf-32be';
      case 'gb18030':
      case 'gb-18030':
        return 'gb18030';
      case 'gbk':
      case 'gb2312':
      case 'gb-2312':
      case 'cp936':
      case 'ms936':
      case 'windows-936':
        return 'gbk';
      case 'shift-jis':
      case 'shiftjis':
      case 'sjis':
      case 'cp932':
      case 'ms932':
      case 'windows-31j':
        return 'shift_jis';
      case 'euc-jp':
      case 'eucjp':
        return 'euc-jp';
      case 'euc-kr':
      case 'euckr':
      case 'cp949':
      case 'ms949':
      case 'windows-949':
      case 'ks-c-5601-1987':
        return 'euc-kr';
      case 'windows-1252':
      case 'cp1252':
      case 'win1252':
        return 'windows-1252';
      case 'iso-8859-1':
      case 'latin1':
      case 'latin-1':
        return 'iso-8859-1';
      default:
        return norm.isEmpty ? null : norm;
    }
  }

  static DecodedTextResult _decodeStrictUtf16(
    Uint8List bytes, {
    required int start,
    required bool bigEndian,
    required bool hasBom,
  }) {
    final label = bigEndian ? 'utf-16be' : 'utf-16le';
    final remaining = bytes.length - start;
    if (remaining == 0) {
      return DecodedTextResult.empty(detectedEncoding: label);
    }
    if (remaining.isOdd) {
      return DecodedTextResult.failure(
        error: 'Odd byte count for $label stream.',
        detectedEncoding: label,
      );
    }
    final units = Uint16List(remaining ~/ 2);
    for (var i = 0; i < units.length; i++) {
      final b0 = bytes[start + i * 2];
      final b1 = bytes[start + i * 2 + 1];
      units[i] = bigEndian ? ((b0 << 8) | b1) : (b0 | (b1 << 8));
    }

    // Validate UTF-16 surrogate pairing strictly.
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (u >= 0xD800 && u <= 0xDBFF) {
        if (i + 1 >= units.length) {
          return DecodedTextResult.failure(
            error: 'Dangling high surrogate in $label stream.',
            detectedEncoding: label,
          );
        }
        final low = units[i + 1];
        if (low < 0xDC00 || low > 0xDFFF) {
          return DecodedTextResult.failure(
            error: 'Invalid surrogate pair in $label stream.',
            detectedEncoding: label,
          );
        }
        i++;
      } else if (u >= 0xDC00 && u <= 0xDFFF) {
        return DecodedTextResult.failure(
          error: 'Unpaired low surrogate in $label stream.',
          detectedEncoding: label,
        );
      }
    }

    final text = String.fromCharCodes(units);
    if (!hasBom && _containsDisallowedControlChars(text)) {
      return DecodedTextResult.failure(
        error: 'Decoded $label contains disallowed binary control characters.',
        detectedEncoding: label,
      );
    }
    return DecodedTextResult(
      text: text,
      detectedEncoding: label,
      isEmpty: text.isEmpty,
    );
  }

  static DecodedTextResult _decodeStrictUtf32(
    Uint8List bytes, {
    required int start,
    required bool bigEndian,
    required bool hasBom,
  }) {
    final label = bigEndian ? 'utf-32be' : 'utf-32le';
    final remaining = bytes.length - start;
    if (remaining == 0) {
      return DecodedTextResult.empty(detectedEncoding: label);
    }
    if (remaining % 4 != 0) {
      return DecodedTextResult.failure(
        error: 'Byte length is not a multiple of 4 for $label stream.',
        detectedEncoding: label,
      );
    }
    final runes = <int>[];
    for (var pos = start; pos < bytes.length; pos += 4) {
      final cp = bigEndian
          ? ((bytes[pos] << 24) |
              (bytes[pos + 1] << 16) |
              (bytes[pos + 2] << 8) |
              bytes[pos + 3])
          : (bytes[pos] |
              (bytes[pos + 1] << 8) |
              (bytes[pos + 2] << 16) |
              (bytes[pos + 3] << 24));
      if (cp < 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
        return DecodedTextResult.failure(
          error: 'Invalid Unicode scalar value 0x${cp.toRadixString(16)} in $label.',
          detectedEncoding: label,
        );
      }
      runes.add(cp);
    }
    final text = String.fromCharCodes(runes);
    if (!hasBom && _containsDisallowedControlChars(text)) {
      return DecodedTextResult.failure(
        error: 'Decoded $label contains disallowed binary control characters.',
        detectedEncoding: label,
      );
    }
    return DecodedTextResult(
      text: text,
      detectedEncoding: label,
      isEmpty: text.isEmpty,
    );
  }

  static DecodedTextResult? _tryDecodeBomlessUtf16(Uint8List bytes) {
    if (bytes.length < 4 || bytes.length.isOdd) {
      return null;
    }
    var evenZeros = 0;
    var oddZeros = 0;
    final samplePairs = bytes.length ~/ 2;
    for (var i = 0; i < samplePairs; i++) {
      if (bytes[i * 2] == 0) {
        evenZeros++;
      }
      if (bytes[i * 2 + 1] == 0) {
        oddZeros++;
      }
    }
    // Strong alternating-zero pattern indicates BOM-less UTF-16 ASCII/BMP text.
    if (oddZeros >= samplePairs * 0.4 && evenZeros == 0) {
      final le = _decodeStrictUtf16(
        bytes,
        start: 0,
        bigEndian: false,
        hasBom: false,
      );
      if (le.isSuccess) {
        return le;
      }
    }
    if (evenZeros >= samplePairs * 0.4 && oddZeros == 0) {
      final be = _decodeStrictUtf16(
        bytes,
        start: 0,
        bigEndian: true,
        hasBom: false,
      );
      if (be.isSuccess) {
        return be;
      }
    }
    return null;
  }

  static DecodedTextResult? _tryDecodeGb18030(Uint8List bytes) {
    final decoded = _decodeGb18030Internal(bytes);
    if (decoded == null) {
      return null;
    }
    return DecodedTextResult(
      text: decoded.text,
      detectedEncoding: decoded.usedFourByte ? 'gb18030' : 'gbk',
      isEmpty: decoded.text.isEmpty,
    );
  }

  static ({String text, bool usedFourByte})? _decodeGb18030Internal(
    Uint8List bytes,
  ) {
    final out = StringBuffer();
    var usedFourByte = false;
    var i = 0;
    while (i < bytes.length) {
      final b1 = bytes[i];
      if (b1 <= 0x7F) {
        if (_isDisallowedAsciiControl(b1)) {
          return null;
        }
        out.writeCharCode(b1);
        i++;
        continue;
      }
      if (b1 < 0x81 || b1 > 0xFE) {
        return null;
      }
      if (i + 1 >= bytes.length) {
        return null;
      }
      final b2 = bytes[i + 1];
      if (b2 >= 0x30 && b2 <= 0x39) {
        // 4-byte GB18030 sequence: [0x81..0xFE][0x30..0x39][0x81..0xFE][0x30..0x39]
        if (i + 3 >= bytes.length) {
          return null;
        }
        final b3 = bytes[i + 2];
        final b4 = bytes[i + 3];
        if (b3 < 0x81 || b3 > 0xFE || b4 < 0x30 || b4 > 0x39) {
          return null;
        }
        final cp = _gb18030FourByteToCodePoint(b1, b2, b3, b4);
        if (cp == null) {
          return null;
        }
        out.writeCharCode(cp);
        usedFourByte = true;
        i += 4;
      } else if ((b2 >= 0x40 && b2 <= 0x7E) || (b2 >= 0x80 && b2 <= 0xFE)) {
        // 2-byte GBK sequence delegated to package:charset's verified GBK table.
        try {
          final ch = cs.gbk.decode(<int>[b1, b2], allowMalformed: false);
          if (ch.isEmpty || ch.contains('\uFFFD')) {
            return null;
          }
          out.write(ch);
        } on Object {
          return null;
        }
        i += 2;
      } else {
        return null;
      }
    }
    return (text: out.toString(), usedFourByte: usedFourByte);
  }

  static int? _gb18030FourByteToCodePoint(int b1, int b2, int b3, int b4) {
    final pointer =
        (((b1 - 0x81) * 10 + (b2 - 0x30)) * 126 + (b3 - 0x81)) * 10 +
            (b4 - 0x30);
    // Supplementary planes U+10000..U+10FFFF (exact linear range).
    if (pointer >= 189000 && pointer <= 1237575) {
      return 0x10000 + (pointer - 189000);
    }
    // BMP 4-byte range 0..39419 (binary search over verified GB18030-2005 ranges).
    if (pointer >= 0 && pointer <= 39419) {
      var lo = 0;
      var hi = (_kGb18030BmpRanges.length ~/ 2) - 1;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        final basePtr = _kGb18030BmpRanges[mid * 2];
        if (basePtr <= pointer) {
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      if (hi < 0) {
        return null;
      }
      final basePtr = _kGb18030BmpRanges[hi * 2];
      final baseCp = _kGb18030BmpRanges[hi * 2 + 1];
      final cp = baseCp + (pointer - basePtr);
      if (cp < 0 || cp > 0xFFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
        return null;
      }
      return cp;
    }
    return null;
  }

  static DecodedTextResult? _tryDecodeShiftJis(Uint8List bytes) {
    // Pre-validate Shift_JIS byte boundaries so package:charset's ShiftJISDecoder
    // cannot throw a RangeError on truncated lead bytes.
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b <= 0x7F) {
        if (_isDisallowedAsciiControl(b)) {
          return null;
        }
        i++;
      } else if (b >= 0xA1 && b <= 0xDF) {
        i++;
      } else if ((b >= 0x81 && b <= 0x9F) || (b >= 0xE0 && b <= 0xEF)) {
        if (i + 1 >= bytes.length) {
          return null;
        }
        final b2 = bytes[i + 1];
        if (b2 < 0x40 || b2 == 0x7F || b2 > 0xFC) {
          return null;
        }
        i += 2;
      } else {
        return null;
      }
    }
    try {
      final text = cs.shiftJis.decode(bytes);
      if (text.contains('\uFFFD')) {
        return null;
      }
      return DecodedTextResult(
        text: text,
        detectedEncoding: 'shift_jis',
        isEmpty: text.isEmpty,
      );
    } on Object {
      return null;
    }
  }

  static DecodedTextResult? _tryDecodeEucJp(Uint8List bytes) {
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b <= 0x7E) {
        if (_isDisallowedAsciiControl(b)) {
          return null;
        }
        i++;
      } else if (b == 0x8E) {
        if (i + 1 >= bytes.length) {
          return null;
        }
        final b2 = bytes[i + 1];
        if (b2 < 0xA1 || b2 > 0xDF) {
          return null;
        }
        i += 2;
      } else if (b == 0x8F) {
        if (i + 2 >= bytes.length) {
          return null;
        }
        final b2 = bytes[i + 1];
        final b3 = bytes[i + 2];
        if (b2 < 0xA1 || b2 > 0xFE || b3 < 0xA1 || b3 > 0xFE) {
          return null;
        }
        i += 3;
      } else if (b >= 0xA1 && b <= 0xFE) {
        if (i + 1 >= bytes.length) {
          return null;
        }
        final b2 = bytes[i + 1];
        if (b2 < 0xA1 || b2 > 0xFE) {
          return null;
        }
        i += 2;
      } else {
        return null;
      }
    }
    try {
      // Note: in charset 2.0.1 EucJPDecoder(true) throws FormatException on
      // unknown sequences instead of pushing U+FFFD into a UTF-8 byte buffer.
      final text = const cs.EucJPDecoder(true).convert(bytes);
      if (text.contains('\uFFFD')) {
        return null;
      }
      return DecodedTextResult(
        text: text,
        detectedEncoding: 'euc-jp',
        isEmpty: text.isEmpty,
      );
    } on Object {
      return null;
    }
  }

  static DecodedTextResult? _tryDecodeEucKr(Uint8List bytes) {
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b <= 0x7F) {
        if (_isDisallowedAsciiControl(b)) {
          return null;
        }
        i++;
      } else if (b >= 0x81 && b <= 0xFE) {
        if (i + 1 >= bytes.length) {
          return null;
        }
        final b2 = bytes[i + 1];
        if (b2 < 0x41 || b2 > 0xFE) {
          return null;
        }
        i += 2;
      } else {
        return null;
      }
    }
    try {
      final text = const cs.EucKRCodec(false).decode(bytes);
      if (text.contains('\uFFFD')) {
        return null;
      }
      return DecodedTextResult(
        text: text,
        detectedEncoding: 'euc-kr',
        isEmpty: text.isEmpty,
      );
    } on Object {
      return null;
    }
  }

  static DecodedTextResult? _tryDecodeWindows1252(Uint8List bytes) {
    for (final b in bytes) {
      if (_isDisallowedAsciiControl(b)) {
        return null;
      }
      // Undefined slots in Windows-1252.
      if (b == 0x81 || b == 0x8D || b == 0x8F || b == 0x90 || b == 0x9D) {
        return null;
      }
    }
    try {
      final text = cs.windows1252.decode(bytes);
      if (text.contains('\uFFFD')) {
        return null;
      }
      return DecodedTextResult(
        text: text,
        detectedEncoding: 'windows-1252',
        isEmpty: text.isEmpty,
      );
    } on Object {
      return null;
    }
  }

  static DecodedTextResult? _tryDecodeStrictLatin1(Uint8List bytes) {
    for (final b in bytes) {
      if (_isDisallowedAsciiControl(b)) {
        return null;
      }
      // Reject non-printable C1 control bytes in strict ISO-8859-1.
      if (b >= 0x80 && b <= 0x9F) {
        return null;
      }
    }
    final text = latin1.decode(bytes);
    return DecodedTextResult(
      text: text,
      detectedEncoding: 'iso-8859-1',
      isEmpty: text.isEmpty,
    );
  }

  static bool _isDisallowedAsciiControl(int b) {
    if (b >= 0x20 && b != 0x7F) {
      return false;
    }
    // Allow TAB, LF, VT, FF, CR.
    return b != 0x09 && b != 0x0A && b != 0x0B && b != 0x0C && b != 0x0D;
  }

  static bool _hasDisallowedRawControlBytes(Uint8List bytes) {
    for (final b in bytes) {
      if (_isDisallowedAsciiControl(b)) {
        return true;
      }
    }
    return false;
  }

  static bool _containsDisallowedControlChars(String text) {
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (c == _kReplacementChar) {
        return true;
      }
      if (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0B && c != 0x0C && c != 0x0D) {
        return true;
      }
      if (c == 0x7F) {
        return true;
      }
    }
    return false;
  }

  /// Heuristic script-affinity scorer used ONLY to disambiguate when multiple
  /// legacy CJK decoders accept the same byte sequence without a `uchardet` hint.
  static int _scoreDecodedText(String text, String encoding) {
    var score = 0;
    var kanaCount = 0;
    var hangulCount = 0;
    var cjkCount = 0;
    var halfwidthKatakana = 0;
    var puaOrWeird = 0;

    for (final r in text.runes) {
      if ((r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30FA)) {
        kanaCount++;
      } else if (r >= 0xAC00 && r <= 0xD7A3) {
        hangulCount++;
      } else if (r >= 0x4E00 && r <= 0x9FFF) {
        cjkCount++;
      } else if (r >= 0xFF61 && r <= 0xFF9F) {
        halfwidthKatakana++;
      } else if ((r >= 0xE000 && r <= 0xF8FF) || (r >= 0x0080 && r <= 0x009F)) {
        puaOrWeird++;
      } else if (r == 0x3000 ||
          r == 0x3001 ||
          r == 0x3002 ||
          r == 0xFF0C ||
          r == 0xFF01 ||
          r == 0xFF1F ||
          r == 0x300A ||
          r == 0x300B ||
          r == 0x300C ||
          r == 0x300D) {
        score += 4;
      }
    }

    if (encoding == 'shift_jis' || encoding == 'euc-jp') {
      score += kanaCount * 10 + cjkCount * 2 - halfwidthKatakana * 4 - puaOrWeird * 10;
    } else if (encoding == 'euc-kr') {
      score += hangulCount * 10 + cjkCount * 1 - puaOrWeird * 10;
    } else {
      // GBK / GB18030: reward CJK ideographs, slightly prefer GBK on tie over
      // Japanese/Korean when no Kana or Hangul appear.
      score += cjkCount * 3 + kanaCount * 2 - puaOrWeird * 10 + 1;
    }
    return score;
  }
}

/// A single lyric line, optionally timed (LRC) and optionally accompanied by
/// translation lines sharing the same timestamp.
@immutable
class LyricLine {
  const LyricLine({
    this.timestampMs,
    required this.text,
    this.translations = const <String>[],
  });

  /// Effective millisecond timestamp (after `[offset:]` adjustment), or `null`
  /// for unsynced plain-text lyrics.
  final int? timestampMs;

  /// Primary lyric text for this line.
  final String text;

  /// Optional secondary/translation lines sharing the same [timestampMs].
  final List<String> translations;

  bool get isTimed => timestampMs != null;

  static const _listEq = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricLine &&
            timestampMs == other.timestampMs &&
            text == other.text &&
            _listEq.equals(translations, other.translations);
  }

  @override
  int get hashCode =>
      Object.hash(timestampMs, text, _listEq.hash(translations));

  @override
  String toString() =>
      'LyricLine(ts=$timestampMs, text="$text"${translations.isEmpty ? '' : ', translations=$translations'})';
}

/// Parsed LRC or plain-text lyrics document.
@immutable
class ParsedLyrics {
  const ParsedLyrics({
    required this.isSynced,
    required this.lines,
    this.metadata = const <String, String>{},
    this.offsetMs = 0,
    this.detectedEncoding,
  });

  const ParsedLyrics.empty({String? detectedEncoding})
      : isSynced = false,
        lines = const <LyricLine>[],
        metadata = const <String, String>{},
        offsetMs = 0,
        detectedEncoding = detectedEncoding;

  /// True for timestamped LRC lyrics; false for plain text lyrics.
  final bool isSynced;

  /// Chronologically ordered lines (when [isSynced]) or source-order lines.
  final List<LyricLine> lines;

  /// Parsed LRC metadata tags keyed by lowercase tag name (`ar`, `ti`, `al`, etc.).
  final Map<String, String> metadata;

  /// Parsed `[offset:+/-ms]` value in milliseconds (positive shifts lyrics earlier).
  final int offsetMs;

  /// Character encoding detected when decoded from raw bytes, if applicable.
  final String? detectedEncoding;

  String? get artist => metadata['ar'];
  String? get title => metadata['ti'];
  String? get album => metadata['al'];

  bool get isEmpty => lines.isEmpty;
  bool get isNotEmpty => lines.isNotEmpty;

  /// Returns the index of the active lyric line at playback [positionMs], or
  /// `-1` if [isSynced] is false, [lines] is empty, or [positionMs] precedes
  /// the first line's timestamp.
  int activeLineIndexAt(int positionMs) {
    if (!isSynced || lines.isEmpty) {
      return -1;
    }
    var lo = 0;
    var hi = lines.length - 1;
    var best = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final ts = lines[mid].timestampMs!;
      if (ts <= positionMs) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  static const _lineEq = ListEquality<LyricLine>();
  static const _mapEq = MapEquality<String, String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ParsedLyrics &&
            isSynced == other.isSynced &&
            _lineEq.equals(lines, other.lines) &&
            _mapEq.equals(metadata, other.metadata) &&
            offsetMs == other.offsetMs &&
            detectedEncoding == other.detectedEncoding;
  }

  @override
  int get hashCode => Object.hash(
        isSynced,
        _lineEq.hash(lines),
        _mapEq.hash(metadata),
        offsetMs,
        detectedEncoding,
      );
}

class _RawTimedEntry {
  const _RawTimedEntry({
    required this.rawMs,
    required this.sourceOrder,
    required this.text,
  });

  final int rawMs;
  final int sourceOrder;
  final String text;
}

/// Pure-Dart parser for LRC synchronized lyrics and plain-text `.txt` lyrics.
abstract final class LyricsParser {
  static final RegExp _kTimestampTag = RegExp(
    r'\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]',
  );
  static final RegExp _kMetadataTag = RegExp(
    r'^\[([a-zA-Z]+):(.*)\]$',
  );
  static final RegExp _kEnhancedWordTag = RegExp(
    r'<\d+:\d{2}(?:[.:]\d{1,3})?>',
  );

  /// Decodes raw [bytes] via [CharsetDecoderService] and parses LRC or plain
  /// text lyrics.
  static ({ParsedLyrics? lyrics, DecodedTextResult decoded}) parseBytes(
    Uint8List bytes, {
    String? uchardetHint,
    double? uchardetConfidence,
  }) {
    final decoded = CharsetDecoderService.decode(
      bytes,
      uchardetHint: uchardetHint,
      uchardetConfidence: uchardetConfidence,
    );
    if (!decoded.isSuccess) {
      return (lyrics: null, decoded: decoded);
    }
    return (
      lyrics: parse(decoded.text!, detectedEncoding: decoded.detectedEncoding),
      decoded: decoded,
    );
  }

  /// Parses [rawText] as LRC (when at least one valid `[mm:ss...]` lyric
  /// timestamp is present) or falls back to plain-text lyrics (`isSynced = false`).
  ///
  /// Per standard LRC semantics, `[offset:+ms]` shifts lyrics earlier
  /// (`effectiveMs = max(0, rawMs - offsetMs)`), while `[offset:-ms]` delays
  /// them (`rawMs - (-ms) = rawMs + ms`).
  static ParsedLyrics parse(
    String rawText, {
    String? detectedEncoding,
  }) {
    // Strip any stray leading UTF-8 BOM char if caller passed raw text directly.
    final cleanedInput =
        rawText.startsWith('\uFEFF') ? rawText.substring(1) : rawText;
    if (cleanedInput.trim().isEmpty) {
      return ParsedLyrics.empty(detectedEncoding: detectedEncoding);
    }

    final rawLines = cleanedInput.split(RegExp(r'\r\n|\n|\r'));
    final metadata = <String, String>{};
    var offsetMs = 0;
    final timedEntries = <_RawTimedEntry>[];
    var orderCounter = 0;

    for (final rawLine in rawLines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }

      // Collect all leading/inline [mm:ss.xx] timestamps on this line.
      final tsMatches = _kTimestampTag.allMatches(line).toList();
      if (tsMatches.isNotEmpty) {
        final timestamps = <int>[];
        for (final m in tsMatches) {
          final parsedMs = _parseTimestampMatch(m);
          if (parsedMs != null) {
            timestamps.add(parsedMs);
          }
        }
        if (timestamps.isNotEmpty) {
          final lyricBody = line
              .replaceAll(_kTimestampTag, '')
              .replaceAll(_kEnhancedWordTag, '')
              .trim();
          for (final ts in timestamps) {
            timedEntries.add(
              _RawTimedEntry(
                rawMs: ts,
                sourceOrder: orderCounter++,
                text: lyricBody,
              ),
            );
          }
          continue;
        }
      }

      // Metadata tag line: [ar:...], [ti:...], [al:...], [offset:+500], etc.
      final metaMatch = _kMetadataTag.firstMatch(line);
      if (metaMatch != null) {
        final key = metaMatch.group(1)!.toLowerCase();
        final value = metaMatch.group(2)!.trim();
        if (key == 'offset') {
          final parsedOffset = int.tryParse(value);
          if (parsedOffset != null) {
            offsetMs = parsedOffset;
          }
        } else {
          metadata[key] = value;
        }
      }
    }

    if (timedEntries.isEmpty) {
      // Plain-text lyrics (preserve non-trailing-CR line structure).
      final plainLines = rawLines
          .map((l) => LyricLine(text: l.trimRight()))
          .toList(growable: false);
      return ParsedLyrics(
        isSynced: false,
        lines: List<LyricLine>.unmodifiable(plainLines),
        metadata: Map<String, String>.unmodifiable(metadata),
        offsetMs: 0,
        detectedEncoding: detectedEncoding,
      );
    }

    // Apply [offset:] adjustment and sort chronologically (preserving source
    // order for lines sharing the exact same timestamp, e.g. bilingual translations).
    final adjusted = timedEntries.map((entry) {
      final effective = entry.rawMs - offsetMs;
      return (
        timestampMs: effective < 0 ? 0 : effective,
        sourceOrder: entry.sourceOrder,
        text: entry.text,
      );
    }).toList();

    adjusted.sort((a, b) {
      final cmp = a.timestampMs.compareTo(b.timestampMs);
      return cmp != 0 ? cmp : a.sourceOrder.compareTo(b.sourceOrder);
    });

    // Group entries sharing the exact same timestamp into primary + translations.
    final merged = <LyricLine>[];
    var idx = 0;
    while (idx < adjusted.length) {
      final ts = adjusted[idx].timestampMs;
      final texts = <String>[adjusted[idx].text];
      idx++;
      while (idx < adjusted.length && adjusted[idx].timestampMs == ts) {
        texts.add(adjusted[idx].text);
        idx++;
      }
      final nonEmpty = texts.where((t) => t.isNotEmpty).toList();
      if (nonEmpty.isEmpty) {
        merged.add(LyricLine(timestampMs: ts, text: ''));
      } else if (nonEmpty.length == 1) {
        merged.add(LyricLine(timestampMs: ts, text: nonEmpty.first));
      } else {
        merged.add(
          LyricLine(
            timestampMs: ts,
            text: nonEmpty.first,
            translations: List<String>.unmodifiable(nonEmpty.sublist(1)),
          ),
        );
      }
    }

    return ParsedLyrics(
      isSynced: true,
      lines: List<LyricLine>.unmodifiable(merged),
      metadata: Map<String, String>.unmodifiable(metadata),
      offsetMs: offsetMs,
      detectedEncoding: detectedEncoding,
    );
  }

  static int? _parseTimestampMatch(RegExpMatch match) {
    final mm = int.tryParse(match.group(1)!);
    final ss = int.tryParse(match.group(2)!);
    if (mm == null || ss == null || mm < 0 || ss < 0 || ss >= 60) {
      return null;
    }
    final fracStr = match.group(3);
    var ms = 0;
    if (fracStr != null && fracStr.isNotEmpty) {
      final frac = int.tryParse(fracStr);
      if (frac == null) {
        return null;
      }
      if (fracStr.length == 1) {
        ms = frac * 100;
      } else if (fracStr.length == 2) {
        ms = frac * 10;
      } else {
        ms = frac;
      }
    }
    return (mm * 60 + ss) * 1000 + ms;
  }
}

/// Active lyrics source selected by [LyricsResolver].
enum LyricsSourceKind {
  /// Priority 1: User-imported private copy in `Application Support/Fidelune/imported_lyrics/`.
  manualImported,

  /// Priority 2: Embedded audio tag lyrics (USLT / LYRICS / ©lyr).
  embedded,

  /// Priority 3: Automatically matched same-directory same-stem `.lrc` or `.txt`.
  externalAuto,

  /// Multiple conflicting external lyric files matched the same stem; do not guess.
  ambiguousExternal,

  /// No lyrics available from any source.
  none,
}

/// Pure selection plan produced by [LyricsResolver.selectSource] before reading
/// any external file bytes.
@immutable
class LyricsSelection {
  const LyricsSelection({
    required this.sourceKind,
    this.manualImportedFilename,
    this.embeddedLyrics,
    this.resolvedExternalRelPath,
    this.ambiguousExternalRelPaths = const <String>[],
    this.secondaryExternalRelPaths = const <String>[],
  });

  final LyricsSourceKind sourceKind;
  final String? manualImportedFilename;
  final String? embeddedLyrics;
  final String? resolvedExternalRelPath;

  /// Non-empty when [sourceKind] == [LyricsSourceKind.ambiguousExternal].
  final List<String> ambiguousExternalRelPaths;

  /// Lower-priority external matches (e.g. a `.txt` when a single `.lrc` won).
  final List<String> secondaryExternalRelPaths;

  bool get isAmbiguous => sourceKind == LyricsSourceKind.ambiguousExternal;

  static const _listEq = ListEquality<String>();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LyricsSelection &&
            sourceKind == other.sourceKind &&
            manualImportedFilename == other.manualImportedFilename &&
            embeddedLyrics == other.embeddedLyrics &&
            resolvedExternalRelPath == other.resolvedExternalRelPath &&
            _listEq.equals(
              ambiguousExternalRelPaths,
              other.ambiguousExternalRelPaths,
            ) &&
            _listEq.equals(
              secondaryExternalRelPaths,
              other.secondaryExternalRelPaths,
            );
  }

  @override
  int get hashCode => Object.hash(
        sourceKind,
        manualImportedFilename,
        embeddedLyrics,
        resolvedExternalRelPath,
        _listEq.hash(ambiguousExternalRelPaths),
        _listEq.hash(secondaryExternalRelPaths),
      );
}

/// Full resolved lyrics payload including parsed lines and encoding diagnostics.
@immutable
class ResolvedLyricsResult {
  const ResolvedLyricsResult({
    required this.sourceKind,
    this.lyrics,
    this.detectedEncoding,
    this.error,
    this.manualImportedFilename,
    this.resolvedExternalRelPath,
    this.ambiguousExternalRelPaths = const <String>[],
  });

  final LyricsSourceKind sourceKind;
  final ParsedLyrics? lyrics;
  final String? detectedEncoding;
  final String? error;
  final String? manualImportedFilename;
  final String? resolvedExternalRelPath;
  final List<String> ambiguousExternalRelPaths;

  bool get hasLyrics => lyrics != null && lyrics!.isNotEmpty && error == null;
  bool get hasError => error != null;
  bool get isAmbiguous => sourceKind == LyricsSourceKind.ambiguousExternal;
}

/// Enforces Fidelune's exact lyrics priority & ambiguity policy
/// (Architecture §7, UX Spec "歌词"):
/// 1. Manual imported private copy in `imported_lyrics/`
/// 2. Embedded audio tag lyrics
/// 3. Same-directory, same-stem `.lrc` first, then `.txt` (flags ambiguity
///    when multiple conflicting external candidates exist at the winning tier).
abstract final class LyricsResolver {
  /// Selects the authoritative lyrics source without performing disk I/O.
  ///
  /// [trackAudioRelPath] is the track's relative path under `Documents/Music/`.
  /// [externalCandidateRelPaths] are candidate `.lrc`/`.txt` relative paths
  /// discovered during scanning (this method filters to same directory + same
  /// normalized stem automatically).
  static LyricsSelection selectSource({
    required String trackAudioRelPath,
    String? manualImportedFilename,
    String? embeddedLyrics,
    Iterable<String> externalCandidateRelPaths = const <String>[],
  }) {
    // Priority 1: Manual imported private copy in imported_lyrics/
    if (manualImportedFilename != null &&
        manualImportedFilename.trim().isNotEmpty) {
      final safeName =
          SafePathNormalizer.validateSingleSegment(manualImportedFilename);
      return LyricsSelection(
        sourceKind: LyricsSourceKind.manualImported,
        manualImportedFilename: safeName,
      );
    }

    // Priority 2: Embedded audio lyrics
    if (embeddedLyrics != null && embeddedLyrics.trim().isNotEmpty) {
      return LyricsSelection(
        sourceKind: LyricsSourceKind.embedded,
        embeddedLyrics: embeddedLyrics,
      );
    }

    // Priority 3: Same-directory, same-stem .lrc then .txt
    final normAudio = SafePathNormalizer.normalize(trackAudioRelPath);
    final audioParent = SafePathNormalizer.parentFolder(normAudio);
    final audioStemNorm = normalizeName(
      SafePathNormalizer.fileStem(normAudio),
      collapseWhitespace: false,
    );

    final matchingLrc = <String>[];
    final matchingTxt = <String>[];
    final seen = <String>{};

    for (final rawCandidate in externalCandidateRelPaths) {
      final normCandidate = SafePathNormalizer.tryNormalize(rawCandidate);
      if (normCandidate == null || !seen.add(normCandidate)) {
        continue;
      }
      if (SafePathNormalizer.parentFolder(normCandidate) != audioParent) {
        continue;
      }
      final ext = SafePathNormalizer.fileExtension(normCandidate);
      if (ext != '.lrc' && ext != '.txt') {
        continue;
      }
      final candidateStemNorm = normalizeName(
        SafePathNormalizer.fileStem(normCandidate),
        collapseWhitespace: false,
      );
      if (candidateStemNorm != audioStemNorm) {
        continue;
      }
      if (ext == '.lrc') {
        matchingLrc.add(normCandidate);
      } else {
        matchingTxt.add(normCandidate);
      }
    }

    matchingLrc.sort();
    matchingTxt.sort();

    if (matchingLrc.length > 1) {
      return LyricsSelection(
        sourceKind: LyricsSourceKind.ambiguousExternal,
        ambiguousExternalRelPaths: List<String>.unmodifiable(matchingLrc),
        secondaryExternalRelPaths: List<String>.unmodifiable(matchingTxt),
      );
    }
    if (matchingLrc.length == 1) {
      return LyricsSelection(
        sourceKind: LyricsSourceKind.externalAuto,
        resolvedExternalRelPath: matchingLrc.first,
        secondaryExternalRelPaths: List<String>.unmodifiable(matchingTxt),
      );
    }
    if (matchingTxt.length > 1) {
      return LyricsSelection(
        sourceKind: LyricsSourceKind.ambiguousExternal,
        ambiguousExternalRelPaths: List<String>.unmodifiable(matchingTxt),
      );
    }
    if (matchingTxt.length == 1) {
      return LyricsSelection(
        sourceKind: LyricsSourceKind.externalAuto,
        resolvedExternalRelPath: matchingTxt.first,
      );
    }

    return const LyricsSelection(sourceKind: LyricsSourceKind.none);
  }

  /// Resolves and parses lyrics according to exact priority using caller-supplied
  /// bytes for the selected file source.
  static ResolvedLyricsResult resolve({
    required String trackAudioRelPath,
    String? manualImportedFilename,
    Uint8List? manualImportedBytes,
    String? manualUchardetHint,
    String? embeddedLyrics,
    Iterable<String> externalCandidateRelPaths = const <String>[],
    Uint8List? externalBytes,
    String? externalUchardetHint,
  }) {
    final selection = selectSource(
      trackAudioRelPath: trackAudioRelPath,
      manualImportedFilename: manualImportedFilename,
      embeddedLyrics: embeddedLyrics,
      externalCandidateRelPaths: externalCandidateRelPaths,
    );

    switch (selection.sourceKind) {
      case LyricsSourceKind.manualImported:
        if (manualImportedBytes == null) {
          return ResolvedLyricsResult(
            sourceKind: LyricsSourceKind.manualImported,
            manualImportedFilename: selection.manualImportedFilename,
            error: 'Manual imported lyric file bytes are unavailable.',
          );
        }
        final parsed = LyricsParser.parseBytes(
          manualImportedBytes,
          uchardetHint: manualUchardetHint,
        );
        if (!parsed.decoded.isSuccess) {
          return ResolvedLyricsResult(
            sourceKind: LyricsSourceKind.manualImported,
            manualImportedFilename: selection.manualImportedFilename,
            detectedEncoding: parsed.decoded.detectedEncoding,
            error: parsed.decoded.error,
          );
        }
        return ResolvedLyricsResult(
          sourceKind: LyricsSourceKind.manualImported,
          lyrics: parsed.lyrics,
          detectedEncoding: parsed.decoded.detectedEncoding,
          manualImportedFilename: selection.manualImportedFilename,
        );

      case LyricsSourceKind.embedded:
        return ResolvedLyricsResult(
          sourceKind: LyricsSourceKind.embedded,
          lyrics: LyricsParser.parse(
            selection.embeddedLyrics!,
            detectedEncoding: 'utf-8',
          ),
          detectedEncoding: 'utf-8',
        );

      case LyricsSourceKind.externalAuto:
        if (externalBytes == null) {
          return ResolvedLyricsResult(
            sourceKind: LyricsSourceKind.externalAuto,
            resolvedExternalRelPath: selection.resolvedExternalRelPath,
            error: 'External lyric file bytes are unavailable.',
          );
        }
        final parsed = LyricsParser.parseBytes(
          externalBytes,
          uchardetHint: externalUchardetHint,
        );
        if (!parsed.decoded.isSuccess) {
          return ResolvedLyricsResult(
            sourceKind: LyricsSourceKind.externalAuto,
            resolvedExternalRelPath: selection.resolvedExternalRelPath,
            detectedEncoding: parsed.decoded.detectedEncoding,
            error: parsed.decoded.error,
          );
        }
        return ResolvedLyricsResult(
          sourceKind: LyricsSourceKind.externalAuto,
          lyrics: parsed.lyrics,
          detectedEncoding: parsed.decoded.detectedEncoding,
          resolvedExternalRelPath: selection.resolvedExternalRelPath,
        );

      case LyricsSourceKind.ambiguousExternal:
        return ResolvedLyricsResult(
          sourceKind: LyricsSourceKind.ambiguousExternal,
          ambiguousExternalRelPaths: selection.ambiguousExternalRelPaths,
          error:
              'Multiple conflicting external lyric files matched the same track stem.',
        );

      case LyricsSourceKind.none:
        return const ResolvedLyricsResult(sourceKind: LyricsSourceKind.none);
    }
  }
}

// Verified GB18030-2005 / WHATWG BMP 4-byte range table (206 interleaved
// (pointer, baseCodePoint) pairs covering all 39,420 BMP 4-byte points).
const List<int> _kGb18030BmpRanges = [
  0, 0x0080, 36, 0x00A5, 38, 0x00A9, 45, 0x00B2,
  50, 0x00B8, 81, 0x00D8, 89, 0x00E2, 95, 0x00EB,
  96, 0x00EE, 100, 0x00F4, 103, 0x00F8, 104, 0x00FB,
  105, 0x00FD, 109, 0x0102, 126, 0x0114, 133, 0x011C,
  148, 0x012C, 172, 0x0145, 175, 0x0149, 179, 0x014E,
  208, 0x016C, 306, 0x01CF, 307, 0x01D1, 308, 0x01D3,
  309, 0x01D5, 310, 0x01D7, 311, 0x01D9, 312, 0x01DB,
  313, 0x01DD, 341, 0x01FA, 428, 0x0252, 443, 0x0262,
  544, 0x02C8, 545, 0x02CC, 558, 0x02DA, 741, 0x03A2,
  742, 0x03AA, 749, 0x03C2, 750, 0x03CA, 805, 0x0402,
  819, 0x0450, 820, 0x0452, 7922, 0x2011, 7924, 0x2017,
  7925, 0x201A, 7927, 0x201E, 7934, 0x2027, 7943, 0x2031,
  7944, 0x2034, 7945, 0x2036, 7950, 0x203C, 8062, 0x20AD,
  8148, 0x2104, 8149, 0x2106, 8152, 0x210A, 8164, 0x2117,
  8174, 0x2122, 8236, 0x216C, 8240, 0x217A, 8262, 0x2194,
  8264, 0x219A, 8374, 0x2209, 8380, 0x2210, 8381, 0x2212,
  8384, 0x2216, 8388, 0x221B, 8390, 0x2221, 8392, 0x2224,
  8393, 0x2226, 8394, 0x222C, 8396, 0x222F, 8401, 0x2238,
  8406, 0x223E, 8416, 0x2249, 8419, 0x224D, 8424, 0x2253,
  8437, 0x2262, 8439, 0x2268, 8445, 0x2270, 8482, 0x2296,
  8485, 0x229A, 8496, 0x22A6, 8521, 0x22C0, 8603, 0x2313,
  8936, 0x246A, 8946, 0x249C, 9046, 0x254C, 9050, 0x2574,
  9063, 0x2590, 9066, 0x2596, 9076, 0x25A2, 9092, 0x25B4,
  9100, 0x25BE, 9108, 0x25C8, 9111, 0x25CC, 9113, 0x25D0,
  9131, 0x25E6, 9162, 0x2607, 9164, 0x260A, 9218, 0x2641,
  9219, 0x2643, 11329, 0x2E82, 11331, 0x2E85, 11334, 0x2E89,
  11336, 0x2E8D, 11346, 0x2E98, 11361, 0x2EA8, 11363, 0x2EAB,
  11366, 0x2EAF, 11370, 0x2EB4, 11372, 0x2EB8, 11375, 0x2EBC,
  11389, 0x2ECB, 11682, 0x2FFC, 11686, 0x3004, 11687, 0x3018,
  11692, 0x301F, 11694, 0x302A, 11714, 0x303F, 11716, 0x3094,
  11723, 0x309F, 11725, 0x30F7, 11730, 0x30FF, 11736, 0x312A,
  11982, 0x322A, 11989, 0x3232, 12102, 0x32A4, 12336, 0x3390,
  12348, 0x339F, 12350, 0x33A2, 12384, 0x33C5, 12393, 0x33CF,
  12395, 0x33D3, 12397, 0x33D6, 12510, 0x3448, 12553, 0x3474,
  12851, 0x359F, 12962, 0x360F, 12973, 0x361B, 13738, 0x3919,
  13823, 0x396F, 13919, 0x39D1, 13933, 0x39E0, 14080, 0x3A74,
  14298, 0x3B4F, 14585, 0x3C6F, 14698, 0x3CE1, 15583, 0x4057,
  15847, 0x4160, 16318, 0x4338, 16434, 0x43AD, 16438, 0x43B2,
  16481, 0x43DE, 16729, 0x44D7, 17102, 0x464D, 17122, 0x4662,
  17315, 0x4724, 17320, 0x472A, 17402, 0x477D, 17418, 0x478E,
  17859, 0x4948, 17909, 0x497B, 17911, 0x497E, 17915, 0x4984,
  17916, 0x4987, 17936, 0x499C, 17939, 0x49A0, 17961, 0x49B8,
  18664, 0x4C78, 18703, 0x4CA4, 18814, 0x4D1A, 18962, 0x4DAF,
  19043, 0x9FA6, 33469, 0xE76C, 33470, 0xE7C8, 33471, 0xE7E7,
  33484, 0xE815, 33485, 0xE819, 33490, 0xE81F, 33497, 0xE827,
  33501, 0xE82D, 33505, 0xE833, 33513, 0xE83C, 33520, 0xE844,
  33536, 0xE856, 33550, 0xE865, 37845, 0xF92D, 37921, 0xF97A,
  37948, 0xF996, 38029, 0xF9E8, 38038, 0xF9F2, 38064, 0xFA10,
  38065, 0xFA12, 38066, 0xFA15, 38069, 0xFA19, 38075, 0xFA22,
  38076, 0xFA25, 38078, 0xFA2A, 39108, 0xFE32, 39109, 0xFE45,
  39113, 0xFE53, 39114, 0xFE58, 39115, 0xFE67, 39116, 0xFE6C,
  39265, 0xFF5F, 39394, 0xFFE6,
];
