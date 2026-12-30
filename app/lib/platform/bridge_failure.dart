import 'package:flutter/services.dart';

import 'generated/platform_bridge.g.dart';

/// 宿主失败的 Dart 侧结构化表示（A §1）：类别、可重试性、相对路径与诊断。
class BridgeFailure implements Exception {
  const BridgeFailure({
    required this.kind,
    required this.retryable,
    this.relativePath,
    this.diagnostic,
    this.requestId,
  });

  factory BridgeFailure.fromPlatformException(PlatformException error) {
    final kind = _kindByName(error.code) ?? BridgeErrorKind.unavailable;
    final rawDetails = error.details;
    final details = rawDetails is Map
        ? Map<Object?, Object?>.from(rawDetails)
        : const <Object?, Object?>{};
    final retryable = details['retryable'];
    final diagnostic = details['diagnostic'];
    final relativePath = details['relativePath'];
    final requestId = details['requestId'];
    return BridgeFailure(
      kind: kind,
      retryable: retryable is bool
          ? retryable
          : kind == BridgeErrorKind.unavailable,
      relativePath: relativePath is String ? relativePath : null,
      diagnostic: diagnostic is String ? diagnostic : error.message,
      requestId: requestId is String ? requestId : null,
    );
  }

  final BridgeErrorKind kind;
  final bool retryable;
  final String? relativePath;
  final String? diagnostic;
  final String? requestId;

  static BridgeErrorKind? _kindByName(String? code) {
    for (final kind in BridgeErrorKind.values) {
      if (kind.name == code) return kind;
    }
    return null;
  }

  @override
  String toString() =>
      'BridgeFailure(${kind.name}, retryable: $retryable, '
      'relativePath: $relativePath, requestId: $requestId, '
      'diagnostic: $diagnostic)';
}
