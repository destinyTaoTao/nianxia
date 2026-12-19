import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test('different named reference numbers cannot share a semantic hit', () {
    for (final (q, yes, no) in [
      ('工单240那台收音机换轴花多少钱？', '工单号：２４０。收音机换轴45元。', '工单241，收音机换轴45元。'),
      ('订单号 ab-2301 什么时候发货', '订单 AB2301，周一发货。', '订单编号AB-2309，周二发货。'),
      ('发票号码001235开给谁', '发票号 001235 公司报账。', '发票号001236也是这家公司。'),
      ('资产编号 s-53 最后放哪了', '资产编号S－53 先放柜子里。', '资产编号 S-530 确认在库房。'),
      ('合同编号YB-93M由谁审批', '合同号YB-93M由部门审批。', '合同号YB-93N已审批。'),
      ('包裹运单号 18700921 到哪了', '寄件单上写运单 18700921。', '运单号码 18700912 已经签收。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(no, .95), isFalse, reason: q);
      expect(filter?.call(yes, .83), isTrue, reason: yes);
    }
  });
  test('a date, a price, another reference type and comparisons are not ID conflicts', () {
    for (final (q, body) in [
      ('工单240的收音机', '验收单上没记工单号。'),
      ('工单240的收音机', '工单收款，发票号241。'),
      ('工单240的收音机', '工单 120 元。'),
      ('工单240的收音机', '工单2026年6月提交。'),
      ('工单240的收音机', '工单 2026-11-01 归档。'),
      ('工单240的收音机', '工单120.50元，周五付款。'),
      ('工单240的收音机', '工单230和工单240都在师傅那里。'),
      ('工单240的收音机', '工单220，后来改成240。'),
      ('工单240和工单239怎么区分', '工单239是银色。'),
      ('工单240的收音机', '工单号是240。修理单号是249。'),
      ('工单240的收音机', '工单上没编号，旁边有手写的239。'),
      ('工单240的收音机', '工单 37 分钟就修好了。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(body, .88) ?? true,
        isTrue,
        reason: body,
      );
    }
  });
}
