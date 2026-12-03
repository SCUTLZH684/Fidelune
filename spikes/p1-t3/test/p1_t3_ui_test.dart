import 'package:fidelune_p1t3/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders telemetry bar and enforces double confirmation before physical delete', (
    tester,
  ) async {
    final invokedMethods = <String>[];
    final invokedArgs = <Map<dynamic, dynamic>?>[];

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('fidelune/p1t3');

    messenger.setMockMethodCallHandler(channel, (call) async {
      invokedMethods.add(call.method);
      invokedArgs.add(call.arguments as Map<dynamic, dynamic>?);
      if (call.method == 'getOverview') {
        return {
          'build_number': '1',
          'bundle_id': 'io.github.scutlzh684.fideluneP1t3',
          'organization_digest': 'abcdef123456',
          'storage': {
            'musicExcludedFromBackup': true,
            'music': {'logicalBytes': 1048576, 'allocatedBytes': 1048576, 'fileCount': 2},
            'extraBytes': 32768,
            'tmpWork': {'logicalBytes': 0, 'allocatedBytes': 0, 'fileCount': 0},
            'overheadPercent': 3.12,
          },
          'counts': {
            'tracks_active': 2,
            'albums_total': 2,
            'tracks_removed': 0,
            'tracks_conflict': 0,
            'tracks_missing': 0,
          },
          'recent_scans': [
            {
              'statEntriesInspected': 500,
              'fileContentOpens': 0,
              'metadataParseCount': 0,
              'artworkDecodeCount': 0,
              'dbWriteRows': 0,
              'stageAEnumMs': 18,
            },
          ],
          'tracks': [
            {
              'trackId': 'trk-001',
              'titleRaw': 'Mahler Movement 1',
              'status': 'active',
              'cueTrackNo': 0,
            },
          ],
          'cue_images': [
            {
              'fileId': 'cue-file-1',
              'relativePath': 'CueTest/image_44100_16.wav',
              'codec': 'wav',
            },
          ],
        };
      }
      return {'ok': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const P1T3ProbeApp());
    await tester.pumpAndSettle();

    expect(find.textContaining('Build 1'), findsOneWidget);
    expect(find.textContaining('排除iCloud备份: 是'), findsOneWidget);
    expect(find.textContaining('opens=0, meta=0, art=0'), findsOneWidget);

    // Expand FT-03 card and test destructive delete confirmation guard.
    await tester.tap(find.textContaining('FT-03'));
    await tester.pumpAndSettle();

    final deleteBtn = find.text('4. 删除原始文件（需二次确认）');
    expect(deleteBtn, findsOneWidget);

    // 1. Tap delete -> tap Cancel -> must NOT invoke native delete!
    await tester.tap(deleteBtn);
    await tester.pumpAndSettle();
    expect(find.text('危险操作：永久删除原始音频文件'), findsOneWidget);
    await tester.tap(find.text('取消（保留文件）'));
    await tester.pumpAndSettle();
    expect(invokedMethods.contains('ft03DeleteOriginalFile'), isFalse);

    // 2. Tap delete -> tap Confirm -> MUST invoke native delete with confirmed: true!
    await tester.tap(deleteBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认永久删除原始文件'));
    await tester.pumpAndSettle();

    final idx = invokedMethods.indexOf('ft03DeleteOriginalFile');
    expect(idx, isNonNegative);
    expect(invokedArgs[idx]?['track_id'], 'trk-001');
    expect(invokedArgs[idx]?['confirmed'], isTrue);
  });
}
