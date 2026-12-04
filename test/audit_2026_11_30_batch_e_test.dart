// 审计 2026-11-30 批次 E：更新与安装链路。
//
// K-U-01/K-U-02 属于 Inno Setup 脚本，无法在单元测试里执行安装器，
// 这里用脚本内容守卫锁定关键约束（dontcopy + ExtractTemporaryFile、
// 三件套 DLL 检测）；K-U-03/K-U-04 是纯逻辑，直接断言。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/github_update_service.dart';

void main() {
  group('审计 K-U-01/K-U-02：安装器 VC 运行库引导', () {
    final script = File('installer/installer.iss').readAsStringSync();

    test('VC 运行库以 dontcopy 分发，并在 PrepareToInstall 里显式释放', () {
      expect(script, contains('Flags: ignoreversion dontcopy'),
          reason: 'dontcopy 才能保证文件不在 PrepareToInstall 之前"假装已释放"');
      expect(script, contains("ExtractTemporaryFile('VC_redist.x64.exe')"),
          reason: 'PrepareToInstall 早于 [Files] 复制，必须显式释放');
    });

    test('VC 检测覆盖三件套 DLL', () {
      expect(script, contains("'MSVCP140.dll'"));
      expect(script, contains("'VCRUNTIME140.dll'"));
      expect(script, contains("'VCRUNTIME140_1.dll'"),
          reason: '只查 MSVCP140 会把不完整运行库误判为已安装');
    });
  });

  group('审计 K-U-03：同号 rebuild 的 build 号比较', () {
    test('latest 有 build、current 也有 build 时按 build 比较', () {
      expect(
        GitHubUpdateService.isNewerVersion('v5.3.5+200', '5.3.5+199'),
        isTrue,
      );
      expect(
        GitHubUpdateService.isNewerVersion('v5.3.5+199', '5.3.5+199'),
        isFalse,
      );
    });

    test('current 缺 build 时视为 0，latest 的增量仍能被发现', () {
      expect(GitHubUpdateService.isNewerVersion('v5.3.5+1', '5.3.5'), isTrue);
      expect(GitHubUpdateService.isNewerVersion('v5.3.5', '5.3.5+199'), isFalse,
          reason: '缺 build 不能反过来把旧版本判成更新');
    });

    test('预发布仍按"正式版更新"处理', () {
      expect(GitHubUpdateService.isNewerVersion('v5.3.6', '5.3.6-rc1'), isTrue);
      expect(
        GitHubUpdateService.isNewerVersion('v5.3.6-rc2', '5.3.6-rc1'),
        isFalse,
        reason: '同号且同为预发布时不做字符串比较（沿用既有行为）',
      );
    });
  });

  group('审计 K-U-04：Windows 系统代理换算', () {
    final uri = Uri.parse('https://api.github.com/repos/x/y/releases/latest');

    test('ProxyServer 只有 host:port 时 http/https 共用', () {
      expect(
        GitHubUpdateService.findProxyFor(uri, '127.0.0.1:7890'),
        'PROXY 127.0.0.1:7890;DIRECT',
      );
    });

    test('ProxyServer 按协议分别配置时取对应项', () {
      expect(
        GitHubUpdateService.findProxyFor(
          uri,
          'http=10.0.0.1:8080;https=10.0.0.2:8443',
        ),
        'PROXY 10.0.0.2:8443;DIRECT',
      );
    });

    test('本机地址直连', () {
      expect(
        GitHubUpdateService.findProxyFor(
          Uri.parse('https://localhost:8080/x'),
          '127.0.0.1:7890',
        ),
        'DIRECT',
      );
    });
  });
}
