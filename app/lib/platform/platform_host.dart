import 'dart:async';

import 'package:flutter/services.dart';

import 'bridge_failure.dart';
import 'generated/platform_bridge.g.dart';
import 'request_id.dart';

/// 宿主生命周期事件（D02）。
sealed class LifecycleEvent {
  const LifecycleEvent();
}

class ForegroundResumed extends LifecycleEvent {
  const ForegroundResumed();
}

class WillEnterBackground extends LifecycleEvent {
  const WillEnterBackground();
}

class BackgroundDrainExpiring extends LifecycleEvent {
  const BackgroundDrainExpiring(this.taskId);

  final String taskId;
}

class MusicDirDirtyHint extends LifecycleEvent {
  const MusicDirDirtyHint();
}

class ProtectedDataAvailabilityChanged extends LifecycleEvent {
  const ProtectedDataAvailabilityChanged(this.available);

  final bool available;
}

/// 正式 Pigeon 桥的 Dart 入口（D02）：自动携带请求标识并把宿主异常转为 [BridgeFailure]。
class PlatformHost {
  PlatformHost({
    SandboxFileHostApi? sandboxApi,
    AppLifecycleHostApi? lifecycleApi,
    BinaryMessenger? binaryMessenger,
  }) : _sandbox =
           sandboxApi ?? SandboxFileHostApi(binaryMessenger: binaryMessenger),
       _lifecycle =
           lifecycleApi ??
           AppLifecycleHostApi(binaryMessenger: binaryMessenger) {
    AppLifecycleFlutterApi.setUp(
      _LifecycleEventHandler(_events),
      binaryMessenger: binaryMessenger,
    );
  }

  final SandboxFileHostApi _sandbox;
  final AppLifecycleHostApi _lifecycle;
  final StreamController<LifecycleEvent> _events =
      StreamController<LifecycleEvent>.broadcast();

  Stream<LifecycleEvent> get events => _events.stream;

  Future<SandboxLayoutInfo> initializeSandboxLayout() =>
      _guard(() => _sandbox.initializeSandboxLayout(newRequestId()));

  Future<FileIdentity> inspectFileIdentity(String relativePath) =>
      _guard(() => _sandbox.inspectFileIdentity(newRequestId(), relativePath));

  Future<BackgroundDrainTask> beginShortBackgroundDrain(String name) =>
      _guard(() => _lifecycle.beginShortBackgroundDrain(newRequestId(), name));

  Future<void> endShortBackgroundDrain(String taskId) =>
      _guard(() => _lifecycle.endShortBackgroundDrain(newRequestId(), taskId));

  Future<void> setMusicRootWatcherEnabled(bool enabled) => _guard(
    () => _lifecycle.setMusicRootWatcherEnabled(newRequestId(), enabled),
  );

  Future<void> dispose() async {
    AppLifecycleFlutterApi.setUp(null);
    await _events.close();
  }

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (error) {
      throw BridgeFailure.fromPlatformException(error);
    }
  }
}

class _LifecycleEventHandler extends AppLifecycleFlutterApi {
  _LifecycleEventHandler(this._events);

  final StreamController<LifecycleEvent> _events;

  @override
  void onForegroundResumed() {
    _events.add(const ForegroundResumed());
  }

  @override
  void onWillEnterBackground() {
    _events.add(const WillEnterBackground());
  }

  @override
  void onBackgroundDrainExpiring(String taskId) {
    _events.add(BackgroundDrainExpiring(taskId));
  }

  @override
  void onMusicDirDirtyHint() {
    _events.add(const MusicDirDirtyHint());
  }

  @override
  void onProtectedDataAvailabilityChanged(bool available) {
    _events.add(ProtectedDataAvailabilityChanged(available));
  }
}
