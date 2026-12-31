import 'package:flutter/widgets.dart';

/// 设计资源来源：冻结原型 `design/P2-T3/C2-Sugina-V3.2/art/` 下的 18 项。
enum FideluneArtSource { raster, rasterizedSvg }

/// 18 项资源对应表的一项。
@immutable
class FideluneArtAsset {
  const FideluneArtAsset({
    required this.id,
    required this.source,
    required this.asset,
    required this.width,
    required this.height,
    required this.sourceKind,
    required this.consumers,
  });

  /// 冻结原型文件名（含扩展名）。
  final String id;

  /// 冻结原型来源相对仓库根路径。
  final String source;

  /// 正式工程打包资源路径。
  final String asset;

  /// 原始逻辑尺寸（像素）；栅格资源为固有像素，SVG 为 3× 栅格化的逻辑尺寸。
  final double width;
  final double height;
  final FideluneArtSource sourceKind;

  /// 消费者卡号（D05 组件/测试场景，其余为后续接线卡）。
  final List<String> consumers;

  double get aspectRatio => width / height;
}

/// 资源对应表与访问入口。
abstract final class FideluneAssets {
  static const designArtRoot = 'design/P2-T3/C2-Sugina-V3.2/art/';
  static const appArtRoot = 'assets/art/';
  static const rasterScale = 3.0;

  static const afterglow = 'assets/art/afterglow.jpg';
  static const bluebird = 'assets/art/bluebird.jpg';
  static const butterflies = 'assets/art/butterflies.webp';
  static const crescent = 'assets/art/crescent.webp';
  static const dusk = 'assets/art/dusk.jpg';
  static const feathers = 'assets/art/feathers.jpg';
  static const fireflies = 'assets/art/fireflies.webp';
  static const luna = 'assets/art/luna.png';
  static const nightSakura = 'assets/art/night-sakura.webp';
  static const origami = 'assets/art/origami.png';
  static const paper = 'assets/art/paper.png';
  static const path = 'assets/art/path.png';
  static const rooftop = 'assets/art/rooftop.png';
  static const sakura = 'assets/art/sakura.png';
  static const sleeves = 'assets/art/sleeves.webp';
  static const snow = 'assets/art/snow.png';
  static const sprig = 'assets/art/sprig.png';
  static const veil = 'assets/art/veil.png';

  /// 18 项冻结资源；SVG 经 headless Chrome 3× 栅格化保持原始比例与透明通道。
  static const List<FideluneArtAsset> manifest = [
    FideluneArtAsset(
      id: 'afterglow.jpg',
      source: '${designArtRoot}afterglow.jpg',
      asset: afterglow,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D23'],
    ),
    FideluneArtAsset(
      id: 'bluebird.jpg',
      source: '${designArtRoot}bluebird.jpg',
      asset: bluebird,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'butterflies.webp',
      source: '${designArtRoot}butterflies.webp',
      asset: butterflies,
      width: 1672,
      height: 941,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06', 'D35'],
    ),
    FideluneArtAsset(
      id: 'crescent.webp',
      source: '${designArtRoot}crescent.webp',
      asset: crescent,
      width: 1942,
      height: 809,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06', 'D24'],
    ),
    FideluneArtAsset(
      id: 'dusk.jpg',
      source: '${designArtRoot}dusk.jpg',
      asset: dusk,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'feathers.jpg',
      source: '${designArtRoot}feathers.jpg',
      asset: feathers,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D24', 'D27'],
    ),
    FideluneArtAsset(
      id: 'fireflies.webp',
      source: '${designArtRoot}fireflies.webp',
      asset: fireflies,
      width: 863,
      height: 1822,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D24', 'D27'],
    ),
    FideluneArtAsset(
      id: 'luna.svg',
      source: '${designArtRoot}luna.svg',
      asset: luna,
      width: 120,
      height: 120,
      sourceKind: FideluneArtSource.rasterizedSvg,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'night-sakura.webp',
      source: '${designArtRoot}night-sakura.webp',
      asset: nightSakura,
      width: 2172,
      height: 724,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'origami.png',
      source: '${designArtRoot}origami.png',
      asset: origami,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'paper.svg',
      source: '${designArtRoot}paper.svg',
      asset: paper,
      width: 180,
      height: 180,
      sourceKind: FideluneArtSource.rasterizedSvg,
      consumers: ['D05', 'D06', 'D21', 'D23'],
    ),
    FideluneArtAsset(
      id: 'path.png',
      source: '${designArtRoot}path.png',
      asset: path,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06', 'D21', 'D23'],
    ),
    FideluneArtAsset(
      id: 'rooftop.png',
      source: '${designArtRoot}rooftop.png',
      asset: rooftop,
      width: 1280,
      height: 1252,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D23'],
    ),
    FideluneArtAsset(
      id: 'sakura.png',
      source: '${designArtRoot}sakura.png',
      asset: sakura,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06'],
    ),
    FideluneArtAsset(
      id: 'sleeves.webp',
      source: '${designArtRoot}sleeves.webp',
      asset: sleeves,
      width: 1254,
      height: 1254,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D23'],
    ),
    FideluneArtAsset(
      id: 'snow.png',
      source: '${designArtRoot}snow.png',
      asset: snow,
      width: 1280,
      height: 1013,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D05', 'D06', 'D24'],
    ),
    FideluneArtAsset(
      id: 'sprig.svg',
      source: '${designArtRoot}sprig.svg',
      asset: sprig,
      width: 168,
      height: 34,
      sourceKind: FideluneArtSource.rasterizedSvg,
      consumers: ['D05', 'D06', 'D21'],
    ),
    FideluneArtAsset(
      id: 'veil.png',
      source: '${designArtRoot}veil.png',
      asset: veil,
      width: 1280,
      height: 720,
      sourceKind: FideluneArtSource.raster,
      consumers: ['D23'],
    ),
  ];

  static FideluneArtAsset byId(String id) =>
      manifest.firstWhere((item) => item.id == id);

  static FideluneArtAsset byAsset(String asset) =>
      manifest.firstWhere((item) => item.asset == asset);
}
