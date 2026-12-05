import 'package:fidelune_p1t3/main.dart';
import 'package:flutter/foundation.dart';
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

  testWidgets(
    'supplemental flow hides jargon and supports fresh isolation-lock-add-backup plus reinstall restore',
    (tester) async {
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fidelune/p1t3');

      Map<String, dynamic> supState(
        String stage, {
        int step = 0,
        bool scanned = false,
        bool lockDone = false,
        bool backedUp = false,
        bool plReady = false,
        bool cpReady = false,
      }) =>
          {
            'stage': stage,
            'currentStepIndex': step,
            'totalSteps': 5,
            'bannerMessage': '当前状态正常',
            'bannerIsError': false,
            'samplesExported': false,
            'externalInitialScanned': scanned,
            'lockTestStarted': lockDone,
            'lockTestFinished': lockDone,
            'lockTestPassed': lockDone,
            'lockTestSummary': lockDone ? '锁屏连续读取通过' : null,
            'preDeleteBackupExported': backedUp,
            'importedPlaylistReady': plReady,
            'importedCheckpointReady': cpReady,
            'overallAllPassed': stage == 'complete',
            'restoreSummary': stage == 'complete' ? '全部恢复一致' : null,
            'checks': [
              {
                'id': 'isolation',
                'title': '独立容器隔离检查',
                'status': step >= 2 ? 'pass' : 'pending',
                'summary': '正常',
              },
              {
                'id': 'delete_restore',
                'title': '删除重装与外部备份恢复',
                'status': stage == 'complete' ? 'pass' : 'pending',
                'summary': '正常',
              },
            ],
          };

      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'supplementGetState':
            return supState('welcome', step: 0);
          case 'supplementStartFresh':
            return supState('isolation', step: 1);
          case 'supplementSubmitIsolation':
            return supState('external_lock_screen', step: 2, scanned: false);
          case 'supplementScanInitialExternal':
            return supState('external_lock_screen', step: 2, scanned: true);
          case 'supplementStartLockScreen':
            return supState('external_lock_screen',
                step: 2, scanned: true, lockDone: true);
          case 'supplementAdvanceToExternalAdd':
            return supState('external_add', step: 3);
          case 'supplementVerifyExternalAdd':
            return supState('backup_and_delete', step: 4, backedUp: false);
          case 'supplementExportPreDeleteBackup':
            return supState('backup_and_delete', step: 4, backedUp: true);
          case 'supplementEnterReinstallRestore':
            return supState('reinstall_restore', step: 5);
          case 'supplementPickBackupFiles':
            return supState('reinstall_restore',
                step: 5, plReady: true, cpReady: true);
          case 'supplementVerifyRestore':
            return supState('complete', step: 5, plReady: true, cpReady: true);
          case 'supplementExportReport':
            return {'exported': true, 'file_count': 3};
          default:
            return supState('welcome', step: 0);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(const FideluneVerifyApp(appMode: 'supplemental'));
      await tester.pumpAndSettle();

      // Zero technical jargon on UI
      expect(find.text('Fidelune 补充验收'), findsOneWidget);
      expect(find.text('开始补充测试'), findsOneWidget);
      expect(find.text('我已删掉重装，继续恢复验证'), findsOneWidget);
      expect(find.textContaining('FT-06'), findsNothing);
      expect(find.textContaining('FT-07'), findsNothing);
      expect(find.textContaining('FT-10'), findsNothing);
      expect(find.textContaining('SHA-256'), findsNothing);
      expect(find.textContaining('Bundle ID'), findsNothing);

      // Walk fresh flow: welcome -> isolation -> external lock -> external add -> backup_and_delete
      await tester.tap(find.text('开始补充测试'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('确认无误，进入下一步'));
      await tester.tap(find.text('确认无误，进入下一步'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('我已拷入 2 首音频，开始检查'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始锁屏连续读取测试'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('继续下一步'));
      await tester.tap(find.text('继续下一步'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('我已新增 1 首音频，立即核验'));
      await tester.tap(find.text('我已新增 1 首音频，立即核验'));
      await tester.pumpAndSettle();
      expect(find.text('导出歌单与进度恢复包'), findsOneWidget);
      await tester.ensureVisible(find.text('导出歌单与进度恢复包'));
      await tester.tap(find.text('导出歌单与进度恢复包'));
      await tester.pumpAndSettle();
      expect(calls, contains('supplementExportPreDeleteBackup'));

      // Walk post-reinstall restore flow in a fresh widget tree
      await tester.pumpWidget(const FideluneVerifyApp(appMode: 'supplemental', key: ValueKey('reinstalled')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('我已删掉重装，继续恢复验证'));
      await tester.tap(find.text('我已删掉重装，继续恢复验证'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('选择之前导出的恢复备份文件'));
      await tester.tap(find.text('选择之前导出的恢复备份文件'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('核验恢复完整性'));
      await tester.tap(find.text('核验恢复完整性'));
      await tester.pumpAndSettle();
      expect(find.text('一键导出完整补测报告'), findsOneWidget);
      await tester.ensureVisible(find.text('一键导出完整补测报告'));
      await tester.tap(find.text('一键导出完整补测报告'));
      await tester.pumpAndSettle();
      expect(calls, contains('supplementExportReport'));
    },
  );
}
