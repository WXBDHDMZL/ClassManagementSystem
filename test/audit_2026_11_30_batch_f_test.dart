// 审计 2026-11-30 批次 F：设置与安全。
//
// K-S-01 考勤死设置：生产开关关闭时，设置页的"启用考勤"必须禁用并说明。
// K-S-02 改密误计数：只比较"是否等于当前密码"不得累加失败次数。
// K-S-03 错误提示：未授权与落盘失败必须可区分。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/attendance_feature.dart';
import 'package:class_management_system/models/app_settings.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/auth_service.dart';
import 'package:class_management_system/services/security_service.dart';
import 'package:class_management_system/widgets/settings_pages.dart';

AppSettings _passwordSettings(String hash) => AppSettings.fromJson({
  'themeMode': 0,
  'passwordEnabled': true,
  'passwordHash': hash,
});

void main() {
  setUp(AuthService.resetForTest);
  tearDown(AuthService.resetForTest);

  group('审计 K-S-01：考勤死设置不再"能改但不生效"', () {
    testWidgets('功能未开放时开关禁用并显示说明', (tester) async {
      AttendanceFeature.enabledForTests = false;
      addTearDown(() => AttendanceFeature.enabledForTests = true);
      final provider = AppDataProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppDataProvider>.value(
          value: provider,
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: AttendanceSettingsPage()),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('启用考勤'), findsOneWidget);
      expect(find.textContaining('考勤功能尚未开放'), findsOneWidget,
          reason: '关闭时必须说明原因，不能让人以为改了就会生效');
      final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
      expect(tile.onChanged, isNull, reason: '功能未开放时开关必须禁用');
    });
  });

  group('审计 K-S-02：比较新旧密码不累加失败次数', () {
    test('连续 10 次新旧比较后仍不触发锁定', () async {
      final hash = SecurityService.hashPassword('abcd1234');
      final settings = _passwordSettings(hash);

      for (var i = 0; i < 10; i++) {
        expect(
          await SecurityService.matchesPasswordAsync('abcd1234', hash),
          isTrue,
          reason: '比较接口本身必须能识别"就是当前密码"',
        );
      }

      expect(AuthService.lockRemaining(AuthCredential.operation), isNull,
          reason: '比较接口不能像 verify 那样累加失败次数');
      expect(
        (await AuthService.verify(
          settings,
          AuthCredential.operation,
          'abcd1234',
        )).success,
        isTrue,
        reason: '比较之后正确密码仍应一次通过',
      );
    });
  });

  group('审计 K-S-03：密码写入结果可区分', () {
    test('无管理会话时返回 unauthorized（不是落盘失败）', () async {
      final provider = AppDataProvider();
      addTearDown(provider.dispose);
      provider.appData.settings = provider.appData.settings.copyWith(
        passwordEnabled: true,
        passwordHash: 'old-hash',
      );

      final result = await provider.setPasswordHash('new-hash');

      expect(result, PasswordSetResult.unauthorized);
      expect(provider.appData.settings.passwordHash, 'old-hash');
    });
  });
}
