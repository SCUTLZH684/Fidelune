import 'dart:io';

import 'package:flutter/services.dart' show BinaryMessenger;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'ffi_metadata_probe.dart';
import 'local_desktop_gateways.dart';
import 'pigeon_gateways.dart';
import 'platform_gateways.dart';

/// Bundle of platform gateways powering playback, sandbox filesystem access,
/// app lifecycle integration, and metadata/charset probing.
@immutable
class PlatformServices {
  const PlatformServices({
    required this.playback,
    required this.sandbox,
    required this.lifecycle,
    required this.metadata,
  });

  /// Creates the default platform gateway bundle for the active runtime:
  /// - On iOS (`Platform.isIOS`): Swift Pigeon gateways for playback, sandbox
  ///   files, and lifecycle + [FfiMetadataProbeGateway] backed by
  ///   [PigeonMetadataProbeGateway] fallback per D1.
  /// - On desktop/test platforms: [LocalSandboxFileGateway],
  ///   [FakePlaybackGateway], [LocalAppLifecycleGateway], and
  ///   [LocalMetadataProbeGateway].
  factory PlatformServices.createDefault({
    Directory? desktopSandboxRoot,
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
    bool? useIosNative,
  }) {
    final isIos = useIosNative ?? Platform.isIOS;
    if (isIos) {
      return PlatformServices.ios(
        binaryMessenger: binaryMessenger,
        messageChannelSuffix: messageChannelSuffix,
      );
    }
    return PlatformServices.desktop(sandboxRoot: desktopSandboxRoot);
  }

  /// Explicitly constructs the production iOS Pigeon + `dart:ffi` bundle.
  factory PlatformServices.ios({
    BinaryMessenger? binaryMessenger,
    String messageChannelSuffix = '',
    String? musicRootPath,
  }) {
    final playback = PigeonPlaybackGateway(
      binaryMessenger: binaryMessenger,
      messageChannelSuffix: messageChannelSuffix,
    );
    final sandbox = PigeonSandboxFileGateway(
      binaryMessenger: binaryMessenger,
      messageChannelSuffix: messageChannelSuffix,
    );
    final lifecycle = PigeonAppLifecycleGateway(
      binaryMessenger: binaryMessenger,
      messageChannelSuffix: messageChannelSuffix,
    );
    final metadataFallback = PigeonMetadataProbeGateway(
      binaryMessenger: binaryMessenger,
      messageChannelSuffix: messageChannelSuffix,
    );
    final metadata = FfiMetadataProbeGateway(
      fallback: metadataFallback,
      musicRootPath: musicRootPath,
      musicRootPathResolver: () async {
        final cached = sandbox.cachedLayout;
        if (cached != null && cached.musicRootPath.isNotEmpty) {
          return cached.musicRootPath;
        }
        final layout = await sandbox.initializeSandboxLayout();
        return layout.musicRootPath;
      },
    );
    return PlatformServices(
      playback: playback,
      sandbox: sandbox,
      lifecycle: lifecycle,
      metadata: metadata,
    );
  }

  /// Explicitly constructs the desktop/test bundle backed by local filesystem
  /// and deterministic in-memory playback.
  factory PlatformServices.desktop({Directory? sandboxRoot}) {
    final resolvedRoot = sandboxRoot ??
        Directory(
          p.join(Directory.systemTemp.path, 'fidelune_desktop_sandbox'),
        );
    final sandbox = LocalSandboxFileGateway(sandboxRoot: resolvedRoot);
    final playback = FakePlaybackGateway(sandboxGateway: sandbox);
    final lifecycle = LocalAppLifecycleGateway(
      musicRootDir: sandbox.musicRootDir,
    );
    final metadata = LocalMetadataProbeGateway.fromSandbox(sandbox);
    return PlatformServices(
      playback: playback,
      sandbox: sandbox,
      lifecycle: lifecycle,
      metadata: metadata,
    );
  }

  final PlaybackGateway playback;
  final SandboxFileGateway sandbox;
  final AppLifecycleGateway lifecycle;
  final MetadataProbeGateway metadata;

  Future<void> dispose() async {
    await playback.dispose();
    await metadata.dispose();
    await lifecycle.dispose();
    await sandbox.dispose();
  }
}
