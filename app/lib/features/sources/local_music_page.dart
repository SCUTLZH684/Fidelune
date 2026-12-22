import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/sugina_icons.dart';
import '../../app/theme/sugina_surfaces.dart';
import '../../app/theme/sugina_tokens.dart';
import '../../data/db/db_models.dart';
import '../../data/db/fidelune_database.dart';
import '../../data/db/fidelune_queries.dart';
import '../../domain/file_ops/file_management_service.dart';
import '../../domain/identity/path_and_identity.dart';
import '../../domain/library/correction_and_recovery_service.dart';
import '../../domain/library/library_service.dart';
import '../../domain/playback/playback_controller.dart';
import '../../domain/playback/playback_models.dart';
import '../../domain/scanner/incremental_scanner.dart';
import '../../domain/scanner/scan_models.dart';
import '../discover/discover_page.dart';
import '../file_management/file_management_page.dart';
import '../search/in_place_search_overlay.dart';
import '../shared/album_grid.dart';

enum _LocalBrowserMode {
  albums,
  tracks,
  folders,
}

enum _FilterDimension {
  format,
  year,
  personGroup,
  genre,
}

/// Complete Local Music browser (`音源 → 本地音乐`) with:
/// - Coalesced `ScanTrigger.localPageEnter` scan on enter + manual refresh
/// - Non-blocking inline scan banner -> [ScanDetailsPage]
/// - Segmented control: `专辑` / `曲目` / `文件夹`
/// - P10 A filter pills (`格式`, `发行年份`, `人物与团体`, `风格`) + anchored sorts
/// - Pinch-zoom 2/3/5 [SuginaAlbumGrid] persisting `sources_columns`
/// - Hierarchical `Documents/Music/` folder browser with Custom Album creation
///   (handling [CustomAlbumRebuildConflict]), folder rename/move, and file menu.
class LocalMusicPage extends StatefulWidget {
  const LocalMusicPage({
    required this.database,
    required this.libraryService,
    required this.scanner,
    required this.fileManagementService,
    required this.correctionService,
    super.key,
    this.playbackController,
    this.onOpenAlbum,
    this.onAlbumLongPress,
    this.onOpenImportGuide,
    this.artworkBuilder,
    this.initialFolderPath = '',
    this.bottomReservedPadding = 112,
  });

  final FideluneDatabase database;
  final LibraryService libraryService;
  final IncrementalScanner scanner;
  final FileManagementService fileManagementService;
  final CorrectionAndRecoveryService correctionService;
  final PlaybackController? playbackController;
  final OpenAlbumCallback? onOpenAlbum;
  final AlbumLongPressCallback? onAlbumLongPress;
  final VoidCallback? onOpenImportGuide;
  final SuginaArtworkBuilder? artworkBuilder;
  final String initialFolderPath;
  final double bottomReservedPadding;

  @override
  State<LocalMusicPage> createState() => _LocalMusicPageState();
}

class _LocalMusicPageState extends State<LocalMusicPage>
    with SingleTickerProviderStateMixin {
  static const Set<String> _kWatchedTables = <String>{
    'albums',
    'tracks',
    'album_links',
    'physical_files',
    'categories',
    'track_categories',
    'album_favorites',
    'playlist_items',
    'scan_runs',
    'scan_issues',
  };

  late final AnimationController _scanSpinController;
  final ScrollController _albumsScrollCtrl = ScrollController();
  final ScrollController _tracksScrollCtrl = ScrollController();
  final ScrollController _foldersScrollCtrl = ScrollController();

  StreamSubscription<ScanProgressState>? _scanSubscription;
  StreamSubscription<Set<String>>? _dbSubscription;

  _LocalBrowserMode _mode = _LocalBrowserMode.albums;
  int _sourcesColumns = 2;

  LocalMediaFilter _filter = const LocalMediaFilter();
  LocalAlbumSort _albumSort = LocalAlbumSort.recentAdded;
  LocalTrackSort _trackSort = LocalTrackSort.recentAdded;

  late ScanProgressState _scanProgress;
  ScanRunRow? _latestScanRun;

  List<AlbumSummary> _albums = const <AlbumSummary>[];
  List<TrackWithFile> _tracks = const <TrackWithFile>[];
  List<MusicFolderEntry> _folderEntries = const <MusicFolderEntry>[];
  late String _currentFolderPath;

  // Dynamic P10 A filter options from local DB
  List<String> _availableCodecs = const <String>[];
  List<int> _availableYears = const <int>[];
  List<CategoryRow> _availablePersons = const <CategoryRow>[];
  List<CategoryRow> _availableGenres = const <CategoryRow>[];

  bool _loading = true;
  String? _toastMessage;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _currentFolderPath = SafePathNormalizer.tryNormalize(
          widget.initialFolderPath,
          allowRoot: true,
        ) ??
        '';
    _scanProgress = widget.scanner.currentProgress;
    _scanSpinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _syncScanSpin();

    _scanSubscription = widget.scanner.progressStream.listen(
      (ScanProgressState state) {
        if (!mounted) return;
        setState(() => _scanProgress = state);
        _syncScanSpin();
        if (!state.isScanning && state.lastSummary != null) {
          unawaited(_loadLatestScanRun());
        }
      },
    );

    _dbSubscription = widget.database.committedTableChanges.listen(
      (Set<String> tables) {
        if (tables.any(_kWatchedTables.contains)) {
          unawaited(_reloadAllData());
        }
      },
    );

    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final int cols = await widget.database.getSourcesColumns();
    if (mounted) {
      setState(() => _sourcesColumns = cols);
    }
    await Future.wait<void>(<Future<void>>[
      _loadLatestScanRun(),
      _reloadAllData(),
    ]);
    // Trigger coalesced localPageEnter scan strictly per §3!
    unawaited(widget.scanner.triggerScan(ScanTrigger.localPageEnter));
  }

  void _syncScanSpin() {
    if (!mounted) return;
    final bool shouldSpin =
        _scanProgress.isScanning && !SuginaMotion.isReduced(context);
    if (shouldSpin) {
      if (!_scanSpinController.isAnimating) {
        unawaited(_scanSpinController.repeat());
      }
    } else if (_scanSpinController.isAnimating) {
      _scanSpinController.stop();
      _scanSpinController.reset();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncScanSpin();
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    unawaited(_scanSubscription?.cancel());
    unawaited(_dbSubscription?.cancel());
    _scanSpinController.dispose();
    _albumsScrollCtrl.dispose();
    _tracksScrollCtrl.dispose();
    _foldersScrollCtrl.dispose();
    super.dispose();
  }

  void _showToast(String message) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toastMessage = message);
    _toastTimer = Timer(SuginaMotion.toastDuration, () {
      if (mounted) {
        setState(() => _toastMessage = null);
      }
    });
  }

  Future<void> _loadLatestScanRun() async {
    final Map<String, Object?>? row = await widget.database
        .selectSingleOrNullMap(
      'SELECT * FROM scan_runs ORDER BY finished_at_ms DESC LIMIT 1;',
    );
    if (!mounted) return;
    setState(() {
      _latestScanRun = row != null ? ScanRunRow.fromMap(row) : null;
    });
  }

  Future<void> _reloadAllData() async {
    final Future<List<AlbumSummary>> albumsFuture =
        widget.libraryService.getLocalAlbums(
      filter: _filter,
      sort: _albumSort,
    );
    final Future<List<TrackWithFile>> tracksFuture =
        widget.libraryService.getLocalTracks(
      filter: _filter,
      sort: _trackSort,
    );
    final Future<List<MusicFolderEntry>> foldersFuture =
        widget.libraryService.listMusicFolder(_currentFolderPath);
    final Future<void> facetsFuture = _loadFilterFacets();

    final List<AlbumSummary> albums = await albumsFuture;
    final List<TrackWithFile> tracks = await tracksFuture;
    final List<MusicFolderEntry> folders = await foldersFuture;
    await facetsFuture;

    if (!mounted) return;
    setState(() {
      _albums = albums;
      _tracks = tracks;
      _folderEntries = folders;
      _loading = false;
    });
  }

  Future<void> _loadFilterFacets() async {
    final List<Map<String, Object?>> codecRows = await widget.database
        .selectMaps('''
SELECT DISTINCT LOWER(pf.codec) AS codec
FROM physical_files pf
JOIN tracks t ON t.file_id = pf.file_id AND t.status = 'active'
JOIN albums a ON a.album_id = t.native_album_id
  AND a.source_type = 'local' AND a.status = 'active'
WHERE pf.codec IS NOT NULL AND pf.codec <> '' AND pf.codec <> 'unreadable'
ORDER BY codec ASC;''');

    final List<Map<String, Object?>> yearRows = await widget.database
        .selectMaps('''
SELECT DISTINCT t.year AS year
FROM tracks t
JOIN albums a ON a.album_id = t.native_album_id
  AND a.source_type = 'local' AND a.status = 'active'
WHERE t.status = 'active' AND t.year IS NOT NULL AND t.year > 0
ORDER BY t.year DESC;''');

    final List<Map<String, Object?>> catRows = await widget.database
        .selectMaps('''
SELECT DISTINCT c.*
FROM categories c
JOIN track_categories tc ON tc.category_id = c.category_id AND tc.is_excluded = 0
JOIN tracks t ON t.track_id = tc.track_id AND t.status = 'active'
JOIN albums a ON a.album_id = t.native_album_id
  AND a.source_type = 'local' AND a.status = 'active'
WHERE c.status = 'active'
ORDER BY c.name_display COLLATE NOCASE ASC;''');

    final List<String> codecs = codecRows
        .map((Map<String, Object?> r) => r['codec'] as String?)
        .whereType<String>()
        .toList(growable: false);
    final List<int> years = yearRows
        .map((Map<String, Object?> r) => r['year'] as int?)
        .whereType<int>()
        .toList(growable: false);
    final List<CategoryRow> persons = <CategoryRow>[];
    final List<CategoryRow> genres = <CategoryRow>[];
    for (final Map<String, Object?> r in catRows) {
      final CategoryRow cat = CategoryRow.fromMap(r);
      if (cat.dimension == 'person_group') {
        persons.add(cat);
      } else if (cat.dimension == 'genre') {
        genres.add(cat);
      }
    }

    if (!mounted) return;
    _availableCodecs = codecs;
    _availableYears = years;
    _availablePersons = persons;
    _availableGenres = genres;
  }

  Future<void> _updateColumns(int nextCols) async {
    if (_sourcesColumns == nextCols) return;
    setState(() => _sourcesColumns = nextCols);
    await widget.database.setSourcesColumns(nextCols);
  }

  void _updateFilter(LocalMediaFilter next) {
    setState(() => _filter = next);
    unawaited(_reloadAllData());
  }

  void _clearFilters() {
    _updateFilter(const LocalMediaFilter());
  }

  void _openImportGuide() {
    if (widget.onOpenImportGuide != null) {
      widget.onOpenImportGuide!();
    } else {
      unawaited(showSuginaImportGuideModal(context));
    }
  }

  void _openScanDetails() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => ScanDetailsPage(
            database: widget.database,
            fileManagementService: widget.fileManagementService,
            correctionService: widget.correctionService,
            libraryService: widget.libraryService,
          ),
        ),
      ),
    );
  }

  void _openFileManagement({String? trackId, String? fileId, String? albumId}) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => FileManagementPage(
            database: widget.database,
            fileManagementService: widget.fileManagementService,
            correctionService: widget.correctionService,
            libraryService: widget.libraryService,
            trackId: trackId,
            fileId: fileId,
            albumId: albumId,
          ),
        ),
      ),
    );
  }

  Future<void> _handlePlayLocalTrack(int index) async {
    final PlaybackController? playback = widget.playbackController;
    if (playback == null || _tracks.isEmpty) return;
    final List<String> ids =
        _tracks.map((TrackWithFile t) => t.track.trackId).toList(growable: false);
    await playback.playFromContext(
      sourceKind: ContextSourceKind.localTracks,
      title: '本地音乐',
      subtitle: '${ids.length} 首曲目',
      trackIds: ids,
      startIndex: index.clamp(0, ids.length - 1),
    );
  }

  // ---------------------------------------------------------------------------
  // P10 A Filter Sheet (`格式`, `发行年份`, `人物与团体`, `风格`)
  // ---------------------------------------------------------------------------
  Future<void> _openFilterSheet(_FilterDimension dimension) async {
    Set<String> codecs = Set<String>.from(_filter.codecs);
    Set<String> badges = Set<String>.from(_filter.audioBadges);
    Set<int> years = Set<int>.from(_filter.years);
    Set<String> personIds = Set<String>.from(_filter.personGroupIds);
    Set<String> genreIds = Set<String>.from(_filter.genreIds);

    final String title = switch (dimension) {
      _FilterDimension.format => '筛选格式',
      _FilterDimension.year => '筛选发行年份',
      _FilterDimension.personGroup => '筛选人物与团体',
      _FilterDimension.genre => '筛选风格',
    };

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final SuginaColors colors = sheetContext.sugina;
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheetState) {
            List<Widget> buildOptions() {
              switch (dimension) {
                case _FilterDimension.format:
                  return <Widget>[
                    Text(
                      '音频格式',
                      style: SuginaTypography.small.copyWith(
                        color: colors.tone,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_availableCodecs.isEmpty)
                      Text(
                        '暂无可用格式选项',
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _availableCodecs.map((String codec) {
                          final bool on = codecs.contains(codec);
                          return _SelectableFilterChip(
                            label: codec.toUpperCase(),
                            selected: on,
                            onTap: () {
                              setSheetState(() {
                                if (on) {
                                  codecs.remove(codec);
                                } else {
                                  codecs.add(codec);
                                }
                              });
                            },
                          );
                        }).toList(growable: false),
                      ),
                    const SizedBox(height: 14),
                    Text(
                      '无损规格徽标',
                      style: SuginaTypography.small.copyWith(
                        color: colors.tone,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: const <(String, String)>[
                        ('cd', 'CD'),
                        ('hi_res', 'Hi-Res'),
                      ].map(((String, String) entry) {
                        final bool on = badges.contains(entry.$1);
                        return _SelectableFilterChip(
                          label: entry.$2,
                          selected: on,
                          onTap: () {
                            setSheetState(() {
                              if (on) {
                                badges.remove(entry.$1);
                              } else {
                                badges.add(entry.$1);
                              }
                            });
                          },
                        );
                      }).toList(growable: false),
                    ),
                  ];
                case _FilterDimension.year:
                  if (_availableYears.isEmpty) {
                    return <Widget>[
                      Text(
                        '暂无发行年份数据',
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                        ),
                      ),
                    ];
                  }
                  return <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _availableYears.map((int year) {
                        final bool on = years.contains(year);
                        return _SelectableFilterChip(
                          label: '$year',
                          selected: on,
                          onTap: () {
                            setSheetState(() {
                              if (on) {
                                years.remove(year);
                              } else {
                                years.add(year);
                              }
                            });
                          },
                        );
                      }).toList(growable: false),
                    ),
                  ];
                case _FilterDimension.personGroup:
                  if (_availablePersons.isEmpty) {
                    return <Widget>[
                      Text(
                        '暂无人物与团体分类',
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                        ),
                      ),
                    ];
                  }
                  return <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _availablePersons.map((CategoryRow c) {
                        final bool on = personIds.contains(c.categoryId);
                        return _SelectableFilterChip(
                          label: c.nameDisplay,
                          selected: on,
                          onTap: () {
                            setSheetState(() {
                              if (on) {
                                personIds.remove(c.categoryId);
                              } else {
                                personIds.add(c.categoryId);
                              }
                            });
                          },
                        );
                      }).toList(growable: false),
                    ),
                  ];
                case _FilterDimension.genre:
                  if (_availableGenres.isEmpty) {
                    return <Widget>[
                      Text(
                        '暂无风格分类',
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                        ),
                      ),
                    ];
                  }
                  return <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _availableGenres.map((CategoryRow c) {
                        final bool on = genreIds.contains(c.categoryId);
                        return _SelectableFilterChip(
                          label: c.nameDisplay,
                          selected: on,
                          onTap: () {
                            setSheetState(() {
                              if (on) {
                                genreIds.remove(c.categoryId);
                              } else {
                                genreIds.add(c.categoryId);
                              }
                            });
                          },
                        );
                      }).toList(growable: false),
                    ),
                  ];
              }
            }

            return Container(
              margin: EdgeInsets.fromLTRB(
                12,
                64,
                12,
                math.max(12.0, bottomInset),
              ),
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.68,
              ),
              decoration: BoxDecoration(
                gradient: colors.cardstockGradient,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SuginaRadii.dialog),
                ),
                border: Border.all(color: colors.thread, width: 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
                    child: Row(
                      children: <Widget>[
                        Text(
                          title,
                          style: SuginaTypography.subhead.copyWith(
                            color: colors.ink,
                          ),
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () => Navigator.of(sheetContext).pop(),
                          behavior: HitTestBehavior.opaque,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Center(
                              child: FideluneIcon(
                                FideluneIconId.close,
                                size: 18,
                                color: colors.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SuginaRuleDivider(horizontalInset: 14),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: buildOptions(),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                    child: Row(
                      children: <Widget>[
                        GestureDetector(
                          onTap: () {
                            setSheetState(() {
                              switch (dimension) {
                                case _FilterDimension.format:
                                  codecs.clear();
                                  badges.clear();
                                case _FilterDimension.year:
                                  years.clear();
                                case _FilterDimension.personGroup:
                                  personIds.clear();
                                case _FilterDimension.genre:
                                  genreIds.clear();
                              }
                            });
                          },
                          behavior: HitTestBehavior.opaque,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 44,
                              minWidth: 64,
                            ),
                            child: Center(
                              child: Text(
                                '重置本项',
                                style: SuginaTypography.small.copyWith(
                                  fontSize: 14,
                                  color: colors.mut,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _updateFilter(
                              LocalMediaFilter(
                                codecs: codecs,
                                audioBadges: badges,
                                years: years,
                                personGroupIds: personIds,
                                genreIds: genreIds,
                              ),
                            );
                          },
                          behavior: HitTestBehavior.opaque,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.ink,
                              borderRadius: const BorderRadius.all(
                                Radius.circular(SuginaRadii.primaryBtn),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 11,
                              ),
                              child: Text(
                                '应用筛选',
                                style: SuginaTypography.body.copyWith(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ivory,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Folder Browser Operations (Custom Album + Rebuild Conflict, Rename, Move)
  // ---------------------------------------------------------------------------
  Future<void> _navigateToFolder(String relPath) async {
    final String normalized =
        SafePathNormalizer.tryNormalize(relPath, allowRoot: true) ?? '';
    final List<MusicFolderEntry> entries =
        await widget.libraryService.listMusicFolder(normalized);
    if (!mounted) return;
    setState(() {
      _currentFolderPath = normalized;
      _folderEntries = entries;
    });
  }

  Future<void> _showFolderMenu(MusicFolderEntry folder) async {
    final SuginaColors colors = context.sugina;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 0, 12, math.max(12.0, bottomInset)),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.menu),
            ),
            border: Border.all(color: colors.thread, width: 1),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            fontSize: 17,
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Documents/Music/${folder.relativePath}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SuginaRuleDivider(horizontalInset: 14),
                  if (!folder.hasCustomAlbum)
                    _SheetActionTile(
                      icon: FideluneIconId.album,
                      label: '创建自设专辑',
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(_handleCreateCustomAlbum(folder));
                      },
                    )
                  else ...<Widget>[
                    _SheetActionTile(
                      icon: FideluneIconId.album,
                      label: '查看自设专辑',
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        widget.onOpenAlbum?.call(
                          folder.customAlbumId!,
                          AlbumEntryMode.sources,
                        );
                      },
                    ),
                  ],
                  _SheetActionTile(
                    icon: FideluneIconId.edit,
                    label: '重命名文件夹',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_handleRenameFolder(folder));
                    },
                  ),
                  _SheetActionTile(
                    icon: FideluneIconId.folder,
                    label: '移动文件夹',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_handleMoveFolder(folder));
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _handleCreateCustomAlbum(MusicFolderEntry folder) async {
    final CreateCustomAlbumResult res = await widget.correctionService
        .createCustomFolderAlbum(folder.relativePath);
    if (!mounted) return;

    switch (res.status) {
      case CreateCustomAlbumStatus.created:
        _showToast(
          '已创建自设专辑「${res.album?.titleDisplay ?? folder.name}」（关联 ${res.linkedTrackCount} 首）',
        );
        await _reloadAllData();
      case CreateCustomAlbumStatus.alreadyActive:
        _showToast('该文件夹已存在有效自设专辑。');
      case CreateCustomAlbumStatus.rebuildConflict:
        final CustomAlbumRebuildConflict conflict = res.rebuildConflict!;
        await _showRebuildConflictDialog(conflict);
    }
  }

  Future<void> _showRebuildConflictDialog(
    CustomAlbumRebuildConflict conflict,
  ) async {
    final SuginaColors colors = context.sugina;
    final String? choice = await showDialog<String>(
      context: context,
      barrierColor: const Color(0x550D1B2B),
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.dialog),
              ),
              border: Border.all(color: colors.thread, width: 1),
            ),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '存在未过期的已取消自设专辑',
                  style: SuginaTypography.subhead.copyWith(color: colors.ink),
                ),
                const SizedBox(height: 10),
                Text(
                  '目录「${conflict.folderRelPath}」下存在先前取消的自设专辑「${conflict.displayName}」（剩余恢复期限 ${conflict.remainingDays} 天）。\n\n选择「恢复旧自设专辑」将还原原定义及受保护的整张收藏；选择「放弃旧记录并新建」将清除旧恢复记录并创建全新自设专辑（不回填旧整张收藏）。',
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: () => Navigator.of(dialogContext).pop('restore'),
                  behavior: HitTestBehavior.opaque,
                  child: SuginaNightSurface(
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.primaryBtn),
                    ),
                    doubleGoldBorder: true,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Center(
                      child: Text(
                        '恢复旧自设专辑',
                        style: SuginaTypography.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFFFFF8E9),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () => Navigator.of(dialogContext).pop('abandon'),
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: colors.soft,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.primaryBtn),
                      ),
                      border: Border.all(color: colors.danger, width: 1),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '放弃旧记录并新建',
                      style: SuginaTypography.body.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: colors.danger,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                GestureDetector(
                  onTap: () => Navigator.of(dialogContext).pop(),
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Center(
                      child: Text(
                        '取消',
                        style: SuginaTypography.body.copyWith(
                          fontSize: 14,
                          color: colors.mut,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted || choice == null) return;
    if (choice == 'restore') {
      final RestoreAlbumResult restored = await widget.correctionService
          .restoreAlbumRecord(conflict.recoveryRecordId);
      if (!mounted) return;
      _showToast(
        restored.isSuccess
            ? '已恢复自设专辑「${conflict.displayName}」'
            : (restored.detail ?? '恢复失败（${restored.status.name}）'),
      );
      await _reloadAllData();
    } else if (choice == 'abandon') {
      final CreateCustomAlbumResult created = await widget.correctionService
          .createCustomFolderAlbum(
        conflict.folderRelPath,
        abandonExistingRecovery: true,
      );
      if (!mounted) return;
      _showToast(
        created.isCreated
            ? '已放弃旧记录并新建自设专辑「${created.album?.titleDisplay ?? conflict.displayName}」'
            : '新建自设专辑未完成（${created.status.name}）',
      );
      await _reloadAllData();
    }
  }

  Future<void> _handleRenameFolder(MusicFolderEntry folder) async {
    final SuginaColors colors = context.sugina;
    final TextEditingController ctrl = TextEditingController(text: folder.name);
    String? errorMsg;

    try {
      final String? newName = await showDialog<String>(
        context: context,
        barrierColor: const Color(0x550D1B2B),
        builder: (BuildContext dialogContext) {
          return StatefulBuilder(
            builder: (BuildContext ctx, StateSetter setDialogState) {
              return Dialog(
                backgroundColor: Colors.transparent,
                insetPadding: const EdgeInsets.symmetric(horizontal: 24),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: colors.cardstockGradient,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(SuginaRadii.dialog),
                    ),
                    border: Border.all(color: colors.thread, width: 1),
                  ),
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        '重命名文件夹',
                        style: SuginaTypography.subhead.copyWith(
                          color: colors.ink,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '将直接重命名 Documents/Music/ 下的真实物理目录，并同步更新文件与自设专辑关联。',
                        style: SuginaTypography.small.copyWith(
                          color: colors.mut,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: colors.glass,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(8),
                          ),
                          border: Border.all(color: colors.line, width: 1),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: TextField(
                          controller: ctrl,
                          autofocus: true,
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            color: colors.text,
                          ),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      if (errorMsg != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          errorMsg!,
                          style: SuginaTypography.small.copyWith(
                            color: colors.danger,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          GestureDetector(
                            onTap: () => Navigator.of(dialogContext).pop(),
                            behavior: HitTestBehavior.opaque,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 60,
                                minHeight: 44,
                              ),
                              child: Center(
                                child: Text(
                                  '取消',
                                  style: SuginaTypography.body.copyWith(
                                    fontSize: 15,
                                    color: colors.mut,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          GestureDetector(
                            onTap: () {
                              final String raw = ctrl.text.trim();
                              try {
                                final String valid = SafePathNormalizer
                                    .validateSingleSegment(raw);
                                Navigator.of(dialogContext).pop(valid);
                              } on SafePathException catch (e) {
                                setDialogState(() => errorMsg = e.message);
                              }
                            },
                            behavior: HitTestBehavior.opaque,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.ink,
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(SuginaRadii.primaryBtn),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 10,
                                ),
                                child: Text(
                                  '确认重命名',
                                  style: SuginaTypography.body.copyWith(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: colors.ivory,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      );

      if (!mounted || newName == null || newName == folder.name) return;
      final String parentDir =
          SafePathNormalizer.parentFolder(folder.relativePath);
      final String dstRel =
          parentDir.isEmpty ? newName : '$parentDir/$newName';

      final FileMutationResult res = await widget.fileManagementService
          .moveOrRenameFolder(folder.relativePath, dstRel);
      if (!mounted) return;
      _showToast(
        res.success
            ? '已重命名文件夹为「$newName」'
            : (res.detail ?? '重命名失败（${res.errorCode.name}）'),
      );
      await _reloadAllData();
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _handleMoveFolder(MusicFolderEntry folder) async {
    final String parentDir =
        SafePathNormalizer.parentFolder(folder.relativePath);
    final String? targetParent = await showMusicFolderPickerDialog(
      context,
      libraryService: widget.libraryService,
      title: '移动文件夹「${folder.name}」至',
      initialDirRelPath: parentDir,
      forbiddenSubtreeRelPath: folder.relativePath,
    );
    if (!mounted || targetParent == null) return;

    final String dstRel =
        targetParent.isEmpty ? folder.name : '$targetParent/${folder.name}';
    if (dstRel == folder.relativePath) {
      _showToast('目标目录未变化。');
      return;
    }

    final FileMutationResult res = await widget.fileManagementService
        .moveOrRenameFolder(folder.relativePath, dstRel);
    if (!mounted) return;
    _showToast(
      res.success
          ? '已移动文件夹至 Documents/Music/$dstRel'
          : (res.detail ?? '移动失败（${res.errorCode.name}）'),
    );
    await _reloadAllData();
  }

  // ---------------------------------------------------------------------------
  // Audio File Menu (`文件信息`, `分享原件`, `文件管理`)
  // ---------------------------------------------------------------------------
  Future<void> _showAudioFileMenu({
    required PhysicalFileRow file,
    String? trackId,
  }) async {
    String? resolvedTrackId = trackId;
    if (resolvedTrackId == null) {
      final Map<String, Object?>? row = await widget.database
          .selectSingleOrNullMap(
        '''
SELECT track_id FROM tracks
WHERE file_id = ? AND status <> 'deleted_physical'
ORDER BY disc_number ASC, track_number ASC, track_id ASC
LIMIT 1;''',
        <Object?>[file.fileId],
      );
      resolvedTrackId = row?['track_id'] as String?;
    }

    WholeImageShareInfo? shareInfo;
    if (resolvedTrackId != null) {
      shareInfo = await widget.fileManagementService
          .getWholeImageShareInfo(resolvedTrackId);
    }
    if (!mounted) return;

    final SuginaColors colors = context.sugina;
    final String fileName = SafePathNormalizer.fileName(file.sourceUri);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 0, 12, math.max(12.0, bottomInset)),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.menu),
            ),
            border: Border.all(color: colors.thread, width: 1),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.subhead.copyWith(
                            fontSize: 16,
                            color: colors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${file.codec.toUpperCase()} · ${formatFileSizeBytes(file.fileSizeBytes)}',
                          style: SuginaTypography.small.copyWith(
                            color: colors.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SuginaRuleDivider(horizontalInset: 14),
                  _SheetActionTile(
                    icon: FideluneIconId.info,
                    label: '文件信息',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_showReadOnlyFileInfoModal(file));
                    },
                  ),
                  if (shareInfo != null)
                    _SheetActionTile(
                      icon: FideluneIconId.share,
                      label: shareInfo.menuLabel,
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(_confirmAndShareOriginal(shareInfo!));
                      },
                    ),
                  _SheetActionTile(
                    icon: FideluneIconId.folder,
                    label: '文件管理',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _openFileManagement(
                        trackId: resolvedTrackId,
                        fileId: file.fileId,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showReadOnlyFileInfoModal(PhysicalFileRow file) {
    final SuginaColors colors = context.sugina;
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final double bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
        return Container(
          margin: EdgeInsets.fromLTRB(12, 0, 12, math.max(12.0, bottomInset)),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.dialog),
            ),
            border: Border.all(color: colors.thread, width: 1),
          ),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '文件信息',
                    style: SuginaTypography.subhead.copyWith(color: colors.ink),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => Navigator.of(sheetContext).pop(),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.close,
                          size: 18,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SuginaRuleDivider(),
              const SizedBox(height: 12),
              _InfoRow(label: '文件名', value: SafePathNormalizer.fileName(file.sourceUri)),
              _InfoRow(label: '路径', value: 'Documents/Music/${file.sourceUri}'),
              _InfoRow(label: '大小', value: formatFileSizeBytes(file.fileSizeBytes)),
              _InfoRow(label: '格式', value: file.codec.toUpperCase()),
              if (file.bitDepth != null)
                _InfoRow(label: '位深', value: '${file.bitDepth}-bit'),
              if (file.sampleRate > 0)
                _InfoRow(
                  label: '采样率',
                  value: '${(file.sampleRate / 1000.0).toStringAsFixed(1)} kHz',
                ),
              if (file.channels > 0)
                _InfoRow(label: '声道', value: '${file.channels} 声道'),
              if (file.bitrateKbps != null && file.bitrateKbps! > 0)
                _InfoRow(label: '码率', value: '${file.bitrateKbps} kbps'),
              _InfoRow(label: '时长', value: formatTrackDurationMs(file.durationMs)),
              _InfoRow(
                label: 'CUE 整轨',
                value: file.isCueImage ? '是（${file.cueRelativePath ?? '关联 CUE'}）' : '否',
              ),
              _InfoRow(label: '状态', value: file.status),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmAndShareOriginal(WholeImageShareInfo info) async {
    final SuginaColors colors = context.sugina;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x550D1B2B),
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            decoration: BoxDecoration(
              gradient: colors.cardstockGradient,
              borderRadius: const BorderRadius.all(
                Radius.circular(SuginaRadii.dialog),
              ),
              border: Border.all(color: colors.thread, width: 1),
            ),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  info.menuLabel,
                  style: SuginaTypography.subhead.copyWith(color: colors.ink),
                ),
                const SizedBox(height: 10),
                Text(
                  '文件：${info.fileName}（${formatFileSizeBytes(info.fileSizeBytes)}）\n\n'
                  '${info.isCueImage ? '该物理文件为包含 ${info.activeTrackCount} 首曲目的整轨镜像，确认后仅分享此音频原件，不附带其他文件。' : '确认后将核验文件版本并仅分享该物理音频原件。'}',
                  style: SuginaTypography.small.copyWith(
                    color: colors.mut,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    GestureDetector(
                      onTap: () => Navigator.of(dialogContext).pop(false),
                      behavior: HitTestBehavior.opaque,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 60,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Text(
                            '取消',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              color: colors.mut,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: () => Navigator.of(dialogContext).pop(true),
                      behavior: HitTestBehavior.opaque,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.ink,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(SuginaRadii.primaryBtn),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          child: Text(
                            '确认分享',
                            style: SuginaTypography.body.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: colors.ivory,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    final res = await widget.fileManagementService.shareTrackFileVerified(
      info.trackId,
      expectedInfo: info,
    );
    if (!mounted) return;
    _showToast(
      res.success
          ? '已调起系统分享：${info.fileName}'
          : (res.detail ?? '分享失败（${res.errorCode.name}）'),
    );
  }

  Future<void> _handleFolderAudioFileTap(MusicFolderEntry entry) async {
    final PhysicalFileRow? pf = entry.file;
    if (pf == null) return;
    if (!pf.isPlayableStatus) {
      _openFileManagement(fileId: pf.fileId);
      return;
    }
    final List<Map<String, Object?>> rows = await widget.database.selectMaps(
      '''
SELECT track_id FROM tracks
WHERE file_id = ? AND status = 'active'
ORDER BY disc_number ASC, track_number ASC, cue_track_no ASC, track_id ASC;''',
      <Object?>[pf.fileId],
    );
    final List<String> trackIds = rows
        .map((Map<String, Object?> r) => r['track_id'] as String?)
        .whereType<String>()
        .toList(growable: false);
    if (trackIds.isEmpty || widget.playbackController == null) {
      _openFileManagement(fileId: pf.fileId);
      return;
    }
    await widget.playbackController!.playFromContext(
      sourceKind: trackIds.length == 1
          ? ContextSourceKind.singleTrack
          : ContextSourceKind.localTracks,
      sourceId: pf.fileId,
      title: entry.name,
      trackIds: trackIds,
      startIndex: 0,
    );
  }

  // ---------------------------------------------------------------------------
  // Build UI
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Stack(
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(height: topInset),
                // Header: Back, 本地音乐, manual scan refresh button (spinning while scanning)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Row(
                    children: <Widget>[
                      GestureDetector(
                        onTap: () => Navigator.of(context).maybePop(),
                        behavior: HitTestBehavior.opaque,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            child: FideluneIcon(
                              FideluneIconId.back,
                              size: 22,
                              color: colors.ink,
                              semanticLabel: '返回',
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: Text(
                            '本地音乐',
                            style: SuginaTypography.subhead.copyWith(
                              color: colors.text,
                            ),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => unawaited(
                          widget.scanner.triggerScan(ScanTrigger.manual),
                        ),
                        behavior: HitTestBehavior.opaque,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            child: RotationTransition(
                              turns: _scanSpinController,
                              child: FideluneIcon(
                                FideluneIconId.refresh,
                                size: 20,
                                color: _scanProgress.isScanning
                                    ? colors.tone
                                    : colors.ink,
                                semanticLabel: '手动扫描',
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SuginaRuleDivider(horizontalInset: 24),

                // Non-blocking inline scan banner
                _buildInlineScanBanner(colors),

                // Segmented control: 专辑 / 曲目 / 文件夹
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                  child: _LocalModeSegmentedControl(
                    selected: _mode,
                    onChanged: (_LocalBrowserMode next) {
                      setState(() => _mode = next);
                    },
                  ),
                ),

                // Filter pills + Sort bar for Albums & Tracks ONLY (never for Folders)
                if (_mode != _LocalBrowserMode.folders)
                  _buildFilterAndSortBar(colors),

                Expanded(child: _buildActiveTabBody(colors)),
              ],
            ),
            if (_toastMessage != null)
              Positioned(
                left: 20,
                right: 20,
                bottom: math.max(24.0, MediaQuery.paddingOf(context).bottom + 16),
                child: Center(
                  child: SuginaToastBanner(message: _toastMessage!),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInlineScanBanner(SuginaColors colors) {
    if (_scanProgress.isScanning) {
      final String detail = switch (_scanProgress.phase) {
        ScanPhase.waitingForLock => '等待文件操作完成…',
        ScanPhase.enumerating =>
          '正在扫描 Music 文件夹（已检查 ${_scanProgress.inspectedCount} 项）…',
        ScanPhase.matching => '正在核对文件身份与变更…',
        ScanPhase.parsing => _scanProgress.totalToParse > 0
            ? '正在解析曲目信息（${_scanProgress.parsedCount}/${_scanProgress.totalToParse}）…'
            : '正在解析曲目信息…',
        ScanPhase.finalizing => '正在整理索引…',
        ScanPhase.idle || ScanPhase.coalescing => '准备扫描…',
      };

      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.tint.withValues(alpha: 0.72),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
            border: Border.all(color: colors.line, width: 1),
          ),
          child: Row(
            children: <Widget>[
              RotationTransition(
                turns: _scanSpinController,
                child: FideluneIcon(
                  FideluneIconId.refresh,
                  size: 16,
                  color: colors.tone,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.small.copyWith(color: colors.text),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final ScanSummary? liveSummary = _scanProgress.lastSummary;
    final int? added = liveSummary?.filesAdded ?? _latestScanRun?.filesAdded;
    if (added == null) {
      return const SizedBox.shrink();
    }
    final int changed = liveSummary != null
        ? liveSummary.filesModified + liveSummary.filesRebound
        : (_latestScanRun!.filesModified + _latestScanRun!.filesRebound);
    final int missing = liveSummary?.filesMissing ?? _latestScanRun!.filesMissing;
    final int issues = liveSummary != null
        ? liveSummary.errorsCount + liveSummary.filesConflicts
        : (_latestScanRun!.errorsCount + _latestScanRun!.filesConflicts);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: GestureDetector(
        onTap: _openScanDetails,
        behavior: HitTestBehavior.opaque,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            gradient: colors.cardstockGradient,
            borderRadius: const BorderRadius.all(Radius.circular(8)),
            border: Border.all(color: colors.line, width: 1),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '新增 $added · 变更 $changed · 缺失 $missing · 异常 $issues',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SuginaTypography.small.copyWith(
                    color: issues > 0 || missing > 0 ? colors.ink : colors.mut,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '查看详情',
                style: SuginaTypography.small.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: colors.tone,
                ),
              ),
              const SizedBox(width: 2),
              FideluneIcon(
                FideluneIconId.right,
                size: 14,
                color: colors.gold,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterAndSortBar(SuginaColors colors) {
    final List<Widget> activeDismissiblePills = _buildActiveFilterChips(colors);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // P10 A filter dimensions: 格式, 发行年份, 人物与团体, 风格 (NO source, NO sampleRate/bitDepth)
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            children: <Widget>[
              _FilterDimensionPill(
                label: '格式',
                activeCount:
                    _filter.codecs.length + _filter.audioBadges.length,
                onTap: () => unawaited(_openFilterSheet(_FilterDimension.format)),
              ),
              const SizedBox(width: 8),
              _FilterDimensionPill(
                label: '发行年份',
                activeCount: _filter.years.length,
                onTap: () => unawaited(_openFilterSheet(_FilterDimension.year)),
              ),
              const SizedBox(width: 8),
              _FilterDimensionPill(
                label: '人物与团体',
                activeCount: _filter.personGroupIds.length,
                onTap: () =>
                    unawaited(_openFilterSheet(_FilterDimension.personGroup)),
              ),
              const SizedBox(width: 8),
              _FilterDimensionPill(
                label: '风格',
                activeCount: _filter.genreIds.length,
                onTap: () => unawaited(_openFilterSheet(_FilterDimension.genre)),
              ),
            ],
          ),
        ),
        if (activeDismissiblePills.isNotEmpty)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
              children: <Widget>[
                ...activeDismissiblePills,
                GestureDetector(
                  onTap: _clearFilters,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Text(
                      '清除全部',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 12,
                        color: colors.tone,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        // Anchored Sort Row + Density indicator for Albums
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 16, 4),
          child: Row(
            children: <Widget>[
              Text(
                _mode == _LocalBrowserMode.albums
                    ? '${_albums.length} 张专辑'
                    : '${_tracks.length} 首曲目',
                style: SuginaTypography.small.copyWith(color: colors.mut),
              ),
              if (_mode == _LocalBrowserMode.albums) ...<Widget>[
                const SizedBox(width: 10),
                GestureDetector(
                  onTap: () {
                    final int next = switch (_sourcesColumns) {
                      2 => 3,
                      3 => 5,
                      _ => 2,
                    };
                    unawaited(_updateColumns(next));
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.soft,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(SuginaRadii.pill),
                      ),
                      border: Border.all(color: colors.line, width: 0.8),
                    ),
                    child: Text(
                      '$_sourcesColumns 列',
                      style: SuginaTypography.small.copyWith(
                        fontSize: 11,
                        color: colors.tone,
                      ),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              _buildAnchoredSortMenu(colors),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildActiveFilterChips(SuginaColors colors) {
    final List<Widget> chips = <Widget>[];

    for (final String codec in _filter.codecs) {
      chips.add(
        _DismissibleFilterPill(
          label: codec.toUpperCase(),
          onDismiss: () {
            final Set<String> next = Set<String>.from(_filter.codecs)
              ..remove(codec);
            _updateFilter(
              LocalMediaFilter(
                codecs: next,
                audioBadges: _filter.audioBadges,
                years: _filter.years,
                personGroupIds: _filter.personGroupIds,
                genreIds: _filter.genreIds,
              ),
            );
          },
        ),
      );
    }

    for (final String badge in _filter.audioBadges) {
      chips.add(
        _DismissibleFilterPill(
          label: badge == 'hi_res' ? 'Hi-Res' : 'CD',
          onDismiss: () {
            final Set<String> next = Set<String>.from(_filter.audioBadges)
              ..remove(badge);
            _updateFilter(
              LocalMediaFilter(
                codecs: _filter.codecs,
                audioBadges: next,
                years: _filter.years,
                personGroupIds: _filter.personGroupIds,
                genreIds: _filter.genreIds,
              ),
            );
          },
        ),
      );
    }

    for (final int year in _filter.years) {
      chips.add(
        _DismissibleFilterPill(
          label: '$year',
          onDismiss: () {
            final Set<int> next = Set<int>.from(_filter.years)..remove(year);
            _updateFilter(
              LocalMediaFilter(
                codecs: _filter.codecs,
                audioBadges: _filter.audioBadges,
                years: next,
                personGroupIds: _filter.personGroupIds,
                genreIds: _filter.genreIds,
              ),
            );
          },
        ),
      );
    }

    final Map<String, String> personNames = <String, String>{
      for (final CategoryRow c in _availablePersons)
        c.categoryId: c.nameDisplay,
    };
    for (final String id in _filter.personGroupIds) {
      chips.add(
        _DismissibleFilterPill(
          label: personNames[id] ?? id,
          onDismiss: () {
            final Set<String> next = Set<String>.from(_filter.personGroupIds)
              ..remove(id);
            _updateFilter(
              LocalMediaFilter(
                codecs: _filter.codecs,
                audioBadges: _filter.audioBadges,
                years: _filter.years,
                personGroupIds: next,
                genreIds: _filter.genreIds,
              ),
            );
          },
        ),
      );
    }

    final Map<String, String> genreNames = <String, String>{
      for (final CategoryRow c in _availableGenres) c.categoryId: c.nameDisplay,
    };
    for (final String id in _filter.genreIds) {
      chips.add(
        _DismissibleFilterPill(
          label: genreNames[id] ?? id,
          onDismiss: () {
            final Set<String> next = Set<String>.from(_filter.genreIds)
              ..remove(id);
            _updateFilter(
              LocalMediaFilter(
                codecs: _filter.codecs,
                audioBadges: _filter.audioBadges,
                years: _filter.years,
                personGroupIds: _filter.personGroupIds,
                genreIds: next,
              ),
            );
          },
        ),
      );
    }

    return chips;
  }

  Widget _buildAnchoredSortMenu(SuginaColors colors) {
    if (_mode == _LocalBrowserMode.albums) {
      final String label = switch (_albumSort) {
        LocalAlbumSort.recentAdded => '最近添加',
        LocalAlbumSort.albumTitle => '专辑名',
        LocalAlbumSort.artist => '作者',
      };
      return PopupMenuButton<LocalAlbumSort>(
        initialValue: _albumSort,
        color: colors.glass,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(
            Radius.circular(SuginaRadii.menu),
          ),
          side: BorderSide(color: colors.thread, width: 1),
        ),
        onSelected: (LocalAlbumSort next) {
          setState(() => _albumSort = next);
          unawaited(_reloadAllData());
        },
        itemBuilder: (BuildContext context) =>
            <PopupMenuEntry<LocalAlbumSort>>[
          _buildSortMenuItem(
            colors,
            LocalAlbumSort.recentAdded,
            '最近添加',
            _albumSort == LocalAlbumSort.recentAdded,
          ),
          _buildSortMenuItem(
            colors,
            LocalAlbumSort.albumTitle,
            '专辑名',
            _albumSort == LocalAlbumSort.albumTitle,
          ),
          _buildSortMenuItem(
            colors,
            LocalAlbumSort.artist,
            '作者',
            _albumSort == LocalAlbumSort.artist,
          ),
        ],
        child: _SortTriggerLabel(label: label),
      );
    }

    final String label = switch (_trackSort) {
      LocalTrackSort.recentAdded => '最近添加',
      LocalTrackSort.trackTitle => '曲名',
      LocalTrackSort.artist => '作者',
      LocalTrackSort.albumTitle => '专辑名',
    };
    return PopupMenuButton<LocalTrackSort>(
      initialValue: _trackSort,
      color: colors.glass,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(
          Radius.circular(SuginaRadii.menu),
        ),
        side: BorderSide(color: colors.thread, width: 1),
      ),
      onSelected: (LocalTrackSort next) {
        setState(() => _trackSort = next);
        unawaited(_reloadAllData());
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<LocalTrackSort>>[
        _buildSortMenuItem(
          colors,
          LocalTrackSort.recentAdded,
          '最近添加',
          _trackSort == LocalTrackSort.recentAdded,
        ),
        _buildSortMenuItem(
          colors,
          LocalTrackSort.trackTitle,
          '曲名',
          _trackSort == LocalTrackSort.trackTitle,
        ),
        _buildSortMenuItem(
          colors,
          LocalTrackSort.artist,
          '作者',
          _trackSort == LocalTrackSort.artist,
        ),
        _buildSortMenuItem(
          colors,
          LocalTrackSort.albumTitle,
          '专辑名',
          _trackSort == LocalTrackSort.albumTitle,
        ),
      ],
      child: _SortTriggerLabel(label: label),
    );
  }

  PopupMenuItem<T> _buildSortMenuItem<T>(
    SuginaColors colors,
    T value,
    String title,
    bool selected,
  ) {
    return PopupMenuItem<T>(
      value: value,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              style: SuginaTypography.body.copyWith(
                fontSize: 15,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? colors.ink : colors.text,
              ),
            ),
          ),
          if (selected)
            FideluneIcon(
              FideluneIconId.check,
              size: 16,
              color: colors.tone,
            ),
        ],
      ),
    );
  }

  Widget _buildActiveTabBody(SuginaColors colors) {
    if (_loading) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.tone,
          ),
        ),
      );
    }

    switch (_mode) {
      case _LocalBrowserMode.albums:
        if (_albums.isEmpty) {
          return _buildEmptyListState();
        }
        return SuginaAlbumGrid(
          albums: _albums,
          columns: _sourcesColumns,
          controller: _albumsScrollCtrl,
          onColumnsChanged: (int next) => unawaited(_updateColumns(next)),
          onTapAlbum: (AlbumSummary a) =>
              widget.onOpenAlbum?.call(a.albumId, AlbumEntryMode.sources),
          onLongPressAlbum: widget.onAlbumLongPress != null
              ? (AlbumSummary a, Rect _) =>
                  widget.onAlbumLongPress!(a, AlbumEntryMode.sources)
              : null,
          bottomPadding: widget.bottomReservedPadding,
        );

      case _LocalBrowserMode.tracks:
        if (_tracks.isEmpty) {
          return _buildEmptyListState();
        }
        return ListView.separated(
          controller: _tracksScrollCtrl,
          padding: EdgeInsets.fromLTRB(
            20,
            6,
            12,
            widget.bottomReservedPadding,
          ),
          itemCount: _tracks.length,
          separatorBuilder: (_, _) =>
              Divider(height: 1, color: colors.line, indent: 56),
          itemBuilder: (BuildContext context, int index) {
            final TrackWithFile item = _tracks[index];
            return _LocalTrackRow(
              item: item,
              artworkBuilder: widget.artworkBuilder,
              onTap: () => unawaited(_handlePlayLocalTrack(index)),
              onMore: () => unawaited(
                _showAudioFileMenu(
                  file: item.file,
                  trackId: item.track.trackId,
                ),
              ),
            );
          },
        );

      case _LocalBrowserMode.folders:
        return _buildFolderBrowserBody(colors);
    }
  }

  Widget _buildEmptyListState() {
    if (_filter.hasTrackPredicates) {
      return Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            24,
            20,
            widget.bottomReservedPadding,
          ),
          child: SuginaEmptyState(
            icon: FideluneIconId.filter,
            title: '没有符合条件的音乐',
            message: '试试调整或清除当前筛选条件。',
            actionLabel: '清除筛选',
            onAction: _clearFilters,
          ),
        ),
      );
    }

    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          24,
          20,
          widget.bottomReservedPadding,
        ),
        child: SuginaEmptyState(
          icon: FideluneIconId.folder,
          title: '还没有音乐',
          message: '通过 iOS「文件」将音乐放入 Fidelune 的 Music 文件夹。',
          actionLabel: '导入说明',
          onAction: _openImportGuide,
        ),
      ),
    );
  }

  Widget _buildFolderBrowserBody(SuginaColors colors) {
    final List<String> segments =
        _currentFolderPath.isEmpty ? <String>[] : _currentFolderPath.split('/');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Breadcrumb bar under Documents/Music/
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: <Widget>[
              _BreadcrumbChip(
                label: 'Music',
                isCurrent: segments.isEmpty,
                onTap: () => unawaited(_navigateToFolder('')),
              ),
              for (int i = 0; i < segments.length; i++) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Center(
                    child: FideluneIcon(
                      FideluneIconId.right,
                      size: 13,
                      color: colors.mut,
                    ),
                  ),
                ),
                _BreadcrumbChip(
                  label: segments[i],
                  isCurrent: i == segments.length - 1,
                  onTap: () {
                    final String path = segments.sublist(0, i + 1).join('/');
                    unawaited(_navigateToFolder(path));
                  },
                ),
              ],
            ],
          ),
        ),
        const SuginaRuleDivider(horizontalInset: 20),
        Expanded(
          child: _folderEntries.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      24,
                      20,
                      widget.bottomReservedPadding,
                    ),
                    child: SuginaEmptyState(
                      icon: FideluneIconId.folder,
                      title: _currentFolderPath.isEmpty ? '还没有音乐' : '此文件夹为空',
                      message: _currentFolderPath.isEmpty
                          ? '通过 iOS「文件」将音乐放入 Fidelune 的 Music 文件夹。'
                          : '当前文件夹下没有已索引的音频文件或子文件夹。',
                      actionLabel: _currentFolderPath.isEmpty ? '导入说明' : '返回上一级',
                      onAction: _currentFolderPath.isEmpty
                          ? _openImportGuide
                          : () => unawaited(
                                _navigateToFolder(
                                  SafePathNormalizer.parentFolder(
                                    _currentFolderPath,
                                  ),
                                ),
                              ),
                    ),
                  ),
                )
              : ListView.separated(
                  controller: _foldersScrollCtrl,
                  padding: EdgeInsets.fromLTRB(
                    20,
                    8,
                    12,
                    widget.bottomReservedPadding,
                  ),
                  itemCount: _folderEntries.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: colors.line, indent: 44),
                  itemBuilder: (BuildContext context, int index) {
                    final MusicFolderEntry entry = _folderEntries[index];
                    if (entry.isDirectory) {
                      return _FolderEntryRow(
                        entry: entry,
                        onTap: () =>
                            unawaited(_navigateToFolder(entry.relativePath)),
                        onMenu: () => unawaited(_showFolderMenu(entry)),
                      );
                    }
                    return _FolderAudioFileRow(
                      entry: entry,
                      onTap: () => unawaited(_handleFolderAudioFileTap(entry)),
                      onMenu: () {
                        if (entry.file != null) {
                          unawaited(_showAudioFileMenu(file: entry.file!));
                        }
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// Secondary Scan Details screen listing `scan_runs` history stats,
/// `scan_issues` warnings/errors, and missing tracks with File Management entry.
class ScanDetailsPage extends StatefulWidget {
  const ScanDetailsPage({
    required this.database,
    required this.fileManagementService,
    required this.correctionService,
    required this.libraryService,
    super.key,
  });

  final FideluneDatabase database;
  final FileManagementService fileManagementService;
  final CorrectionAndRecoveryService correctionService;
  final LibraryService libraryService;

  @override
  State<ScanDetailsPage> createState() => _ScanDetailsPageState();
}

class _ScanDetailsPageState extends State<ScanDetailsPage> {
  List<ScanRunRow> _runs = const <ScanRunRow>[];
  List<ScanIssueRow> _issues = const <ScanIssueRow>[];
  List<({String trackId, String title, String sourceUri})> _missingTracks =
      const <({String trackId, String title, String sourceUri})>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final List<Map<String, Object?>> runRows = await widget.database.selectMaps(
      'SELECT * FROM scan_runs ORDER BY finished_at_ms DESC LIMIT 15;',
    );
    final List<Map<String, Object?>> issueRows = await widget.database
        .selectMaps(
      'SELECT * FROM scan_issues ORDER BY created_at_ms DESC LIMIT 100;',
    );
    final List<Map<String, Object?>> missingRows = await widget.database
        .selectMaps('''
SELECT t.track_id, t.title_raw, pf.source_uri
FROM tracks t
JOIN physical_files pf ON pf.file_id = t.file_id
WHERE pf.status = 'missing_file'
  AND t.status <> 'deleted_physical'
ORDER BY pf.source_uri ASC
LIMIT 100;''');

    if (!mounted) return;
    setState(() {
      _runs = runRows.map(ScanRunRow.fromMap).toList(growable: false);
      _issues = issueRows.map(ScanIssueRow.fromMap).toList(growable: false);
      _missingTracks = missingRows
          .map(
            (Map<String, Object?> r) => (
              trackId: (r['track_id'] as String?) ?? '',
              title: (r['title_raw'] as String?) ?? '',
              sourceUri: (r['source_uri'] as String?) ?? '',
            ),
          )
          .where((({String trackId, String title, String sourceUri}) e) =>
              e.trackId.isNotEmpty)
          .toList(growable: false);
      _loading = false;
    });
  }

  String _formatTimestamp(int ms) {
    if (ms <= 0) return '--';
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final String m = dt.month.toString().padLeft(2, '0');
    final String d = dt.day.toString().padLeft(2, '0');
    final String hh = dt.hour.toString().padLeft(2, '0');
    final String mm = dt.minute.toString().padLeft(2, '0');
    final String ss = dt.second.toString().padLeft(2, '0');
    return '$m-$d $hh:$mm:$ss';
  }

  String _triggerLabel(String trigger) {
    switch (trigger) {
      case 'initial':
        return '首次扫描';
      case 'manual':
        return '手动扫描';
      case 'app_launch':
        return '启动扫描';
      case 'foreground_resume':
        return '回前台扫描';
      case 'local_page_enter':
        return '进入本地页';
      case 'dir_dirty_hint':
        return '目录变动触发';
      default:
        return trigger;
    }
  }

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: colors.bg,
      body: SuginaPageCanvas(
        scene: SuginaPageScene.utility,
        showRootHeaderArt: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(height: topInset),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () => Navigator.of(context).maybePop(),
                    behavior: HitTestBehavior.opaque,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: FideluneIcon(
                          FideluneIconId.back,
                          size: 22,
                          color: colors.ink,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        '扫描详情',
                        style: SuginaTypography.subhead.copyWith(
                          color: colors.text,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),
            const SuginaRuleDivider(horizontalInset: 24),
            Expanded(
              child: _loading
                  ? Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.tone,
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      color: colors.tone,
                      backgroundColor: colors.glass,
                      onRefresh: _load,
                      child: ListView(
                        padding: EdgeInsets.fromLTRB(
                          20,
                          14,
                          20,
                          bottomInset + 36,
                        ),
                        children: <Widget>[
                          Text(
                            '原始文件缺失（${_missingTracks.length}）',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 14,
                              color: colors.tone,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (_missingTracks.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6, bottom: 16),
                              child: Text(
                                '没有待处理的缺失文件。',
                                style: SuginaTypography.small.copyWith(
                                  color: colors.mut,
                                ),
                              ),
                            )
                          else
                            SuginaCardGroup(
                              padding: EdgeInsets.zero,
                              children: _missingTracks.map(
                                (({String trackId, String title, String sourceUri}) item) {
                                  return GestureDetector(
                                    onTap: () {
                                      unawaited(
                                        Navigator.of(context).push<void>(
                                          MaterialPageRoute<void>(
                                            builder: (BuildContext context) =>
                                                FileManagementPage(
                                              database: widget.database,
                                              fileManagementService:
                                                  widget.fileManagementService,
                                              correctionService:
                                                  widget.correctionService,
                                              libraryService:
                                                  widget.libraryService,
                                              trackId: item.trackId,
                                            ),
                                          ),
                                        ).then((_) => _load()),
                                      );
                                    },
                                    behavior: HitTestBehavior.opaque,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 11,
                                      ),
                                      child: Row(
                                        children: <Widget>[
                                          FideluneIcon(
                                            FideluneIconId.music,
                                            size: 18,
                                            color: colors.danger,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: <Widget>[
                                                Text(
                                                  item.title.isNotEmpty
                                                      ? item.title
                                                      : SafePathNormalizer
                                                          .fileName(
                                                            item.sourceUri,
                                                          ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: SuginaTypography.body
                                                      .copyWith(
                                                    fontSize: 15,
                                                    color: colors.text,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  'Documents/Music/${item.sourceUri}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: SuginaTypography.small
                                                      .copyWith(
                                                    color: colors.mut,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          FideluneIcon(
                                            FideluneIconId.right,
                                            size: 15,
                                            color: colors.gold,
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ).toList(growable: false),
                            ),

                          Text(
                            '扫描异常与冲突（${_issues.length}）',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 14,
                              color: colors.tone,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (_issues.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6, bottom: 16),
                              child: Text(
                                '暂无扫描异常记录。',
                                style: SuginaTypography.small.copyWith(
                                  color: colors.mut,
                                ),
                              ),
                            )
                          else
                            SuginaCardGroup(
                              padding: EdgeInsets.zero,
                              children: _issues.map((ScanIssueRow issue) {
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: FideluneIcon(
                                          FideluneIconId.warning,
                                          size: 17,
                                          color: colors.danger,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              issue.issueCode,
                                              style: SuginaTypography.body
                                                  .copyWith(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: colors.text,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              issue.relativePath,
                                              style: SuginaTypography.small
                                                  .copyWith(color: colors.tone),
                                            ),
                                            if (issue
                                                .detailMessage
                                                .isNotEmpty) ...<Widget>[
                                              const SizedBox(height: 2),
                                              Text(
                                                issue.detailMessage,
                                                style: SuginaTypography.small
                                                    .copyWith(
                                                  color: colors.mut,
                                                  height: 1.4,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(growable: false),
                            ),

                          Text(
                            '最近扫描记录（${_runs.length}）',
                            style: SuginaTypography.small.copyWith(
                              fontSize: 14,
                              color: colors.tone,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (_runs.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                '尚无扫描记录。',
                                style: SuginaTypography.small.copyWith(
                                  color: colors.mut,
                                ),
                              ),
                            )
                          else
                            SuginaCardGroup(
                              padding: EdgeInsets.zero,
                              children: _runs.map((ScanRunRow run) {
                                final int totalMs = run.stageAMs +
                                    run.stageBMs +
                                    run.dbCommitMs;
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Row(
                                        children: <Widget>[
                                          Text(
                                            _triggerLabel(run.triggerSource),
                                            style: SuginaTypography.body
                                                .copyWith(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: colors.text,
                                            ),
                                          ),
                                          const Spacer(),
                                          Text(
                                            _formatTimestamp(run.finishedAtMs),
                                            style: SuginaTypography.small
                                                .copyWith(
                                              fontSize: 12,
                                              color: colors.mut,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '新增 ${run.filesAdded} · 重关联 ${run.filesRebound} · 变更 ${run.filesModified} · 缺失 ${run.filesMissing} · 冲突 ${run.filesConflicts} · 错误 ${run.errorsCount}',
                                        style: SuginaTypography.small.copyWith(
                                          color: colors.mut,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '检查 ${run.statInspected} 项 · 解析 ${run.metadataParses} 首 · 耗时 $totalMs ms'
                                        '${run.completedFullEnum ? '' : '（未完整枚举）'}',
                                        style: SuginaTypography.small.copyWith(
                                          fontSize: 12,
                                          color: colors.mut,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(growable: false),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Private helper widgets
// -----------------------------------------------------------------------------

class _LocalModeSegmentedControl extends StatelessWidget {
  const _LocalModeSegmentedControl({
    required this.selected,
    required this.onChanged,
  });

  final _LocalBrowserMode selected;
  final ValueChanged<_LocalBrowserMode> onChanged;

  static const List<(_LocalBrowserMode, String)> _items =
      <(_LocalBrowserMode, String)>[
    (_LocalBrowserMode.albums, '专辑'),
    (_LocalBrowserMode.tracks, '曲目'),
    (_LocalBrowserMode.folders, '文件夹'),
  ];

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.soft,
        borderRadius: const BorderRadius.all(Radius.circular(9)),
        border: Border.all(color: colors.line, width: 1),
      ),
      child: Row(
        children: _items.map(((_LocalBrowserMode, String) item) {
          final bool active = item.$1 == selected;
          return Expanded(
            child: GestureDetector(
              onTap: () => onChanged(item.$1),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: SuginaMotion.durationOf(context, SuginaMotion.standard),
                curve: SuginaMotion.curve,
                height: 34,
                decoration: BoxDecoration(
                  color: active ? colors.ink : Colors.transparent,
                  borderRadius: const BorderRadius.all(Radius.circular(6)),
                ),
                alignment: Alignment.center,
                child: Text(
                  item.$2,
                  style: SuginaTypography.small.copyWith(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: active ? colors.ivory : colors.text,
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _FilterDimensionPill extends StatelessWidget {
  const _FilterDimensionPill({
    required this.label,
    required this.activeCount,
    required this.onTap,
  });

  final String label;
  final int activeCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final bool active = activeCount > 0;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: active ? colors.ink : null,
          gradient: active ? null : colors.cardstockGradient,
          borderRadius: const BorderRadius.all(
            Radius.circular(SuginaRadii.pill),
          ),
          border: Border.all(
            color: active ? colors.ink : colors.line,
            width: 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                active ? '$label · $activeCount' : label,
                style: SuginaTypography.small.copyWith(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? colors.ivory : colors.tone,
                ),
              ),
              const SizedBox(width: 4),
              FideluneIcon(
                FideluneIconId.down,
                size: 12,
                color: active ? colors.ivory : colors.tone,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DismissibleFilterPill extends StatelessWidget {
  const _DismissibleFilterPill({
    required this.label,
    required this.onDismiss,
  });

  final String label;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: onDismiss,
        behavior: HitTestBehavior.opaque,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.tint,
            borderRadius: const BorderRadius.all(
              Radius.circular(SuginaRadii.pill),
            ),
            border: Border.all(color: colors.thread, width: 1),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  style: SuginaTypography.small.copyWith(
                    fontSize: 12,
                    color: colors.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 5),
                FideluneIcon(
                  FideluneIconId.close,
                  size: 12,
                  color: colors.ink,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectableFilterChip extends StatelessWidget {
  const _SelectableFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? colors.ink : colors.glass,
          borderRadius: const BorderRadius.all(
            Radius.circular(SuginaRadii.pill),
          ),
          border: Border.all(
            color: selected ? colors.ink : colors.line,
            width: 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: Text(
            label,
            style: SuginaTypography.small.copyWith(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? colors.ivory : colors.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _SortTriggerLabel extends StatelessWidget {
  const _SortTriggerLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '排序：$label',
            style: SuginaTypography.small.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: colors.tone,
            ),
          ),
          const SizedBox(width: 4),
          FideluneIcon(
            FideluneIconId.down,
            size: 13,
            color: colors.tone,
          ),
        ],
      ),
    );
  }
}

class _LocalTrackRow extends StatelessWidget {
  const _LocalTrackRow({
    required this.item,
    required this.onTap,
    required this.onMore,
    this.artworkBuilder,
  });

  final TrackWithFile item;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final SuginaArtworkBuilder? artworkBuilder;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(SuginaRadii.cover),
    );
    final Widget art = artworkBuilder != null
        ? artworkBuilder!(
            context,
            item.track.artworkSha256 ?? item.file.artworkSha256,
            width: 44,
            height: 44,
            borderRadius: radius,
            fallbackTitle: item.track.titleRaw,
          )
        : buildDefaultSuginaArtwork(
            context,
            artworkSha256: item.track.artworkSha256 ?? item.file.artworkSha256,
            width: 44,
            height: 44,
            borderRadius: radius,
            fallbackTitle: item.track.titleRaw,
            fallbackIcon: FideluneIconId.music,
          );

    final SuginaAudioQuality? quality = item.track.audioBadge == 'hi_res'
        ? SuginaAudioQuality.hiRes
        : (item.track.audioBadge == 'cd' ? SuginaAudioQuality.cd : null);

    return GestureDetector(
      onTap: onTap,
      onLongPress: onMore,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: <Widget>[
              art,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.track.titleRaw.isNotEmpty
                          ? item.track.titleRaw
                          : SafePathNormalizer.fileName(item.file.sourceUri),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SuginaTypography.body.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: colors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            <String>[
                              if (item.track.artistRaw.isNotEmpty)
                                item.track.artistRaw,
                              if ((item.nativeAlbumTitle ?? item.track.albumRaw)
                                  .isNotEmpty)
                                item.nativeAlbumTitle ?? item.track.albumRaw,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SuginaTypography.small.copyWith(
                              color: colors.mut,
                            ),
                          ),
                        ),
                        if (quality != null) ...<Widget>[
                          const SizedBox(width: 6),
                          SuginaAudioBadge(quality: quality),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                formatTrackDurationMs(item.track.durationMs),
                style: SuginaTypography.small.copyWith(
                  color: colors.mut,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              GestureDetector(
                onTap: onMore,
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: FideluneIcon(
                      FideluneIconId.more,
                      size: 18,
                      color: colors.mut,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BreadcrumbChip extends StatelessWidget {
  const _BreadcrumbChip({
    required this.label,
    required this.isCurrent,
    required this.onTap,
  });

  final String label;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: isCurrent ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Text(
            label,
            style: SuginaTypography.small.copyWith(
              fontSize: 13,
              fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
              color: isCurrent ? colors.text : colors.tone,
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderEntryRow extends StatelessWidget {
  const _FolderEntryRow({
    required this.entry,
    required this.onTap,
    required this.onMenu,
  });

  final MusicFolderEntry entry;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onMenu,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          children: <Widget>[
            FideluneIcon(
              FideluneIconId.folder,
              size: 22,
              color: colors.tone,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SuginaTypography.body.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: colors.text,
                          ),
                        ),
                      ),
                      if (entry.hasCustomAlbum) ...<Widget>[
                        const SizedBox(width: 6),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.tint,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(SuginaRadii.badge),
                            ),
                            border: Border.all(color: colors.thread, width: 0.8),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            child: Text(
                              '自设专辑',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: colors.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${entry.childFileCount} 个音频文件',
                    style: SuginaTypography.small.copyWith(color: colors.mut),
                  ),
                ],
              ),
            ),
            GestureDetector(
              onTap: onMenu,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.more,
                    size: 18,
                    color: colors.mut,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FolderAudioFileRow extends StatelessWidget {
  const _FolderAudioFileRow({
    required this.entry,
    required this.onTap,
    required this.onMenu,
  });

  final MusicFolderEntry entry;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    final PhysicalFileRow? pf = entry.file;
    final bool playable = pf?.isPlayableStatus ?? false;

    return GestureDetector(
      onTap: onTap,
      onLongPress: onMenu,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          children: <Widget>[
            FideluneIcon(
              FideluneIconId.music,
              size: 20,
              color: playable ? colors.tone : colors.danger,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.body.copyWith(
                      fontSize: 15,
                      color: playable ? colors.text : colors.mut,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    pf == null
                        ? ''
                        : '${pf.codec.toUpperCase()} · ${formatFileSizeBytes(pf.fileSizeBytes)}'
                            '${pf.isCueImage ? ' · CUE 整轨（${entry.trackCount} 首）' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SuginaTypography.small.copyWith(color: colors.mut),
                  ),
                ],
              ),
            ),
            GestureDetector(
              onTap: onMenu,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: FideluneIcon(
                    FideluneIconId.more,
                    size: 18,
                    color: colors.mut,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetActionTile extends StatelessWidget {
  const _SheetActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final FideluneIconId icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: <Widget>[
              FideluneIcon(icon, size: 19, color: colors.tone),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: SuginaTypography.body.copyWith(
                    fontSize: 15,
                    color: colors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final SuginaColors colors = context.sugina;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: SuginaTypography.small.copyWith(color: colors.mut),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: SuginaTypography.small.copyWith(
                color: colors.text,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
