import 'dart:io';
import 'dart:ui' as ui;

import 'package:fidelune/ui/fidelune_assets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('18 项资源对应表：源文件、打包资源与 pubspec 声明完整', () {
    expect(FideluneAssets.manifest, hasLength(18));
    final ids = FideluneAssets.manifest.map((item) => item.id).toSet();
    final assets = FideluneAssets.manifest.map((item) => item.asset).toSet();
    expect(ids, hasLength(18));
    expect(assets, hasLength(18));

    final designFiles = Directory('../${FideluneAssets.designArtRoot}')
        .listSync()
        .whereType<File>()
        .map((file) => file.uri.pathSegments.last)
        .toSet();
    expect(designFiles, ids);

    final appFiles = Directory(FideluneAssets.appArtRoot)
        .listSync()
        .whereType<File>()
        .map(
          (file) => '${FideluneAssets.appArtRoot}${file.uri.pathSegments.last}',
        )
        .toSet();
    expect(appFiles, assets);

    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('assets:\n    - assets/art/'));
    for (final item in FideluneAssets.manifest) {
      expect(item.source, '${FideluneAssets.designArtRoot}${item.id}');
      expect(item.consumers, isNotEmpty);
      expect(
        item.consumers.every((card) => RegExp(r'^D\d\d$').hasMatch(card)),
        isTrue,
      );
    }
  });

  test('15 项栅格资源与冻结原型逐字节一致，3 项 SVG 按原始比例 3× 栅格化', () async {
    for (final item in FideluneAssets.manifest) {
      final appBytes = File(item.asset).readAsBytesSync();
      final sourceBytes = File('../${item.source}').readAsBytesSync();
      final image = await _decode(appBytes);
      if (item.sourceKind == FideluneArtSource.raster) {
        expect(appBytes, sourceBytes, reason: '${item.id} 必须与冻结原型逐字节一致');
        expect(image.width, item.width, reason: '${item.id} 宽度');
        expect(image.height, item.height, reason: '${item.id} 高度');
      } else {
        expect(item.id, endsWith('.svg'));
        expect(item.asset, endsWith('.png'));
        final svg = String.fromCharCodes(sourceBytes);
        final viewBox = RegExp(r'viewBox="([\d.\s-]+)"').firstMatch(svg);
        late final double sourceWidth;
        late final double sourceHeight;
        if (viewBox != null) {
          final parts = viewBox
              .group(1)!
              .trim()
              .split(RegExp(r'\s+'))
              .map(double.parse)
              .toList();
          sourceWidth = parts[2];
          sourceHeight = parts[3];
        } else {
          final width = RegExp(r'width="([\d.]+)"').firstMatch(svg)!;
          final height = RegExp(r'height="([\d.]+)"').firstMatch(svg)!;
          sourceWidth = double.parse(width.group(1)!);
          sourceHeight = double.parse(height.group(1)!);
        }
        expect(
          sourceWidth / sourceHeight,
          closeTo(item.aspectRatio, 1e-9),
          reason: '${item.id} 原始比例',
        );
        expect(item.width, sourceWidth, reason: '${item.id} 逻辑宽度');
        expect(item.height, sourceHeight, reason: '${item.id} 逻辑高度');
        expect(image.width, (item.width * FideluneAssets.rasterScale).round());
        expect(
          image.height,
          (item.height * FideluneAssets.rasterScale).round(),
        );
        final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final bytes = rgba!.buffer.asUint8List();
        var hasTransparent = false;
        var hasVisible = false;
        for (var i = 3; i < bytes.length; i += 4) {
          if (bytes[i] == 0) hasTransparent = true;
          if (bytes[i] > 0) hasVisible = true;
          if (hasTransparent && hasVisible) break;
        }
        expect(hasTransparent && hasVisible, isTrue, reason: '${item.id} 透明通道');
      }
      expect(
        image.width / image.height,
        closeTo(item.aspectRatio, 0.01),
        reason: '${item.id} 保持原始比例',
      );
      image.dispose();
    }
  });

  testWidgets('18 项资源随包加载且非空', (tester) async {
    for (final item in FideluneAssets.manifest) {
      final data = await rootBundle.load(item.asset);
      expect(data.lengthInBytes, greaterThan(0), reason: item.id);
    }
  });
}
