import 'package:citizen_citizen/institution.dart';
import 'package:citizen_citizen/proposal.dart' show ProposalContext;
import 'package:citizen_multisig/detail.dart';
import 'package:citizen_multisig/service.dart';
import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TransferReads extends MultisigTransferService {
  bool fail = true;
  bool executed = false;

  @override
  Future<InstitutionTransferRequest?> fetchTransferRequest(String cid, BigInt id) async {
    if (fail) throw StateError('读取失败');
    return (kind: 0, source: 'source', recipient: 'recipient', amount: BigInt.from(500),
      gross: null, remark: '', required: 2, signed: executed ? 2 : 1,
      executed: executed, expired: false);
  }
}

void main() {
  testWidgets('机构转账详情读取模块请求并显示逐笔签署进度', (tester) async {
    final reader = _TransferReads();
    const institution = InstitutionInfo(
      fullName: '机构测试', shortName: '机构', fullNameZh: '机构测试',
      shortNameZh: '机构', fullNameEn: 'Fixture', shortNameEn: 'Fixture',
      cidNumber: 'LN001-CGOV0-944805165-2026', orgType: OrgType.institution,
      accounts: InstitutionAccounts(mainAccountId: 'source', payAccountId: 'pay'),
    );
    final block = CitizenBlockRef(hash: '0x${'11' * 32}', number: BigInt.one,
      finality: CitizenBlockFinality.finalized);
    await tester.pumpWidget(MaterialApp(home: MultisigTransferDetailPage(
      institution: institution, proposalId: BigInt.one,
      proposalContext: const ProposalContext(institution: institution),
      readBlock: (_) async => block, readService: (_) => reader,
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('读取失败'), findsOneWidget);
    reader.fail = false;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('签署转账'), findsOneWidget);
    reader.executed = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('已结算'), findsOneWidget);
    expect(find.text('签署转账'), findsNothing);
  });
}
