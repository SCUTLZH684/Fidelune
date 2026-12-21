import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// Immutable database row & query projection models for Fidelune Schema v1.
///
/// Strictly aligns with `docs/architecture/DATA_AND_MODULE_DESIGN.md` §2, §5,
/// §6, §7, §8.

int _asInt(Object? v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is bool) return v ? 1 : 0;
  return fallback;
}

int? _asNullableInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is bool) return v ? 1 : 0;
  return null;
}

double _asDouble(Object? v, [double fallback = 0.0]) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return fallback;
}

bool _asBool(Object? v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is int) return v != 0;
  if (v is num) return v != 0;
  return fallback;
}

String _asString(Object? v, [String fallback = '']) {
  if (v is String) return v;
  return fallback;
}

String? _asNullableString(Object? v) {
  if (v == null) return null;
  if (v is String) return v;
  return v.toString();
}

@immutable
class PhysicalFileRow {
  const PhysicalFileRow({
    required this.fileId,
    this.sourceType = 'local',
    required this.sourceUri,
    this.pathSpelling,
    required this.fileSizeBytes,
    required this.mtimeNs,
    this.revision = 1,
    this.volumeKey,
    this.identitySession,
    this.fsResourceId,
    this.documentId,
    this.generationId,
    this.fileProtection,
    required this.codec,
    this.isLossless = false,
    this.isDsd = false,
    this.sampleRate = 0,
    this.bitDepth,
    this.channels = 0,
    this.bitrateKbps,
    this.totalPcmFrames = 0,
    this.durationMs = 0,
    this.quickHashAlgo = '4pt_192k_v1',
    this.quickContentHash,
    this.fullContentHash,
    this.audioDigestV1,
    this.artworkSha256,
    this.isCueImage = false,
    this.cueRelativePath,
    this.cueSha256,
    this.cueSizeBytes,
    this.cueMtimeNs,
    this.status = 'active',
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  factory PhysicalFileRow.fromMap(Map<String, Object?> m, {String prefix = ''}) {
    return PhysicalFileRow(
      fileId: _asString(m['${prefix}file_id']),
      sourceType: _asString(m['${prefix}source_type'], 'local'),
      sourceUri: _asString(m['${prefix}source_uri']),
      pathSpelling: _asNullableString(m['${prefix}path_spelling']),
      fileSizeBytes: _asInt(m['${prefix}file_size_bytes']),
      mtimeNs: _asInt(m['${prefix}mtime_ns']),
      revision: _asInt(m['${prefix}revision'], 1),
      volumeKey: _asNullableString(m['${prefix}volume_key']),
      identitySession: _asNullableString(m['${prefix}identity_session']),
      fsResourceId: _asNullableString(m['${prefix}fs_resource_id']),
      documentId: _asNullableInt(m['${prefix}document_id']),
      generationId: _asNullableString(m['${prefix}generation_id']),
      fileProtection: _asNullableString(m['${prefix}file_protection']),
      codec: _asString(m['${prefix}codec']),
      isLossless: _asBool(m['${prefix}is_lossless']),
      isDsd: _asBool(m['${prefix}is_dsd']),
      sampleRate: _asInt(m['${prefix}sample_rate']),
      bitDepth: _asNullableInt(m['${prefix}bit_depth']),
      channels: _asInt(m['${prefix}channels']),
      bitrateKbps: _asNullableInt(m['${prefix}bitrate_kbps']),
      totalPcmFrames: _asInt(m['${prefix}total_pcm_frames']),
      durationMs: _asInt(m['${prefix}duration_ms']),
      quickHashAlgo: _asString(m['${prefix}quick_hash_algo'], '4pt_192k_v1'),
      quickContentHash: _asNullableString(m['${prefix}quick_content_hash']),
      fullContentHash: _asNullableString(m['${prefix}full_content_hash']),
      audioDigestV1: _asNullableString(m['${prefix}audio_digest_v1']),
      artworkSha256: _asNullableString(m['${prefix}artwork_sha256']),
      isCueImage: _asBool(m['${prefix}is_cue_image']),
      cueRelativePath: _asNullableString(m['${prefix}cue_relative_path']),
      cueSha256: _asNullableString(m['${prefix}cue_sha256']),
      cueSizeBytes: _asNullableInt(m['${prefix}cue_size_bytes']),
      cueMtimeNs: _asNullableInt(m['${prefix}cue_mtime_ns']),
      status: _asString(m['${prefix}status'], 'active'),
      createdAtMs: _asInt(m['${prefix}created_at_ms']),
      updatedAtMs: _asInt(m['${prefix}updated_at_ms']),
    );
  }

  final String fileId;
  final String sourceType;
  final String sourceUri;
  final String? pathSpelling;
  final int fileSizeBytes;
  final int mtimeNs;
  final int revision;
  final String? volumeKey;
  final String? identitySession;
  final String? fsResourceId;
  final int? documentId;
  final String? generationId;
  final String? fileProtection;
  final String codec;
  final bool isLossless;
  final bool isDsd;
  final int sampleRate;
  final int? bitDepth;
  final int channels;
  final int? bitrateKbps;
  final int totalPcmFrames;
  final int durationMs;
  final String quickHashAlgo;
  final String? quickContentHash;
  final String? fullContentHash;
  final String? audioDigestV1;
  final String? artworkSha256;
  final bool isCueImage;
  final String? cueRelativePath;
  final String? cueSha256;
  final int? cueSizeBytes;
  final int? cueMtimeNs;
  final String status;
  final int createdAtMs;
  final int updatedAtMs;

  bool get isPlayableStatus => status == 'active' && codec != 'unreadable';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhysicalFileRow &&
          fileId == other.fileId &&
          sourceType == other.sourceType &&
          sourceUri == other.sourceUri &&
          pathSpelling == other.pathSpelling &&
          fileSizeBytes == other.fileSizeBytes &&
          mtimeNs == other.mtimeNs &&
          revision == other.revision &&
          volumeKey == other.volumeKey &&
          identitySession == other.identitySession &&
          fsResourceId == other.fsResourceId &&
          documentId == other.documentId &&
          generationId == other.generationId &&
          fileProtection == other.fileProtection &&
          codec == other.codec &&
          isLossless == other.isLossless &&
          isDsd == other.isDsd &&
          sampleRate == other.sampleRate &&
          bitDepth == other.bitDepth &&
          channels == other.channels &&
          bitrateKbps == other.bitrateKbps &&
          totalPcmFrames == other.totalPcmFrames &&
          durationMs == other.durationMs &&
          quickHashAlgo == other.quickHashAlgo &&
          quickContentHash == other.quickContentHash &&
          fullContentHash == other.fullContentHash &&
          audioDigestV1 == other.audioDigestV1 &&
          artworkSha256 == other.artworkSha256 &&
          isCueImage == other.isCueImage &&
          cueRelativePath == other.cueRelativePath &&
          cueSha256 == other.cueSha256 &&
          cueSizeBytes == other.cueSizeBytes &&
          cueMtimeNs == other.cueMtimeNs &&
          status == other.status &&
          createdAtMs == other.createdAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    fileId,
    sourceType,
    sourceUri,
    pathSpelling,
    fileSizeBytes,
    mtimeNs,
    revision,
    volumeKey,
    identitySession,
    fsResourceId,
    documentId,
    generationId,
    fileProtection,
    codec,
    isLossless,
    isDsd,
    sampleRate,
    bitDepth,
    channels,
    bitrateKbps,
    totalPcmFrames,
    durationMs,
    quickHashAlgo,
    quickContentHash,
    fullContentHash,
    audioDigestV1,
    artworkSha256,
    isCueImage,
    cueRelativePath,
    cueSha256,
    cueSizeBytes,
    cueMtimeNs,
    status,
    createdAtMs,
    updatedAtMs,
  ]);
}

@immutable
class AlbumRow {
  const AlbumRow({
    required this.albumId,
    this.sourceType = 'local',
    this.albumKind = 'native',
    required this.originKey,
    required this.folderRelPath,
    this.folderFsResId,
    this.folderSession,
    this.folderVolumeKey,
    this.favoriteRev = 0,
    required this.titleRaw,
    required this.titleDisplay,
    this.artistDisplay = '',
    this.year,
    this.releaseDateRaw,
    this.recordLabelRaw,
    this.copyrightRaw,
    this.descriptionRaw,
    this.coverArtworkSha256,
    this.badgeFlags = 0,
    this.contentSizeSig,
    this.contentFullSig,
    this.status = 'active',
    required this.addedAtMs,
    required this.updatedAtMs,
  });

  factory AlbumRow.fromMap(Map<String, Object?> m, {String prefix = ''}) {
    return AlbumRow(
      albumId: _asString(m['${prefix}album_id']),
      sourceType: _asString(m['${prefix}source_type'], 'local'),
      albumKind: _asString(m['${prefix}album_kind'], 'native'),
      originKey: _asString(m['${prefix}origin_key']),
      folderRelPath: _asString(m['${prefix}folder_rel_path']),
      folderFsResId: _asNullableString(m['${prefix}folder_fs_res_id']),
      folderSession: _asNullableString(m['${prefix}folder_session']),
      folderVolumeKey: _asNullableString(m['${prefix}folder_volume_key']),
      favoriteRev: _asInt(m['${prefix}favorite_rev']),
      titleRaw: _asString(m['${prefix}title_raw']),
      titleDisplay: _asString(m['${prefix}title_display']),
      artistDisplay: _asString(m['${prefix}artist_display']),
      year: _asNullableInt(m['${prefix}year']),
      releaseDateRaw: _asNullableString(m['${prefix}release_date_raw']),
      recordLabelRaw: _asNullableString(m['${prefix}record_label_raw']),
      copyrightRaw: _asNullableString(m['${prefix}copyright_raw']),
      descriptionRaw: _asNullableString(m['${prefix}description_raw']),
      coverArtworkSha256: _asNullableString(
        m['${prefix}cover_artwork_sha256'],
      ),
      badgeFlags: _asInt(m['${prefix}badge_flags']),
      contentSizeSig: _asNullableString(m['${prefix}content_size_sig']),
      contentFullSig: _asNullableString(m['${prefix}content_full_sig']),
      status: _asString(m['${prefix}status'], 'active'),
      addedAtMs: _asInt(m['${prefix}added_at_ms']),
      updatedAtMs: _asInt(m['${prefix}updated_at_ms']),
    );
  }

  final String albumId;
  final String sourceType;
  final String albumKind;
  final String originKey;
  final String folderRelPath;
  final String? folderFsResId;
  final String? folderSession;
  final String? folderVolumeKey;
  final int favoriteRev;
  final String titleRaw;
  final String titleDisplay;
  final String artistDisplay;
  final int? year;
  final String? releaseDateRaw;
  final String? recordLabelRaw;
  final String? copyrightRaw;
  final String? descriptionRaw;
  final String? coverArtworkSha256;
  final int badgeFlags;
  final String? contentSizeSig;
  final String? contentFullSig;
  final String status;
  final int addedAtMs;
  final int updatedAtMs;

  bool get hasCdBadge => (badgeFlags & 1) != 0;
  bool get hasHiResBadge => (badgeFlags & 2) != 0;
  bool get isNative => albumKind == 'native';
  bool get isCustomFolder => albumKind == 'custom_folder';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumRow &&
          albumId == other.albumId &&
          sourceType == other.sourceType &&
          albumKind == other.albumKind &&
          originKey == other.originKey &&
          folderRelPath == other.folderRelPath &&
          folderFsResId == other.folderFsResId &&
          folderSession == other.folderSession &&
          folderVolumeKey == other.folderVolumeKey &&
          favoriteRev == other.favoriteRev &&
          titleRaw == other.titleRaw &&
          titleDisplay == other.titleDisplay &&
          artistDisplay == other.artistDisplay &&
          year == other.year &&
          releaseDateRaw == other.releaseDateRaw &&
          recordLabelRaw == other.recordLabelRaw &&
          copyrightRaw == other.copyrightRaw &&
          descriptionRaw == other.descriptionRaw &&
          coverArtworkSha256 == other.coverArtworkSha256 &&
          badgeFlags == other.badgeFlags &&
          contentSizeSig == other.contentSizeSig &&
          contentFullSig == other.contentFullSig &&
          status == other.status &&
          addedAtMs == other.addedAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    albumId,
    sourceType,
    albumKind,
    originKey,
    folderRelPath,
    folderFsResId,
    folderSession,
    folderVolumeKey,
    favoriteRev,
    titleRaw,
    titleDisplay,
    artistDisplay,
    year,
    releaseDateRaw,
    recordLabelRaw,
    copyrightRaw,
    descriptionRaw,
    coverArtworkSha256,
    badgeFlags,
    contentSizeSig,
    contentFullSig,
    status,
    addedAtMs,
    updatedAtMs,
  ]);
}

@immutable
class TrackRow {
  const TrackRow({
    required this.trackId,
    required this.fileId,
    required this.nativeAlbumId,
    this.isCueTrack = false,
    this.cueTrackNo = 0,
    this.startFrame = 0,
    this.endFrame,
    this.pregapStartFrame,
    required this.titleRaw,
    this.artistRaw = '',
    this.albumRaw = '',
    this.albumArtistRaw = '',
    this.composerRaw = '',
    this.genreRaw = '',
    this.year,
    this.discNumber = 1,
    this.discTotal,
    this.trackNumber = 0,
    this.trackTotal,
    this.durationMs = 0,
    this.audioBadge = 'none',
    this.artworkSha256,
    this.hasEmbeddedLyrics = false,
    this.rawTagsJson,
    this.favoriteRev = 0,
    this.hasEverPlayed = false,
    this.hasCompleted80Pct = false,
    this.playCount = 0,
    this.firstPlayedAtMs,
    this.lastPlayedAtMs,
    this.status = 'active',
    required this.addedAtMs,
    required this.updatedAtMs,
  });

  factory TrackRow.fromMap(Map<String, Object?> m, {String prefix = ''}) {
    return TrackRow(
      trackId: _asString(m['${prefix}track_id']),
      fileId: _asString(m['${prefix}file_id']),
      nativeAlbumId: _asString(m['${prefix}native_album_id']),
      isCueTrack: _asBool(m['${prefix}is_cue_track']),
      cueTrackNo: _asInt(m['${prefix}cue_track_no']),
      startFrame: _asInt(m['${prefix}start_frame']),
      endFrame: _asNullableInt(m['${prefix}end_frame']),
      pregapStartFrame: _asNullableInt(m['${prefix}pregap_start_frame']),
      titleRaw: _asString(m['${prefix}title_raw']),
      artistRaw: _asString(m['${prefix}artist_raw']),
      albumRaw: _asString(m['${prefix}album_raw']),
      albumArtistRaw: _asString(m['${prefix}album_artist_raw']),
      composerRaw: _asString(m['${prefix}composer_raw']),
      genreRaw: _asString(m['${prefix}genre_raw']),
      year: _asNullableInt(m['${prefix}year']),
      discNumber: _asInt(m['${prefix}disc_number'], 1),
      discTotal: _asNullableInt(m['${prefix}disc_total']),
      trackNumber: _asInt(m['${prefix}track_number']),
      trackTotal: _asNullableInt(m['${prefix}track_total']),
      durationMs: _asInt(m['${prefix}duration_ms']),
      audioBadge: _asString(m['${prefix}audio_badge'], 'none'),
      artworkSha256: _asNullableString(m['${prefix}artwork_sha256']),
      hasEmbeddedLyrics: _asBool(m['${prefix}has_embedded_lyrics']),
      rawTagsJson: _asNullableString(m['${prefix}raw_tags_json']),
      favoriteRev: _asInt(m['${prefix}favorite_rev']),
      hasEverPlayed: _asBool(m['${prefix}has_ever_played']),
      hasCompleted80Pct: _asBool(m['${prefix}has_completed_80pct']),
      playCount: _asInt(m['${prefix}play_count']),
      firstPlayedAtMs: _asNullableInt(m['${prefix}first_played_at_ms']),
      lastPlayedAtMs: _asNullableInt(m['${prefix}last_played_at_ms']),
      status: _asString(m['${prefix}status'], 'active'),
      addedAtMs: _asInt(m['${prefix}added_at_ms']),
      updatedAtMs: _asInt(m['${prefix}updated_at_ms']),
    );
  }

  final String trackId;
  final String fileId;
  final String nativeAlbumId;
  final bool isCueTrack;
  final int cueTrackNo;
  final int startFrame;
  final int? endFrame;
  final int? pregapStartFrame;
  final String titleRaw;
  final String artistRaw;
  final String albumRaw;
  final String albumArtistRaw;
  final String composerRaw;
  final String genreRaw;
  final int? year;
  final int discNumber;
  final int? discTotal;
  final int trackNumber;
  final int? trackTotal;
  final int durationMs;
  final String audioBadge;
  final String? artworkSha256;
  final bool hasEmbeddedLyrics;
  final String? rawTagsJson;
  final int favoriteRev;
  final bool hasEverPlayed;
  final bool hasCompleted80Pct;
  final int playCount;
  final int? firstPlayedAtMs;
  final int? lastPlayedAtMs;
  final String status;
  final int addedAtMs;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackRow &&
          trackId == other.trackId &&
          fileId == other.fileId &&
          nativeAlbumId == other.nativeAlbumId &&
          isCueTrack == other.isCueTrack &&
          cueTrackNo == other.cueTrackNo &&
          startFrame == other.startFrame &&
          endFrame == other.endFrame &&
          pregapStartFrame == other.pregapStartFrame &&
          titleRaw == other.titleRaw &&
          artistRaw == other.artistRaw &&
          albumRaw == other.albumRaw &&
          albumArtistRaw == other.albumArtistRaw &&
          composerRaw == other.composerRaw &&
          genreRaw == other.genreRaw &&
          year == other.year &&
          discNumber == other.discNumber &&
          discTotal == other.discTotal &&
          trackNumber == other.trackNumber &&
          trackTotal == other.trackTotal &&
          durationMs == other.durationMs &&
          audioBadge == other.audioBadge &&
          artworkSha256 == other.artworkSha256 &&
          hasEmbeddedLyrics == other.hasEmbeddedLyrics &&
          rawTagsJson == other.rawTagsJson &&
          favoriteRev == other.favoriteRev &&
          hasEverPlayed == other.hasEverPlayed &&
          hasCompleted80Pct == other.hasCompleted80Pct &&
          playCount == other.playCount &&
          firstPlayedAtMs == other.firstPlayedAtMs &&
          lastPlayedAtMs == other.lastPlayedAtMs &&
          status == other.status &&
          addedAtMs == other.addedAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    trackId,
    fileId,
    nativeAlbumId,
    isCueTrack,
    cueTrackNo,
    startFrame,
    endFrame,
    pregapStartFrame,
    titleRaw,
    artistRaw,
    albumRaw,
    albumArtistRaw,
    composerRaw,
    genreRaw,
    year,
    discNumber,
    discTotal,
    trackNumber,
    trackTotal,
    durationMs,
    audioBadge,
    artworkSha256,
    hasEmbeddedLyrics,
    rawTagsJson,
    favoriteRev,
    hasEverPlayed,
    hasCompleted80Pct,
    playCount,
    firstPlayedAtMs,
    lastPlayedAtMs,
    status,
    addedAtMs,
    updatedAtMs,
  ]);
}

/// Summary card projection for Library Home (P1 A) and Local Albums (P10 A).
@immutable
class AlbumSummary {
  const AlbumSummary({
    required this.album,
    this.effectiveFavMs,
    this.isAlbumFavorited = false,
    this.favoritedTrackCount = 0,
    this.activeTrackCount = 0,
    this.totalDurationMs = 0,
    this.badgeFlagsOverride,
  });

  factory AlbumSummary.fromMap(Map<String, Object?> m) {
    final album = AlbumRow.fromMap(m);
    return AlbumSummary(
      album: album,
      effectiveFavMs: _asNullableInt(m['effective_fav_ms']),
      isAlbumFavorited: _asBool(m['is_album_favorited']),
      favoritedTrackCount: _asInt(m['favorited_track_count']),
      activeTrackCount: _asInt(m['active_track_count']),
      totalDurationMs: _asInt(m['total_duration_ms']),
      badgeFlagsOverride: _asNullableInt(m['computed_badge_flags']),
    );
  }

  final AlbumRow album;
  final int? effectiveFavMs;
  final bool isAlbumFavorited;
  final int favoritedTrackCount;
  final int activeTrackCount;
  final int totalDurationMs;
  final int? badgeFlagsOverride;

  String get albumId => album.albumId;
  int get effectiveBadgeFlags => badgeFlagsOverride ?? album.badgeFlags;
  bool get hasCdBadge => (effectiveBadgeFlags & 1) != 0;
  bool get hasHiResBadge => (effectiveBadgeFlags & 2) != 0;

  /// Per §5 P1 A: when entered from Library Home, if the album has single-track
  /// favorites, default to the collapsed favorites subset first.
  bool get defaultsToFavoritesSubset => favoritedTrackCount > 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumSummary &&
          album == other.album &&
          effectiveFavMs == other.effectiveFavMs &&
          isAlbumFavorited == other.isAlbumFavorited &&
          favoritedTrackCount == other.favoritedTrackCount &&
          activeTrackCount == other.activeTrackCount &&
          totalDurationMs == other.totalDurationMs &&
          badgeFlagsOverride == other.badgeFlagsOverride;

  @override
  int get hashCode => Object.hash(
    album,
    effectiveFavMs,
    isAlbumFavorited,
    favoritedTrackCount,
    activeTrackCount,
    totalDurationMs,
    badgeFlagsOverride,
  );
}

/// Joined view of a `TrackRow` with its backing `PhysicalFileRow` and native
/// album metadata.
@immutable
class TrackWithFile {
  const TrackWithFile({
    required this.track,
    required this.file,
    this.nativeAlbumTitle,
    this.nativeAlbumStatus,
    this.isFavorited = false,
  });

  final TrackRow track;
  final PhysicalFileRow file;
  final String? nativeAlbumTitle;
  final String? nativeAlbumStatus;
  final bool isFavorited;

  bool get isPlayable =>
      track.status == 'active' &&
      file.isPlayableStatus &&
      (nativeAlbumStatus == null || nativeAlbumStatus == 'active');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackWithFile &&
          track == other.track &&
          file == other.file &&
          nativeAlbumTitle == other.nativeAlbumTitle &&
          nativeAlbumStatus == other.nativeAlbumStatus &&
          isFavorited == other.isFavorited;

  @override
  int get hashCode => Object.hash(
    track,
    file,
    nativeAlbumTitle,
    nativeAlbumStatus,
    isFavorited,
  );
}

@immutable
class PlaylistRow {
  const PlaylistRow({
    required this.playlistId,
    required this.name,
    required this.nameNorm,
    this.isSystem = false,
    this.systemKind,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  factory PlaylistRow.fromMap(Map<String, Object?> m) {
    return PlaylistRow(
      playlistId: _asString(m['playlist_id']),
      name: _asString(m['name']),
      nameNorm: _asString(m['name_norm']),
      isSystem: _asBool(m['is_system']),
      systemKind: _asNullableString(m['system_kind']),
      createdAtMs: _asInt(m['created_at_ms']),
      updatedAtMs: _asInt(m['updated_at_ms']),
    );
  }

  final String playlistId;
  final String name;
  final String nameNorm;
  final bool isSystem;
  final String? systemKind;
  final int createdAtMs;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaylistRow &&
          playlistId == other.playlistId &&
          name == other.name &&
          nameNorm == other.nameNorm &&
          isSystem == other.isSystem &&
          systemKind == other.systemKind &&
          createdAtMs == other.createdAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hash(
    playlistId,
    name,
    nameNorm,
    isSystem,
    systemKind,
    createdAtMs,
    updatedAtMs,
  );
}

@immutable
class PlaylistItemView {
  const PlaylistItemView({
    required this.itemId,
    required this.playlistId,
    required this.trackId,
    required this.sortOrder,
    required this.addedAtMs,
    required this.track,
    required this.file,
    this.nativeAlbumTitle,
    this.nativeAlbumStatus,
  });

  final int itemId;
  final String playlistId;
  final String trackId;
  final int sortOrder;
  final int addedAtMs;
  final TrackRow track;
  final PhysicalFileRow file;
  final String? nativeAlbumTitle;
  final String? nativeAlbumStatus;

  bool get isPlayable =>
      track.status == 'active' &&
      file.isPlayableStatus &&
      (nativeAlbumStatus == null || nativeAlbumStatus == 'active');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaylistItemView &&
          itemId == other.itemId &&
          playlistId == other.playlistId &&
          trackId == other.trackId &&
          sortOrder == other.sortOrder &&
          addedAtMs == other.addedAtMs &&
          track == other.track &&
          file == other.file &&
          nativeAlbumTitle == other.nativeAlbumTitle &&
          nativeAlbumStatus == other.nativeAlbumStatus;

  @override
  int get hashCode => Object.hash(
    itemId,
    playlistId,
    trackId,
    sortOrder,
    addedAtMs,
    track,
    file,
    nativeAlbumTitle,
    nativeAlbumStatus,
  );
}

@immutable
class CategoryRow {
  const CategoryRow({
    required this.categoryId,
    required this.dimension,
    required this.nameDisplay,
    required this.nameNorm,
    this.roleHint,
    this.source = 'auto_tag',
    this.status = 'active',
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  factory CategoryRow.fromMap(Map<String, Object?> m) {
    return CategoryRow(
      categoryId: _asString(m['category_id']),
      dimension: _asString(m['dimension']),
      nameDisplay: _asString(m['name_display']),
      nameNorm: _asString(m['name_norm']),
      roleHint: _asNullableString(m['role_hint']),
      source: _asString(m['source'], 'auto_tag'),
      status: _asString(m['status'], 'active'),
      createdAtMs: _asInt(m['created_at_ms']),
      updatedAtMs: _asInt(m['updated_at_ms']),
    );
  }

  final String categoryId;
  final String dimension;
  final String nameDisplay;
  final String nameNorm;
  final String? roleHint;
  final String source;
  final String status;
  final int createdAtMs;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CategoryRow &&
          categoryId == other.categoryId &&
          dimension == other.dimension &&
          nameDisplay == other.nameDisplay &&
          nameNorm == other.nameNorm &&
          roleHint == other.roleHint &&
          source == other.source &&
          status == other.status &&
          createdAtMs == other.createdAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hash(
    categoryId,
    dimension,
    nameDisplay,
    nameNorm,
    roleHint,
    source,
    status,
    createdAtMs,
    updatedAtMs,
  );
}

@immutable
class FolderSuggestionRow {
  const FolderSuggestionRow({
    required this.suggestionId,
    required this.folderRelPath,
    required this.dimension,
    required this.suggestedName,
    required this.suggestedNorm,
    this.status = 'pending',
    required this.createdAtMs,
  });

  factory FolderSuggestionRow.fromMap(Map<String, Object?> m) {
    return FolderSuggestionRow(
      suggestionId: _asString(m['suggestion_id']),
      folderRelPath: _asString(m['folder_rel_path']),
      dimension: _asString(m['dimension']),
      suggestedName: _asString(m['suggested_name']),
      suggestedNorm: _asString(m['suggested_norm']),
      status: _asString(m['status'], 'pending'),
      createdAtMs: _asInt(m['created_at_ms']),
    );
  }

  final String suggestionId;
  final String folderRelPath;
  final String dimension;
  final String suggestedName;
  final String suggestedNorm;
  final String status;
  final int createdAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FolderSuggestionRow &&
          suggestionId == other.suggestionId &&
          folderRelPath == other.folderRelPath &&
          dimension == other.dimension &&
          suggestedName == other.suggestedName &&
          suggestedNorm == other.suggestedNorm &&
          status == other.status &&
          createdAtMs == other.createdAtMs;

  @override
  int get hashCode => Object.hash(
    suggestionId,
    folderRelPath,
    dimension,
    suggestedName,
    suggestedNorm,
    status,
    createdAtMs,
  );
}

@immutable
class CorrectionRuleRow {
  const CorrectionRuleRow({
    required this.ruleId,
    required this.ruleType,
    this.targetAlbumId,
    this.targetCategoryId,
    this.targetOriginKey,
    this.targetContentSig,
    this.targetDimension,
    this.targetNameNorm,
    this.isActive = true,
    required this.createdAtMs,
    this.releasedAtMs,
  });

  factory CorrectionRuleRow.fromMap(Map<String, Object?> m) {
    return CorrectionRuleRow(
      ruleId: _asString(m['rule_id']),
      ruleType: _asString(m['rule_type']),
      targetAlbumId: _asNullableString(m['target_album_id']),
      targetCategoryId: _asNullableString(m['target_category_id']),
      targetOriginKey: _asNullableString(m['target_origin_key']),
      targetContentSig: _asNullableString(m['target_content_sig']),
      targetDimension: _asNullableString(m['target_dimension']),
      targetNameNorm: _asNullableString(m['target_name_norm']),
      isActive: _asBool(m['is_active'], true),
      createdAtMs: _asInt(m['created_at_ms']),
      releasedAtMs: _asNullableInt(m['released_at_ms']),
    );
  }

  final String ruleId;
  final String ruleType;
  final String? targetAlbumId;
  final String? targetCategoryId;
  final String? targetOriginKey;
  final String? targetContentSig;
  final String? targetDimension;
  final String? targetNameNorm;
  final bool isActive;
  final int createdAtMs;
  final int? releasedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CorrectionRuleRow &&
          ruleId == other.ruleId &&
          ruleType == other.ruleType &&
          targetAlbumId == other.targetAlbumId &&
          targetCategoryId == other.targetCategoryId &&
          targetOriginKey == other.targetOriginKey &&
          targetContentSig == other.targetContentSig &&
          targetDimension == other.targetDimension &&
          targetNameNorm == other.targetNameNorm &&
          isActive == other.isActive &&
          createdAtMs == other.createdAtMs &&
          releasedAtMs == other.releasedAtMs;

  @override
  int get hashCode => Object.hash(
    ruleId,
    ruleType,
    targetAlbumId,
    targetCategoryId,
    targetOriginKey,
    targetContentSig,
    targetDimension,
    targetNameNorm,
    isActive,
    createdAtMs,
    releasedAtMs,
  );
}

@immutable
class RecoveryRecordRow {
  const RecoveryRecordRow({
    required this.recordId,
    required this.recordType,
    required this.ruleId,
    required this.displayName,
    required this.displayNameNorm,
    required this.reasonCode,
    required this.snapshotJson,
    this.status = 'recoverable',
    required this.deletedAtMs,
    this.restoredAtMs,
  });

  factory RecoveryRecordRow.fromMap(Map<String, Object?> m) {
    return RecoveryRecordRow(
      recordId: _asString(m['record_id']),
      recordType: _asString(m['record_type']),
      ruleId: _asString(m['rule_id']),
      displayName: _asString(m['display_name']),
      displayNameNorm: _asString(m['display_name_norm']),
      reasonCode: _asString(m['reason_code']),
      snapshotJson: _asString(m['snapshot_json']),
      status: _asString(m['status'], 'recoverable'),
      deletedAtMs: _asInt(m['deleted_at_ms']),
      restoredAtMs: _asNullableInt(m['restored_at_ms']),
    );
  }

  final String recordId;
  final String recordType;
  final String ruleId;
  final String displayName;
  final String displayNameNorm;
  final String reasonCode;
  final String snapshotJson;
  final String status;
  final int deletedAtMs;
  final int? restoredAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecoveryRecordRow &&
          recordId == other.recordId &&
          recordType == other.recordType &&
          ruleId == other.ruleId &&
          displayName == other.displayName &&
          displayNameNorm == other.displayNameNorm &&
          reasonCode == other.reasonCode &&
          snapshotJson == other.snapshotJson &&
          status == other.status &&
          deletedAtMs == other.deletedAtMs &&
          restoredAtMs == other.restoredAtMs;

  @override
  int get hashCode => Object.hash(
    recordId,
    recordType,
    ruleId,
    displayName,
    displayNameNorm,
    reasonCode,
    snapshotJson,
    status,
    deletedAtMs,
    restoredAtMs,
  );
}

@immutable
class TrackLyricsRow {
  const TrackLyricsRow({
    required this.trackId,
    this.manualImportedFilename,
    this.manualImportedAtMs,
    this.autoExternalRelpath,
    this.autoFileMtimeNs,
    this.detectedEncoding,
    this.lastParseError,
    required this.updatedAtMs,
  });

  factory TrackLyricsRow.fromMap(Map<String, Object?> m) {
    return TrackLyricsRow(
      trackId: _asString(m['track_id']),
      manualImportedFilename: _asNullableString(m['manual_imported_filename']),
      manualImportedAtMs: _asNullableInt(m['manual_imported_at_ms']),
      autoExternalRelpath: _asNullableString(m['auto_external_relpath']),
      autoFileMtimeNs: _asNullableInt(m['auto_file_mtime_ns']),
      detectedEncoding: _asNullableString(m['detected_encoding']),
      lastParseError: _asNullableString(m['last_parse_error']),
      updatedAtMs: _asInt(m['updated_at_ms']),
    );
  }

  final String trackId;
  final String? manualImportedFilename;
  final int? manualImportedAtMs;
  final String? autoExternalRelpath;
  final int? autoFileMtimeNs;
  final String? detectedEncoding;
  final String? lastParseError;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackLyricsRow &&
          trackId == other.trackId &&
          manualImportedFilename == other.manualImportedFilename &&
          manualImportedAtMs == other.manualImportedAtMs &&
          autoExternalRelpath == other.autoExternalRelpath &&
          autoFileMtimeNs == other.autoFileMtimeNs &&
          detectedEncoding == other.detectedEncoding &&
          lastParseError == other.lastParseError &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hash(
    trackId,
    manualImportedFilename,
    manualImportedAtMs,
    autoExternalRelpath,
    autoFileMtimeNs,
    detectedEncoding,
    lastParseError,
    updatedAtMs,
  );
}

@immutable
class AlbumAuxFileRow {
  const AlbumAuxFileRow({
    required this.auxId,
    required this.albumId,
    required this.auxKind,
    required this.relativePath,
    required this.fileSizeBytes,
    required this.mtimeNs,
  });

  factory AlbumAuxFileRow.fromMap(Map<String, Object?> m) {
    return AlbumAuxFileRow(
      auxId: _asString(m['aux_id']),
      albumId: _asString(m['album_id']),
      auxKind: _asString(m['aux_kind']),
      relativePath: _asString(m['relative_path']),
      fileSizeBytes: _asInt(m['file_size_bytes']),
      mtimeNs: _asInt(m['mtime_ns']),
    );
  }

  final String auxId;
  final String albumId;
  final String auxKind;
  final String relativePath;
  final int fileSizeBytes;
  final int mtimeNs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AlbumAuxFileRow &&
          auxId == other.auxId &&
          albumId == other.albumId &&
          auxKind == other.auxKind &&
          relativePath == other.relativePath &&
          fileSizeBytes == other.fileSizeBytes &&
          mtimeNs == other.mtimeNs;

  @override
  int get hashCode => Object.hash(
    auxId,
    albumId,
    auxKind,
    relativePath,
    fileSizeBytes,
    mtimeNs,
  );
}

@immutable
class PlaybackStateRow {
  const PlaybackStateRow({
    this.singletonId = 1,
    this.currentTrackId,
    this.currentPosition,
    this.playMode = 'sequential',
    this.positionMs = 0,
    this.contextSourceKind,
    this.contextSourceId,
    this.contextTitle,
    this.contextSubtitle,
    required this.updatedAtMs,
  });

  factory PlaybackStateRow.fromMap(Map<String, Object?> m) {
    return PlaybackStateRow(
      singletonId: _asInt(m['singleton_id'], 1),
      currentTrackId: _asNullableString(m['current_track_id']),
      currentPosition: _asNullableInt(m['current_position']),
      playMode: _asString(m['play_mode'], 'sequential'),
      positionMs: _asInt(m['position_ms']),
      contextSourceKind: _asNullableString(m['context_source_kind']),
      contextSourceId: _asNullableString(m['context_source_id']),
      contextTitle: _asNullableString(m['context_title']),
      contextSubtitle: _asNullableString(m['context_subtitle']),
      updatedAtMs: _asInt(m['updated_at_ms']),
    );
  }

  final int singletonId;
  final String? currentTrackId;
  final int? currentPosition;
  final String playMode;
  final int positionMs;
  final String? contextSourceKind;
  final String? contextSourceId;
  final String? contextTitle;
  final String? contextSubtitle;
  final int updatedAtMs;

  /// Per §6 06A: TRUE when the active item was invalidated by native ban and
  /// `current_position` is preserved as the skip anchor.
  bool get hasBanSkipAnchor =>
      currentTrackId == null && currentPosition != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackStateRow &&
          singletonId == other.singletonId &&
          currentTrackId == other.currentTrackId &&
          currentPosition == other.currentPosition &&
          playMode == other.playMode &&
          positionMs == other.positionMs &&
          contextSourceKind == other.contextSourceKind &&
          contextSourceId == other.contextSourceId &&
          contextTitle == other.contextTitle &&
          contextSubtitle == other.contextSubtitle &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hash(
    singletonId,
    currentTrackId,
    currentPosition,
    playMode,
    positionMs,
    contextSourceKind,
    contextSourceId,
    contextTitle,
    contextSubtitle,
    updatedAtMs,
  );
}

@immutable
class PlaybackContextItemRow {
  const PlaybackContextItemRow({
    required this.position,
    required this.trackId,
    this.shuffleOrder = 0,
  });

  factory PlaybackContextItemRow.fromMap(Map<String, Object?> m) {
    return PlaybackContextItemRow(
      position: _asInt(m['position']),
      trackId: _asString(m['track_id']),
      shuffleOrder: _asInt(m['shuffle_order']),
    );
  }

  final int position;
  final String trackId;
  final int shuffleOrder;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackContextItemRow &&
          position == other.position &&
          trackId == other.trackId &&
          shuffleOrder == other.shuffleOrder;

  @override
  int get hashCode => Object.hash(position, trackId, shuffleOrder);
}

@immutable
class PlayHistoryItemView {
  const PlayHistoryItemView({
    required this.historyId,
    required this.trackId,
    required this.playbackToken,
    required this.playedAtMs,
    required this.sourceKind,
    required this.track,
    required this.file,
    this.nativeAlbumTitle,
    this.nativeAlbumStatus,
  });

  final int historyId;
  final String trackId;
  final String playbackToken;
  final int playedAtMs;
  final String sourceKind;
  final TrackRow track;
  final PhysicalFileRow file;
  final String? nativeAlbumTitle;
  final String? nativeAlbumStatus;

  bool get isPlayable =>
      track.status == 'active' &&
      file.isPlayableStatus &&
      (nativeAlbumStatus == null || nativeAlbumStatus == 'active');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayHistoryItemView &&
          historyId == other.historyId &&
          trackId == other.trackId &&
          playbackToken == other.playbackToken &&
          playedAtMs == other.playedAtMs &&
          sourceKind == other.sourceKind &&
          track == other.track &&
          file == other.file &&
          nativeAlbumTitle == other.nativeAlbumTitle &&
          nativeAlbumStatus == other.nativeAlbumStatus;

  @override
  int get hashCode => Object.hash(
    historyId,
    trackId,
    playbackToken,
    playedAtMs,
    sourceKind,
    track,
    file,
    nativeAlbumTitle,
    nativeAlbumStatus,
  );
}

@immutable
class PlaybackReceiptRow {
  const PlaybackReceiptRow({
    required this.token,
    required this.trackId,
    required this.loadSeq,
    required this.sourceKind,
    this.rendered = false,
    this.completed = false,
    this.suppressHistory = false,
  });

  factory PlaybackReceiptRow.fromMap(Map<String, Object?> m) {
    return PlaybackReceiptRow(
      token: _asString(m['token']),
      trackId: _asString(m['track_id']),
      loadSeq: _asInt(m['load_seq']),
      sourceKind: _asString(m['source_kind']),
      rendered: _asBool(m['rendered']),
      completed: _asBool(m['completed']),
      suppressHistory: _asBool(m['suppress_history']),
    );
  }

  final String token;
  final String trackId;
  final int loadSeq;
  final String sourceKind;
  final bool rendered;
  final bool completed;
  final bool suppressHistory;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackReceiptRow &&
          token == other.token &&
          trackId == other.trackId &&
          loadSeq == other.loadSeq &&
          sourceKind == other.sourceKind &&
          rendered == other.rendered &&
          completed == other.completed &&
          suppressHistory == other.suppressHistory;

  @override
  int get hashCode => Object.hash(
    token,
    trackId,
    loadSeq,
    sourceKind,
    rendered,
    completed,
    suppressHistory,
  );
}

@immutable
class ScanRunRow {
  const ScanRunRow({
    required this.scanRunId,
    required this.triggerSource,
    required this.startedAtMs,
    required this.finishedAtMs,
    required this.completedFullEnum,
    required this.statInspected,
    required this.fileOpens,
    required this.metadataParses,
    required this.artworkDecodes,
    required this.filesAdded,
    required this.filesRebound,
    required this.filesModified,
    required this.filesConflicts,
    required this.filesMissing,
    required this.errorsCount,
    required this.stageAMs,
    required this.stageBMs,
    required this.dbCommitMs,
  });

  factory ScanRunRow.fromMap(Map<String, Object?> m) {
    return ScanRunRow(
      scanRunId: _asString(m['scan_run_id']),
      triggerSource: _asString(m['trigger_source']),
      startedAtMs: _asInt(m['started_at_ms']),
      finishedAtMs: _asInt(m['finished_at_ms']),
      completedFullEnum: _asBool(m['completed_full_enum']),
      statInspected: _asInt(m['stat_inspected']),
      fileOpens: _asInt(m['file_opens']),
      metadataParses: _asInt(m['metadata_parses']),
      artworkDecodes: _asInt(m['artwork_decodes']),
      filesAdded: _asInt(m['files_added']),
      filesRebound: _asInt(m['files_rebound']),
      filesModified: _asInt(m['files_modified']),
      filesConflicts: _asInt(m['files_conflicts']),
      filesMissing: _asInt(m['files_missing']),
      errorsCount: _asInt(m['errors_count']),
      stageAMs: _asInt(m['stage_a_ms']),
      stageBMs: _asInt(m['stage_b_ms']),
      dbCommitMs: _asInt(m['db_commit_ms']),
    );
  }

  final String scanRunId;
  final String triggerSource;
  final int startedAtMs;
  final int finishedAtMs;
  final bool completedFullEnum;
  final int statInspected;
  final int fileOpens;
  final int metadataParses;
  final int artworkDecodes;
  final int filesAdded;
  final int filesRebound;
  final int filesModified;
  final int filesConflicts;
  final int filesMissing;
  final int errorsCount;
  final int stageAMs;
  final int stageBMs;
  final int dbCommitMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScanRunRow &&
          scanRunId == other.scanRunId &&
          triggerSource == other.triggerSource &&
          startedAtMs == other.startedAtMs &&
          finishedAtMs == other.finishedAtMs &&
          completedFullEnum == other.completedFullEnum &&
          statInspected == other.statInspected &&
          fileOpens == other.fileOpens &&
          metadataParses == other.metadataParses &&
          artworkDecodes == other.artworkDecodes &&
          filesAdded == other.filesAdded &&
          filesRebound == other.filesRebound &&
          filesModified == other.filesModified &&
          filesConflicts == other.filesConflicts &&
          filesMissing == other.filesMissing &&
          errorsCount == other.errorsCount &&
          stageAMs == other.stageAMs &&
          stageBMs == other.stageBMs &&
          dbCommitMs == other.dbCommitMs;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    scanRunId,
    triggerSource,
    startedAtMs,
    finishedAtMs,
    completedFullEnum,
    statInspected,
    fileOpens,
    metadataParses,
    artworkDecodes,
    filesAdded,
    filesRebound,
    filesModified,
    filesConflicts,
    filesMissing,
    errorsCount,
    stageAMs,
    stageBMs,
    dbCommitMs,
  ]);
}

@immutable
class ScanIssueRow {
  const ScanIssueRow({
    required this.issueId,
    this.scanRunId,
    this.groupKey,
    required this.issueCode,
    required this.relativePath,
    required this.detailMessage,
    required this.createdAtMs,
  });

  factory ScanIssueRow.fromMap(Map<String, Object?> m) {
    return ScanIssueRow(
      issueId: _asInt(m['issue_id']),
      scanRunId: _asNullableString(m['scan_run_id']),
      groupKey: _asNullableString(m['group_key']),
      issueCode: _asString(m['issue_code']),
      relativePath: _asString(m['relative_path']),
      detailMessage: _asString(m['detail_message']),
      createdAtMs: _asInt(m['created_at_ms']),
    );
  }

  final int issueId;
  final String? scanRunId;
  final String? groupKey;
  final String issueCode;
  final String relativePath;
  final String detailMessage;
  final int createdAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScanIssueRow &&
          issueId == other.issueId &&
          scanRunId == other.scanRunId &&
          groupKey == other.groupKey &&
          issueCode == other.issueCode &&
          relativePath == other.relativePath &&
          detailMessage == other.detailMessage &&
          createdAtMs == other.createdAtMs;

  @override
  int get hashCode => Object.hash(
    issueId,
    scanRunId,
    groupKey,
    issueCode,
    relativePath,
    detailMessage,
    createdAtMs,
  );
}

@immutable
class FsJournalRow {
  const FsJournalRow({
    required this.opId,
    required this.opType,
    required this.phase,
    this.workDirRel,
    required this.payloadJson,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  factory FsJournalRow.fromMap(Map<String, Object?> m) {
    return FsJournalRow(
      opId: _asString(m['op_id']),
      opType: _asString(m['op_type']),
      phase: _asString(m['phase']),
      workDirRel: _asNullableString(m['work_dir_rel']),
      payloadJson: _asString(m['payload_json']),
      createdAtMs: _asInt(m['created_at_ms']),
      updatedAtMs: _asInt(m['updated_at_ms']),
    );
  }

  final String opId;
  final String opType;
  final String phase;
  final String? workDirRel;
  final String payloadJson;
  final int createdAtMs;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FsJournalRow &&
          opId == other.opId &&
          opType == other.opType &&
          phase == other.phase &&
          workDirRel == other.workDirRel &&
          payloadJson == other.payloadJson &&
          createdAtMs == other.createdAtMs &&
          updatedAtMs == other.updatedAtMs;

  @override
  int get hashCode => Object.hash(
    opId,
    opType,
    phase,
    workDirRel,
    payloadJson,
    createdAtMs,
    updatedAtMs,
  );
}

@immutable
class CacheEntryRow {
  const CacheEntryRow({
    required this.cacheKey,
    required this.bucket,
    required this.relPath,
    required this.sizeBytes,
    required this.lastAccessedAtMs,
  });

  factory CacheEntryRow.fromMap(Map<String, Object?> m) {
    return CacheEntryRow(
      cacheKey: _asString(m['cache_key']),
      bucket: _asString(m['bucket']),
      relPath: _asString(m['rel_path']),
      sizeBytes: _asInt(m['size_bytes']),
      lastAccessedAtMs: _asInt(m['last_accessed_at_ms']),
    );
  }

  final String cacheKey;
  final String bucket;
  final String relPath;
  final int sizeBytes;
  final int lastAccessedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CacheEntryRow &&
          cacheKey == other.cacheKey &&
          bucket == other.bucket &&
          relPath == other.relPath &&
          sizeBytes == other.sizeBytes &&
          lastAccessedAtMs == other.lastAccessedAtMs;

  @override
  int get hashCode =>
      Object.hash(cacheKey, bucket, relPath, sizeBytes, lastAccessedAtMs);
}

@immutable
class PendingAlbumFavoriteRow {
  const PendingAlbumFavoriteRow({
    required this.pendingId,
    required this.restoreId,
    required this.anchorJson,
    required this.favoritedAtMs,
  });

  factory PendingAlbumFavoriteRow.fromMap(Map<String, Object?> m) {
    return PendingAlbumFavoriteRow(
      pendingId: _asString(m['pending_id']),
      restoreId: _asString(m['restore_id']),
      anchorJson: _asString(m['anchor_json']),
      favoritedAtMs: _asInt(m['favorited_at_ms']),
    );
  }

  final String pendingId;
  final String restoreId;
  final String anchorJson;
  final int favoritedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PendingAlbumFavoriteRow &&
          pendingId == other.pendingId &&
          restoreId == other.restoreId &&
          anchorJson == other.anchorJson &&
          favoritedAtMs == other.favoritedAtMs;

  @override
  int get hashCode =>
      Object.hash(pendingId, restoreId, anchorJson, favoritedAtMs);
}

@immutable
class BackupRestoreHistoryRow {
  const BackupRestoreHistoryRow({
    required this.restoreId,
    required this.backupId,
    required this.contentSha256,
    required this.exportScope,
    required this.restoredAtMs,
    required this.summaryJson,
  });

  factory BackupRestoreHistoryRow.fromMap(Map<String, Object?> m) {
    return BackupRestoreHistoryRow(
      restoreId: _asString(m['restore_id']),
      backupId: _asString(m['backup_id']),
      contentSha256: _asString(m['content_sha256']),
      exportScope: _asString(m['export_scope']),
      restoredAtMs: _asInt(m['restored_at_ms']),
      summaryJson: _asString(m['summary_json']),
    );
  }

  final String restoreId;
  final String backupId;
  final String contentSha256;
  final String exportScope;
  final int restoredAtMs;
  final String summaryJson;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackupRestoreHistoryRow &&
          restoreId == other.restoreId &&
          backupId == other.backupId &&
          contentSha256 == other.contentSha256 &&
          exportScope == other.exportScope &&
          restoredAtMs == other.restoredAtMs &&
          summaryJson == other.summaryJson;

  @override
  int get hashCode => Object.hash(
    restoreId,
    backupId,
    contentSha256,
    exportScope,
    restoredAtMs,
    summaryJson,
  );
}

/// Persisted preference keys defined in §7 P8 B / P9 A / migration metadata.
abstract final class AppSettingKeys {
  static const String defaultHomeTab = 'default_home_tab';
  static const String libraryColumns = 'library_columns';
  static const String sourcesColumns = 'sources_columns';
  static const String welcomeCompleted = 'welcome_completed';
  static const String themeMode = 'theme_mode';
  static const String resumeToPosition = 'resume_to_position';
  static const String recoveryRetentionDays = 'recovery_retention_days';
  static const String cacheLimitMb = 'cache_limit_mb';
  static const String dbInstanceId = 'db_instance_id';
}

/// Typed snapshot of all persisted application settings (§7 P8 B, P9 A).
@immutable
class AppSettingsSnapshot {
  const AppSettingsSnapshot({
    this.defaultHomeTab = 'sources',
    this.libraryColumns = 2,
    this.sourcesColumns = 2,
    this.welcomeCompleted = false,
    this.themeMode = 'system',
    this.resumeToPosition = false,
    this.recoveryRetentionDays = 30,
    this.cacheLimitMb = 1024,
    this.dbInstanceId,
  });

  final String defaultHomeTab;
  final int libraryColumns;
  final int sourcesColumns;
  final bool welcomeCompleted;
  final String themeMode;
  final bool resumeToPosition;
  final int recoveryRetentionDays;
  final int cacheLimitMb;
  final String? dbInstanceId;

  AppSettingsSnapshot copyWith({
    String? defaultHomeTab,
    int? libraryColumns,
    int? sourcesColumns,
    bool? welcomeCompleted,
    String? themeMode,
    bool? resumeToPosition,
    int? recoveryRetentionDays,
    int? cacheLimitMb,
    String? dbInstanceId,
  }) {
    return AppSettingsSnapshot(
      defaultHomeTab: defaultHomeTab ?? this.defaultHomeTab,
      libraryColumns: libraryColumns ?? this.libraryColumns,
      sourcesColumns: sourcesColumns ?? this.sourcesColumns,
      welcomeCompleted: welcomeCompleted ?? this.welcomeCompleted,
      themeMode: themeMode ?? this.themeMode,
      resumeToPosition: resumeToPosition ?? this.resumeToPosition,
      recoveryRetentionDays:
          recoveryRetentionDays ?? this.recoveryRetentionDays,
      cacheLimitMb: cacheLimitMb ?? this.cacheLimitMb,
      dbInstanceId: dbInstanceId ?? this.dbInstanceId,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppSettingsSnapshot &&
          defaultHomeTab == other.defaultHomeTab &&
          libraryColumns == other.libraryColumns &&
          sourcesColumns == other.sourcesColumns &&
          welcomeCompleted == other.welcomeCompleted &&
          themeMode == other.themeMode &&
          resumeToPosition == other.resumeToPosition &&
          recoveryRetentionDays == other.recoveryRetentionDays &&
          cacheLimitMb == other.cacheLimitMb &&
          dbInstanceId == other.dbInstanceId;

  @override
  int get hashCode => Object.hash(
    defaultHomeTab,
    libraryColumns,
    sourcesColumns,
    welcomeCompleted,
    themeMode,
    resumeToPosition,
    recoveryRetentionDays,
    cacheLimitMb,
    dbInstanceId,
  );
}

// ---------------------------------------------------------------------------
// Query filters, sorts & diagnostic result models
// ---------------------------------------------------------------------------

enum LocalAlbumSort {
  recentAdded,
  albumTitle,
  artist,
}

enum LocalTrackSort {
  recentAdded,
  albumTitle,
  artist,
  trackTitle,
}

/// Multi-dimension filter for P10 A Local Albums and Local Tracks.
///
/// Semantics: OR within each dimension, AND across dimensions, evaluated on
/// the SAME track predicate (never stitched across distinct tracks of an album).
@immutable
class LocalMediaFilter {
  const LocalMediaFilter({
    this.codecs = const <String>{},
    this.audioBadges = const <String>{},
    this.years = const <int>{},
    this.personGroupIds = const <String>{},
    this.genreIds = const <String>{},
    this.includeMissingFolders = false,
  });

  final Set<String> codecs;
  final Set<String> audioBadges;
  final Set<int> years;
  final Set<String> personGroupIds;
  final Set<String> genreIds;
  final bool includeMissingFolders;

  bool get hasTrackPredicates =>
      codecs.isNotEmpty ||
      audioBadges.isNotEmpty ||
      years.isNotEmpty ||
      personGroupIds.isNotEmpty ||
      genreIds.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalMediaFilter &&
          const SetEquality<String>().equals(codecs, other.codecs) &&
          const SetEquality<String>().equals(audioBadges, other.audioBadges) &&
          const SetEquality<int>().equals(years, other.years) &&
          const SetEquality<String>().equals(
            personGroupIds,
            other.personGroupIds,
          ) &&
          const SetEquality<String>().equals(genreIds, other.genreIds) &&
          includeMissingFolders == other.includeMissingFolders;

  @override
  int get hashCode => Object.hash(
    const SetEquality<String>().hash(codecs),
    const SetEquality<String>().hash(audioBadges),
    const SetEquality<int>().hash(years),
    const SetEquality<String>().hash(personGroupIds),
    const SetEquality<String>().hash(genreIds),
    includeMissingFolders,
  );
}

@immutable
class RecoveryExpiryResult {
  const RecoveryExpiryResult({
    required this.releasedCancelCustomRules,
    required this.deletedRecoveryRecords,
  });

  final int releasedCancelCustomRules;
  final int deletedRecoveryRecords;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecoveryExpiryResult &&
          releasedCancelCustomRules == other.releasedCancelCustomRules &&
          deletedRecoveryRecords == other.deletedRecoveryRecords;

  @override
  int get hashCode =>
      Object.hash(releasedCancelCustomRules, deletedRecoveryRecords);
}

@immutable
class ReceiptRenderOutcome {
  const ReceiptRenderOutcome({
    required this.applied,
    this.sourceKind,
    this.suppressHistory = false,
    this.historyWritten = false,
  });

  final bool applied;
  final String? sourceKind;
  final bool suppressHistory;
  final bool historyWritten;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReceiptRenderOutcome &&
          applied == other.applied &&
          sourceKind == other.sourceKind &&
          suppressHistory == other.suppressHistory &&
          historyWritten == other.historyWritten;

  @override
  int get hashCode =>
      Object.hash(applied, sourceKind, suppressHistory, historyWritten);
}

@immutable
class DirectoryCascadeCandidate {
  const DirectoryCascadeCandidate({
    required this.fileId,
    required this.newUri,
  });

  factory DirectoryCascadeCandidate.fromMap(Map<String, Object?> m) {
    return DirectoryCascadeCandidate(
      fileId: _asString(m['file_id']),
      newUri: _asString(m['new_uri']),
    );
  }

  final String fileId;
  final String newUri;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectoryCascadeCandidate &&
          fileId == other.fileId &&
          newUri == other.newUri;

  @override
  int get hashCode => Object.hash(fileId, newUri);
}

enum SearchScope {
  all,
  personal,
  nonPersonal,
}

enum SearchEntityType {
  album('album'),
  track('track'),
  categoryPerson('category_person'),
  categoryGenre('category_genre'),
  playlist('playlist');

  const SearchEntityType(this.dbValue);

  final String dbValue;

  static SearchEntityType fromDbValue(String value) {
    for (final item in SearchEntityType.values) {
      if (item.dbValue == value) return item;
    }
    throw ArgumentError.value(value, 'value', 'Unknown search entity_type');
  }
}

@immutable
class SearchMatchRow {
  const SearchMatchRow({
    required this.docRowId,
    required this.entityType,
    required this.entityId,
    required this.sourceType,
    required this.titleNorm,
    required this.subtitleNorm,
    required this.extraNorm,
    required this.rankScore,
  });

  factory SearchMatchRow.fromMap(Map<String, Object?> m) {
    return SearchMatchRow(
      docRowId: _asInt(m['doc_rowid']),
      entityType: SearchEntityType.fromDbValue(_asString(m['entity_type'])),
      entityId: _asString(m['entity_id']),
      sourceType: _asString(m['source_type'], 'local'),
      titleNorm: _asString(m['title_norm']),
      subtitleNorm: _asString(m['subtitle_norm']),
      extraNorm: _asString(m['extra_norm']),
      rankScore: _asDouble(m['rank_score']),
    );
  }

  final int docRowId;
  final SearchEntityType entityType;
  final String entityId;
  final String sourceType;
  final String titleNorm;
  final String subtitleNorm;
  final String extraNorm;
  final double rankScore;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SearchMatchRow &&
          docRowId == other.docRowId &&
          entityType == other.entityType &&
          entityId == other.entityId &&
          sourceType == other.sourceType &&
          titleNorm == other.titleNorm &&
          subtitleNorm == other.subtitleNorm &&
          extraNorm == other.extraNorm &&
          rankScore == other.rankScore;

  @override
  int get hashCode => Object.hash(
    docRowId,
    entityType,
    entityId,
    sourceType,
    titleNorm,
    subtitleNorm,
    extraNorm,
    rankScore,
  );
}

@immutable
class RecentSearchRow {
  const RecentSearchRow({
    required this.scopeBucket,
    required this.queryNorm,
    required this.queryRaw,
    required this.searchedAtMs,
  });

  factory RecentSearchRow.fromMap(Map<String, Object?> m) {
    return RecentSearchRow(
      scopeBucket: _asString(m['scope_bucket'], 'music'),
      queryNorm: _asString(m['query_norm']),
      queryRaw: _asString(m['query_raw']),
      searchedAtMs: _asInt(m['searched_at_ms']),
    );
  }

  final String scopeBucket;
  final String queryNorm;
  final String queryRaw;
  final int searchedAtMs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecentSearchRow &&
          scopeBucket == other.scopeBucket &&
          queryNorm == other.queryNorm &&
          queryRaw == other.queryRaw &&
          searchedAtMs == other.searchedAtMs;

  @override
  int get hashCode =>
      Object.hash(scopeBucket, queryNorm, queryRaw, searchedAtMs);
}

/// Result of `PRAGMA wal_checkpoint(PASSIVE)`.
///
/// Per §7: `busy == 0` alone does not guarantee all frames were flushed;
/// `isCaughtUp` requires `busy == 0`, non-negative counts, and
/// `logFrames == checkpointedFrames`.
@immutable
class WalCheckpointResult {
  const WalCheckpointResult({
    required this.busy,
    required this.logFrames,
    required this.checkpointedFrames,
  });

  final int busy;
  final int logFrames;
  final int checkpointedFrames;

  bool get isCaughtUp =>
      busy == 0 &&
      logFrames >= 0 &&
      checkpointedFrames >= 0 &&
      logFrames == checkpointedFrames;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WalCheckpointResult &&
          busy == other.busy &&
          logFrames == other.logFrames &&
          checkpointedFrames == other.checkpointedFrames;

  @override
  int get hashCode => Object.hash(busy, logFrames, checkpointedFrames);
}

@immutable
class ForeignKeyViolation {
  const ForeignKeyViolation({
    required this.table,
    required this.rowId,
    required this.parent,
    required this.fkId,
  });

  factory ForeignKeyViolation.fromMap(Map<String, Object?> m) {
    return ForeignKeyViolation(
      table: _asString(m['table']),
      rowId: _asNullableInt(m['rowid']),
      parent: _asString(m['parent']),
      fkId: _asInt(m['fkid']),
    );
  }

  final String table;
  final int? rowId;
  final String parent;
  final int fkId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ForeignKeyViolation &&
          table == other.table &&
          rowId == other.rowId &&
          parent == other.parent &&
          fkId == other.fkId;

  @override
  int get hashCode => Object.hash(table, rowId, parent, fkId);
}

@immutable
class IntegrityCheckResult {
  const IntegrityCheckResult({
    required this.integrityMessages,
    required this.foreignKeyViolations,
  });

  final List<String> integrityMessages;
  final List<ForeignKeyViolation> foreignKeyViolations;

  bool get isIntegrityOk =>
      integrityMessages.length == 1 &&
      integrityMessages.first.toLowerCase() == 'ok';

  bool get isForeignKeysOk => foreignKeyViolations.isEmpty;

  bool get isHealthy => isIntegrityOk && isForeignKeysOk;
}

@immutable
class CompileOptionsReport {
  const CompileOptionsReport({
    required this.sqliteVersion,
    required this.hasFts5,
    required this.hasTrigramTokenizer,
    required this.hasReturning,
    required this.compileOptions,
  });

  final String sqliteVersion;
  final bool hasFts5;
  final bool hasTrigramTokenizer;
  final bool hasReturning;
  final Set<String> compileOptions;

  bool get isAllRequiredSupported =>
      hasFts5 && hasTrigramTokenizer && hasReturning;
}

@immutable
class PreMigrationBackupResult {
  const PreMigrationBackupResult({
    required this.migrationBatchId,
    required this.dbInstanceId,
    required this.sourceVersion,
    required this.targetVersion,
    required this.verifiedFilePath,
    required this.sizeBytes,
    required this.sha256,
    required this.orgCounts,
  });

  final String migrationBatchId;
  final String dbInstanceId;
  final int sourceVersion;
  final int targetVersion;
  final String verifiedFilePath;
  final int sizeBytes;
  final String sha256;
  final Map<String, int> orgCounts;
}
