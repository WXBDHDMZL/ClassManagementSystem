/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V4.9.7
 * 创建日期 (Created): 2026-11-15
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:async';
import 'dart:io';

import 'package:class_management_system/services/github_update_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _digest =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

String _releaseJson({String tag = 'v4.9.8'}) =>
    '''
{
  "tag_name": "$tag",
  "name": "V4.9.8",
  "body": "修复若干问题。",
  "assets": [
    {
      "name": "ClassManagementSystem_Setup_v4.9.8.exe",
      "browser_download_url": "https://github.com/WXBDHDMZL/ClassManagementSystem/releases/download/v4.9.8/ClassManagementSystem_Setup_v4.9.8.exe",
      "size": 12000000,
      "digest": "sha256:$_digest"
    },
    {
      "name": "ClassManagementSystem_Setup_v4.9.8.exe.sha256",
      "browser_download_url": "https://github.com/WXBDHDMZL/ClassManagementSystem/releases/download/v4.9.8/ClassManagementSystem_Setup_v4.9.8.exe.sha256",
      "size": 105
    }
  ]
}
''';

void main() {
  group('GitHubUpdateService.parseRelease', () {
    test('解析版本号、说明和附件', () {
      final release = GitHubUpdateService.parseRelease(_releaseJson());
      expect(release.tagName, 'v4.9.8');
      expect(release.title, 'V4.9.8');
      expect(release.notes, '修复若干问题。');
      expect(release.assets, hasLength(2));
      expect(release.assets.first.size, 12000000);
      expect(release.assets.first.digest, 'sha256:$_digest');
    });

    test('缺少 tag_name 时抛错', () {
      expect(
        () => GitHubUpdateService.parseRelease('{"assets": []}'),
        throwsA(isA<GitHubUpdateException>()),
      );
    });
  });

  group('GitHubReleaseInfo', () {
    test('优先选择名字带 Setup 的 exe', () {
      final release = GitHubUpdateService.parseRelease(_releaseJson());
      final asset = release.installerAsset;
      expect(asset, isNotNull);
      expect(asset!.name, 'ClassManagementSystem_Setup_v4.9.8.exe');
    });

    test('能找到对应的 sha256 校验文件', () {
      final release = GitHubUpdateService.parseRelease(_releaseJson());
      final asset = release.installerAsset!;
      expect(release.checksumAssetFor(asset)?.name, '${asset.name}.sha256');
    });
  });

  group('GitHubUpdateService.isNewerVersion', () {
    test('新补丁版本可用', () {
      expect(GitHubUpdateService.isNewerVersion('v4.9.8', 'V4.9.7'), isTrue);
      expect(GitHubUpdateService.isNewerVersion('V5.0.0', 'V4.9.7'), isTrue);
      expect(GitHubUpdateService.isNewerVersion('v4.10.0', 'V4.9.7'), isTrue);
    });

    test('相同版本或旧版本不可用', () {
      expect(GitHubUpdateService.isNewerVersion('v4.9.7', 'V4.9.7'), isFalse);
      expect(GitHubUpdateService.isNewerVersion('v4.9.6', 'V4.9.7'), isFalse);
      expect(GitHubUpdateService.isNewerVersion('', 'V4.9.7'), isFalse);
    });

    test('构建号参与比较', () {
      expect(
        GitHubUpdateService.isNewerVersion('v4.9.7+170', '4.9.7+169'),
        isTrue,
      );
      expect(
        GitHubUpdateService.isNewerVersion('v4.9.7+168', '4.9.7+169'),
        isFalse,
      );
    });
  });

  group('GitHubUpdateService.parseChecksum', () {
    test('解析文件名匹配的 sha256sum 行', () {
      final text =
          '$_digest  ClassManagementSystem_Setup_v4.9.8.exe\n'
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  other.exe\n';
      expect(
        GitHubUpdateService.parseChecksum(
          text,
          'ClassManagementSystem_Setup_v4.9.8.exe',
        ),
        _digest,
      );
    });

    test('文件名不匹配时返回 null', () {
      const text = '$_digest  OtherSetup.exe\n';
      expect(
        GitHubUpdateService.parseChecksum(
          text,
          'ClassManagementSystem_Setup_v4.9.8.exe',
        ),
        isNull,
      );
    });
  });

  test('formatBytes 显示可读单位', () {
    expect(GitHubUpdateService.formatBytes(900), '900 B');
    expect(GitHubUpdateService.formatBytes(2048), '2 KB');
    expect(GitHubUpdateService.formatBytes(12 * 1024 * 1024), '12.0 MB');
  });

  // 审计补强（P2-23 / P2-40）：下载分支此前完全没有单测。
  // 用假的 HttpClient 覆盖「重定向次数、跨主机、HTTP 状态、中途取消、
  // 长度不符、正常落盘」六条路径；真实网络行为另见人工冒烟清单。
  group('downloadAsset 下载分支', () {
    late Directory targetDir;

    setUp(() async {
      targetDir = await Directory.systemTemp.createTemp('cms_download_test_');
    });

    tearDown(() async {
      if (await targetDir.exists()) {
        await targetDir.delete(recursive: true);
      }
    });

    const downloadUrl =
        'https://github.com/WXBDHDMZL/ClassManagementSystem/releases/download/v5.0.1/a.exe';

    GitHubAsset asset({int size = 6}) => GitHubAsset(
      name: 'a.exe',
      downloadUrl: Uri.parse(downloadUrl),
      size: size,
    );

    test('重定向超过 5 次即取消，不无限跟随', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(statusCode: 302, location: uri.path),
      );

      await expectLater(
        GitHubUpdateService.downloadAsset(
          asset(),
          targetDir: targetDir,
          client: client,
        ),
        throwsA(
          isA<GitHubUpdateException>().having(
            (e) => e.message,
            'message',
            contains('重定向次数过多'),
          ),
        ),
      );
      expect(client.requests, hasLength(6), reason: '首次请求 + 5 次跟随后放弃');
      expect(targetDir.listSync(), isEmpty);
    });

    test('重定向到非 GitHub 主机直接拒绝', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(
          statusCode: 302,
          location: 'https://evil.example.com/a.exe',
        ),
      );

      await expectLater(
        GitHubUpdateService.downloadAsset(
          asset(),
          targetDir: targetDir,
          client: client,
        ),
        throwsA(
          isA<GitHubUpdateException>().having(
            (e) => e.message,
            'message',
            contains('不是 GitHub 官方地址'),
          ),
        ),
      );
      expect(client.requests, hasLength(1));
    });

    test('HTTP 非 200 报错且不留半成品', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(statusCode: 404, contentLength: 0),
      );

      await expectLater(
        GitHubUpdateService.downloadAsset(
          asset(),
          targetDir: targetDir,
          client: client,
        ),
        throwsA(
          isA<GitHubUpdateException>().having(
            (e) => e.message,
            'message',
            contains('HTTP 404'),
          ),
        ),
      );
      expect(targetDir.listSync(), isEmpty);
    });

    test('下载中途取消：抛 UpdateCancelledException 并删除半成品', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(
          statusCode: 200,
          contentLength: 6,
          chunks: const <List<int>>[
            [1, 2, 3],
            [4, 5, 6],
          ],
        ),
      );
      var polls = 0;

      await expectLater(
        GitHubUpdateService.downloadAsset(
          asset(),
          targetDir: targetDir,
          client: client,
          shouldCancel: () => ++polls > 1,
        ),
        throwsA(isA<UpdateCancelledException>()),
      );
      expect(polls, 2);
      expect(targetDir.listSync(), isEmpty);
    });

    test('收到字节数与声明长度不符时判为不完整', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(
          statusCode: 200,
          contentLength: 10,
          chunks: const <List<int>>[
            [1, 2, 3, 4],
          ],
        ),
      );

      await expectLater(
        GitHubUpdateService.downloadAsset(
          asset(size: 10),
          targetDir: targetDir,
          client: client,
        ),
        throwsA(
          isA<GitHubUpdateException>().having(
            (e) => e.message,
            'message',
            contains('下载不完整'),
          ),
        ),
      );
      // 审计 P3-21：网络中断保留 .part 供下次续传（取消/HTTP 错误才清理）。
      final leftovers = targetDir.listSync();
      expect(leftovers, hasLength(1));
      expect(leftovers.single.path, endsWith('.part'));
    });

    test('已有 .part 时发 Range 续传，落盘为完整文件', () async {
      final part = File('${targetDir.path}/a.exe.part');
      await part.writeAsBytes(const [1, 2, 3]);
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(
          statusCode: 206,
          contentLength: 3,
          chunks: const <List<int>>[
            [4, 5, 6],
          ],
        ),
      );

      final file = await GitHubUpdateService.downloadAsset(
        asset(size: 6),
        targetDir: targetDir,
        client: client,
      );
      expect(await file.readAsBytes(), const [1, 2, 3, 4, 5, 6]);
      expect(await part.exists(), isFalse);
      expect(client.sentRequests.single.headers.value('range'), 'bytes=3-');
    });

    test('正常下载：落盘字节正确且进度回调收尾为全长', () async {
      final client = _FakeHttpClient(
        (uri) => _FakeResponse(
          statusCode: 200,
          contentLength: 6,
          chunks: const <List<int>>[
            [1, 2, 3],
            [4, 5, 6],
          ],
        ),
      );
      final progress = <List<int>>[];

      final file = await GitHubUpdateService.downloadAsset(
        asset(),
        targetDir: targetDir,
        client: client,
        onProgress: (received, total) => progress.add([received, total]),
      );

      expect(await file.readAsBytes(), [1, 2, 3, 4, 5, 6]);
      expect(progress.last, [6, 6]);
      expect(client.requests.single.toString(), downloadUrl);
    });
  });
}

class _FakeHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = '$value';
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 只实现被测代码真正用到的成员，其余走 [noSuchMethod]。
class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse({
    required this.statusCode,
    this.location,
    this.chunks = const <List<int>>[],
    this.contentLength = -1,
  });

  @override
  final int statusCode;

  @override
  final int contentLength;

  final String? location;
  final List<List<int>> chunks;

  @override
  late final HttpHeaders headers = _buildHeaders();

  HttpHeaders _buildHeaders() {
    final headers = _FakeHeaders();
    final value = location;
    if (value != null) headers.values[HttpHeaders.locationHeader] = value;
    return headers;
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(chunks).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._response);

  final HttpClientResponse _response;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.responder);

  final HttpClientResponse Function(Uri uri) responder;
  final List<Uri> requests = <Uri>[];
  final List<HttpClientRequest> sentRequests = <HttpClientRequest>[];

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    final request = _FakeRequest(responder(url));
    sentRequests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
