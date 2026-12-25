import 'package:citizen_system/session.dart' show ServiceUserIdentity;
// 验证当前用户、公开绑定及按CID持久归属。 / Verify the current user, public binding and persistent attribution according to CID.

import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart' show MyIdService, BindingRecovery,
    IdentityBadgeSnapshotStore, FinalizedIdentityResolver, SquareSessionProvider,
    CitizenIdentityTransaction, SelfRebindAuthorizationContext, AppBindingReceipt;
import 'package:citizen_system/security.dart';
import 'package:citizen_user/user.dart'
    show
        AccountSecurityService,
        PublicIdentityRecordStore,
        PublicIdentityStore,
        UserRegistrationChain;
import '../../system/test/sdk.dart';
import 'dart:async';
import 'dart:typed_data';
import 'package:citizen_system/sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_user/user.dart'
    show CurrentUserContext, IdentityBinding, reboundWalletOrder;
import 'package:citizen_user/user.dart' show IdentityBadgeSnapshot;
import 'dart:convert';
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart' as app_store show Entity;
import 'package:citizen_citizen/directory.dart'
    show IsarPublicInstitutionStore, PublicInstitutionDto;
import '../../storage/test/database.dart';

void main() {
  group('current_user_context_test', suite78);
  group('identity_binding_test', suite82);
  group('user_service_test', suite123);
}

// 验证默认账户精确绑定、并发读取合并及失效后的迟到拒绝。 / Verify exact binding of the default account, coalescing concurrent reads, and rejecting late results after invalidation.

const _hotId =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _coldId =
    '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void suite78() {
  final core = TestCitizenSdkHarness();
  late AccountSecurityService security;

  setUp(() {
    security = AccountSecurityService(
      removeOffbankBalances: (_) async => throw StateError('本测试不清理清算余额'),
      clearOffbankBinding: (_) async => throw StateError('本测试不清理清算行绑定'),
      getWalletState: _FakeWallet(
        _account(_hotId, CitizenWalletSignMode.hot),
      ).getWalletState,
      signing: core.sdk,
      blobStore: _MemoryStore(),
      mlsDeviceRegistrar: _registerNothing,
      coldMlsDeviceBindingSigner: _rejectColdBinding,
    );
  });
  tearDown(() => security.dispose());

  test('只读取 SDK 顺序第一账户的精确绑定', () async {
    final requested = <String>[];
    final context = (() {
      final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (accountId) async {
          requested.add(accountId);
          return null;
        },
      );
    })();
    expect((await context.resolve())!.accountId, _hotId);
    expect(requested, [_hotId]);
  });

  test('缺绑定是未知，只有已核实空身份才是未注册', () async {
    for (final verified in [false, true]) {
      final context = (() {
        final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
        return CurrentUserContext(
          getWalletState: reads0.getWalletState,
          accountSecurity: security,
          bindingReader: (_) async => null,
          identityReader: (_) async => verified
              ? const IdentityBadgeSnapshot(
                  cidNumber: '',
                  cidLevel: 'visitor',
                  updatedAt: 1,
                  verified: true,
                )
              : null,
        );
      })();
      final current = (await context.resolve())!;
      expect(current.isRegistered, isFalse);
      expect(current.isUnregistered, verified);
    }
  });

  test('已核实未注册不会继续使用旧公开绑定', () async {
    final context = (() {
      final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) async => _binding(_hotId, 'CID-OLD'),
        identityReader: (_) async => const IdentityBadgeSnapshot(
          cidNumber: '',
          cidLevel: 'visitor',
          updatedAt: 1,
          verified: true,
        ),
      );
    })();
    final current = (await context.resolve())!;
    expect(current.binding, isNull);
    expect(current.isUnregistered, isTrue);
  });

  test('冷账户可以成为当前默认用户', () async {
    final context = (() {
      final reads0 = _FakeWallet(_account(_coldId, CitizenWalletSignMode.cold));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) async => _binding(_coldId, 'CID-COLD'),
      );
    })();
    final current = await context.resolve();
    expect(current!.account.signMode, CitizenWalletSignMode.cold);
    expect(current.cidNumber, 'CID-COLD');
  });

  test('并发读取合并，显式失效后重新精确读取', () async {
    var calls = 0;
    final completer = Completer<IdentityBinding?>();
    final context = (() {
      final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) {
          calls += 1;
          return calls == 1
              ? completer.future
              : Future.value(_binding(_hotId, 'CID-HOT'));
        },
      );
    })();
    final reads = [context.resolve(), context.resolve(), context.resolve()];
    completer.complete(_binding(_hotId, 'CID-HOT'));
    await Future.wait(reads);
    await context.resolve();
    expect(calls, 1);
    context.invalidate();
    expect((await context.resolve())!.cidNumber, 'CID-HOT');
    expect(calls, 2);
  });

  test('账户上下文失效后拒绝迟到绑定，不返回旧账户数据', () async {
    final completion = Completer<IdentityBinding?>();
    final context = (() {
      final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) => completion.future,
      );
    })();
    final pending = context.resolve();
    await Future<void>.delayed(Duration.zero);
    context.invalidate();
    completion.complete(_binding(_hotId, 'CID-HOT'));
    await expectLater(pending, throwsA(isA<AccountSecurityException>()));
  });

  test('重复激活同一会话绑定不广播身份变化且保留正在读取的快照', () async {
    final binding = _binding(_hotId, 'CID-HOT');
    Future<void> activate() => security.activateIdentityBinding(
      genesisHash: binding.genesisHash,
      cidNumber: binding.cidNumber,

      accountId: binding.accountId,
    );
    await activate();
    final revision = security.revision.value;
    final completion = Completer<IdentityBinding?>();
    final context = (() {
      final reads0 = _FakeWallet(_account(_hotId, CitizenWalletSignMode.hot));
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) => completion.future,
      );
    })();
    final pending = context.resolve();
    await Future<void>.delayed(Duration.zero);
    await activate();
    expect(security.revision.value, revision);
    completion.complete(binding);
    expect((await pending)!.cidNumber, binding.cidNumber);
    await activate();
    expect(security.revision.value, revision);
  });

  test('SDK 账户目录为空时返回 null', () async {
    final context = (() {
      final reads0 = _FakeWallet(null);
      return CurrentUserContext(
        getWalletState: reads0.getWalletState,
        accountSecurity: security,
        bindingReader: (_) async => throw StateError('不应读取绑定'),
      );
    })();
    expect(await context.resolve(), isNull);
  });
}

CitizenWalletStateAccount _account(
  String accountId,
  CitizenWalletSignMode mode,
) => CitizenWalletStateAccount(
  signMode: mode,
  walletIndex: 0,
  accountIndex: mode == CitizenWalletSignMode.hot ? 0 : null,
  accountId: accountId,
  cc58Address: '${mode.name}-cc58',
  name: mode.name,
  createdAtMillis: BigInt.zero,
  isDefault: true,
);

IdentityBinding _binding(String accountId, String cid) => IdentityBinding(
  genesisHash: '0x${'11' * 32}',
  cidNumber: cid,

  accountId: accountId,
);

final class _FakeWallet extends TestWalletReads {
  _FakeWallet(this.account);
  final CitizenWalletStateAccount? account;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: account == null
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: account == null ? const [] : [account!],
        ),
      );
}

Future<void> _registerNothing({
  UserRegistrationChain? createUser,
  required ServiceUserIdentity user,
  required String accountId,
  required Future<String> Function({
    required Uint8List payload,
    required Uint8List signingMessage,
    required String publicKey,
    required int issuedAtMillis,
  })
  signBinding,
}) async {}

Future<String> _rejectColdBinding({
  required IdentityBinding binding,
  required Uint8List payload,
  required Uint8List signingMessage,
  required String publicKey,
  required int issuedAtMillis,
}) => throw UnimplementedError();

class _MemoryStore implements PublicIdentityRecordStore {
  final entries = <String, String>{};
  @override
  Future<String?> read(String key) async => entries[key];
  @override
  Future<void> write(String key, String value) async {
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    entries.remove(key);
  }

  @override
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  }) async {
    if (entries[key] != expected) return false;
    if (next == null) {
      entries.remove(key);
    } else {
      entries[key] = next;
    }
    return true;
  }
}

// 验证公开绑定严格字段、跨实例CAS及修订不回退。 / Verify that the public binding of strict fields, cross-instance CAS and revision do not return.

class _Records implements PublicIdentityRecordStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  }) async {
    if (values[key] != expected) return false;
    if (next == null) {
      values.remove(key);
    } else {
      values[key] = next;
    }
    return true;
  }
}

IdentityBinding binding(String cid, String account) => IdentityBinding(
  genesisHash: '0x${'11' * 32}',
  chainId: 'fixture-chain',
  cidNumber: cid,
  accountId: account,
);

class _Catalog extends Fake implements CitizenSdk {
  final ids = [_hotId, _coldId, '0x${'cc' * 32}'];
  BigInt revision = BigInt.one;
  int writes = 0;
  CitizenWalletState get state => CitizenWalletState(
    initializationState: CitizenWalletInitializationState.ready,
    cleanupPending: false,
    revision: revision,
    hotProfile: null,
    accounts: ids
        .map((id) => _account(id, CitizenWalletSignMode.cold))
        .toList(),
  );
  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(() => state);
  @override
  CitizenSdkOperation<CitizenWalletState> reorderAccounts({
    required BigInt expectedRevision,
    required List<String> accountIds,
  }) => testCitizenOperation(() {
    if (revision != expectedRevision) throw StateError('版本冲突');
    ids
      ..clear()
      ..addAll(accountIds);
    revision += BigInt.one;
    writes++;
    return state;
  });
}

class _FinalChain extends Fake implements CitizenIdentityChainReader {
  @override
  Future<CitizenBindingChainSnapshot?> readBindingByCidNumber(
    String cid, {
    CitizenBlockRef? at,
    CitizenRuntimeContext? runtime,
  }) async => (await readByCidNumber(cid, at: at))?.binding;
  bool online = false;
  List<String> backups = [];
  @override
  Future<CitizenIdentityChainSnapshot?> readByCidNumber(
    String cid, {
    CitizenBlockRef? at,
  }) async {
    if (!online) throw StateError('断网');
    final bytes = citizenAccountIdBytes(_coldId);
    return CitizenIdentityChainSnapshot(
      cidNumber: cid,
      accountId: bytes,
      votingIdentity: null,
      binding: CitizenBindingChainSnapshot(
        cidNumber: cid,
        accountId: bytes,
        backups: backups.map(citizenAccountIdBytes).toList(),
        block: at,
      ),
    );
  }

  @override
  Future<CitizenIdentityChainSnapshot?> readByAccountId(
    String id, {
    CitizenBlockRef? at,
  }) async => null;
}

class _Session extends Fake implements SquareSessionProvider {
  @override
  void invalidateAccount(String id) {}
}

class _Resolver extends Fake implements FinalizedIdentityResolver {}

class _Tx extends CitizenIdentityTransaction {
  _Tx(this.backups);
  final List<String> backups;
  int calls = 0;

  @override
  Future<SelfRebindAuthorizationContext> fetchSelfRebindAuthorizationContext(
    String cidNumber,
  ) async => SelfRebindAuthorizationContext(
    genesisHash: Uint8List.fromList(List.filled(32, 17)),
    currentAccountId: _hotId,
    backups: backups,
    expiresAt: BigInt.from(1800000000),
  );

  @override
  Future<({String txHash, int usedNonce, String blockHash})>
  selfRebindCidAccount({
    required String cidNumber,
    required String newAccountId,
    required String currentAccountId,
    required SelfRebindAuthorizationContext context,
    required Uint8List currentAccountSignature,
    int slot = 0,
    required Future<String?> Function(CitizenTransactionExternalSigningPending)
    externalSigning,
  }) async {
    calls++;
    return (txHash: 'tx', blockHash: 'block', usedNonce: 0);
  }

  @override
  Future<AppBindingReceipt> dualRebind({
    required String cidNumber,
    required SelfRebindAuthorizationContext binding,
    required int slot,
    required String submitter,
    required String newAccountId,
    required Uint8List otherSignature,
    required Future<String?> Function(CitizenTransactionExternalSigningPending)
    externalSigning,
  }) async {
    calls++;
    return (txHash: 'tx', blockHash: 'block', signer: submitter);
  }
}

class _Badges extends IdentityBadgeSnapshotStore {
  final facts = <String, String?>{};
  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String id) async => null;
  @override
  Future<void> writeVerified({
    required String accountId,
    required CitizenIdentityChainSnapshot? identity,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) throw StateError('旧快照');
    facts[accountId] = identity?.cidNumber;
  }
}

void suite82() {
  for (final mode in ['注册局', '新旧账户', '双签', '旧单']) {
    for (final scenario in [
      '正常',
      '手动调序',
      if (mode != '旧单') '已切换',
      if (mode != '旧单') '直接确认',
    ]) {
      final manual = scenario == '手动调序';
      testWidgets('$mode 换绑恢复，$scenario，重复通知不重排', (tester) async {
        await tester.pumpWidget(const SizedBox());
        final context = tester.element(find.byType(SizedBox));
        await tester.runAsync(() async {
          final dir = Directory.systemTemp.createTempSync('rebind-test-');
          addTearDown(() => dir.deleteSync(recursive: true));
          final records = SystemProtectedRecordStore(
            'registration.json',
            directory: () async => dir.resolveSymbolicLinks(),
          );
          final catalog = _Catalog(), chain = _FinalChain(), badges = _Badges();
          final genesis = '0x${'11' * 32}';
          final network = CitizenNetwork.fromConfiguration(
            'CN',
            Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'id': 'fixture-chain',
                  'properties': {'genesisHash': genesis},
                }),
              ),
            ),
          );
          final security = AccountSecurityService(
            getWalletState: catalog.getWalletState,
            removeOffbankBalances: (_) async {},
            clearOffbankBinding: (_) async {},
            blobStore: _Records(),
            mlsDeviceRegistrar: _registerNothing,
            coldMlsDeviceBindingSigner: _rejectColdBinding,
          );
          addTearDown(security.dispose);
          await security.activateIdentityBinding(
            genesisHash: genesis,
            chainId: network.chainId,
            cidNumber: 'CID-A',
            accountId: _hotId,
            finalizedAccounts: [_hotId],
          );
          if (mode == '双签') {
            catalog.ids.add('0x${'dd' * 32}');
            chain.backups = catalog.ids.skip(2).toList();
          }
          final tx = _Tx(chain.backups);
          var chats = 0;
          MyIdService open() => MyIdService(
            wallet: catalog,
            registrationNetwork: network,
            bindingReader: chain,
            bindingReportStore: records,
            badgeSnapshotStore: badges,
            accountSecurity: security,
            identityTransaction: tx,
            identityResolver: _Resolver(),
            payloadSigner: (id, bytes, action, ctx) async => Uint8List(64),
            sessionProvider: _Session(),
            currentUserContext: CurrentUserContext(
              wallet: catalog,
              accountSecurity: security,
            ),
            getFinalizedHead: () async => CitizenBlockRef(
              hash: genesis,
              number: BigInt.one,
              finality: CitizenBlockFinality.finalized,
            ),
            onChatBindingChanged: (binding, {required existingOnly}) async {
              chats++;
            },
          );
          final app = open();
          final immediate = scenario == '直接确认';
          chain.online = immediate;
          if (mode == '旧单') {
            chain.online = true;
            await app.repairPreviousBinding((cid, address) async {
              expect(cid, 'CID-A');
              expect(address, 'cold-cc58');
              return !manual;
            });
            expect(tx.calls, 0);
            expect(catalog.ids.first, manual ? _hotId : _coldId);
            expect(catalog.writes, manual ? 0 : 1);
            expect(badges.facts, {_hotId: null, _coldId: 'CID-A'});
            expect(
              await security.readIdentityBindingForAccountId(_hotId),
              isNull,
            );
            expect(
              (await security.readIdentityBindingForAccountId(
                _coldId,
              ))?.cidNumber,
              'CID-A',
            );
            return;
          }
          if (mode == '注册局') {
            await app.observeRegistryChange(
              genesis,
              'CID-A',
              [_hotId],
              0,
              _coldId,
              catalog.state,
            );
            await app.resumeBindingChanges();
          } else {
            final proof = await tx.fetchSelfRebindAuthorizationContext('CID-A');
            final action = mode == '双签'
                ? app.submitDualRebind(context, 'CID-A', 0, _coldId, (
                    binding: proof,
                    submitter: proof.backups.first,
                    signature: Uint8List(64),
                  ))
                : app.rebindCidTo(
                    buildContext: null,
                    cidNumber: 'CID-A',
                    newAccountId: _coldId,
                  );
            if (immediate) {
              await action;
            } else {
              await expectLater(
                action,
                throwsA(isA<StateError>().having((e) => e.message, '断网', '断网')),
              );
            }
          }
          expect(catalog.writes, immediate ? 1 : 0);
          expect(
            (await records.readAll()).length,
            immediate
                ? 0
                : mode == '注册局'
                ? 1
                : 2,
          );
          if (scenario == '已切换') {
            catalog.ids
              ..remove(_coldId)
              ..insert(0, _coldId);
            catalog.revision += BigInt.one;
          }
          final other = catalog.ids.last;
          if (manual) {
            catalog.ids
              ..removeLast()
              ..insert(0, other);
            catalog.revision += BigInt.one;
          }
          chain.online = true;
          final restarted = open();
          await restarted.resumeBindingChanges();
          await restarted.resumeBindingChanges(force: true);
          expect(tx.calls, mode == '注册局' ? 0 : 1);
          expect(
            (await records.readAll()).keys.where(
              (k) => k.startsWith('identity-change:'),
            ),
            isEmpty,
          );
          expect(catalog.ids.first, manual ? other : _coldId);
          expect(catalog.writes, manual || scenario == '已切换' ? 0 : 1);
          expect(chats, manual ? 0 : 1);
          expect(badges.facts, {_hotId: null, _coldId: 'CID-A'});
          expect(
            (await security.readIdentityBindingForCid('CID-A'))?.walletAccounts,
            [_coldId, ...chain.backups],
          );
          expect(
            await security.readIdentityBindingForAccountId(_hotId),
            isNull,
          );
        });
      });
    }
  }
  test('换绑只在首位及目录版本均未变时移动新主账户，其他钱包相对顺序不变', () {
    final original = BigInt.from(4);
    final changed = BigInt.from(5);
    const order = ['A', 'B', 'C', 'D'];
    expect(reboundWalletOrder(order, 'A', 'C', original, original), [
      'C',
      'A',
      'B',
      'D',
    ]);
    expect(reboundWalletOrder(order, 'A', 'C', original, changed), isNull);
    expect(
      reboundWalletOrder(['B', 'A', 'C'], 'A', 'C', original, original),
      isNull,
    );
    expect(
      reboundWalletOrder(['C', 'A', 'B'], 'A', 'C', original, changed),
      isNull,
    );
    expect(reboundWalletOrder(order, 'A', 'C', null, original), isNull);
    expect(reboundWalletOrder(order, 'B', 'C', original, original), isNull);
    expect(reboundWalletOrder(order, 'A', 'X', original, original), isNull);
    expect(order, ['A', 'B', 'C', 'D']);
  });

  test('换绑后重开只认新账户，副账户变更持久化且不影响其他用户', () async {
    final storage = _Records();
    final store = PublicIdentityStore(storage);
    final a = '0x${'11' * 32}', b = '0x${'22' * 32}', c = '0x${'33' * 32}';
    final d = '0x${'44' * 32}', e = '0x${'55' * 32}';
    await store.activate(binding('CID-A', a), finalizedAccounts: [a, d, e]);
    await store.activate(binding('CID-B', b), finalizedAccounts: [b]);
    await store.activate(binding('CID-A', c), finalizedAccounts: [c, d, e]);
    final reopened = PublicIdentityStore(storage);
    expect(await reopened.readForAccountId(a), isNull);
    expect((await reopened.readForAccountId(c))?.walletAccounts, [c, d, e]);
    await reopened.activate(binding('CID-A', c), finalizedAccounts: [c, a, e]);
    expect((await store.readForCid('CID-A'))?.walletAccounts, [c, a, e]);
    expect((await store.readForAccountId(b))?.walletAccounts, [b]);
    expect(await store.readForAccountId(a), isNull);
  });

  test('公开绑定严格拒绝多余字段、无效CID和非规范账户', () {
    final current = binding('CID-A', '0x${'22' * 32}');
    expect(
      IdentityBinding.fromJson(jsonEncode(current.toJson()))!.cidNumber,
      'CID-A',
    );
    expect(
      IdentityBinding.fromJson(
        jsonEncode({...current.toJson(), 'bind_rev': 1}),
      ),
      isNull,
    );
    expect(
      () => binding('CID:A', current.accountId).validate(),
      throwsFormatException,
    );
    expect(
      () => binding('CID-A', 'not-an-account').validate(),
      throwsFormatException,
    );
  });
  test('账户名单随完整用户键读取，不进入设备授权属主', () {
    final current = IdentityBinding(
      genesisHash: '0x${'11' * 32}',
      chainId: 'fixture-chain',
      cidNumber: 'CID-A',
      accountId: '0x${'22' * 32}',
    );
    final accounts = ['0x${'33' * 32}', current.accountId, '0x${'44' * 32}'];
    final binding = IdentityBinding.fromJson(jsonEncode({
      ...current.toJson(),
      'wallet_accounts': accounts,
    }));
    expect(binding?.walletAccounts, accounts);
    expect(binding?.userIdentity, current.userIdentity);
    expect(binding?.toJson(), current.toJson());
    final unscoped = current.toJson()
      ..remove('chain_id')
      ..['wallet_accounts'] = accounts;
    expect(IdentityBinding.fromJson(jsonEncode(unscoped)), isNull);
  });
  test('多实例CAS保留两个CID并拒绝不在最终绑定名单中的账户', () async {
    final records = _Records();
    final a = PublicIdentityStore(records), b = PublicIdentityStore(records);
    await Future.wait([
      a.activate(binding('CID-A', '0x${'22' * 32}')),
      b.activate(binding('CID-B', '0x${'33' * 32}')),
    ]);
    expect(
      (await a.readAll()).map((item) => item.cidNumber),
      unorderedEquals(['CID-A', 'CID-B']),
    );
    final saved = jsonDecode(records.values['identity.bindings']!) as List;
    expect(
      saved.map((item) => (item as Map)['cid_number']),
      unorderedEquals(['CID-A', 'CID-B']),
    );
    final replacement = binding('CID-A', '0x${'44' * 32}');
    await a.activate(replacement, finalizedAccounts: [replacement.accountId]);
    await expectLater(
      b.activate(
        binding('CID-A', '0x${'22' * 32}'),
        finalizedAccounts: [replacement.accountId],
      ),
      throwsStateError,
    );
    expect((await b.readForCid('CID-A'))!.toJson(), replacement.toJson());
    await a.clear((await a.readForCid('CID-A'))!);
    expect(await b.readForCid('CID-A'), isNull);
    expect((await b.readForCid('CID-B'))!.accountId, '0x${'33' * 32}');
  });
  test('同号按登记链查找，删除一份记录不影响另一登记链', () async {
    final store = PublicIdentityStore(_Records());
    final account = '0x${'22' * 32}';
    final first = IdentityBinding(
      cidNumber: 'CID-A',
      accountId: account,
      chainId: 'first',
      genesisHash: '0x${'11' * 32}',
    );
    final second = IdentityBinding(
      cidNumber: 'CID-A',
      accountId: account,
      chainId: 'second',
      genesisHash: '0x${'11' * 32}',
    );
    await store.activate(first);
    await store.activate(second);
    await expectLater(store.readForAccountId(account), throwsStateError);
    expect(
      (await store.readForAccountId(account, chainId: 'second'))?.userIdentity,
      second.userIdentity,
    );
    await store.clear(first);
    expect(
      (await store.readForCid('CID-A'))?.userIdentity,
      second.userIdentity,
    );
  });

  test('重复CID和旧对象索引拒绝且原值保持', () async {
    final records = _Records();
    final value = binding('CID-A', '0x${'22' * 32}').toJson();
    final store = PublicIdentityStore(records);
    for (final raw in [
      jsonEncode([value, value]),
      jsonEncode({'CID-A': value}),
    ]) {
      records.values['identity.bindings'] = raw;
      await expectLater(store.readAll(), throwsFormatException);
      expect(records.values['identity.bindings'], raw);
    }
  });
}

// 验证机构关注按永久CID持久化，换绑后保持同一分区。 / The verification agency pays attention to permanent CID persistence and maintain the same partition after changing the binding.

const _ownerCidNumber = 'CN220-CTZN2-198805200-2026';
void suite123() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  test('公权机构关注按订阅者 CID 持久化，钱包换绑不产生新分区', () async {
    const peerCid = 'GD001-CGOV0-000000001-2026';
    final isar = await UserIsar.instance.db();
    await isar.writeTxn(() async {
      await isar.collection<app_store.Entity>().clear();
    });
    final store = IsarPublicInstitutionStore(isar: isar);
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': peerCid,
        'full_name': '广东省人民政府',
        'province_code': 'GD',
        'city_code': '001',
        'institution_code': 'CGOV',
        'account_count': 2,
      }),
    ]);

    await store.subscribe(_ownerCidNumber, peerCid);

    expect(
      (await store.listSubscribed(_ownerCidNumber)).map((row) => row.cidNumber),
      [peerCid],
      reason: '关注归属永久 CID，不接收或存储当前钱包账户作为分区键',
    );
    expect(await store.listSubscribed('CN220-CTZN2-OTHER-2026'), isEmpty);
  });
}
