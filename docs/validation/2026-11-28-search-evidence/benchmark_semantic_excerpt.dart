import 'dart:convert';
import 'dart:io';

import 'package:nianxia/data/record_search_store.dart';

double median(List<int> v) => (v.toList()..sort())[v.length ~/ 2] / 1000;
double p95(List<int> v) =>
    (v.toList()..sort())[(v.length * .95).ceil() - 1] / 1000;

void main() {
  const clue = '自动恢复清理记录复核通过';
  const query = '自动恢复清理记录有没有复核结果，什么时候整理完成';
  const wideQuery =
      '高速记录内容反馈采集设备缓存召回日期输入标注校验本地加密路径解码审计删除重复发布找回嵌入结果回顾试用二次导入截断归档'
      '自动恢复清理记录有没有复核结果';
  final cases = {
    'shortNoClue': ('一条短手记，结论仍在讨论中。', query),
    '20kClueNearEnd': ('${'开场说明🔒' * 3900}$clue', query),
    '100kNoClue48Probes': ('${'无关正文' * 24999}。', wideQuery),
  };
  final result = <String, Object>{};
  var checksum = 0;
  for (final entry in cases.entries) {
    final (body, query) = entry.value;
    final rows = List.generate(40, (i) => '$i$body');
    final before = <int>[], after = <int>[];
    for (var i = -5; i < 20; i++) {
      for (final now in i.isEven ? [false, true] : [true, false]) {
        final watch = Stopwatch()..start();
        for (final row in rows) {
          final excerpt = now
              ? RecordSearchStore.excerpt(row, query).text
              : RecordSearchStore.snippet(
                  row,
                  RecordSearchStore.keywordOffset(row, query),
                );
          checksum += excerpt.length;
        }
        watch.stop();
        if (i >= 0) (now ? after : before).add(watch.elapsedMicroseconds);
      }
    }
    final original = RecordSearchStore.excerpt(rows.first, query).text;
    if (!rows.first.contains(original)) {
      throw StateError('Excerpt must be a raw substring');
    }
    if (entry.key.contains('ClueNearEnd') && !original.contains(clue)) {
      throw StateError('Expected source clue');
    }
    result[entry.key] = {
      'bodyUtf16Units': body.length,
      'beforeMedianMs': median(before),
      'afterMedianMs': median(after),
      'beforeP95Ms': p95(before),
      'afterP95Ms': p95(after),
    };
  }
  stdout.writeln(
    jsonEncode({
      'rows': 40,
      'samples': 20,
      'checksum': checksum,
      'cases': result,
    }),
  );
}
