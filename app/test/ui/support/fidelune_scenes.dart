import 'package:fidelune/ui/fidelune_album_card.dart';
import 'package:fidelune/ui/fidelune_art.dart';
import 'package:fidelune/ui/fidelune_backdrop.dart';
import 'package:fidelune/ui/fidelune_assets.dart';
import 'package:fidelune/ui/fidelune_buttons.dart';
import 'package:fidelune/ui/fidelune_dock.dart';
import 'package:fidelune/ui/fidelune_header.dart';
import 'package:fidelune/ui/fidelune_icons.dart';
import 'package:fidelune/ui/fidelune_page.dart';
import 'package:fidelune/ui/fidelune_rows.dart';
import 'package:fidelune/ui/fidelune_source_card.dart';
import 'package:fidelune/ui/fidelune_theme.dart';
import 'package:fidelune/ui/fidelune_tokens.dart';
import 'package:flutter/material.dart';

/// D05 测试场景专用夹具（仅测试/证据代码，不进入正式包）。
class FideluneTestShell extends StatelessWidget {
  const FideluneTestShell({
    super.key,
    required this.home,
    this.dark = false,
    this.disableAnimations = false,
    this.padding = const EdgeInsets.only(top: 48, bottom: 24),
  });

  final Widget home;
  final bool dark;
  final bool disableAnimations;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: dark ? FideluneTheme.dark() : FideluneTheme.light(),
      builder: (context, child) {
        final media = MediaQuery.of(context).copyWith(
          padding: padding,
          viewPadding: padding,
          viewInsets: EdgeInsets.zero,
          disableAnimations: disableAnimations,
        );
        return MediaQuery(data: media, child: child!);
      },
      home: Material(type: MaterialType.transparency, child: home),
    );
  }
}

const fideluneNavItems = [
  FideluneNavItem(label: '发现', icon: FideluneGlyph.discover),
  FideluneNavItem(label: '音源', icon: FideluneGlyph.signal),
  FideluneNavItem(label: '资料库', icon: FideluneGlyph.shelf),
  FideluneNavItem(label: '设置', icon: FideluneGlyph.settings),
];

class SampleAlbum {
  const SampleAlbum({
    required this.title,
    required this.artist,
    required this.cover,
  });

  final String title;
  final String artist;
  final int cover;
}

const sampleAlbums = [
  SampleAlbum(
    title: 'Mahler: The Symphonies',
    artist: '伯恩斯坦 & 维也纳爱乐乐团',
    cover: 0,
  ),
  SampleAlbum(title: '落日以后', artist: '林遥', cover: 1),
  SampleAlbum(title: 'Opus', artist: '坂本龍一', cover: 5),
  SampleAlbum(title: 'Night Train', artist: 'Eli Carter Quartet', cover: 2),
];

const sampleCurrentTrack = SampleAlbum(title: '落日以后', artist: '林遥', cover: 1);

/// 音源测试场景：三张音源卡 + 迷你播放器 + 导航（音源选中）。
class SourceScene extends StatelessWidget {
  const SourceScene({
    super.key,
    this.hasMini = true,
    this.starred = true,
    this.playing = false,
    this.selectedTab = 1,
    this.onSearch,
    this.onOpenLocal,
    this.onOpenPlayer,
    this.onToggleStar,
    this.onTogglePlay,
    this.onTab,
  });

  final bool hasMini;
  final bool starred;
  final bool playing;
  final int selectedTab;
  final VoidCallback? onSearch;
  final VoidCallback? onOpenLocal;
  final VoidCallback? onOpenPlayer;
  final VoidCallback? onToggleStar;
  final VoidCallback? onTogglePlay;
  final ValueChanged<int>? onTab;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    return FidelunePage(
      kind: FidelunePageKind.source,
      hasMini: hasMini,
      header: FideluneHeader.root(
        title: '音源',
        actions: [
          FideluneIconButton(
            icon: FideluneGlyph.search,
            semanticLabel: '搜索',
            onPressed: onSearch ?? () {},
            size: 21,
            color: colors.ink,
            shadows: [Shadow(color: colors.bg, blurRadius: 4)],
          ),
        ],
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 9),
            child: FideluneSourceCard(
              title: '本地音乐',
              subtitle: '50 张专辑 · 464 首',
              icon: FideluneGlyph.phone,
              onTap: onOpenLocal ?? () {},
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: FideluneSourceCard(
              title: '第三方音源',
              subtitle: '未开放',
              icon: FideluneGlyph.cloud,
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: FideluneSourceCard(
              title: '其他连接',
              subtitle: '未开放',
              icon: FideluneGlyph.signal,
            ),
          ),
        ],
      ),
      dock: FideluneDock(
        items: fideluneNavItems,
        currentIndex: selectedTab,
        onSelect: onTab ?? (_) {},
        mini: hasMini
            ? _FixtureMiniPlayer(
                album: sampleCurrentTrack,
                starred: starred,
                playing: playing,
                onOpen: onOpenPlayer ?? () {},
                onToggleStar: onToggleStar ?? () {},
                onTogglePlay: onTogglePlay ?? () {},
              )
            : null,
      ),
    );
  }
}

/// 资料库测试场景：分类/歌单入口、专辑墙与带迷你栏的底部区域。
class LibraryScene extends StatelessWidget {
  const LibraryScene({
    super.key,
    this.starred = true,
    this.playing = false,
    this.selectedTab = 2,
    this.onCategory,
    this.onPlaylists,
    this.onSearch,
    this.onMore,
    this.onFilter,
    this.onAlbum,
    this.onOpenPlayer,
    this.onToggleStar,
    this.onTogglePlay,
    this.onTab,
    this.scrollController,
  });

  final bool starred;
  final bool playing;
  final int selectedTab;
  final VoidCallback? onCategory;
  final VoidCallback? onPlaylists;
  final VoidCallback? onSearch;
  final VoidCallback? onMore;
  final VoidCallback? onFilter;
  final ValueChanged<int>? onAlbum;
  final VoidCallback? onOpenPlayer;
  final VoidCallback? onToggleStar;
  final VoidCallback? onTogglePlay;
  final ValueChanged<int>? onTab;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final colors = FideluneThemeData.of(context).colors;
    final rowTitleStyle = FideluneType.book(
      size: 17,
      weight: 560,
      height: 1.36,
      letterSpacing: 0.51,
      color: colors.text,
    );
    return FidelunePage(
      kind: FidelunePageKind.library,
      hasMini: true,
      scrollController: scrollController,
      header: FideluneHeader.root(
        title: '资料库',
        actions: [
          FideluneIconButton(
            icon: FideluneGlyph.search,
            semanticLabel: '搜索',
            onPressed: onSearch ?? () {},
            size: 21,
            color: colors.ink,
            shadows: [Shadow(color: colors.bg, blurRadius: 4)],
          ),
          FideluneIconButton(
            icon: FideluneGlyph.more,
            semanticLabel: '更多',
            onPressed: onMore ?? () {},
            size: 19,
            color: colors.ink,
            shadows: [Shadow(color: colors.bg, blurRadius: 4)],
          ),
        ],
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FideluneRow(
            leading: FideluneIcon(
              FideluneGlyph.category,
              size: 22,
              color: colors.tone,
            ),
            title: '分类',
            titleStyle: rowTitleStyle,
            showChevron: true,
            onTap: onCategory ?? () {},
          ),
          FideluneRow(
            leading: FideluneIcon(
              FideluneGlyph.playlist,
              size: 22,
              color: colors.tone,
            ),
            title: '歌单',
            titleStyle: rowTitleStyle,
            showChevron: true,
            showTopDivider: true,
            onTap: onPlaylists ?? () {},
          ),
          const SizedBox(height: 15),
          SizedBox(
            height: 44,
            child: Row(
              children: [
                Text(
                  '专辑',
                  style: FideluneType.book(
                    size: 21,
                    weight: 620,
                    height: 1.27,
                    letterSpacing: 1.155,
                    color: colors.text,
                  ),
                ),
                const SizedBox(width: 10),
                const FideluneSprig(),
                const Spacer(),
                FideluneIconButton(
                  icon: FideluneGlyph.filter,
                  semanticLabel: '筛选',
                  onPressed: onFilter ?? () {},
                  size: 21,
                  color: colors.tone,
                ),
              ],
            ),
          ),
          const SizedBox(height: 9),
          LayoutBuilder(
            builder: (context, constraints) {
              final cardWidth = (constraints.maxWidth - 14) / 2;
              return Wrap(
                spacing: 14,
                runSpacing: 20,
                children: [
                  for (var i = 0; i < sampleAlbums.length; i++)
                    SizedBox(
                      width: cardWidth,
                      child: FideluneAlbumCard(
                        title: sampleAlbums[i].title,
                        artist: sampleAlbums[i].artist,
                        cover: SampleCover(cover: sampleAlbums[i].cover),
                        onTap: () => onAlbum?.call(i),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
      dock: FideluneDock(
        items: fideluneNavItems,
        currentIndex: selectedTab,
        onSelect: onTab ?? (_) {},
        mini: _FixtureMiniPlayer(
          album: sampleCurrentTrack,
          starred: starred,
          playing: playing,
          onOpen: onOpenPlayer ?? () {},
          onToggleStar: onToggleStar ?? () {},
          onTogglePlay: onTogglePlay ?? () {},
        ),
      ),
    );
  }
}

class _FixtureMiniPlayer extends StatelessWidget {
  const _FixtureMiniPlayer({
    required this.album,
    required this.starred,
    required this.playing,
    this.onOpen,
    this.onToggleStar,
    this.onTogglePlay,
  });

  final SampleAlbum album;
  final bool starred;
  final bool playing;
  final VoidCallback? onOpen;
  final VoidCallback? onToggleStar;
  final VoidCallback? onTogglePlay;

  @override
  Widget build(BuildContext context) {
    return FideluneMiniPlayer(
      title: album.title,
      artist: album.artist,
      cover: SampleCover(cover: album.cover),
      starred: starred,
      playing: playing,
      onOpen: onOpen,
      onToggleStar: onToggleStar,
      onTogglePlay: onTogglePlay,
    );
  }
}

/// 复刻原型样本封套的测试夹具（仅用于对照，不代表正式封面渲染）。
class SampleCover extends StatelessWidget {
  const SampleCover({super.key, required this.cover});

  final int cover;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        switch (cover) {
          case 0:
            return _coverMahler(w);
          case 1:
            return _coverSunset(w);
          case 5:
            return _coverOpus(w);
          case 2:
            return _coverNightTrain(w);
          default:
            return Image.asset(FideluneAssets.snow, fit: BoxFit.cover);
        }
      },
    );
  }

  Widget _coverMahler(double w) {
    final cqw = w / 100;
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(FideluneAssets.snow, fit: BoxFit.cover),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x16233849),
                Color(0x00233849),
                Color(0x3316263A),
                Color(0xCF102335),
              ],
              stops: [0, 0.24, 0.46, 1],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: w * 0.10,
          child: Text(
            'MAHLER',
            textAlign: TextAlign.center,
            style: FideluneType.roman(
              size: 14 * cqw,
              height: 1,
              letterSpacing: 0.06 * 14 * cqw,
              color: const Color(0xFF172838),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: w * 0.26,
          child: Text(
            'THE  SYMPHONIES',
            textAlign: TextAlign.center,
            style: FideluneType.roman(
              size: 3.9 * cqw,
              height: 1,
              letterSpacing: 0.47 * 3.9 * cqw,
              color: const Color(0xFF172838),
            ),
          ),
        ),
      ],
    );
  }

  Widget _coverSunset(double w) {
    final cqw = w / 100;
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          FideluneAssets.afterglow,
          fit: BoxFit.cover,
          alignment: const Alignment(0, 0.2),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0x45F1CD9D), Color(0x00F1CD9D), Color(0x7D351724)],
              stops: [0, 0.49, 1],
            ),
          ),
        ),
        Positioned(
          left: w * 0.75,
          top: w * 0.10,
          child: Column(
            children: [
              for (final ch in '落日以后'.split(''))
                Padding(
                  padding: EdgeInsets.only(bottom: 0.18 * 11 * cqw * 0.5),
                  child: Text(
                    ch,
                    style: FideluneType.book(
                      size: 11 * cqw,
                      weight: 500,
                      height: 1.2,
                      color: const Color(0xFFFFF1DB),
                      shadows: [
                        Shadow(
                          color: const Color(0xFF371926),
                          blurRadius: 2 * cqw,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        Positioned(
          left: w * 0.764,
          bottom: w * 0.23,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 0.02 * w,
              vertical: 0.03 * w,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF943E30),
              border: Border.all(
                color: const Color(0x80FFF4D6),
                width: 0.007 * w,
              ),
            ),
            child: Column(
              children: [
                for (final ch in '林遥'.split(''))
                  Text(
                    ch,
                    style: FideluneType.book(
                      size: 3.9 * cqw,
                      weight: 550,
                      height: 1,
                      color: const Color(0xFFFFF1D9),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _coverOpus(double w) {
    final cqw = w / 100;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: (w - 4.14 * w) * 0.3352,
          top: (w - 4.14 * w) * 0.0056,
          width: 4.14 * w,
          height: 4.14 * w,
          child: Image.asset(FideluneAssets.sleeves, fit: BoxFit.fill),
        ),
        Positioned(
          left: w * 0.48,
          top: w * 0.68,
          child: Text(
            'opus',
            style: FideluneType.roman(
              size: 18 * cqw,
              height: 1,
              color: const Color(0xFFFFF8E6),
            ).copyWith(fontStyle: FontStyle.italic),
          ),
        ),
      ],
    );
  }

  Widget _coverNightTrain(double w) {
    final cqw = w / 100;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: (w - 4.14 * w) * 0.0056,
          top: (w - 4.14 * w) * 0.0056,
          width: 4.14 * w,
          height: 4.14 * w,
          child: Image.asset(FideluneAssets.sleeves, fit: BoxFit.fill),
        ),
        Positioned(
          left: w * 0.08,
          top: w * 0.67,
          child: Text(
            'NIGHT\nTRAIN',
            style: FideluneType.roman(
              size: 15 * cqw,
              weight: 700,
              height: 0.94,
              letterSpacing: -0.04 * 15 * cqw,
              color: const Color(0xFFFAF4D8),
            ).copyWith(fontStyle: FontStyle.italic),
          ),
        ),
      ],
    );
  }
}
