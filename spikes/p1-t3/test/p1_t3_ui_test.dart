import 'package:fidelune_p1t3/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'minimal guided flow hides jargon, runs auto suite, enforces delete double confirmation, and exports report',
    (tester) async {
      final calls = <String>[];
      final callArgs = <Map<dynamic, dynamic>?>[];

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fidelune/p1t3');

      Map<String, dynamic> stateFor(
        String stage, {
        int step = 0,
        bool cancelVerified = false,
      }) =>
          {
            'stage': stage,
            'currentStepIndex': step,
            'totalSteps': 6,
            'bannerMessage': '当前状态正常',
            'bannerIsError': false,
            'deleteCandidateTitle': '测试音频样本（可安全删除）',
            'deleteCancelVerified': cancelVerified,
            'checks': [
              {
                'id': 'music_root_backup',
                'title': '音乐文件夹与不占云备份检查',
                'status': stage == 'welcome' ? 'pending' : 'pass',
                'summary': stage == 'welcome' ? '等待开始' : '正常通过',
                'requiresHuman': false,
              },
              {
                'id': 'delete_confirm',
                'title': '永久删除二次确认体验',
                'status': stage == 'complete' ? 'pass' : 'waiting',
                'summary': '等待你体验删除确认保护',
                'requiresHuman': true,
              },
            ],
          };

      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        callArgs.add(call.arguments as Map<dynamic, dynamic>?);
        switch (call.method) {
          case 'guidedGetState':
            return stateFor('welcome', step: 0);
          case 'guidedRunAutomatedSuite':
            return stateFor('confirm_delete', step: 1);
          case 'guidedConfirmDeleteTest':
            final confirmed = (call.arguments as Map?)?['confirmed'] == true;
            return confirmed
                ? stateFor('complete', step: 6, cancelVerified: true)
                : stateFor('confirm_delete', step: 1, cancelVerified: true);
          case 'exportAndShareAcceptanceReport':
            return {'exported': true, 'file_count': 3};
          default:
            return stateFor('welcome', step: 0);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(const FideluneVerifyApp());
      await tester.pumpAndSettle();

      // Verify clean plain-Chinese UI with zero technical jargon
      expect(find.text('Fidelune 文件验证'), findsOneWidget);
      expect(find.text('开始测试'), findsOneWidget);
      expect(find.textContaining('FT-01'), findsNothing);
      expect(find.textContaining('SHA-256'), findsNothing);
      expect(find.textContaining('opens='), findsNothing);

      // 1. Tap Start Test -> runs automated suite -> moves to confirm_delete
      await tester.tap(find.text('开始测试'));
      await tester.pumpAndSettle();
      expect(calls, contains('guidedRunAutomatedSuite'));
      expect(find.text('测试永久删除保护'), findsOneWidget);

      // 2. Tap delete test -> tap Cancel -> sends confirmed: false
      await tester.tap(find.text('测试永久删除保护'));
      await tester.pumpAndSettle();
      expect(find.text('确认永久删除原始音频吗？'), findsOneWidget);
      await tester.tap(find.text('取消（保留文件）'));
      await tester.pumpAndSettle();

      final cancelIdx = calls.lastIndexOf('guidedConfirmDeleteTest');
      expect(callArgs[cancelIdx]?['confirmed'], isFalse);
      expect(find.text('再次点击并确认删除测试文件'), findsOneWidget);

      // 3. Tap delete test again -> tap Confirm -> sends confirmed: true -> complete stage
      await tester.tap(find.text('再次点击并确认删除测试文件'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('永久删除测试文件'));
      await tester.pumpAndSettle();

      final confirmIdx = calls.lastIndexOf('guidedConfirmDeleteTest');
      expect(callArgs[confirmIdx]?['confirmed'], isTrue);
      expect(find.text('一键导出完整验收报告'), findsOneWidget);

      // 4. Tap Export Report
      await tester.tap(find.text('一键导出完整验收报告'));
      await tester.pumpAndSettle();
      expect(calls, contains('exportAndShareAcceptanceReport'));
    },
  );
}
