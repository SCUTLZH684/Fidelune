import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'fidelune_tokens.dart';

/// 原型 `glyph` 图标集；`!` 前缀为实心填充图形。
enum FideluneGlyph {
  discover,
  signal,
  shelf,
  settings,
  search,
  back,
  right,
  down,
  close,
  check,
  plus,
  more,
  star,
  play,
  pause,
  next,
  shuffle,
  sequence,
  repeatOne,
  repeat,
  list,
  lyrics,
  device,
  refresh,
  history,
  folder,
  music,
  album,
  category,
  playlist,
  person,
  cloud,
  share,
  trash,
  edit,
  info,
  locate,
  moon,
  circle,
  phone,
  filter,
  warning,
}

class FideluneGlyphData {
  const FideluneGlyphData(this.path, this.viewBox, {this.solid = false});

  final String path;
  final Rect viewBox;
  final bool solid;
}

const _viewBox24 = Rect.fromLTWH(0, 0, 24, 24);

final Map<FideluneGlyph, FideluneGlyphData> fideluneGlyphData = {
  FideluneGlyph.discover: FideluneGlyphData(
    'M573.5 683Q600 655 641 667.5L654.6 498C656 482 671 479 684 487C708 502 727 521 741 549C754 573 767 583 784 588C790 590 791 598 784 600C758 610 727 600 704 573Q689 554 679 548L666.5 708Q666 712 663 718Q621 693 573.5 683ZM677 712C706 696 761 661 790 682C816 704 843 726 884 748C841 750 785 740 782 702C781 689 774 686 752 693C726 701 669 726 677 712ZM370 792C435 738 482 686 559 693C651 699 694 774 809 792C708 811 646 721 563 713C496 708 430 780 370 792Z',
    const Rect.fromLTWH(360, 437, 534, 400),
    solid: true,
  ),
  FideluneGlyph.signal: const FideluneGlyphData(
    'M14 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0M8 7.5a6 6 0 0 1 8 0M5.5 4.5a10 10 0 0 1 13 0M6 11a6 6 0 0 0 4 6.7M2 10a10 10 0 0 0 6.5 11.5M18 11a6 6 0 0 1-4 6.7M22 10a10 10 0 0 1-6.5 11.5',
    _viewBox24,
  ),
  FideluneGlyph.shelf: const FideluneGlyphData(
    'M2 3l8 3v13l-8 2zM22 3l-8 3v13l8 2zM2 10l8 1m4 0 8-1M2 16l8-1m4 0 8 1M5 6v4m2 3v2m10-8v3m2 2v3M5 18v2m13-3v3',
    _viewBox24,
  ),
  FideluneGlyph.settings: const FideluneGlyphData(
    'M5 3v10m0 5v3M12 3v3m0 5v10m7-18v9m0 5v4M3 13h4v5H3zM10 6h4v5h-4zm7 6h4v5h-4z',
    _viewBox24,
  ),
  FideluneGlyph.search: const FideluneGlyphData(
    'M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 1 1 15 0M16 16l5 5',
    _viewBox24,
  ),
  FideluneGlyph.back: const FideluneGlyphData('M15 4 7 12l8 8', _viewBox24),
  FideluneGlyph.right: const FideluneGlyphData('m9 5 7 7-7 7', _viewBox24),
  FideluneGlyph.down: const FideluneGlyphData('m4 8 8 8 8-8', _viewBox24),
  FideluneGlyph.close: const FideluneGlyphData(
    'm6 6 12 12M6 18 18 6',
    _viewBox24,
  ),
  FideluneGlyph.check: const FideluneGlyphData('m4 12 5 5L20 6', _viewBox24),
  FideluneGlyph.plus: const FideluneGlyphData('M12 4v16M4 12h16', _viewBox24),
  FideluneGlyph.more: const FideluneGlyphData(
    'M6 12a2 2 0 1 0-4 0 2 2 0 1 0 4 0m8 0a2 2 0 1 0-4 0 2 2 0 1 0 4 0m8 0a2 2 0 1 0-4 0 2 2 0 1 0 4 0',
    _viewBox24,
    solid: true,
  ),
  FideluneGlyph.star: const FideluneGlyphData(
    'M12 2 15 8.4l7 1-5.1 4.9 1.2 7-6.1-3.4-6.2 3.4 1.2-7-5-4.9 7-1Z',
    _viewBox24,
  ),
  FideluneGlyph.play: const FideluneGlyphData(
    'M5 4Q5 1 8 3L21 11Q23 12 21 13L8 21Q5 23 5 20Z',
    _viewBox24,
    solid: true,
  ),
  FideluneGlyph.pause: const FideluneGlyphData(
    'M5 3h4q1 0 1 1v16q0 1-1 1H5q-1 0-1-1V4Q4 3 5 3m10 0h4q1 0 1 1v16q0 1-1 1h-4q-1 0-1-1V4q0-1 1-1',
    _viewBox24,
    solid: true,
  ),
  FideluneGlyph.next: const FideluneGlyphData(
    'M1 5q0-2 2-1l9 6V5q0-2 2-1l9 7q1 1 0 2l-9 7q-2 1-2-1v-5l-9 6q-2 1-2-1Z',
    _viewBox24,
    solid: true,
  ),
  FideluneGlyph.shuffle: const FideluneGlyphData(
    'M3 6h2c6 0 8 12 13 12h3m-3-3 3 3-3 3M3 18h2c2 0 4-2 5-4m4-5q2-3 4-3h3m-3-3 3 3-3 3',
    _viewBox24,
  ),
  FideluneGlyph.sequence: const FideluneGlyphData(
    'M3 5h18M3 12h9M3 19h9M16 10l6 4.5-6 4.5Z',
    _viewBox24,
  ),
  FideluneGlyph.repeatOne: const FideluneGlyphData(
    'M3 10V9a3 3 0 0 1 3-3h14l-3-3m0 6 3-3M21 14v1a3 3 0 0 1-3 3H4l3 3m0-6-3 3M10.5 11l2-1.8v5.6',
    _viewBox24,
  ),
  FideluneGlyph.repeat: const FideluneGlyphData(
    'M3 11V9a3 3 0 0 1 3-3h14l-3-3m0 6 3-3M21 13v2a3 3 0 0 1-3 3H4l3 3m0-6-3 3',
    _viewBox24,
  ),
  FideluneGlyph.list: const FideluneGlyphData(
    'M4 6h1m3 0h13M4 12h1m3 0h13M4 18h1m3 0h13',
    _viewBox24,
  ),
  FideluneGlyph.lyrics: const FideluneGlyphData(
    'M6 18H5a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v9a3 3 0 0 1-3 3h-7l-6 4ZM8 8v3h2l-2 3m6-6v3h2l-2 3',
    _viewBox24,
  ),
  FideluneGlyph.device: const FideluneGlyphData(
    'M7 17H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-3M5 22l7-8 7 8ZM9 10q3-3 6 0',
    _viewBox24,
  ),
  FideluneGlyph.refresh: const FideluneGlyphData(
    'M21 10a9 9 0 1 0-2 8M21 4v6h-6',
    _viewBox24,
  ),
  FideluneGlyph.history: const FideluneGlyphData(
    'M3 10a9 9 0 1 1 1 7M3 4v6h6m3-3v6l4 2',
    _viewBox24,
  ),
  FideluneGlyph.folder: const FideluneGlyphData(
    'M2 6q0-2 2-2h5l2 3h9q2 0 2 2v9q0 2-2 2H4q-2 0-2-2ZM2 10h20',
    _viewBox24,
  ),
  FideluneGlyph.music: const FideluneGlyphData(
    'M9 17V5l12-3v12M9 8l12-3M9 17a3.5 2.7 0 1 1-7 0 3.5 2.7 0 1 1 7 0m12-3a3.5 2.7 0 1 1-7 0 3.5 2.7 0 1 1 7 0',
    _viewBox24,
  ),
  FideluneGlyph.album: const FideluneGlyphData(
    'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0M5.5 12A6.5 6.5 0 0 1 12 5.5',
    _viewBox24,
  ),
  FideluneGlyph.category: const FideluneGlyphData(
    'M3 3h7v7H3zm11 0h7v7h-7zM3 14h7v7H3zm11 0h7v7h-7z',
    _viewBox24,
  ),
  FideluneGlyph.playlist: const FideluneGlyphData(
    'M3 5h17M3 10h9m-9 5h6m9 3V9l4 2m-4 7a3.5 2.5 0 1 1-7 0 3.5 2.5 0 1 1 7 0',
    _viewBox24,
  ),
  FideluneGlyph.person: const FideluneGlyphData(
    'M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21a8 7 0 1 1 16 0Z',
    _viewBox24,
  ),
  FideluneGlyph.cloud: const FideluneGlyphData(
    'M7 19a5 5 0 0 1-1-10 7 7 0 0 1 13 2 4 4 0 0 1 0 8Z',
    _viewBox24,
  ),
  FideluneGlyph.share: const FideluneGlyphData(
    'M5 9H3v12h18V9h-2M12 15V2l-5 5m5-5 5 5',
    _viewBox24,
  ),
  FideluneGlyph.trash: const FideluneGlyphData(
    'M3 6h18m-13 0V3h8v3M5 6l1 15h12l1-15M10 10v7m4-7v7',
    _viewBox24,
  ),
  FideluneGlyph.edit: const FideluneGlyphData(
    'm4 16 13-13 4 4L8 20l-5 1Z M14 6l4 4',
    _viewBox24,
  ),
  FideluneGlyph.info: const FideluneGlyphData(
    'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M12 11v6m0-10v.2',
    _viewBox24,
  ),
  FideluneGlyph.locate: const FideluneGlyphData(
    'M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M12 2v4m0 12v4M2 12h4m12 0h4m-4 0a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
    _viewBox24,
  ),
  FideluneGlyph.moon: const FideluneGlyphData(
    'M21 15A10 10 0 0 1 9 2a10 10 0 1 0 12 13ZM10 13v4m3-2v3m-6-8v5',
    _viewBox24,
  ),
  FideluneGlyph.circle: const FideluneGlyphData(
    'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0',
    _viewBox24,
  ),
  FideluneGlyph.phone: const FideluneGlyphData(
    'M7 2h10q2 0 2 2v16q0 2-2 2H7q-2 0-2-2V4q0-2 2-2ZM10 19h4',
    _viewBox24,
  ),
  FideluneGlyph.filter: const FideluneGlyphData(
    'M3 6h18M6 12h12m-9 6h6',
    _viewBox24,
  ),
  FideluneGlyph.warning: const FideluneGlyphData(
    'M12 3 1.5 21h21ZM12 9v5m0 3v.2',
    _viewBox24,
  ),
};

final Map<FideluneGlyph, Path> _pathCache = {};

Path fideluneGlyphPath(FideluneGlyph glyph) {
  return _pathCache.putIfAbsent(glyph, () {
    return parseSvgPath(fideluneGlyphData[glyph]!.path);
  });
}

/// 解析原型中的 SVG path 数据（M/L/H/V/C/S/Q/T/A/Z 及相对形式）。
Path parseSvgPath(String source) {
  final parser = _SvgPathParser(source);
  return parser.parse();
}

class _SvgPathParser {
  _SvgPathParser(this.source);

  final String source;
  final Path path = Path();
  int _pos = 0;
  double _cx = 0;
  double _cy = 0;
  double _sx = 0;
  double _sy = 0;
  String _command = '';
  double _cubicCtrlX = 0;
  double _cubicCtrlY = 0;
  double _quadCtrlX = 0;
  double _quadCtrlY = 0;
  bool _prevCubic = false;
  bool _prevQuad = false;

  static final RegExp _number = RegExp(
    r'[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?',
  );

  Path parse() {
    while (true) {
      _skipSeparators();
      if (_pos >= source.length) break;
      final ch = source[_pos];
      if (_isCommand(ch)) {
        _command = ch;
        _pos++;
      } else if (_command.isEmpty) {
        throw FormatException(
          'SVG path must start with a command',
          source,
          _pos,
        );
      }
      switch (_command) {
        case 'M':
        case 'm':
          _moveTo();
        case 'L':
        case 'l':
          _lineTo();
        case 'H':
        case 'h':
          _horizontal();
        case 'V':
        case 'v':
          _vertical();
        case 'C':
        case 'c':
          _cubic();
        case 'S':
        case 's':
          _smoothCubic();
        case 'Q':
        case 'q':
          _quadratic();
        case 'T':
        case 't':
          _smoothQuadratic();
        case 'A':
        case 'a':
          _arc();
        case 'Z':
        case 'z':
          path.close();
          _cx = _sx;
          _cy = _sy;
          _resetControls();
        default:
          throw FormatException('Unsupported SVG path command $_command');
      }
    }
    return path;
  }

  bool _isCommand(String ch) {
    final code = ch.codeUnitAt(0);
    return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
  }

  void _skipSeparators() {
    while (_pos < source.length) {
      final c = source.codeUnitAt(_pos);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x2C) {
        _pos++;
      } else {
        break;
      }
    }
  }

  bool _hasNumber() {
    _skipSeparators();
    if (_pos >= source.length) return false;
    return !_isCommand(source[_pos]);
  }

  double _readNumber() {
    _skipSeparators();
    final match = _number.matchAsPrefix(source, _pos);
    if (match == null) {
      throw FormatException('Expected number in SVG path', source, _pos);
    }
    _pos = match.end;
    return double.parse(match.group(0)!);
  }

  void _resetControls() {
    _prevCubic = false;
    _prevQuad = false;
  }

  void _moveTo() {
    final relative = _command == 'm';
    var first = true;
    do {
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x += _cx;
        y += _cy;
      }
      if (first) {
        path.moveTo(x, y);
        _sx = x;
        _sy = y;
        first = false;
      } else {
        path.lineTo(x, y);
      }
      _cx = x;
      _cy = y;
      _resetControls();
    } while (_hasNumber());
    _command = relative ? 'l' : 'L';
  }

  void _lineTo() {
    final relative = _command == 'l';
    do {
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x += _cx;
        y += _cy;
      }
      path.lineTo(x, y);
      _cx = x;
      _cy = y;
      _resetControls();
    } while (_hasNumber());
  }

  void _horizontal() {
    final relative = _command == 'h';
    do {
      var x = _readNumber();
      if (relative) x += _cx;
      path.lineTo(x, _cy);
      _cx = x;
      _resetControls();
    } while (_hasNumber());
  }

  void _vertical() {
    final relative = _command == 'v';
    do {
      var y = _readNumber();
      if (relative) y += _cy;
      path.lineTo(_cx, y);
      _cy = y;
      _resetControls();
    } while (_hasNumber());
  }

  void _cubic() {
    final relative = _command == 'c';
    do {
      var x1 = _readNumber();
      var y1 = _readNumber();
      var x2 = _readNumber();
      var y2 = _readNumber();
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x1 += _cx;
        y1 += _cy;
        x2 += _cx;
        y2 += _cy;
        x += _cx;
        y += _cy;
      }
      path.cubicTo(x1, y1, x2, y2, x, y);
      _cubicCtrlX = x2;
      _cubicCtrlY = y2;
      _prevCubic = true;
      _prevQuad = false;
      _cx = x;
      _cy = y;
    } while (_hasNumber());
  }

  void _smoothCubic() {
    final relative = _command == 's';
    do {
      var x2 = _readNumber();
      var y2 = _readNumber();
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x2 += _cx;
        y2 += _cy;
        x += _cx;
        y += _cy;
      }
      final x1 = _prevCubic ? 2 * _cx - _cubicCtrlX : _cx;
      final y1 = _prevCubic ? 2 * _cy - _cubicCtrlY : _cy;
      path.cubicTo(x1, y1, x2, y2, x, y);
      _cubicCtrlX = x2;
      _cubicCtrlY = y2;
      _prevCubic = true;
      _prevQuad = false;
      _cx = x;
      _cy = y;
    } while (_hasNumber());
  }

  void _quadratic() {
    final relative = _command == 'q';
    do {
      var x1 = _readNumber();
      var y1 = _readNumber();
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x1 += _cx;
        y1 += _cy;
        x += _cx;
        y += _cy;
      }
      path.quadraticBezierTo(x1, y1, x, y);
      _quadCtrlX = x1;
      _quadCtrlY = y1;
      _prevQuad = true;
      _prevCubic = false;
      _cx = x;
      _cy = y;
    } while (_hasNumber());
  }

  void _smoothQuadratic() {
    final relative = _command == 't';
    do {
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x += _cx;
        y += _cy;
      }
      final x1 = _prevQuad ? 2 * _cx - _quadCtrlX : _cx;
      final y1 = _prevQuad ? 2 * _cy - _quadCtrlY : _cy;
      path.quadraticBezierTo(x1, y1, x, y);
      _quadCtrlX = x1;
      _quadCtrlY = y1;
      _prevQuad = true;
      _prevCubic = false;
      _cx = x;
      _cy = y;
    } while (_hasNumber());
  }

  void _arc() {
    final relative = _command == 'a';
    do {
      final rx = _readNumber();
      final ry = _readNumber();
      final rotation = _readNumber();
      final largeArc = _readNumber() != 0;
      final sweep = _readNumber() != 0;
      var x = _readNumber();
      var y = _readNumber();
      if (relative) {
        x += _cx;
        y += _cy;
      }
      _arcTo(_cx, _cy, rx, ry, rotation, largeArc, sweep, x, y);
      _cx = x;
      _cy = y;
      _resetControls();
    } while (_hasNumber());
  }

  void _arcTo(
    double x1,
    double y1,
    double rx,
    double ry,
    double rotationDeg,
    bool largeArc,
    bool sweep,
    double x2,
    double y2,
  ) {
    if (x1 == x2 && y1 == y2) return;
    rx = rx.abs();
    ry = ry.abs();
    if (rx == 0 || ry == 0) {
      path.lineTo(x2, y2);
      return;
    }
    final phi = rotationDeg * math.pi / 180;
    final cosPhi = math.cos(phi);
    final sinPhi = math.sin(phi);
    final dx = (x1 - x2) / 2;
    final dy = (y1 - y2) / 2;
    final x1p = cosPhi * dx + sinPhi * dy;
    final y1p = -sinPhi * dx + cosPhi * dy;
    var rx2 = rx * rx;
    var ry2 = ry * ry;
    final x1p2 = x1p * x1p;
    final y1p2 = y1p * y1p;
    final lambda = x1p2 / rx2 + y1p2 / ry2;
    if (lambda > 1) {
      final scale = math.sqrt(lambda);
      rx *= scale;
      ry *= scale;
      rx2 = rx * rx;
      ry2 = ry * ry;
    }
    final numerator = rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2;
    final denominator = rx2 * y1p2 + ry2 * x1p2;
    final coef =
        (largeArc == sweep ? -1 : 1) *
        math.sqrt(math.max(0, numerator / denominator));
    final cxp = coef * rx * y1p / ry;
    final cyp = -coef * ry * x1p / rx;
    final cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) / 2;
    final cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) / 2;

    double angle(double ux, double uy, double vx, double vy) {
      final dot = ux * vx + uy * vy;
      final len = math.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
      final a = math.acos((dot / len).clamp(-1.0, 1.0));
      return (ux * vy - uy * vx < 0) ? -a : a;
    }

    final ux = (x1p - cxp) / rx;
    final uy = (y1p - cyp) / ry;
    final vx = (-x1p - cxp) / rx;
    final vy = (-y1p - cyp) / ry;
    final theta1 = angle(1, 0, ux, uy);
    var delta = angle(ux, uy, vx, vy);
    if (!sweep && delta > 0) delta -= 2 * math.pi;
    if (sweep && delta < 0) delta += 2 * math.pi;
    final segments = math.max(1, (delta.abs() / (math.pi / 2)).ceil());
    final step = delta / segments;
    final factor = 4 / 3 * math.tan(step / 4);

    double px(double theta) =>
        cx + cosPhi * rx * math.cos(theta) - sinPhi * ry * math.sin(theta);
    double py(double theta) =>
        cy + sinPhi * rx * math.cos(theta) + cosPhi * ry * math.sin(theta);
    double dxdt(double theta) =>
        -cosPhi * rx * math.sin(theta) - sinPhi * ry * math.cos(theta);
    double dydt(double theta) =>
        -sinPhi * rx * math.sin(theta) + cosPhi * ry * math.cos(theta);

    for (var i = 0; i < segments; i++) {
      final t1 = theta1 + i * step;
      final t2 = t1 + step;
      final c1x = px(t1) + factor * dxdt(t1);
      final c1y = py(t1) + factor * dydt(t1);
      final c2x = px(t2) - factor * dxdt(t2);
      final c2y = py(t2) - factor * dydt(t2);
      path.cubicTo(c1x, c1y, c2x, c2y, px(t2), py(t2));
    }
  }
}

/// V3.2 图标组件；非实心图形统一 1.55 线宽，装饰不接收触控。
class FideluneIcon extends StatelessWidget {
  const FideluneIcon(
    this.glyph, {
    super.key,
    this.size = 22,
    this.color,
    this.filled = false,
    this.shadows = const [],
  });

  final FideluneGlyph glyph;
  final double size;
  final Color? color;
  final bool filled;
  final List<Shadow> shadows;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? FideluneThemeData.of(context).colors.text;
    final data = fideluneGlyphData[glyph]!;
    final width = glyph == FideluneGlyph.discover
        ? (size * 1.35).roundToDouble()
        : size;
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: size,
        child: CustomPaint(
          painter: _GlyphPainter(
            path: fideluneGlyphPath(glyph),
            viewBox: data.viewBox,
            color: resolved,
            fill: filled || data.solid,
            solid: data.solid,
            shadows: shadows,
          ),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter({
    required this.path,
    required this.viewBox,
    required this.color,
    required this.fill,
    required this.solid,
    required this.shadows,
  });

  final Path path;
  final Rect viewBox;
  final Color color;
  final bool fill;
  final bool solid;
  final List<Shadow> shadows;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(
      size.width / viewBox.width,
      size.height / viewBox.height,
    );
    final dx = (size.width - viewBox.width * scale) / 2 - viewBox.left * scale;
    final dy = (size.height - viewBox.height * scale) / 2 - viewBox.top * scale;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);

    for (final shadow in shadows) {
      final paint = Paint()
        ..color = shadow.color
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          math.max(0.01, shadow.blurRadius / 2),
        );
      canvas.save();
      canvas.translate(shadow.offset.dx, shadow.offset.dy);
      _paintShape(canvas, paint, shadow: true);
      canvas.restore();
    }
    _paintShape(
      canvas,
      Paint()
        ..color = color
        ..isAntiAlias = true,
    );
    canvas.restore();
  }

  void _paintShape(Canvas canvas, Paint base, {bool shadow = false}) {
    if (solid) {
      base.style = PaintingStyle.fill;
      canvas.drawPath(path, base);
      return;
    }
    if (fill) {
      base.style = PaintingStyle.fill;
      canvas.drawPath(path, base);
    }
    final stroke = Paint()
      ..color = base.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = FideluneMetrics.iconStroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    if (shadow) {
      stroke.maskFilter = base.maskFilter;
    }
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) {
    return old.path != path ||
        old.viewBox != viewBox ||
        old.color != color ||
        old.fill != fill ||
        old.solid != solid ||
        old.shadows != shadows;
  }
}
