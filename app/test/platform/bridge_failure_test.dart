import 'package:fidelune/platform/bridge_failure.dart';
import 'package:fidelune/platform/generated/platform_bridge.g.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('maps structured host failure details', () {
    final failure = BridgeFailure.fromPlatformException(
      PlatformException(
        code: 'insufficientSpace',
        message: '磁盘空间不足',
        details: <Object?, Object?>{
          'retryable': true,
          'relativePath': '专辑/01.flac',
          'diagnostic': 'disk full',
          'requestId': '550e8400-e29b-41d4-a716-446655440000',
        },
      ),
    );

    expect(failure.kind, BridgeErrorKind.insufficientSpace);
    expect(failure.retryable, isTrue);
    expect(failure.relativePath, '专辑/01.flac');
    expect(failure.diagnostic, 'disk full');
    expect(failure.requestId, '550e8400-e29b-41d4-a716-446655440000');
    expect(failure.toString(), contains('insufficientSpace'));
  });

  test('keeps non-retryable flag when details omit optional fields', () {
    final failure = BridgeFailure.fromPlatformException(
      PlatformException(
        code: 'invalidPath',
        message: '拒绝符号链接',
        details: <Object?, Object?>{'retryable': false},
      ),
    );

    expect(failure.kind, BridgeErrorKind.invalidPath);
    expect(failure.retryable, isFalse);
    expect(failure.relativePath, isNull);
    expect(failure.diagnostic, '拒绝符号链接');
    expect(failure.requestId, isNull);
  });

  test('unknown channel errors fall back to retryable unavailable', () {
    final failure = BridgeFailure.fromPlatformException(
      PlatformException(code: 'channel-error', message: 'no connection'),
    );

    expect(failure.kind, BridgeErrorKind.unavailable);
    expect(failure.retryable, isTrue);
    expect(failure.diagnostic, 'no connection');
  });
}
