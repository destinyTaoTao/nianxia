import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/platform/organizer.dart';
import 'package:nianxia/platform/calendar.dart';

class CapturingTransport implements CloudTransport {
  CapturingTransport(this.response, {this.status = 200, this.wait});
  final String response;
  final int status;
  final Future<void>? wait;
  final requests = <Map<String, dynamic>>[];
  @override
  Future<CloudResponse> post(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    requests.add({
      'url': uri.toString(),
      'headers': headers,
      'body': jsonDecode(body),
    });
    if (wait != null) {
      await wait;
    }
    return CloudResponse(status, response);
  }
}

String result({String evidence = '暂时不做同步'}) => jsonEncode({
  'choices': [
    {
      'finish_reason': 'stop',
      'message': {
        'content': jsonEncode({
          'title': '同步边界',
          'points': [
            {'text': '暂时不做同步', 'evidence': evidence},
          ],
          'tasks': [],
        }),
      },
    },
  ],
});
void main() {
  test('无效的密钥不会写入安全存储或随正文发出', () async {
    for (final key in [
      'bad\u0000key',
      'bad\u007fkey',
      'test 密钥',
      '按错了',
      'x' * 513,
    ]) {
      final wire = CapturingTransport(result());
      final organizer = DeepSeekOrganizer(key: key, transport: wire);
      await expectLater(
        organizer.organize('暂时不做同步'),
        throwsA(isA<NotebookException>()),
      );
      expect(wire.requests, isEmpty);
      await expectLater(
        KeyVault().save(key),
        throwsA(isA<NotebookException>()),
      );
    }
  });

  late Directory home;
  late Notebook book;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nianxia-cloud-');
    book = await Notebook.open(home);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });
  test('逐次确认只发送单条正文，结果独立绑定修订，编辑后过期', () async {
    final r = await book.saveText('暂时不做同步');
    await book.saveText('其他私密笔记不应被发送');
    final consent = (await book.prepareOrganization(r.id));
    final wire = CapturingTransport(result());
    expect(
      await book.organize(
        consent,
        DeepSeekOrganizer(key: 'test-secret', transport: wire),
      ),
      isTrue,
    );
    final sent = jsonEncode(wire.requests.single['body']);
    expect(sent, contains('暂时不做同步'));
    expect(sent, isNot(contains('其他私密笔记')));
    expect(sent, isNot(contains('test-secret')));
    expect(
      wire.requests.single['url'],
      'https://api.deepseek.com/chat/completions',
    );
    expect((await book.get(r.id))!.body, '暂时不做同步');
    await book.edit(r.id, '暂时不做同步，先观察', expectedRevision: r.revision);
    expect((await book.get(r.id))!.organizationStale, isTrue);
    await expectLater(
      book.organize(
        consent,
        DeepSeekOrganizer(key: 'test-secret', transport: wire),
      ),
      throwsA(isA<NotebookException>()),
    );
    expect(wire.requests.length, 1);
  });
  test('并发删除和重复点击不会复活记录或重放付费请求', () async {
    final r = await book.saveText('暂时不做同步');
    final consent = (await book.prepareOrganization(r.id));
    final gate = Completer<void>();
    final wire = CapturingTransport(result(), wait: gate.future);
    final engine = DeepSeekOrganizer(key: 'test-secret', transport: wire);
    final work = book.organize(consent, engine);
    await expectLater(
      book.organize(consent, engine),
      throwsA(isA<NotebookException>()),
    );
    await book.delete(r.id);
    gate.complete();
    expect(await work, isFalse);
    expect((await book.records), isEmpty);
    expect(wire.requests.length, 1);
  });
  test('已发送的确认用一次，请求失败后要重新核对正文', () async {
    final record = await book.saveText('暂时不做同步');
    final consent = await book.prepareOrganization(record.id);
    final failed = CapturingTransport('', status: 429);
    await expectLater(
      book.organize(
        consent,
        DeepSeekOrganizer(key: 'test-secret', transport: failed),
      ),
      throwsA(isA<NotebookException>()),
    );

    final next = CapturingTransport(result());
    final organizer = DeepSeekOrganizer(key: 'test-secret', transport: next);
    await expectLater(
      book.organize(consent, organizer),
      throwsA(isA<NotebookException>()),
    );
    expect(next.requests, isEmpty);
    expect(
      await book.organize(await book.prepareOrganization(record.id), organizer),
      isTrue,
    );
    expect(next.requests, hasLength(1));
  });
  test('关闭并重开资料库后，要重新核对正文才能发送', () async {
    final record = await book.saveText('暂时不做同步');
    final consent = await book.prepareOrganization(record.id);
    await book.close();
    book = await Notebook.open(home);
    final transport = CapturingTransport(result());
    final organizer = DeepSeekOrganizer(
      key: 'test-secret',
      transport: transport,
    );

    await expectLater(
      book.organize(consent, organizer),
      throwsA(isA<NotebookException>()),
    );
    expect(transport.requests, isEmpty);
  });
  testWidgets('云端整理超时只反馈一次，迟到的成功结果不触发重发', (tester) async {
    final resume = Completer<void>();
    final wire = CapturingTransport(result(), wait: resume.future);
    final endpoint = DeepSeekOrganizer(key: 'test-secret', transport: wire);
    var finished = false;
    final operation = endpoint.organize('暂时不做同步').whenComplete(() {
      finished = true;
    });
    final timeout = expectLater(
      operation,
      throwsA(
        isA<NotebookException>()
            .having((e) => e.message, 'timeout', contains('超时'))
            .having((e) => e.message, 'no replay', contains('重复费用')),
      ),
    );
    await tester.pump(const Duration(seconds: 29));
    expect(finished, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(finished, isTrue);
    await timeout;
    resume.complete();
    await tester.pump(const Duration(minutes: 1));
    expect(wire.requests, hasLength(1));
  });

  test('错误、重定向、空白、截断和无来源结果均失败且不自动重试', () async {
    for (final wire in [
      CapturingTransport('', status: 429),
      CapturingTransport('', status: 302),
      CapturingTransport('not json'),
      CapturingTransport(result(evidence: '无中生有')),
      CapturingTransport('{"choices":[{"finish_reason":"length"}]}'),
      CapturingTransport(
        '{"choices":[{"finish_reason":"stop","message":{"content":"  "}}]}',
      ),
    ]) {
      final r = await book.saveText('暂时不做同步');
      await expectLater(
        book.organize(
          (await book.prepareOrganization(r.id)),
          DeepSeekOrganizer(key: 'test-secret', transport: wire),
        ),
        throwsA(isA<NotebookException>()),
      );
      expect((await book.get(r.id))!.organization, isNull);
      expect(wire.requests.length, 1);
    }
  });
  test('日历校验明确时段和提醒，不把打开编辑器当保存', () {
    final event = CalendarEvent(
      title: '检查试用反馈',
      start: DateTime(2026, 11, 9, 9),
      end: DateTime(2026, 11, 9, 10),
      reminderMinutes: 15,
    );
    expect(event.validate(), isNull);
    expect(event.toMap()['reminderMinutes'], 15);
    expect(
      CalendarEvent(title: '', start: event.start, end: event.end).validate(),
      isNotNull,
    );
    expect(
      CalendarEvent(title: '测试', start: event.end, end: event.start).validate(),
      isNotNull,
    );
    expect(CalendarOutcome.unknown.message, contains('未确认'));
  });
}
