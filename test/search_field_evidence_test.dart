import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_field_evidence.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test('a number after 排在 or 定在 can locate a seat, carriage or counter', () {
    for (final (question, correct, wrong) in [
      ('北上的车排在几号车厢', '去北边那列给了5号车厢。', '北上的车五月十号出发，座位8B。'),
      ('卧铺安排在几号车厢？', '卧铺分在 07 车 15F，靠过道。', '卧铺只有换乘日期，九月六号。'),
      ('聚餐定在几号桌', '聚餐定在十八号桌。', '聚餐日期是三月十号，桌号还没排。'),
      ('高铁改到几号站台？', '高铁在 16 站台等车。', '高铁改到七月一号，检票口是 A12。'),
      ('下午的列车站台号是多少', '站台号改成了十一。', '下午列车二号车厢，站台未定。'),
      ('红眼航班几号登机口', '红眼航班在 C18 登机口。', '红眼航班选了18F，航站楼是 T2。'),
      ('坐高铁从哪个检票口走', '进西门，检票是 D12。', '高铁座位是12D。'),
      ('高铁要走几号检票口？', '早点走到检票室C9别迟到。', '明天9号出发，检票口另行通知。'),
      ('去武汉的动车检票口是哪个', '去武汉那一班，检票口：12A。', '去武汉动车的票是03车12A。'),
    ]) {
      final filter = semanticEvidenceFor(question);
      expect(filter?.call(correct, .81), isTrue, reason: question);
      expect(filter?.call(wrong, .81), isFalse, reason: question);
    }
  });

  test(
    'an explicitly different transport code cannot serve as a seat number',
    () {
      final seat = semanticEvidenceFor('去杭州那趟车座位号是多少');
      for (final note in [
        '去杭州车次 G1722，三号站台。',
        '始发站去杭州的检票口是B16。',
        '去杭州的票上写着 7月12日，门口见。',
        '去杭州是 12 号车厢，站台 B7。',
        '杭州开来的车明天到，候车室 A1。',
        '杭州站走B7检票口。',
        '杭州站是 A8 号候车室。',
        '杭州的票开车时间是 7:40，车次 D 9。',
      ]) {
        expect(seat?.call(note, .78), isFalse, reason: note);
      }
      for (final note in [
        '去杭州 G61，座位号 10A。',
        '杭州那列坐的是二等座07车05F。',
        '座位号写的B16，检票口改了。',
        '车次D38，杭州站台是2号，坐 5 排 7 座。',
        '11车12A，到杭州以后再改签。',
        '去杭州的票上写着 13 号，自己取票。',
        '座位号 17，靠过道。',
        '杭州的票是站票。',
        '去杭州改成了 ３３Ｋ。',
      ]) {
        expect(seat?.call(note, .78), isTrue, reason: note);
      }
    },
  );

  test('timezone is not an hour on a clock', () {
    final accepts = semanticEvidenceFor('海外办公室属于哪一时区？');
    for (final note in ['海外办公室时差，UTC+8。', '办公室按西五区的时间。', '海外办公室用东京时间。']) {
      expect(accepts?.call(note, .78), isTrue, reason: note);
    }
    expect(accepts?.call('海外办公室下午一时开放大门。', .78), isFalse);
  });

  test('a gift or refund alone does not identify the purchase channel', () {
    final accepts = semanticEvidenceFor('演唱会门票是在哪个平台下的单？');
    for (final note in [
      '演唱会的票朋友送的，门口刷二维码。',
      '公司发的演唱会门票，统一入场。',
      '演唱会先把酒店的订金退了，门票照收。',
      '演唱会门票全额退款了。',
    ]) {
      expect(accepts?.call(note, .85), isFalse, reason: note);
    }
    for (final note in [
      '演唱会门票朋友在小鲸岛帮忙订的，后来退款了。',
      '公司发的演唱会门票，来源是小象票务。',
      '门票朋友送的，在音符街下单。',
      '演唱会门票是在售票处现场买的。',
      '演唱会门票：鲸鱼。',
      '用本地小程序直接选座，退票晚了。',
      '演唱会通过当日通购票，退款了。',
      '演唱会票是学校发的，平台名没记。',
    ]) {
      expect(accepts?.call(note, .85), isTrue, reason: note);
    }
    for (final question in ['艺人在哪个平台公开声援？', '订票平台为什么退款？', '票是公司发的吗？']) {
      expect(SearchFieldEvidence.forQuery(question), isNull, reason: question);
    }
  });

  test('排队 is about a queue, not a seat row', () {
    expect(SearchFieldEvidence.forQuery('在演出入口哪排队？'), isNull);
    expect(SearchFieldEvidence.forQuery('观众去哪里排队？'), isNull);
  });

  test(
    'rail codes cannot borrow gates, platforms, departure dates or times',
    () {
      final train = SearchFieldEvidence.forQuery('去黄山买的车次是什么');
      for (final note in [
        '检票口 D13，别迟到。',
        '候车室是 G21，和窗口挨着。',
        '看错了，是 C6 号入口，不是车次。',
        '进站口在南侧，走K7通道。',
        '车次 2026年再安排。',
      ]) {
        expect(train?.permits(note.toLowerCase()), isFalse, reason: note);
      }
      for (final note in ['D542 次，杭州上车。', '过了检票口去找 G61。', 'K7，11车，卧铺。']) {
        expect(train?.permits(note.toLowerCase()), isTrue, reason: note);
      }
      final car = SearchFieldEvidence.forQuery('黄山的高铁几号车厢？');
      for (final note in ['这趟车厢11点就安静了。', '车厢26度。', '最后一节课讲了高铁。']) {
        expect(car?.permits(note), isFalse, reason: note);
      }
    },
  );

  test('rail carriage, service, platform and seat are distinct fields', () {
    for (final (question, covered, unrelated) in [
      ('南站这班高铁几号车厢', '高铁买了07车厢，过道旁。', '进站走二号入口，检票口 B16。'),
      ('那次出差安排在第几节车厢？', '快到站了，我坐第七节车厢。', '出差坐卧铺，座位13A。'),
      ('从上海回来的票在哪节车厢', '票上写着 03 车 12D，靠过道。', '站台在8号口旁边。'),
      ('票的车厢号是多少', '车厢号是十一，别记成座位号。', '车厢号没记，车次G2288，12A。'),
      ('西站出发的火车车次是多少', '列车 Z38 次，西站。', '车次在另一条短信上，检票口 A16。'),
      ('改签成了哪趟车次？', '最后还是高铁，Ｇ２４１。', '改签到周一，03车9F。'),
      ('买到的那趟是什么车次', '车次是 1461，硬座。', '票上写的 2026 年 11 月 8 日出发。'),
    ]) {
      final evidence = SearchFieldEvidence.forQuery(question);
      expect(
        evidence?.permits(unrelated.toLowerCase()),
        isFalse,
        reason: question,
      );
      expect(evidence?.permits(covered.toLowerCase()), isTrue, reason: covered);
    }
    for (final q in ['为什么查询车次要实名', '哪几趟车次晚点', '哪天改的车厢号', '车厢里怎么选座位']) {
      expect(SearchFieldEvidence.forQuery(q), isNull, reason: q);
    }
  });

  test('file types include explicit export labels, uncommon extensions and codec families', () {
    for (final (question, covered, unrelated) in [
      ('直播回放的视频文件用什么格式？', '回放改成 WebM 后没有出错。', '回放用 Web 页面，文件在媒资库。'),
      ('手机抓的图片文件是什么格式？', '相册只给了 HEIF，缩略图另外拉。', '手机抓图另存为副本，过会儿再筛选。'),
      ('打包前封面图片是哪种格式', '封面压成 AVIF，存到资源目录。', '封面没有压过，点击另存就行。'),
      ('屏幕录制的视频用了什么编码', '画面用 H.265，另外测试过 AV1。', '屏幕录制是 1080p 60fps，没记编码。'),
      ('电脑录的音频是什么格式', '录音软件默认保存成 AIFF。', '音频放在临时文件夹，别另存为草稿。'),
      ('语音标注导出文件什么格式？', '标注工具导出为 nxCue，保留原始轨道。', '想把语音导出为 2 MB 以内的小文件。'),
      ('贴图文件导出用哪种格式？', '原图转成 KTX2，等美术确认。', '贴图导出成 512x512。'),
      ('元数据文件用的什么格式', '只支持 .xmp，大小写不敏感。', '元数据大小 20KB，内存中读写。'),
      ('预览文件转成什么格式？', '预览工具使用自定扩展名 .nxb2。', '这次预览文件标识是 webmPreview，先换个名字。'),
      ('报表写回文件最后用什么编码', '文件编码是 GB18030，补一条兼容。', '编码是下次发布前再定的事。'),
      ('整理之后的文件是什么格式', '整理后的内容存为纯文本。', '整理好的内容另存了一份。'),
      ('保险单导出的图片格式是啥', '导出时我选的格式是长图。', '导出图片，格式是待定。'),
      ('测试数据文件什么格式', '测试数据先输出为 Protobuf。', '临时格式是还没定，今天只做了个小样。'),
    ]) {
      final evidence = SearchFieldEvidence.forQuery(question);
      expect(
        evidence?.permits(covered.toLowerCase()),
        isTrue,
        reason: '$question — $covered',
      );
      expect(
        evidence?.permits(unrelated.toLowerCase()),
        isFalse,
        reason: '$question — $unrelated',
      );
    }
  });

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
      ('今晚演出的座位在哪排？', '演出票 8排12座。', '演出票是 8 号那天订的。'),
      ('音乐厅坐哪一排', '位置在后排正中间。', '入场走左边那扇门。'),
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
