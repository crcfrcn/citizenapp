// 验证账户派生及金标。 / Verify the account derivative and golden fixtures.

import '../../system/test/sdk.dart' show testCitizenNetwork;
import 'package:citizen_system/sdk.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_citizen/data.dart'
    show
        deriveAccountId,
        deriveInstitutionAccountIdByName,
        deriveInstitutionClearingAccountId,
        deriveInstitutionCustomAccountId,
        deriveInstitutionPayAccountId,
        deriveInstitutionMainAccountId,
        kOpHe,
        kOpSafetyFund,
        kOpStake,
        isForbiddenAccountName,
        kReservedAccountNames,
        kReservedNameFcsf,
        kReservedNamePay,
        kReservedNameHe,
        kReservedNameMain,
        kReservedNameSafetyFund;
import 'package:polkadart/polkadart.dart' show Hasher;

void main() {
  group('account_derivation_golden_test', _registerGolden);
  group('account_derivation_test', _registerAccounts);
}

// 以链端黄金向量逐字节核对App统一账户派生。 / Check the App unified account derived by byte with the gold vector at the chain end.

const _fixturePath = 'citizen/test/account.json';

void _registerGolden() {
  final file = File(_fixturePath);
  if (!file.existsSync()) throw StateError('账户派生金标缺失：$_fixturePath');

  final root = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final int cc58 = root['cc58_format'] as int;
  final vectors = (root['vectors'] as List).cast<Map<String, dynamic>>();

  group('账户派生金标向量(链端 ↔ Dart 逐字节对齐)', () {
    test('fixture 域常量与本端 _domain 一致', () {
      // 域已改名 GMB(账户派生域),fixture 与 _domain 同步为 GMB。 / The domain has been renamed to GMB (account derived domain), and the fixture is synchronized with _domain to GMB.
      expect(root['domain'], 'GMB');
      expect(cc58, testCitizenNetwork.cc58Prefix);
    });

    for (final v in vectors) {
      final kind = v['kind'] as String;
      final expectedHex = v['account_id'] as String;
      final label = v['account_name'] != null
          ? '$kind / ${v['account_name']}'
          : kind;

      test('$label → $expectedHex', () {
        final actual = _deriveForVector(v);
        expect(citizenAccountIdFromBytes(actual), expectedHex);
      });
    }
  });
}

Uint8List _deriveForVector(Map<String, dynamic> v) {
  final kind = v['kind'] as String;
  switch (kind) {
    case 'Personal':
      return deriveAccountId(
        network: testCitizenNetwork,
        opTag:
            0x06, // 链端 AccountKind::Personal，输入为创建账户32字节和账户名称。 / The chain accountKind::Personal, enter 32 bytes to create an account and the account name.
        payload: [
          ...citizenAccountIdBytes(v['creator_account_id'] as String),
          ...utf8.encode(v['account_name'] as String),
        ],
      );
    case 'PersonalPay':
      return deriveAccountId(
        network: testCitizenNetwork,
        opTag: 0x09,
        payload: utf8.encode(v['cid_number'] as String),
      );
    case 'InstitutionMain':
      return deriveInstitutionMainAccountId(
        testCitizenNetwork,
        v['cid_number'] as String,
      );
    case 'InstitutionPay':
      return deriveInstitutionPayAccountId(
        testCitizenNetwork,
        v['cid_number'] as String,
      );
    case 'InstitutionStake':
      return deriveAccountId(
        network: testCitizenNetwork,
        opTag: kOpStake,
        payload: utf8.encode(v['cid_number'] as String),
      );
    case 'InstitutionSafetyFund':
      return deriveAccountId(
        network: testCitizenNetwork,
        opTag: kOpSafetyFund,
        payload: utf8.encode(v['cid_number'] as String),
      );
    case 'InstitutionHe':
      return deriveAccountId(
        network: testCitizenNetwork,
        opTag: kOpHe,
        payload: utf8.encode(v['cid_number'] as String),
      );
    case 'InstitutionClearing':
      return deriveInstitutionClearingAccountId(
        testCitizenNetwork,
        v['cid_number'] as String,
      );
    case 'InstitutionNamed':
      return deriveInstitutionCustomAccountId(
        testCitizenNetwork,
        v['cid_number'] as String,
        v['account_name'] as String,
      );
    default:
      fail('未知金标向量 kind: $kind');
  }
}

// 验证各类制度账户名称路由、前缀和派生边界。 / Verify the routing, prefix and derived boundaries of various institutional account names.

void _registerAccounts() {
  // 国家储委会 LN001-NRC0G-944805165-2026（T3/T4 新机构码 + GMB 域，单源 china_cb.rs） / National Reserve CLN001-NRC0G-944805165-2026 (T3/T4 new institution code + GMB domain, single source china_cb.rs)
  const nrcCid = 'LN001-NRC0G-944805165-2026';
  const nrcMain =
      '0x7c0c099ee4df10c5bd3f618ddf132b6d15390fa27d2c1369f70aeb6b5f3907e5';
  const nrcFee =
      '0xfabe3c11d600221ab4156ebaae3c00c8efae939442f4cd1a764cfdf62461a387';
  const nrcSafety =
      '0x4ac779852c175087c445c35efecfef3ce6e0232702152ea2283f0b5ec3952e53';
  const nrcHe =
      '0xda5544a52e806f6e5daeba3e2f0be134b218a9c348f2804b7e933deb9ed84e86';
  // 中枢省 ZS001-PRC0E-016974075-2026（T3/T4 新机构码 + GMB 域，单源 china_cb.rs） / Central Province ZS001-PRC0E-016974075-2026 (T3/T4 new institution code + GMB domain, single source china_cb.rs)
  const prcCid = 'ZS001-PRC0E-016974075-2026';
  const prcMain =
      '0x54bad80b12cedbf7a1569fb96d18d90c4793949a356eb16c6304841af81001dd';
  const prcFee =
      '0x1f88202bf56fad5c7acfb08bc95322bb0149f8561cdb1f10a9331d46067b353a';
  // 联邦安全局与正式创世 FCSF 账户（链上 finalized 余额账户）。 / Federal Security Agency and officially created FCSF account (on-chain finalized balance account).
  const fscCid = 'ZS001-FSC0W-434172688-2026';
  const fcsfAccountId =
      '0xc0e4ce3c11401ad661ae139081bbc797db51d0efe71df3ffb107f3dcb0064802';

  group('机构账户派生 golden 向量(链上注册表交叉验证)', () {
    test('国家储委会主账户 OP_MAIN', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionMainAccountId(testCitizenNetwork, nrcCid),
        ),
        nrcMain,
      );
    });

    test('国家储委会公民付账户 OP_PAY', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionPayAccountId(testCitizenNetwork, nrcCid),
        ),
        nrcFee,
      );
    });

    test('中枢省主账户 / 公民付账户', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionMainAccountId(testCitizenNetwork, prcCid),
        ),
        prcMain,
      );
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionPayAccountId(testCitizenNetwork, prcCid),
        ),
        prcFee,
      );
    });

    test('名字路由:主账户/公民付账户与显式派生一致', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionAccountIdByName(
            testCitizenNetwork,
            nrcCid,
            kReservedNameMain,
          ),
        ),
        nrcMain,
      );
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionAccountIdByName(
            testCitizenNetwork,
            nrcCid,
            kReservedNamePay,
          ),
        ),
        nrcFee,
      );
    });

    test('名字路由:安全基金 OP_SAFETY / 两和基金 OP_HE', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionAccountIdByName(
            testCitizenNetwork,
            nrcCid,
            kReservedNameSafetyFund,
          ),
        ),
        nrcSafety,
      );
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionAccountIdByName(
            testCitizenNetwork,
            nrcCid,
            kReservedNameHe,
          ),
        ),
        nrcHe,
      );
    });

    test('名字路由:联邦公民安全基金 OP_FCSF', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionAccountIdByName(
            testCitizenNetwork,
            fscCid,
            kReservedNameFcsf,
          ),
        ),
        fcsfAccountId,
      );
      expect(kReservedAccountNames, contains(kReservedNameFcsf));
      expect(isForbiddenAccountName(kReservedNameFcsf), isTrue);
    });
  });

  group('自定义账户 OP_NAME(0x00)', () {
    test('payload 追加 account_name,与手工构造一致', () {
      const name = '业务专户A';
      final expected = Hasher.blake2b256.hash(
        Uint8List.fromList(<int>[
          ...utf8.encode('GMB'),
          0x00,
          2027 & 0xFF,
          (2027 >> 8) & 0xFF,
          ...utf8.encode(nrcCid),
          ...utf8.encode(name),
        ]),
      );
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionCustomAccountId(testCitizenNetwork, nrcCid, name),
        ),
        citizenAccountIdFromBytes(expected),
      );
    });

    test('自定义账户不同于主账户', () {
      expect(
        citizenAccountIdFromBytes(
          deriveInstitutionCustomAccountId(testCitizenNetwork, nrcCid, '专户'),
        ),
        isNot(
          citizenAccountIdFromBytes(
            deriveInstitutionMainAccountId(testCitizenNetwork, nrcCid),
          ),
        ),
      );
    });

    test('空账户名抛错(对齐链端 EmptyAccountName)', () {
      expect(
        () => deriveInstitutionCustomAccountId(testCitizenNetwork, nrcCid, ''),
        throwsArgumentError,
      );
    });

    test('自定义名命中受限保留名抛错', () {
      expect(
        () => deriveInstitutionCustomAccountId(
          testCitizenNetwork,
          nrcCid,
          kReservedNameMain,
        ),
        throwsArgumentError,
      );
      expect(
        () => deriveInstitutionCustomAccountId(
          testCitizenNetwork,
          fscCid,
          kReservedNameFcsf,
        ),
        throwsArgumentError,
      );
    });
  });
}
