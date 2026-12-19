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
      final json = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
      expect(json['messages'].last, {'role': 'user', 'content': body});
      expect(json['stream'], isFalse);
      expect(utf8.decode(payload), isNot(contains('fixture-token')));
      req.response.add(utf8.encode(result()));
      await req.response.close();
    });

    expect((await organizer.organize(body))['title'], '同步边界');
    expect(requests, 1);
  });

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
        .having((error) => error.message, 'message', contains('限流或余额不足'))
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
