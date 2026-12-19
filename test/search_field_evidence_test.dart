import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_field_evidence.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test('specific codes and labels cannot borrow a time, price or quantity', () {
    for (final (q, hit, miss) in [
      ('停车报销那张发票号码是多少？', '抬头已经改好。停车票的号码是 00112233。', '停车发票36元，在小程序上申请。'),
      ('我留在前台的取件码是多少？', '取件用 ６４１－０２。', '箱子型号 M25，别当成取件码。'),
      ('另一个柜子取件码是多少', '从3号柜取货，用 32-5。', '取件约到2026年5月，运费129 元。'),
      ('进楼的口令是啥？', '告诉前台说「看猫」。', '进楼约好15:20前到。'),
      ('进工作室用哪个口令？', '工作室口令换成「双纸鹤」。', '工作室约了5月3号上午8点，找门卫。'),
      ('接站车的车牌号是什么？', '司机说车牌尾号 307。', '说好接站 85 元，18:00 见。'),
      ('灯箱驱动板选什么型号？', '最后买的型号是轻便版，配一个电源。', '灯箱驱动下周到，开足一小时看看温度。'),
      ('柜门锁芯最后买哪个型号', '锁芯最后用了 ZX-370，左开门。', '柜门试过两遍，会自己关上。'),
      ('上次电影买的是第几排', '票在第四排12座。', '电影 20:25 开始，广告有12分钟。'),
      ('这支棒针用几号？', '上次拿的 8 号针。', '起了三十针，织五圈。'),
      ('那包螺栓收在几号柜', '螺栓放在 12号柜里。', '螺栓一共12根，柜子钥匙在我这。'),
      ('压缩参数选几级', 'zstd 压缩等级设为 7。', '源文本有 5000 行。'),
      ('玄关需要几层隔板', '玄关要上三层木板。', '量到玄关净宽48公分。'),
      ('茶叶和水按多少比例放', '配方，茶叶 4 克配水 200 毫升。', '水烧到90度再泡。'),
      ('徽标的十六进制色值是多少', '字色 #36A6E8。', '字色是天蓝，角标为白。'),
      ('台灯光通量有多少流明', '说明书写 420 lm。', '台灯色温 5000 K。'),
    ]) {
      final field = SearchFieldEvidence.forQuery(q);
      expect(field, isNotNull, reason: q);
      expect(field!.permits(hit), isTrue, reason: hit);
      expect(field.permits(miss), isFalse, reason: miss);
    }
  });

  test('files can have a path, a quoted name or an explicit encoding', () {
    for (final (q, hit, miss) in [
      ('导出的脚本文件叫什么', '导出工具改用 tidy_notes.py。', '导出时别忘记勾去重。'),
      ('预览时用的文件名叫啥', '预览那份叫「三月样稿」。', '预览时用轻量设置。'),
      ('海报原始文件是什么格式', '海报源图单独存成 tiff。', '海报采集600 dpi。'),
      ('排班结果用哪种格式写回文件', '汇总支持 CSV 和 NDJSON。', '排班表按 UTC 读，换到本地时区。'),
      ('导出音频用什么文件编码', '默认 FLAC。', '麦的增益先留着，下午去导出。'),
      ('离线地图包有多大', '占 214 MiB。', '导好了，一共17个图层。'),
    ]) {
      final field = SearchFieldEvidence.forQuery(q);
      expect(field?.permits(hit), isTrue, reason: q);
      expect(field?.permits(miss), isFalse, reason: q);
    }
  });

  test('the question must request that field, not just mention it', () {
    for (final q in [
      '怎么重置门禁口令',
      '员工编号为什么按字符串读取',
      '忘了取件码怎么办',
      '发票号码要不要填',
      '文件名里日期改成什么格式',
      '这个型号用了多久？',
      '车牌号去哪里登记',
      '预览里日期用的哪种格式',
      '为什么压缩后图片打不开',
      '传输格式的争议',
      '滑轮型号要比基础款多掏多少？',
      '型号有什么区别',
      '有哪几层软件架构？',
      '前几层贴好后怎么处理？',
      '取件码是多少，发票号码又是多少？',
      '文件名有什么规定？',
      '随口记几句',
    ]) {
      expect(SearchFieldEvidence.forQuery(q), isNull, reason: q);
    }
    expect(
      SearchFieldEvidence.forQuery('要用哪个门禁口令？')?.permits('不需要口令，刷脸即可。'),
      isTrue,
    );
    expect(
      SearchFieldEvidence.forQuery('进门要什么取件码？')?.permits('手机号后四位就是取件码。'),
      isTrue,
    );
    expect(
      SearchFieldEvidence.forQuery('阀门型号是哪种？')?.permits('手写卡片，老式短柄款。'),
      isTrue,
    );
    expect(
      SearchFieldEvidence.forQuery('票上是第几排？')?.permits('不分排，随便坐。'),
      isTrue,
    );
  });

  test(
    'standard filtering checks the field before a second vector can promote it',
    () {
      final filter = semanticEvidenceFor('展览的电子发票号码是什么？');
      expect(filter, isNotNull);
      expect(filter!('展览发票花了15元。', null), isFalse);
      expect(filter('展览发票花了15元。', .93), isFalse);
      expect(filter('展览发票号码 0012345678。', .78), isTrue);
    },
  );
}
