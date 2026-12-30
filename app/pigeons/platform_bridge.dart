import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/generated/platform_bridge.g.dart',
    dartOptions: DartOptions(),
    swiftOut: 'ios/Runner/Platform/Generated/PlatformBridge.g.swift',
    swiftOptions: SwiftOptions(),
    dartPackageName: 'fidelune',
  ),
)

/// 所有宿主桥共用失败类别（A §1）。线上编码为枚举名。
enum BridgeErrorKind {
  invalidPath,
  malformedInput,
  protectedDataUnavailable,
  permissionDenied,
  insufficientSpace,
  conflict,
  malformedFormat,
  outputMismatch,
  notFound,
  ioFailure,
  cancelled,
  unavailable,
}

/// 沙盒分区与实测保护状态（D02）。
class SandboxLayoutInfo {
  SandboxLayoutInfo({
    required this.containerPath,
    required this.documentsPath,
    required this.musicRootPath,
    required this.appSupportPath,
    required this.databasePath,
    required this.diagnosticsPath,
    required this.importedLyricsPath,
    required this.deleteStagingPath,
    required this.cueStagingPath,
    required this.migrationStagingPath,
    required this.cachesPath,
    required this.artworkCachePath,
    required this.tmpWorkPath,
    required this.tmpJobsPath,
    required this.musicExcludedFromBackup,
    required this.appSupportProtection,
    required this.artworkCacheProtection,
    required this.protectedDataAvailable,
  });

  String containerPath;
  String documentsPath;
  String musicRootPath;
  String appSupportPath;
  String databasePath;
  String diagnosticsPath;
  String importedLyricsPath;
  String deleteStagingPath;
  String cueStagingPath;
  String migrationStagingPath;
  String cachesPath;
  String artworkCachePath;
  String tmpWorkPath;
  String tmpJobsPath;
  bool musicExcludedFromBackup;

  /// 实测：在私有库区新建文件继承到的保护等级原始值（模拟器可能为 unknown）。
  String appSupportProtection;

  /// 实测：在封面缓存区新建文件继承到的保护等级原始值。
  String artworkCacheProtection;
  bool protectedDataAvailable;
}

/// 原生文件身份检查结果（A §2；D02 提供，D13/D46 复用）。
class FileIdentity {
  FileIdentity({
    required this.relativePath,
    required this.normalizedPath,
    required this.exists,
    required this.isDirectory,
    required this.isRegularFile,
    required this.sizeBytes,
    required this.mtimeNs,
  });

  /// 磁盘上的实际拼写；尾部不存在段保留输入拼写。
  String relativePath;

  /// NFC 比较键（POSIX 相对路径）。
  String normalizedPath;
  bool exists;
  bool isDirectory;
  bool isRegularFile;
  int sizeBytes;
  int mtimeNs;
  String? fileResourceId;
  int? documentId;
  String? generationId;
  String? fileProtection;
}

/// 短后台排空任务（A §1、§7）。
class BackgroundDrainTask {
  BackgroundDrainTask({
    required this.taskId,
    required this.name,
    required this.startedAtMs,
  });

  /// 小写 UUIDv4，由宿主分配并在过期回调中回传。
  String taskId;
  String name;
  int startedAtMs;
}

@HostApi()
abstract class SandboxFileHostApi {
  /// 建立并核对唯一 `Documents/Music/`、私有库与作业区、缓存及 tmp 分区。
  @async
  SandboxLayoutInfo initializeSandboxLayout(String requestId);

  /// 沿安全路径检查现有或待建条目的原生身份；拒绝越根、符号链接与规范化碰撞。
  @async
  FileIdentity inspectFileIdentity(String requestId, String relativePath);
}

@HostApi()
abstract class AppLifecycleHostApi {
  BackgroundDrainTask beginShortBackgroundDrain(String requestId, String name);

  void endShortBackgroundDrain(String requestId, String taskId);

  void setMusicRootWatcherEnabled(String requestId, bool enabled);
}

@FlutterApi()
abstract class AppLifecycleFlutterApi {
  void onForegroundResumed();

  void onWillEnterBackground();

  void onBackgroundDrainExpiring(String taskId);

  void onMusicDirDirtyHint();

  void onProtectedDataAvailabilityChanged(bool available);
}
