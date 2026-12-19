import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/platform/organizer.dart';

import 'cloud_calendar_test.dart' show result;

class _LoopbackTransport implements CloudTransport {
  _LoopbackTransport(this.address);

  final Uri address;

  @override
  Future<CloudResponse> post(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) {
    expect(uri, DeepSeekOrganizer.endpoint);
    return DirectCloudTransport().post(address, headers, body);
  }
}

void main() {
  late HttpServer server;
  late Uri address;
  late DeepSeekOrganizer organizer;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    address = Uri.http('127.0.0.1:${server.port}', '/organize');
    organizer = DeepSeekOrganizer(
      key: 'fixture-token',
      transport: _LoopbackTransport(address),
    );
  });

  test('通过真实传输发送逐字 UTF-8 中文、混合符号与换行', () async {
    const body = '暂时不做同步 🔒\n先测 SQLite，再复盘。';
    late Map<String, dynamic> json;
    var requests = 0;
    server.listen((req) async {
      requests++;
      expect(req.method, 'POST');
      expect(req.uri.path, '/organize');
      expect(
        req.headers.value(HttpHeaders.authorizationHeader),
        'Bearer fixture-token',
      );
      final bytes = await req.fold(
        BytesBuilder(),
        (buffer, chunk) => buffer..add(chunk),
      );
      final payload = bytes.takeBytes();
      expect(req.contentLength, payload.length);
      expect(req.headers.contentType?.charset, 'utf-8');
      json = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
      expect(json['messages'].last, {'role': 'user', 'content': body});
      expect(json['stream'], isFalse);
      expect(utf8.decode(payload), isNot(contains('fixture-token')));
      req.response.add(utf8.encode(result()));
      await req.response.close();
    });

    expect((await organizer.organize(body))['title'], '同步边界');
    expect(json['model'], 'deepseek-flash');
    expect(json['thinking'], {'type': 'disabled'});
    expect(json['response_format'], {'type': 'json_object'});
    expect(json['max_tokens'], 1200);
    expect(json['messages'], hasLength(2));
    expect(requests, 1);
  });

  for (final (status, reason) in [
    (401, '密钥无效'),
    (402, '账户余额不足'),
    (422, '请求参数'),
    (429, '请求过于频繁'),
    (503, '服务繁忙'),
  ]) {
    test('HTTP $status 显示可区分的原因，保留原文且不自动重发', () async {
      var requests = 0;
      server.listen((req) async {
        requests++;
        await req.drain<void>();
        req.response.statusCode = status;
        req.response.write('fixture-server-error');
        await req.response.close();
      });
      await expectLater(
        organizer.organize('fixture-body'),
        throwsA(
          isA<NotebookException>()
              .having((e) => e.message, 'reason', contains(reason))
              .having((e) => e.message, 'retention', contains('原文已保留'))
              .having((e) => e.message, 'retry', contains('重复费用'))
              .having((e) => e.message, 'redacted', isNot(contains('fixture-')))
              .having(
                (e) => e.message,
                'separate',
                isNot(contains(status == 402 ? '频繁' : '余额')),
              ),
        ),
      );
      expect(requests, 1);
    });
  }

  test('非成功状态依据 HTTP 状态分类，不尝试解码供应商错误正文', () async {
    var requests = 0;
    server.listen((req) async {
      requests++;
      await req.drain<void>();
      req.response.statusCode = HttpStatus.tooManyRequests;
      req.response.add([0xff, 0xfe, 0xff]);
      await req.response.close();
    });

    final bad = isA<NotebookException>()
        .having((error) => error.message, 'message', contains('请求过于频繁'))
        .having((error) => error.message, 'retry', contains('重复费用'));
    await expectLater(organizer.organize('fixture'), throwsA(bad));
    expect(requests, 1);
  });

  test('拒绝 Dart 默认会跟随的 POST 303，凭证和正文只发到原路径', () async {
    final paths = <String>[];
    server.listen((req) async {
      paths.add(req.uri.path);
      await req.drain<void>();
      if (req.uri.path == '/organize') {
        req.response.statusCode = HttpStatus.seeOther;
        req.response.headers.set(HttpHeaders.locationHeader, '/redirected');
      }
      await req.response.close();
    });

    final defaultClient = HttpClient();
    addTearDown(() => defaultClient.close(force: true));
    final probe = await defaultClient.postUrl(address);
    final response = await probe.close();
    await response.drain<void>();
    expect(paths, ['/organize', '/redirected']);
    paths.clear();

    await expectLater(
      organizer.organize('fixture'),
      throwsA(
        isA<NotebookException>().having(
          (error) => error.message,
          'message',
          contains('重定向'),
        ),
      ),
    );
    expect(paths, ['/organize']);
  });

  test('压缩响应按解码后的字节计上限，超限不会再次发请求', () async {
    final withinLimit = gzip.encode(Uint8List(65536));
    final beyondLimit = gzip.encode(Uint8List(65537));
    var requests = 0;
    server.listen((req) async {
      final payload = ++requests == 1 ? withinLimit : beyondLimit;
      await req.drain<void>();
      req.response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    final transport = DirectCloudTransport();
    expect((await transport.post(address, {}, '{}')).body.length, 65536);
    await expectLater(
      transport.post(address, {}, '{}'),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          contains('响应过大'),
        ),
      ),
    );
    expect(requests, 2);
  });
}
