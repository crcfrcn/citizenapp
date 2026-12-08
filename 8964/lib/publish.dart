// 发布菜单、统一发布页、交易编排与发布服务。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:citizen_chain/service.dart';
import 'package:citizen_citizen/data.dart' show PalletRegistry;
import 'package:citizen_membership/membership.dart';
import 'package:citizen_chain/subscription.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_system/sign.dart';
import 'package:citizen_square/article.dart';
import 'package:citizen_square/draft.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart' as social_store show Publish;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_square/api.dart'
    show SquareContentClient, SquarePublicationConfirmer;
import 'package:citizen_user/user.dart' show CurrentUserContext;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show
        FinalizedIdentity,
        FinalizedIdentityResolver,
        SquareIdentityService,
        SquareIdentityState,
        selectCidSigner;
import 'package:citizen_user/user.dart'
    show CitizenProfileCache, CitizenProfileMediaCache;
import 'package:citizen_user/user.dart' show ProfileAvatar;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 通过原链调用发布内容，保留交易结果与事件确认。 / Publish content through original chain calls, retaining transaction results and event confirmation.

// 准备广场发布链调用，关联本次签名并核对准确最终执行结果。 / Prepare to publish the chain call on the plaza, associate this signature and verify the accurate final execution result.

class SquareChainPublishedResult {
  const SquareChainPublishedResult({
    required this.txHash,
    required this.blockHash,
    this.failed = false,
  });

  final String txHash;
  final String blockHash;
  final bool failed;
}

class SquareChainPublishException implements Exception {
  const SquareChainPublishException(
    this.message, {
    required this.canAbortUpload,
  });

  final String message;

  /// 只有 finalized ExtrinsicFailed 等确定未写入 SquarePosts 的结果才允许清理上传。 / Only finalized ExtrinsicFailed results that are confirmed not to be written to SquarePosts allow for cleanup of uploads.
  final bool canAbortUpload;

  @override
  String toString() => message;
}

abstract class SquarePostChainPublisher {
  Future<SquareChainPublishedResult> publishPost({
    required Uint8List signerPublicKey,
    required String postId,
    required SquarePostType postType,
    required String contentHashHex,
    required String receiptId,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
    void Function(String txHash)? onSigned,
  });
  Future<SquareChainPublishedResult?> recoverPost({
    required String accountId,
    required String postId,
    required SquarePostType postType,
    required String contentHash,
    required String receiptId,
  });
}

class SquareChainService implements SquarePostChainPublisher {
  SquareChainService({
    CitizenSdk? chain,
    CitizenSdk? transactions,
    CitizenIdentityChainReader? identityChainReader,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<CitizenPreparedTransaction> Function(
      Uint8List sourceAccountId,
      Uint8List callData,
    )?
    prepareTransaction,
    Future<CitizenTransactionExecution> Function(String preparationId)?
    executePreparedTransaction,
    Future<void> Function(String executionId)?
    cancelPreparedTransactionExecution,
    Future<CitizenTransactionExecutionCompleted> Function(
      String executionId,
      String response,
    )?
    consumePreparedTransactionQrResponse,
    Stream<CitizenSdkEvent>? events,
    CitizenHistoryReader? getHistory,
  }) : _events = events ?? transactions?.events,
       _getHistory = getHistory ?? transactions?.getTransactionHistory,
       _identityChainReader =
           identityChainReader ??
           CitizenIdentityChainReader(
             chain: chain,
             getFinalizedHead: getFinalizedHead,
             getRuntimeContext: getRuntimeContext,
             getStorageBatch: getStorageBatch,
             getStorage: getStorage,
           ),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch')),
       _prepareTransaction =
           prepareTransaction ??
           transactions?.prepareTransaction ??
           ((Uint8List sourceAccountId, Uint8List callData) =>
               throw StateError('未配置prepareTransaction')),
       _executePreparedTransaction =
           executePreparedTransaction ??
           transactions?.executePreparedTransaction ??
           ((String preparationId) =>
               throw StateError('未配置executePreparedTransaction')),
       _cancelPreparedTransactionExecution =
           cancelPreparedTransactionExecution ??
           transactions?.cancelPreparedTransactionExecution ??
           ((String executionId) =>
               throw StateError('未配置cancelPreparedTransactionExecution')),
       _consumePreparedTransactionQrResponse =
           consumePreparedTransactionQrResponse ??
           transactions?.consumePreparedTransactionQrResponse ??
           ((String executionId, String response) =>
               throw StateError('未配置consumePreparedTransactionQrResponse'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;
  final Future<CitizenPreparedTransaction> Function(
    Uint8List sourceAccountId,
    Uint8List callData,
  )
  _prepareTransaction;
  final Future<CitizenTransactionExecution> Function(String preparationId)
  _executePreparedTransaction;
  final Future<void> Function(String executionId)
  _cancelPreparedTransactionExecution;
  final Future<CitizenTransactionExecutionCompleted> Function(
    String executionId,
    String response,
  )
  _consumePreparedTransactionQrResponse;

  final CitizenIdentityChainReader _identityChainReader;

  final Stream<CitizenSdkEvent>? _events;
  final CitizenHistoryReader? _getHistory;

  static String _hash(String s) => s.startsWith('0x') ? s : '0x$s';
  Future<CitizenTransactionHistoryRecord?> _matching(
    String account,
    String call,
  ) async {
    final history = await _getHistory?.call(limit: 4);
    if (history == null) return null;
    for (final record in history.records) {
      if (record.sourceAccountId == account &&
          _hash(record.callDataHash) == _hash(call)) {
        return record;
      }
    }
    return null;
  }

  @override
  Future<SquareChainPublishedResult?> recoverPost({
    required String accountId,
    required String postId,
    required SquarePostType postType,
    required String contentHash,
    required String receiptId,
  }) async {
    final call = buildPublishPostCallData(
      postId: postId,
      postType: postType,
      contentHashHex: contentHash,
      receiptId: receiptId,
    );
    final record = await _matching(
      accountId,
      hexEncode(CitizenScale.blake2b256(call)),
    );
    if (record == null) return null;
    final finalBlock = record.execution?.block.hash;
    return SquareChainPublishedResult(
      txHash: _hash(record.transactionHash),
      blockHash: finalBlock ?? '',
      failed: record.status == CitizenTransactionHistoryStatus.finalizedFailed,
    );
  }

  static const int palletIndex = PalletRegistry.squarePallet;
  static const int publishPostCallIndex = PalletRegistry.publishPostCall;
  static const int maxPostIdBytes = 64;
  static const int maxStorageReceiptIdBytes = 96;

  @override
  Future<SquareChainPublishedResult> publishPost({
    required Uint8List signerPublicKey,
    required String postId,
    required SquarePostType postType,
    required String contentHashHex,
    required String receiptId,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
    void Function(String txHash)? onSigned,
  }) async {
    final callData = buildPublishPostCallData(
      postId: postId,
      postType: postType,
      contentHashHex: contentHashHex,
      receiptId: receiptId,
    );
    final prepared = await _prepareTransaction(signerPublicKey, callData);
    String? observed;
    var closed = false;
    void signed(String hash) {
      if (closed || observed != null) return;
      observed = hash;
      onSigned?.call(hash);
    }

    final events = _events;
    final getHistory = _getHistory;
    // 同一准备标识观察 SDK 已持久化的本次签名，上传仍由广场决定。 / The signature of the same prepared identifier observation SDK that has been persisted this time is uploaded by the Square, as decided.
    final listener = onSigned == null || events == null || getHistory == null
        ? null
        : watchCitizenPreparedTransaction(
            prepared: prepared,
            events: events,
            getHistory: getHistory,
          ).listen(
            (record) => signed(_hash(record.transactionHash)),
            onError: (Object _) {
              // 最终回执仍交付同一哈希。观察失败由原发布流程处理。 / The final receipt is still delivered with the same hash. The failure to observe will be handled by the original publishing process.
            },
          );
    try {
      final completed = await completeCitizenTransaction(
        await _executePreparedTransaction(prepared.preparationId),
        requestResponse: externalSigning,
        consumeResponse: _consumePreparedTransactionQrResponse,
        cancelExecution: _cancelPreparedTransactionExecution,
      );
      if (completed == null) {
        throw const SquareChainPublishException(
          '广场发布签名已取消',
          canAbortUpload: true,
        );
      }
      final hash = _hash(hexEncode(completed.transactionHash));
      if (observed != null && observed != hash) {
        throw const SquareChainPublishException(
          '签名和最终交易哈希不一致',
          canAbortUpload: false,
        );
      }
      signed(hash);
      final execution = completed.execution;
      if (execution == null ||
          completed.resolution == CitizenTransactionResolution.poolRejected) {
        throw const SquareChainPublishException(
          '交易最终结果未确定',
          canAbortUpload: false,
        );
      }
      // 成功或失败都上报同一最终区块。广场状态由服务端独立验证。 / Both success and failure are reported to the same final block. The plaza status is independently verified by the server.
      return SquareChainPublishedResult(
        txHash: hash,
        blockHash: execution.block.hash,
        failed:
            completed.resolution ==
            CitizenTransactionResolution.finalizedFailed,
      );
    } finally {
      closed = true;
      await listener?.cancel();
    }
  }

  Future<String?> fetchNormalCitizenCidNumber(String accountId) async {
    final identity = await _identityChainReader.readByAccountId(accountId);
    // 广场普通帖子只要求 active CID；匿名已注册同样拥有稳定的 CID 归属。 / Ordinary posts on the forum only require active CID; anonymous users registered with a similarly stable CID belong.
    return identity?.cidNumber;
  }

  /// 读链上身份档：有效投票身份的 cid + 是否竞选公民。 / Read the identity file on the chain: cid of valid voting identity + whether to run for citizenship.
  /// cid_level = visitor（无有效投票身份）/ voting / candidate（另有候选记录）。 / cid_level = visitor (no valid voting identity) / voting / candidate (there are other candidate records).
  Future<({String? cidNumber, String identityLevel})> fetchIdentity(
    String accountId,
  ) async {
    final identity = await _identityChainReader.readByAccountId(accountId);
    // 匿名已注册仍暴露 CID 作为帖子归属，但不升级投票/竞选身份徽章。 / Anonymous registered users still expose CID as post attribution, but do not upgrade voting/election identity badges.
    final voting = identity?.votingIdentity;
    if (voting == null || !votingIdentityIsActive(voting)) {
      return (cidNumber: identity?.cidNumber, identityLevel: 'visitor');
    }
    return (
      cidNumber: identity!.cidNumber,
      identityLevel: identity.candidateIdentity != null
          ? 'candidate'
          : 'voting',
    );
  }

  /// 读链上平台会员某档月价：`PlatformPrice[level]`（u128 分，OptionQuery）。 / Read the monthly price of a certain category of Platform member on the chain: `PlatformPrice[level]` (u128 points, OptionQuery).
  /// 平台价链上单源（治理设置），未设该档返回 null，页面据此显示占位。 / The source of the order on the platform price chain (governance setting), if not set, returns null, and the page displays a placeholder based on this.
  Future<int?> fetchPlatformPriceFen(String level) async {
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    final data = await _getStorage(
      finalized,
      _platformPriceKey(runtime, level),
    );
    return decodePlatformPriceFen(data);
  }

  /// 一次批量读三档平台价（自由/民主/薪火），会员页据此逐档展示；缺档不入表。 / Read the platform prices of three files in bulk at once (freedom/democracy/salary), and the member page will display them one by one according to this; missing files will not be included in the table.
  Future<Map<String, int>> fetchAllPlatformPrices({
    bool forceFresh = false,
  }) async {
    const levels = ['freedom', 'democracy', 'spark'];
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    final values = await _getStorageBatch(finalized, [
      for (final level in levels) _platformPriceKey(runtime, level),
    ]);
    final prices = <String, int>{};
    for (var index = 0; index < levels.length; index++) {
      final level = levels[index];
      final fen = decodePlatformPriceFen(values[index]);
      if (fen != null) prices[level] = fen;
    }
    return prices;
  }

  static Uint8List _platformPriceKey(
    CitizenRuntimeContext runtime,
    String level,
  ) => runtime.storageKey('Square', 'PlatformPrice', [
    SubscriptionChain.membershipLevelVariant(level),
  ]);

  /// 解码 `PlatformPrice` 值：u128 小端 16 字节 → int（分级金额在 int 安全范围）。 / Decode the `PlatformPrice` value: u128 little-endian 16 bytes → int (the tiered amount is within the int safe range).
  /// 未设（null）或字节不足返回 null。 / Returns null if not set (null) or if there are insufficient bytes.
  @visibleForTesting
  static int? decodePlatformPriceFen(Uint8List? data) {
    if (data == null || data.length < 16) return null;
    return CitizenScale.readUnsigned(data, 0, 16).toInt();
  }

  @visibleForTesting
  static Uint8List buildPublishPostCallData({
    required String postId,
    required SquarePostType postType,
    required String contentHashHex,
    required String receiptId,
  }) {
    final postIdBytes = Uint8List.fromList(utf8.encode(postId.trim()));
    if (postIdBytes.isEmpty || postIdBytes.length > maxPostIdBytes) {
      throw ArgumentError('post_id 长度需在 1..=$maxPostIdBytes 字节');
    }

    final receiptBytes = Uint8List.fromList(utf8.encode(receiptId.trim()));
    if (receiptBytes.isEmpty ||
        receiptBytes.length > maxStorageReceiptIdBytes) {
      throw ArgumentError(
        'storage_receipt_id 长度需在 1..=$maxStorageReceiptIdBytes 字节',
      );
    }

    final contentHash = hexDecode(contentHashHex);
    if (contentHash.length != 32 || contentHash.every((byte) => byte == 0)) {
      throw ArgumentError('content_hash 必须是非零 32 字节 sha256 hex');
    }
    final output = CitizenScaleWriter();
    output.pushByte(palletIndex);
    output.pushByte(publishPostCallIndex);
    writeCompactBytes(output, postIdBytes);
    output.pushByte(postType.index);
    output.write(contentHash);
    writeCompactBytes(output, receiptBytes);
    return output.toBytes();
  }

  @visibleForTesting
  static bool votingIdentityIsActive(Uint8List data, {int? today}) {
    try {
      if (!CitizenIdentityChainReader.votingIdentityLayoutIsValid(data)) {
        return false;
      }
      var offset = 0;
      final validFrom = CitizenScale.readUnsigned(data, offset, 4).toInt();
      offset += 4;
      final validUntil = CitizenScale.readUnsigned(data, offset, 4).toInt();
      offset += 4;
      final citizenStatus = data[offset];
      if (citizenStatus != 0) return false;
      final beijingNow = DateTime.now().toUtc().add(const Duration(hours: 8));
      final currentDate =
          today ??
          beijingNow.year * 10000 + beijingNow.month * 100 + beijingNow.day;
      return currentDate >= validFrom && currentDate <= validUntil;
    } catch (_) {
      return false;
    }
  }

  static void writeCompactBytes(CitizenScaleWriter output, Uint8List bytes) {
    output.write(CitizenScale.compact(bytes.length));
    output.write(bytes);
  }

  static String hexEncode(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List hexDecode(String hex) {
    final h = hex.startsWith('0x') ? hex.substring(2) : hex;
    if (h.isEmpty || h.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(h)) {
      throw FormatException('非法 hex: $hex');
    }
    final result = Uint8List(h.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      result[i] = int.parse(h.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }
}

// 协调发布预检、上传、链确认和本地原件回写。 / Coordinate the release of pre-inspection, upload, chain confirmation and local original copy return.

// 协调身份验真、媒体上传、链确认和本地收尾及发布恢复。 / Coordinate identity verification, media uploads, chain confirmation, local completion, and publication recovery.

class SquarePublishException implements Exception {
  const SquarePublishException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SquarePublishResult {
  const SquarePublishResult({
    required this.post,
    required this.txHash,
    required this.blockHash,
    this.completionWarning,
  });

  final SquarePost post;
  final String txHash;
  final String blockHash;

  /// 远端已发布、本地收尾或原帖删除仍待显式恢复时的成功告警。 / A success warning indicating that remote publication succeeded but local completion or deletion of the original post still requires explicit recovery.
  final String? completionWarning;
}

abstract class SquarePublishBalanceReader {
  Future<BigInt> fetchFreshFinalizedBalanceFen(String accountId);

  /// 自付一笔最低链上交易所需的余额门槛(分),取自链上常量,App 侧无副本。 / The minimum balance threshold (units) required for a one-time on-chain transaction is paid by the user, derived from on-chain constants, and there is no copy on the App side.
  Future<BigInt> fetchMinSelfPayBalanceFen();
}

class SquareChainBalanceReader implements SquarePublishBalanceReader {
  const SquareChainBalanceReader(this._chain);

  final CitizenSdk? _chain;

  @override
  Future<BigInt> fetchFreshFinalizedBalanceFen(String accountId) async {
    final balance = await _chain!.getAccountBalance(
      accountId,
      forceRefresh: true,
    );
    return balance.freeFen;
  }

  @override
  Future<BigInt> fetchMinSelfPayBalanceFen() async {
    final fees = await _chain!.getFeeSnapshot();
    return fees.minimumSelfPayFen;
  }
}

class SquarePublishService {
  SquarePublishService({
    required SquareContentUploader uploadService,
    required FinalizedIdentityResolver identityResolver,
    CitizenSdk? chain,
    CitizenSdk? transactions,
    SquarePostChainPublisher? chainService,
    SquarePublicationConfirmer? publicationConfirmer,
    SquarePostDeleteCoordinator? postDeletionCoordinator,
    SquarePublishBalanceReader? balanceReader,
    SquareLocalPostWriter? localPostWriter,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<CitizenPreparedTransaction> Function(
      Uint8List sourceAccountId,
      Uint8List callData,
    )?
    prepareTransaction,
    Future<CitizenTransactionExecution> Function(String preparationId)?
    executePreparedTransaction,
    Future<void> Function(String executionId)?
    cancelPreparedTransactionExecution,
    Future<CitizenTransactionExecutionCompleted> Function(
      String executionId,
      String response,
    )?
    consumePreparedTransactionQrResponse,
  }) : _identityResolver = identityResolver,
       _uploadService = uploadService,
       _chainService =
           chainService ??
           SquareChainService(
             chain: chain,
             transactions: transactions,
             getFinalizedHead: getFinalizedHead,
             getStorage: getStorage,
             getStorageBatch: getStorageBatch,
             prepareTransaction: prepareTransaction,
             executePreparedTransaction: executePreparedTransaction,
             cancelPreparedTransactionExecution:
                 cancelPreparedTransactionExecution,
             consumePreparedTransactionQrResponse:
                 consumePreparedTransactionQrResponse,
           ),
       _publicationConfirmer = publicationConfirmer ?? SquareContentClient(),
       _postDeletionCoordinator =
           postDeletionCoordinator ?? SquarePostDeletionCoordinator(),
       _balanceReader = balanceReader ?? SquareChainBalanceReader(chain),
       _localPostWriter = localPostWriter ?? const SquarePostStore();

  final FinalizedIdentityResolver _identityResolver;
  final SquareContentUploader _uploadService;
  final SquarePostChainPublisher _chainService;
  final SquarePublicationConfirmer _publicationConfirmer;
  final SquarePostDeleteCoordinator _postDeletionCoordinator;
  final SquarePublishBalanceReader _balanceReader;
  final SquareLocalPostWriter _localPostWriter;
  static const _postStore = SquarePostStore();

  /// 只取消尚未上传的本地媒体处理；链上或云端阶段不接受客户端取消。 / Only cancel the local media processing that has not been uploaded; client cancellation is not accepted at the chain or cloud stage.
  Future<void> cancelMediaProcessing() async {
    final uploader = _uploadService;
    if (uploader is SquareMediaProcessingController) {
      await (uploader as SquareMediaProcessingController)
          .cancelMediaProcessing();
    }
  }

  Future<SquarePublishResult> publish({
    required SquareIdentityState identity,
    required String draftId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    required SquareSessionResolver sessionForAccount,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
    String? title,
    List<Map<String, Object?>>? contentSections,
    String? replaceId,
    Future<String> Function(FinalizedIdentity identity)? chooseSigner,
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    final trimmedText = text.trim();
    if (!identity.hasWallet || identity.accountAddress == null) {
      throw const SquarePublishException('请先创建或选择钱包');
    }
    if (trimmedText.isEmpty && mediaDrafts.isEmpty) {
      throw const SquarePublishException('发布内容不能为空');
    }

    final cid = identity.cidNumber;
    final pending = cid == null
        ? null
        : await _postStore.readPublication(cid, draftId);
    if (pending?.jobState == 'confirmed') {
      // 远端成功事实已在本机：仅恢复本地事务，不再验真、上传或发起交易。 / The remote success is already recorded locally: recover only the local transaction; do not verify identity again, upload again, or submit another transaction.
      final local = SquarePostStore.confirmedPublication(pending!);
      final warning = await _finishLocal(pending);
      return SquarePublishResult(
        post: const SquareLocalPostPresenter().present(local).post,
        txHash: pending.txHash!,
        blockHash: pending.blockHash!,
        completionWarning:
            warning ?? (pending.replaceId == null ? null : '本地副本已恢复，请检查原帖删除状态'),
      );
    }

    // 点击发布才验真一次；后续上传与签名只复用此结果和本机版本校验。 / Only one verification is done after clicking to publish; subsequent uploads and signatures can only reuse this result and verify the version of this machine.
    final verified = await _identityResolver.resolve();
    if (verified == null || verified.snapshot == null) {
      throw const SquarePublishException('请先注册公民号');
    }
    if (verified.accountId != identity.accountId ||
        (identity.cidNumber?.isNotEmpty == true &&
            identity.cidNumber != verified.snapshot!.cidNumber)) {
      throw const SquarePublishException('身份已变化，请重新进入发布');
    }
    final snapshot = verified.snapshot!;
    final signer =
        pending?.accountId ??
        await chooseSigner?.call(verified) ??
        verified.accountId;
    if (!(snapshot.binding?.accounts
                .map(citizenAccountIdFromBytes)
                .contains(signer) ??
            (signer == verified.accountId)) &&
        pending == null) {
      throw const SquarePublishException('签名钱包不是当前 CID 的绑定账户');
    }
    identity = SquareIdentityState(
      accountId: verified.accountId,
      cidNumber: snapshot.cidNumber,
      accountAddress: verified.accountAddress,
      displayName: identity.displayName,
      walletIndex: identity.walletIndex,
      signMode: identity.signMode,
      cidLevel: snapshot.votingIdentity == null
          ? 'visitor'
          : snapshot.candidateIdentity == null
          ? 'voting'
          : 'candidate',
    );
    await _identityResolver.assertCurrent(verified);

    if (pending != null) {
      final session = await _uploadService.resumeSession(
        identity.accountId,
        sessionForAccount,
      );
      if (session.cidNumber != pending.cidNumber ||
          session.accountId != verified.accountId) {
        throw const SquarePublishException('发布恢复会话与原发布归属不一致');
      }
      final evidence = pending.blockHash == null
          ? await _chainService.recoverPost(
              accountId: pending.accountId,
              postId: pending.postId,
              postType: SquarePostType.values.byName(pending.postType),
              contentHash: pending.contentHash,
              receiptId: pending.receiptId,
            )
          : SquareChainPublishedResult(
              txHash: pending.txHash!,
              blockHash: pending.blockHash!,
            );
      final tx = pending.txHash ?? evidence?.txHash;
      if (tx == null || (evidence != null && evidence.txHash != tx)) {
        throw const SquarePublishException('正在核对原发布交易，请稍后继续');
      }
      if (evidence != null &&
          (pending.jobState == 'finalized' || evidence.failed)) {
        pending.txHash = tx;
        return _confirm(pending, session, evidence, onStage);
      }
      pending.txHash = tx;
      await _postStore.savePublication(pending);
      final prepared = await _uploadService.resumePreparedContent(
        session,
        pending.postId,
        pending.contentHash,
        Uint8List.fromList(pending.manifestBytes),
        SquarePostVisibility.parse(pending.postVisibility),
      );
      await _uploadService.uploadPreparedContent(
        prepared,
        txHash: tx,
        onStage: onStage,
      );
      if (evidence == null || evidence.blockHash.isEmpty) {
        throw const SquarePublishException('上传已完成，等待原交易最终确认');
      }
      return _confirm(pending, session, evidence, onStage);
    }

    final prepared = await _uploadService.preparePostContent(
      accountId: identity.accountId,
      postType: postType,
      postVisibility: postVisibility,
      text: trimmedText,
      mediaDrafts: mediaDrafts,
      sessionForAccount: sessionForAccount,
      title: title,
      contentSections: contentSections,
      onStage: onStage,
    );
    social_store.Publish? publication;
    try {
      if (prepared.session.accountId != verified.accountId ||
          prepared.session.cidNumber != snapshot.cidNumber ||
          prepared.session.bindRev != snapshot.bindRev ||
          prepared.postVisibility != postVisibility) {
        throw const SquarePublishException('发布准备与当前身份或范围不一致，请重新操作');
      }
      onStage?.call(SquarePublishStage.checkingBalance);
      await _ensurePublishBalance(signer);
      await _identityResolver.assertCurrent(verified);
      final row = social_store.Publish()
        ..cidNumber = prepared.session.cidNumber
        ..draftId = draftId
        ..accountId = signer
        ..postId = prepared.postId
        ..postType = postType.workerValue
        ..postVisibility = postVisibility.name
        ..contentHash = prepared.contentHash
        ..receiptId = prepared.receiptId
        ..uploadId = prepared.postId
        ..manifestBytes = prepared.manifestBytes
        ..jobState = 'submitting'
        ..replaceId = replaceId;
      await _postStore.savePublication(
        row,
        references: prepared.mediaReferences,
      );
      publication = row;

      final signed = Completer<String>();
      void observe(String hash) {
        if (!signed.isCompleted) signed.complete(hash);
      }

      final upload = signed.future.then((hash) async {
        row.txHash = hash;
        await _postStore.savePublication(row);
        return _uploadService.uploadPreparedContent(
          prepared,
          txHash: hash,
          onStage: onStage,
        );
      });
      onStage?.call(SquarePublishStage.submittingChain);
      SquareChainPublishedResult? finalized;
      final chain =
          Future.sync(
            () => _chainService.publishPost(
              signerPublicKey: citizenAccountIdBytes(signer),
              postId: prepared.postId,
              postType: postType,
              contentHashHex: prepared.contentHash,
              receiptId: prepared.receiptId,
              externalSigning: externalSigning,
              onSigned: observe,
            ),
          ).then(
            (result) {
              observe(result.txHash);
              finalized = result;
              return result;
            },
            onError: (Object e, StackTrace stack) {
              if (!signed.isCompleted) signed.completeError(e, stack);
              Error.throwWithStackTrace(e, stack);
            },
          );
      // 等在途上传退出。最终失败可先核验并清理，成功仍须完整上传。 / Upload and exit in progress. If it fails at the end, you can verify and clean it up first, but if it succeeds, you still need to upload it completely.
      try {
        await Future.wait<Object>([chain, upload]);
      } on Object {
        final evidence = finalized;
        if (evidence == null) rethrow;
        if (evidence.failed) {
          return await _confirm(row, prepared.session, evidence, onStage);
        }
        row.blockHash = evidence.blockHash;
        await _postStore.savePublication(row);
        rethrow;
      }
      return await _confirm(row, prepared.session, finalized!, onStage);
    } catch (e) {
      if (publication != null &&
          publication.txHash == null &&
          e is SquareChainPublishException &&
          e.canAbortUpload) {
        await _postStore.discardPublication(
          publication.cidNumber,
          draftId,
          publication.postId,
          definitiveFailure: true,
        );
      }
      throw SquarePublishException(_messageOf(e));
    } finally {
      await prepared.deleteTemporaryMedia();
    }
  }

  Future<SquarePublishResult> _confirm(
    social_store.Publish row,
    SquareSession session,
    SquareChainPublishedResult evidence,
    void Function(SquarePublishStage)? onStage,
  ) async {
    if (row.txHash != evidence.txHash || evidence.blockHash.isEmpty) {
      throw const SquarePublishException('原发布交易最终证明不完整');
    }
    row
      ..blockHash = evidence.blockHash
      ..jobState = 'finalized';
    await _postStore.savePublication(row);
    onStage?.call(SquarePublishStage.confirmingPost);
    late final SquarePost post;
    try {
      post = await _publicationConfirmer.confirmPublishedPost(
        session: session,
        postId: row.postId,
        blockHash: evidence.blockHash,
        txHash: evidence.txHash,
        signerAccountId: row.accountId,
      );
    } on SquareApiException catch (e) {
      if (e.errorCode == 'post_chain_failed') {
        await _postStore.discardPublication(
          row.cidNumber,
          row.draftId,
          row.postId,
          definitiveFailure: true,
        );
      }
      rethrow;
    }
    _recordConfirmation(row, post);
    String? warning;
    try {
      await _postStore.savePublication(row);
      warning = await _finishLocal(row);
    } catch (e) {
      AppLog.d('[SquarePublishService] local copy pending: $e');
      warning = '内容已发布，本地收尾尚未完成';
    }
    final cleanup = await _deleteReplacedPostAfterSuccess(
      session: session,
      newPostId: row.postId,
      replaceId: row.replaceId,
    );
    final warnings = <String>[?warning, ?cleanup].join('\n');
    onStage?.call(SquarePublishStage.completed);
    return SquarePublishResult(
      post: post,
      txHash: evidence.txHash,
      blockHash: evidence.blockHash,
      completionWarning: warnings.isEmpty ? null : warnings,
    );
  }

  Future<String?> _finishLocal(social_store.Publish row) async {
    try {
      await _localPostWriter.save(
        SquarePostStore.confirmedPublication(row),
        draftId: row.draftId,
      );
    } catch (_) {
      return '内容已发布，本地收尾尚未完成；请从草稿重试恢复，不会重复发布';
    }
    try {
      await SquareComposeDraftStore.instance.retryPendingFileCleanup(
        cidNumber: row.cidNumber,
      );
      return null;
    } catch (_) {
      return '内容已发布并保存在数据库，临时媒体文件仍待清理';
    }
  }

  static void _recordConfirmation(social_store.Publish row, SquarePost post) {
    if (post.postId != row.postId ||
        post.author.cidNumber != row.cidNumber ||
        post.author.accountId != row.accountId ||
        post.contentHash != row.contentHash ||
        post.receiptId != row.receiptId ||
        post.postType.workerValue != row.postType ||
        post.postVisibility.name != row.postVisibility) {
      throw const SquarePublishException('远端确认与本机发布记录不一致');
    }
    row
      ..jobState = 'confirmed'
      ..postCategory = post.postCategory.workerValue
      ..chainBlock = post.chainBlock
      ..publishedAt = post.publishedAt.millisecondsSinceEpoch;
  }

  Future<String?> _deleteReplacedPostAfterSuccess({
    required SquareSession session,
    required String newPostId,
    required String? replaceId,
  }) async {
    final oldPostId = replaceId?.trim();
    if (oldPostId == null || oldPostId.isEmpty || oldPostId == newPostId) {
      return null;
    }
    try {
      // 修改视为重新发布：新帖成功后再清旧帖，避免发布失败导致原内容丢失。 / Modifying is considered a repost: delete old posts after a new post is successfully published to avoid losing the original content due to a failed post.
      await _postDeletionCoordinator.delete(
        session: session,
        cidNumber: session.cidNumber,
        postId: oldPostId,
      );
      return null;
    } catch (error) {
      final message = '新内容已发布，但旧内容清理失败：${_messageOf(error)}';
      AppLog.d('[SquarePublishService] $message');
      return message;
    }
  }

  /// 发布前余额闸。发布是自签自付的链上交易，余额不够连入池预检都过不了。 / Balance gate before posting. Posting is a on-chain transaction that is self-signed and self-paid; if the balance is insufficient, you cannot even pass the pre-inspection of the pool.
  ///
  /// 门槛 = 链上 `OnchainMinFee + ExistentialDeposit`，两个数**现取自链上 metadata**： / Threshold = On-chain `OnchainMinFee + ExistentialDeposit`, the two numbers are **currently taken from on-chain metadata**:
  /// 交易费常量的真源恒为区块链常量库（`primitives::fee_policy`，经 runtime 转发）， / Transaction fees are the true source of constants in the blockchain constant library (`primitives::fee_policy`, forwarded by runtime),
  /// App 侧一律不留副本。链读失败不吞，上抛由发布流程按失败处理。 / The app will never keep a copy on the side. If the chain read fails and it is not swallowed, the upload will be handled by the publishing process according to the failure.
  Future<void> _ensurePublishBalance(String accountId) async {
    final requiredFen = await _balanceReader.fetchMinSelfPayBalanceFen();
    final balanceFen = await _balanceReader.fetchFreshFinalizedBalanceFen(
      accountId,
    );
    if (balanceFen < requiredFen) {
      throw SquarePublishException(
        '钱包余额不足，发布内容需至少 ${formatFen(requiredFen, group: false)} 元'
        '（含账户存在最低余额与链上最低交易费）',
      );
    }
  }

  static String _messageOf(Object error) {
    if (error is SquarePublishException) return error.message;
    if (error is SquareApiException) return error.message;
    return error.toString();
  }
}

// 编辑公文和视频正文，保留原快照收集合同。 / Edit the official documents and video text, and retain the original snapshot collection.

// 编辑最多300字和9张图片的公文，校验非空内容。 / Edit a document with up to 300 characters and 9 pictures, and check the non-empty content.

const int documentTextMax = 300;
const int documentMaxImages = 9;

/// 公文编辑器：只允许纯文字、纯图片或图文，不接收视频。 / Document editor: only allows pure text, pure pictures or text and pictures, and does not accept videos.
class SquareDocumentComposeBody extends StatefulWidget {
  const SquareDocumentComposeBody({
    super.key,
    this.initialText,
    this.initialMedia = const <SquareLocalMediaDraft>[],
    this.onChanged,
    this.persistMedia,
    this.mediaPicker = const DeviceComposeMediaPicker(),
    this.mediaDraftBuilder = buildSquareMediaDraft,
    this.onMediaCountChanged,
  });

  final String? initialText;
  final List<SquareLocalMediaDraft> initialMedia;
  final VoidCallback? onChanged;
  final ComposeMediaPersistor? persistMedia;
  final ComposeMediaPicker mediaPicker;
  final SquareMediaDraftBuilder mediaDraftBuilder;
  final ValueChanged<int>? onMediaCountChanged;

  @override
  State<SquareDocumentComposeBody> createState() =>
      SquareDocumentComposeBodyState();
}

class SquareDocumentComposeBodyState extends State<SquareDocumentComposeBody>
    implements ComposeBodyCollector {
  final TextEditingController _text = TextEditingController();
  final List<SquareLocalMediaDraft> _media = [];

  @override
  void initState() {
    super.initState();
    _text.text = widget.initialText ?? '';
    _media.addAll(
      widget.initialMedia.where(
        (item) => item.mediaKind == SquareMediaKind.image,
      ),
    );
    _text.addListener(() => widget.onChanged?.call());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onMediaCountChanged?.call(_media.length);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void restore(SquareComposeDraft draft) {
    if (draft.postType != SquarePostType.document ||
        draft.media.any((item) => item.mediaKind != SquareMediaKind.image)) {
      throw const FormatException('公文草稿类型或媒体不合法');
    }
    setState(() {
      _text.text = draft.text;
      _media
        ..clear()
        ..addAll(draft.media);
    });
    widget.onMediaCountChanged?.call(_media.length);
  }

  @override
  bool get isContentValid {
    final text = _text.text.trim();
    return text.runes.length <= documentTextMax &&
        _media.length <= documentMaxImages &&
        _media.every((item) => item.mediaKind == SquareMediaKind.image) &&
        (text.isNotEmpty || _media.isNotEmpty);
  }

  @override
  ComposePayload collect() {
    final text = _text.text.trim();
    if (text.runes.length > documentTextMax) {
      return const ComposePayload.invalid('公文文字不能超过300字');
    }
    if (_media.length > documentMaxImages) {
      return const ComposePayload.invalid('公文图片不能超过9张');
    }
    if (_media.any((item) => item.mediaKind != SquareMediaKind.image)) {
      return const ComposePayload.invalid('公文只能使用图片');
    }
    if (text.isEmpty && _media.isEmpty) {
      return const ComposePayload.invalid('公文内容不能为空');
    }
    return ComposePayload.ok(
      text: text,
      mediaDrafts: List<SquareLocalMediaDraft>.unmodifiable(_media),
    );
  }

  @override
  ComposeSnapshot snapshot() => ComposeSnapshot(
    text: _text.text,
    media: List<SquareLocalMediaDraft>.of(_media),
  );

  Future<void> pickImages() async {
    final remaining = documentMaxImages - _media.length;
    if (remaining <= 0) return;
    // 选择器与落盘逻辑都按剩余数量截断，避免平台实现忽略 limit 时突破 9 张。 / The selector and the landing logic both cut off based on the remaining quantity, avoiding the platform from breaking through 9 cards when ignoring the limit.
    final images = await widget.mediaPicker.pickImages(context, remaining);
    if (images.isEmpty || !mounted) return;
    final next = <SquareLocalMediaDraft>[];
    for (final image in images.take(remaining)) {
      var draft = await widget.mediaDraftBuilder(image, SquareMediaKind.image);
      final persist = widget.persistMedia;
      if (persist != null) draft = await persist(draft);
      next.add(draft);
    }
    if (!mounted) return;
    setState(() {
      _media.addAll(next);
    });
    widget.onMediaCountChanged?.call(_media.length);
    widget.onChanged?.call();
  }

  void _remove(int index) {
    setState(() => _media.removeAt(index));
    widget.onMediaCountChanged?.call(_media.length);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        TextField(
          key: const ValueKey('document-text-field'),
          controller: _text,
          minLines: 5,
          maxLines: 10,
          maxLength: documentTextMax,
          decoration: InputDecoration(
            hintText: Language.of(context).uiWriteYourOfficialDocument,
          ),
        ),
        if (_media.isNotEmpty) ...[
          SizedBox(height: AppLayout.scaled(context, 10)),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _media.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: AppLayout.scaled(context, 6),
              mainAxisSpacing: AppLayout.scaled(context, 6),
            ),
            itemBuilder: (context, index) => ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    File(_media[index].path),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: AppTheme.surfaceElevated,
                      child: Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          color: AppTheme.textTertiary,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 3,
                    right: 3,
                    child: ComposeMediaRemoveButton(
                      tooltip: '删除图片',
                      onPressed: () => _remove(index),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// 编辑单个视频及最多300字配文，并校验必需视频。 / Edit a single video and up to 300-character caption, and verify the required video.

const int videoTextMax = 300;

/// 视频编辑器：固定一个视频，可附带最多300字配文，不接受图片。 / Video editor: Fixed a video, with a maximum of 300-character caption, no pictures are accepted.
class SquareVideoComposeBody extends StatefulWidget {
  const SquareVideoComposeBody({
    super.key,
    this.initialText,
    this.initialMedia = const <SquareLocalMediaDraft>[],
    this.onChanged,
    this.persistMedia,
    this.imagePicker,
    this.mediaDraftBuilder = buildSquareMediaDraft,
    this.onVideoChanged,
  });

  final String? initialText;
  final List<SquareLocalMediaDraft> initialMedia;
  final VoidCallback? onChanged;
  final ComposeMediaPersistor? persistMedia;
  final ImagePicker? imagePicker;
  final SquareMediaDraftBuilder mediaDraftBuilder;
  final ValueChanged<SquareLocalMediaDraft?>? onVideoChanged;

  @override
  State<SquareVideoComposeBody> createState() => SquareVideoComposeBodyState();
}

class SquareVideoComposeBodyState extends State<SquareVideoComposeBody>
    implements ComposeBodyCollector {
  final TextEditingController _text = TextEditingController();
  late final ImagePicker _picker;
  SquareLocalMediaDraft? _video;

  @override
  void initState() {
    super.initState();
    _picker = widget.imagePicker ?? ImagePicker();
    _text.text = widget.initialText ?? '';
    if (widget.initialMedia.length == 1 &&
        widget.initialMedia.single.mediaKind == SquareMediaKind.video) {
      _video = widget.initialMedia.single;
    }
    _text.addListener(() => widget.onChanged?.call());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onVideoChanged?.call(_video);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void restore(SquareComposeDraft draft) {
    if (draft.postType != SquarePostType.video ||
        draft.media.length != 1 ||
        draft.media.single.mediaKind != SquareMediaKind.video) {
      throw const FormatException('视频草稿类型或媒体不合法');
    }
    setState(() {
      _text.text = draft.text;
      _video = draft.media.single;
    });
    widget.onVideoChanged?.call(_video);
  }

  @override
  bool get isContentValid {
    final video = _video;
    return _text.text.trim().runes.length <= videoTextMax &&
        video != null &&
        video.mediaKind == SquareMediaKind.video;
  }

  @override
  ComposePayload collect() {
    final text = _text.text.trim();
    if (text.runes.length > videoTextMax) {
      return const ComposePayload.invalid('视频配文不能超过300字');
    }
    final video = _video;
    if (video == null || video.mediaKind != SquareMediaKind.video) {
      return const ComposePayload.invalid('请选择1个视频');
    }
    return ComposePayload.ok(text: text, mediaDrafts: [video]);
  }

  @override
  ComposeSnapshot snapshot() =>
      ComposeSnapshot(text: _text.text, media: [?_video]);

  Future<void> pickVideo() async {
    final file = await _picker.pickVideo(source: ImageSource.gallery);
    if (file == null || !mounted) return;
    var draft = await widget.mediaDraftBuilder(file, SquareMediaKind.video);
    final persist = widget.persistMedia;
    if (persist != null) draft = await persist(draft);
    if (!mounted) return;
    setState(() => _video = draft);
    widget.onVideoChanged?.call(_video);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        TextField(
          key: const ValueKey('video-text-field'),
          controller: _text,
          minLines: 4,
          maxLines: 8,
          maxLength: videoTextMax,
          decoration: InputDecoration(
            hintText: Language.of(context).uiAddVideoCaptions,
          ),
        ),
        SizedBox(height: AppLayout.scaled(context, 12)),
        if (video != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ComposeLocalVideoPreview(
                    key: const ValueKey('video-local-preview'),
                    path: video.path,
                    interactive: true,
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: ComposeMediaRemoveButton(
                      tooltip: '删除视频',
                      onPressed: () {
                        setState(() => _video = null);
                        widget.onVideoChanged?.call(null);
                        widget.onChanged?.call();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// 装配统一发布页面及原正文收集合同。 / Uniformly publish the configuration and collect the original text on the unified release page.

// 装配固定类型发布编辑器，按CID隔离草稿、媒体和发布生命周期。 / Install a fixed type publishing editor that isolates drafts, media, and publishing lifecycle by CID.

/// 广场发布页公共外壳；[postType] 由广场圆弧入口决定，页面内不可切换。 / The public shell of the plaza announcement page; [postType] is determined by the plaza arc entrance, and the page cannot be switched inside.
class SquareComposePage extends StatefulWidget {
  const SquareComposePage({
    super.key,
    required this.postType,
    this.identityService,
    this.identityRevision,
    this.publishService,
    this.draftStore,
    this.profileCache,
    this.profileMediaCache,
    this.initialText,
    this.initialTitle,
    this.replaceId,
    this.initialVisibility = SquarePostVisibility.public,
  });

  final SquareIdentityService? identityService;
  final Listenable? identityRevision;
  final SquarePublishService? publishService;
  final SquareComposeDraftRepository? draftStore;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquarePostType postType;

  /// 编辑既有帖时预填正文/标题；媒体需重选（远端资源无法转回本地草稿）。 / When editing existing posts, pre-fill the text/title; media needs to be re-selected (remote resources cannot be transferred back to the local draft).
  final String? initialText;
  final String? initialTitle;
  final String? replaceId;
  final SquarePostVisibility initialVisibility;

  @override
  State<SquareComposePage> createState() => _SquareComposePageState();
}

/// 一次本地编辑的归属；排队写入只消费此对象，不重读当前页面的CID、类型或仓库。 / Ownership of a local edit; queued writes consume only this object, without re-reading the CID, type or repository of the current page.
class _DraftEditor {
  _DraftEditor({
    required this.id,
    required this.type,
    required this.store,
    this.initialText,
    this.initialTitle,
    this.replaceId,
    this.visibility = SquarePostVisibility.public,
  });
  final String id;
  final SquarePostType type;
  final SquareComposeDraftRepository store;
  final String? initialText, initialTitle, replaceId;
  SquarePostVisibility visibility;
  SquareIdentityState? identity;
  ComposeSnapshot? snapshot;
  bool saved = false,
      pendingIdentity = false,
      published = false,
      recovering = false,
      installing = false;
  String? get cid => identity?.cidNumber;
}

class _SquareComposePageState extends State<SquareComposePage>
    with WidgetsBindingObserver {
  var _documentKey = GlobalKey<SquareDocumentComposeBodyState>();
  var _articleKey = GlobalKey<SquareArticleComposeBodyState>();
  var _videoKey = GlobalKey<SquareVideoComposeBodyState>();

  SquarePublishService? _publishService;
  late SquareIdentityService _identityService;
  late CitizenProfileCache _profileCache;
  late CitizenProfileMediaCache _profileMediaCache;
  late Future<SquareIdentityState> _identityFuture;
  late _DraftEditor _draft;
  final _boxOwner = ValueNotifier<_DraftEditor?>(null);
  Listenable? _identityRevision;
  int _identityGeneration = 0;
  bool _changingIdentity = false;
  _DraftEditor? _publishingEditor;
  SquareIdentityState? get _identity => _draft.identity;
  bool get _publishing => identical(_publishingEditor, _draft);
  Timer? _autosaveTimer;
  Future<void> _saveChain = Future<void>.value();
  String? _avatarPath;
  bool _avatarSet = false;
  int _documentImageCount = 0;
  SquareLocalMediaDraft? _selectedVideo;

  SquarePublishStage _stage = SquarePublishStage.idle;
  bool _contentValid = false;
  bool _dependenciesReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _draft = _newDraft(seed: true);
    _profileCache = widget.profileCache ?? const CitizenProfileCache();
    _profileMediaCache = widget.profileMediaCache ?? CitizenProfileMediaCache();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final injectedIdentity = widget.identityService;
    if (injectedIdentity != null) {
      _identityService = injectedIdentity;
    } else {
      final sdk = context.read<CitizenSdk>();
      _identityService = SquareIdentityService(
        wallet: sdk,
        currentUserContext: context.read<CurrentUserContext>(),
      );
    }
    _publishService = widget.publishService;
    _identityRevision =
        widget.identityRevision ??
        context.read<AccountSecurityService?>()?.revision;
    _identityRevision?.addListener(_onIdentityChanged);
    _reloadIdentity();
    _dependenciesReady = true;
  }

  _DraftEditor _newDraft({bool seed = false}) => _DraftEditor(
    id: 'd${DateTime.now().microsecondsSinceEpoch}',
    type: widget.postType,
    store: widget.draftStore ?? SquareComposeDraftStore.instance,
    initialText: seed ? widget.initialText : null,
    initialTitle: seed ? widget.initialTitle : null,
    replaceId: seed ? widget.replaceId : null,
    visibility: seed ? widget.initialVisibility : SquarePostVisibility.public,
  );
  bool _current(_DraftEditor draft) => identical(draft, _draft);
  void _resetEditor({bool seed = false}) {
    _draft = _newDraft(seed: seed);
    _documentKey = GlobalKey<SquareDocumentComposeBodyState>();
    _articleKey = GlobalKey<SquareArticleComposeBodyState>();
    _videoKey = GlobalKey<SquareVideoComposeBodyState>();
    _avatarPath = null;
    _avatarSet = false;
    _documentImageCount = 0;
    _selectedVideo = null;
    _contentValid = false;
    _stage = SquarePublishStage.idle;
  }

  @override
  void didUpdateWidget(covariant SquareComposePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identityRevision != widget.identityRevision) {
      _identityRevision?.removeListener(_onIdentityChanged);
      _identityRevision =
          widget.identityRevision ??
          context.read<AccountSecurityService?>()?.revision;
      _identityRevision?.addListener(_onIdentityChanged);
    }
    if (oldWidget.postType != widget.postType ||
        oldWidget.draftStore != widget.draftStore ||
        oldWidget.identityService != widget.identityService ||
        oldWidget.identityRevision != widget.identityRevision) {
      _captureLatestSnapshot();
      _autosaveTimer?.cancel();
      _saveInBackground(_draft);
      if (oldWidget.postType != widget.postType ||
          oldWidget.draftStore != widget.draftStore) {
        _resetEditor(seed: true);
      } else if (_draft.identity == null) {
        _resetEditor();
      }
      if (widget.identityService != null) {
        _identityService = widget.identityService!;
      }
      _reloadIdentity(changing: true);
    }
  }

  void _onIdentityChanged() {
    if (!mounted) return;
    _captureLatestSnapshot();
    _autosaveTimer?.cancel();
    _saveInBackground(_draft);
    if (_draft.identity == null) _resetEditor();
    setState(() => _reloadIdentity(changing: true));
  }

  void _reloadIdentity({bool changing = false}) {
    final generation = ++_identityGeneration, original = _draft;
    _changingIdentity = changing;
    if (changing) {
      _avatarPath = null;
      _avatarSet = false;
      _boxOwner.value = null;
    }
    _identityFuture = _identityService.loadCurrent().then((identity) {
      if (generation != _identityGeneration || !_current(original)) {
        if (generation != _identityGeneration &&
            original.identity == null &&
            original.pendingIdentity) {
          unawaited(_saveRetiredIdentity(original, identity));
        }
        return identity;
      }
      final old = original.identity;
      final sameOwner =
          old == null ||
          (old.cidNumber?.isNotEmpty == true &&
              old.cidNumber == identity.cidNumber) ||
          (old.cidNumber?.isNotEmpty != true &&
              old.accountId == identity.accountId);
      if (!sameOwner) _resetEditor();
      final draft = _draft;
      draft.identity = identity;
      _changingIdentity = false;
      if (mounted) {
        _boxOwner.value = draft;
        unawaited(_loadAvatar(identity, generation));
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _refreshEditorState(draft),
        );
      }
      // 系统返回后本地身份才到达时，仍为退出时的编辑保存，不读取已销毁子组件。 / When the local identity reaches the system after returning, it is still saved as an edit at the time of exit and does not read the destroyed subcomponents.
      if (draft.pendingIdentity) _saveInBackground(draft);
      return identity;
    });
  }

  Future<void> _saveRetiredIdentity(
    _DraftEditor draft,
    SquareIdentityState identity,
  ) async {
    final cid = identity.cidNumber;
    if (cid == null || cid.isEmpty) return;
    try {
      // 迟到的本地读取只补全原编辑对象；当前编辑对象和页面不采用此结果。 / Delayed local read only fills in the original editing object; the current editing object and page do not use this result.
      draft.identity = identity;
      await _flushDraft(draft);
    } on Object {
      /* 原仓库失败不能改写当前草稿归属。 / The original repository failed and cannot be rewritten to change the current draft's ownership. */
    }
  }

  /// 发布页只读当前 CID 的公开资料与已验证媒体缓存，不额外联网，也不建立本机头像 / The post editor reads only the current CID's public profile and verified media cache; it makes no additional network requests and does not establish a local avatar
  /// 第二真源。用户已设置但缓存暂缺时显示中性占位，不能回退内置随机头像。 / a second source of truth. If the user has set an avatar but its cache is temporarily missing, show a neutral placeholder; never fall back to a built-in random avatar.
  Future<void> _loadAvatar(SquareIdentityState identity, int generation) async {
    final cidNumber = identity.cidNumber?.trim() ?? '';
    if (cidNumber.isEmpty) return;
    try {
      final profile = await _profileCache.read(cidNumber);
      if (profile == null) return;
      final media = await _profileMediaCache.read(profile);
      if (mounted &&
          generation == _identityGeneration &&
          _identity?.cidNumber == identity.cidNumber) {
        setState(() {
          _avatarPath = media.avatarPath;
          _avatarSet = profile.avatarKey?.trim().isNotEmpty == true;
        });
      }
    } on Exception {
      // 头像缓存读取失败不阻塞发布编辑。 / The failed reading of the avatar cache does not block the release editing.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _identityRevision?.removeListener(_onIdentityChanged);
    _boxOwner.dispose();
    _autosaveTimer?.cancel();
    // 路由被系统手势直接移除时，使用已缓存快照继续排队保存；不再读取已销毁子组件。 / When the routing is removed by the system gesture, continue queuing to save using the cached snapshot; no longer read the destroyed subcomponents.
    _saveInBackground(_draft);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _autosaveTimer?.cancel();
      _refreshEditorState();
      _saveInBackground(_draft);
    }
  }

  ComposeBodyCollector? get _activeBody => switch (_draft.type) {
    SquarePostType.document =>
      _documentKey.currentState as ComposeBodyCollector?,
    SquarePostType.article => _articleKey.currentState as ComposeBodyCollector?,
    SquarePostType.video => _videoKey.currentState as ComposeBodyCollector?,
  };

  Future<SquareLocalMediaDraft> _persistMedia(
    _DraftEditor draft,
    SquareLocalMediaDraft media,
  ) async {
    if (!_current(draft) || _changingIdentity) return media;
    if (draft.cid?.isNotEmpty != true) await _identityFuture;
    if (!_current(draft) ||
        _changingIdentity ||
        draft.cid?.isNotEmpty != true) {
      return media;
    }
    return ComposeDraftMedia.persist(draft.cid!, draft.id, media);
  }

  /// 内容变化同时更新发布按钮和最新快照，再防抖 800ms 持久化草稿。 / Content changes are simultaneously updated and published buttons and the latest snapshots, and then prevent shaking 800ms durable drafts.
  void _handleBodyChanged(_DraftEditor draft) {
    if (!_current(draft) || _changingIdentity || draft.installing) return;
    // 文本监听器触发时先同步缓存，保证同一帧立刻发生系统返回也能取得最后一个字符； / When the text listener triggers, the synchronization cache is first synchronized to ensure that the last character can be obtained immediately after the system returns for the same frame;
    // 发布按钮的 setState 延到下一帧，避免在子组件构建阶段重建父组件。 / The setState of the publish button is deferred to the next frame to avoid rebuilding the parent component during the construction phase of the child component.
    _captureLatestSnapshot();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _refreshEditorState(draft),
    );
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(
      const Duration(milliseconds: 800),
      () => _saveInBackground(draft),
    );
  }

  void _refreshEditorState([_DraftEditor? owner]) {
    if (!mounted || _changingIdentity || (owner != null && !_current(owner))) {
      return;
    }
    final valid = _captureLatestSnapshot();
    if (valid == null) return;
    // 即使合法性未变化也重建顶部媒体入口，使首图缩略图等子编辑器状态即时同步。 / Even if the legality doesn't change, it rebuilds the top media entry point, making the subeditor state of thumbnails and other subeditors like the homepage update in real time.
    setState(() => _contentValid = valid);
  }

  /// 只同步读取子编辑器，不触发布局；用于输入事件与退出事件之间的零帧窗口。 / Synchronous reading of subeditors only, without touching the hub; used for a zero-frame window between input and exit events.
  bool? _captureLatestSnapshot() {
    final collector = _activeBody;
    if (collector == null) return null;
    _draft.snapshot = collector.snapshot();
    final valid = collector.isContentValid;
    return valid;
  }

  /// 快照当前内容存草稿；空内容不存（已存过则删除）。 / The snapshot saves the current content as a draft; empty content is not saved (delete if it has been saved).
  Future<void> _saveDraft() async {
    _refreshEditorState();
    await _flushLatestSnapshot();
  }

  void _saveInBackground(_DraftEditor draft) {
    unawaited(
      _flushDraft(draft).catchError((Object _) {
        if (mounted && _current(draft) && !_changingIdentity) {
          _showError('草稿保存失败，请重试');
        }
      }),
    );
  }

  Future<void> _flushLatestSnapshot() => _flushDraft(_draft);

  /// 每份快照固定发起时的CID、草稿、类型及仓库；保存链只负责顺序，不改变归属。 / The CID, draft, type and repository of each snapshot when it is fixedly initiated; the save chain only takes care of the order, and does not change the attribution.
  Future<void> _flushDraft(_DraftEditor draft) async {
    if (identical(_publishingEditor, draft) ||
        draft.published ||
        draft.recovering ||
        draft.installing) {
      return;
    }
    final cid = draft.cid, snapshot = draft.snapshot;
    final visibility = draft.visibility;
    if (cid == null || cid.isEmpty) {
      draft.pendingIdentity = snapshot != null && !snapshot.isEmpty;
      return;
    }
    if (snapshot == null) return;
    draft.pendingIdentity = false;
    _saveChain = _saveChain
        .catchError((_) {})
        .then((_) => _writeSnapshot(draft, cid, snapshot, visibility));
    await _saveChain;
  }

  Future<void> _writeSnapshot(
    _DraftEditor draft,
    String cid,
    ComposeSnapshot snapshot,
    SquarePostVisibility visibility,
  ) async {
    if (snapshot.isEmpty) {
      if (draft.saved) {
        await draft.store.delete(cid, draft.id);
        draft.saved = false;
      }
      return;
    }
    await draft.store.save(
      SquareComposeDraft(
        draftId: draft.id,
        cidNumber: cid,
        postType: draft.type,
        postVisibility: visibility,
        title: snapshot.title,
        text: snapshot.text,
        media: snapshot.media,
        contentSections: snapshot.contentSections,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    draft.saved = true;
  }

  /// 退出/取消前把待保存的草稿立即落盘。 / Save the draft you're working on immediately before exiting/canceling.
  Future<void> _flushAndPop() async {
    final draft = _draft;
    _autosaveTimer?.cancel();
    try {
      await _saveDraft();
      if (mounted && _current(draft)) Navigator.of(context).maybePop();
    } on Object {
      if (mounted && _current(draft)) _showError('草稿保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _saveInBackground(_draft);
      },
      child: Scaffold(
        body: SafeArea(
          child: FutureBuilder<SquareIdentityState>(
            future: _identityFuture,
            builder: (context, snapshot) {
              final identity = snapshot.connectionState == ConnectionState.done
                  ? (snapshot.data ?? const SquareIdentityState(accountId: ''))
                  : const SquareIdentityState(accountId: '');
              return Column(
                children: [
                  _TopBar(
                    title: '发${widget.postType.label}',
                    publishing: _publishing,
                    recovering: _draft.recovering,
                    canCancel:
                        !_publishing ||
                        _stage == SquarePublishStage.processingMedia,
                    stageLabel: _stage.label,
                    onCancel:
                        _publishing &&
                            _stage == SquarePublishStage.processingMedia
                        ? _cancelMediaProcessing
                        : _flushAndPop,
                    onDrafts: _openDrafts,
                    onPublish:
                        identity.hasWallet &&
                            identity.signMode != null &&
                            identity.cidNumber?.isNotEmpty == true &&
                            _contentValid &&
                            _publishingEditor == null &&
                            !_changingIdentity
                        ? () => _publish(identity)
                        : null,
                  ),
                  _IdentityBar(
                    identity: identity,
                    avatarPath: _avatarPath,
                    avatarSet: _avatarSet,
                    visibility: _draft.visibility,
                    onVisibility:
                        _publishing || _draft.recovering || _changingIdentity
                        ? null
                        : _chooseVisibility,
                    mediaAction:
                        _publishing || _draft.recovering || _changingIdentity
                        ? null
                        : _buildMediaAction(),
                  ),
                  Expanded(
                    child: Visibility(
                      visible: !_changingIdentity,
                      maintainState: true,
                      replacement: Center(
                        child: Text(
                          snapshot.hasError
                              ? Language.of(context).couldNotReadThe
                              : Language.of(context).readingTheIdentityOn,
                        ),
                      ),
                      child: IgnorePointer(
                        ignoring: _publishing || _draft.recovering,
                        child: _buildBody(),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final draft = _draft;
    return switch (draft.type) {
      SquarePostType.document => SquareDocumentComposeBody(
        key: _documentKey,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
        onMediaCountChanged: (count) {
          if (mounted && _current(draft) && count != _documentImageCount) {
            setState(() => _documentImageCount = count);
          }
        },
      ),
      SquarePostType.article => SquareArticleComposeBody(
        key: _articleKey,
        initialTitle: draft.initialTitle,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
      ),
      SquarePostType.video => SquareVideoComposeBody(
        key: _videoKey,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
        onVideoChanged: (video) {
          if (mounted && _current(draft) && video != _selectedVideo) {
            setState(() => _selectedVideo = video);
          }
        },
      ),
    };
  }

  /// 原类型胶囊位置只承载当前编辑器的媒体入口，不重复显示内容类型。 / The original type capsule position only carries the media entry of the current editor and does not display the content type repeatedly.
  Widget? _buildMediaAction() => switch (_draft.type) {
    SquarePostType.document => ComposeMediaAddButton(
      key: const ValueKey('document-add-images'),
      icon: Icons.add_photo_alternate_outlined,
      tooltip: _documentImageCount >= documentMaxImages
          ? '最多选择 $documentMaxImages 张图片'
          : '添加图片',
      onPressed: _documentImageCount >= documentMaxImages
          ? null
          : () => _documentKey.currentState?.pickImages(),
    ),
    SquarePostType.video =>
      _selectedVideo == null
          ? ComposeMediaAddButton(
              key: const ValueKey('video-picker'),
              icon: Icons.video_library_outlined,
              tooltip: '选择视频',
              onPressed: () => _videoKey.currentState?.pickVideo(),
            )
          : ComposeVideoThumbnailButton(
              key: const ValueKey('video-picker-thumbnail'),
              path: _selectedVideo!.path,
              onPressed: () => _videoKey.currentState?.pickVideo(),
            ),
    SquarePostType.article => ComposeMediaAddButton(
      key: const ValueKey('article-add-section'),
      icon: Icons.post_add_outlined,
      iconSize: 25,
      tooltip: '添加图文框',
      onPressed: () => _articleKey.currentState?.addTextSection(),
    ),
  };

  Future<void> _chooseVisibility() async {
    final owner = _draft;
    final selected = await showDialog<SquarePostVisibility>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(Language.of(context).uiSelectVisible),
        children: [
          RadioGroup<SquarePostVisibility>(
            groupValue: owner.visibility,
            onChanged: (value) {
              if (value != null) Navigator.of(dialog).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in SquarePostVisibility.values)
                  RadioListTile<SquarePostVisibility>(
                    title: Text(value.label),
                    value: value,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!mounted ||
        !_current(owner) ||
        _changingIdentity ||
        _publishing ||
        owner.recovering ||
        selected == null) {
      return;
    }
    setState(() => owner.visibility = selected);
    _handleBodyChanged(owner);
  }

  Future<void> _openDrafts() async {
    final original = _draft;
    if (_changingIdentity || original.cid?.isNotEmpty != true || _publishing) {
      return;
    }
    _autosaveTimer?.cancel();
    try {
      await _saveDraft();
    } on Object {
      if (mounted && _current(original)) _showError('草稿保存失败，请重试');
      return;
    }
    if (!mounted || !_current(original) || _changingIdentity) return;
    final selected = await Navigator.of(context).push<SquareComposeDraft>(
      MaterialPageRoute(
        builder: (_) => ValueListenableBuilder<_DraftEditor?>(
          valueListenable: _boxOwner,
          builder: (context, draft, _) {
            final cid = draft?.cid;
            if (cid == null || cid.isEmpty) {
              return Scaffold(
                appBar: AppBar(title: Text(Language.of(context).uiDraftBox)),
                body: Center(
                  child: Text(
                    Language.of(context).uiLocalIdentityInformationIs,
                  ),
                ),
              );
            }
            return DraftsPage(
              cidNumber: cid,
              postType: draft!.type,
              store: draft.store,
            );
          },
        ),
      ),
    );
    if (selected == null || !mounted || _changingIdentity) return;
    final owner = _draft;
    if (selected.cidNumber != owner.cid || selected.postType != owner.type) {
      _showError('草稿身份或类型已变化，请重新选择');
      return;
    }
    var restored = selected;
    try {
      final store = owner.store;
      if (store is SquareComposeDraftStore) {
        restored = await store.restore(selected);
      }
    } on Object {
      if (mounted && _current(owner)) _showError('草稿媒体读取失败，原数据已保留');
      return;
    }
    if (!mounted || !_current(owner) || _changingIdentity) return;
    final pending = await const SquarePostStore().readPublication(
      selected.cidNumber,
      restored.draftId,
    );
    if (!mounted || !_current(owner) || _changingIdentity) return;
    final draft =
        _DraftEditor(id: restored.draftId, type: owner.type, store: owner.store)
          ..visibility = restored.postVisibility
          ..identity = owner.identity
          ..saved = true
          ..recovering = pending != null
          ..installing = true;
    _autosaveTimer?.cancel();
    setState(() => _draft = draft);
    _boxOwner.value = draft;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_current(draft) || _changingIdentity) return;
      switch (draft.type) {
        case SquarePostType.document:
          _documentKey.currentState?.restore(restored);
        case SquarePostType.article:
          _articleKey.currentState?.restore(restored);
        case SquarePostType.video:
          _videoKey.currentState?.restore(restored);
      }
      draft.installing = false;
      _refreshEditorState(draft);
    });
  }

  SquarePublishService _requirePublishService() {
    final existing = _publishService;
    if (existing != null) return existing;
    final sdk = context.read<CitizenSdk>();
    final created = SquarePublishService(
      identityResolver: context.read<FinalizedIdentityResolver>(),
      chain: sdk,
      transactions: sdk,
      uploadService: SquareUploadService(
        subscriptionService: SubscriptionService(
          wallet: sdk,
          chain: sdk,
          transactions: sdk,
          identityResolver: context.read<FinalizedIdentityResolver>(),
          chainData: context.read<ChainDataService>(),
        ),
      ),
    );
    _publishService = created;
    return created;
  }

  Future<void> _publish(SquareIdentityState identity) async {
    if (_publishingEditor != null || _changingIdentity) return;
    final draft = _draft;
    final collector = _activeBody;
    if (collector == null) return;
    final payload = collector.collect();
    if (!payload.isValid) {
      _showError(payload.error!);
      return;
    }
    final service = _requirePublishService();
    _captureLatestSnapshot();
    _autosaveTimer?.cancel();
    setState(() {
      _publishingEditor = draft;
      _stage = SquarePublishStage.signingIn;
    });
    final sessions = context.read<SquareSessionProvider>();
    try {
      await _saveChain;
      if (!_current(draft) ||
          _changingIdentity ||
          draft.identity?.accountId != identity.accountId) {
        throw StateError('发布身份已变化');
      }
      final cid = identity.cidNumber;
      if (cid == null) throw StateError('保存发布草稿前必须取得 CID');
      final pending = await const SquarePostStore().readPublication(
        cid,
        draft.id,
      );
      if (pending == null && draft.snapshot != null) {
        await _writeSnapshot(draft, cid, draft.snapshot!, draft.visibility);
      }
      if (!_current(draft) ||
          _changingIdentity ||
          draft.identity?.accountId != identity.accountId) {
        throw StateError('发布身份已变化');
      }
      final result = await service.publish(
        draftId: draft.id,
        identity: identity,
        chooseSigner: (verified) async {
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          final wallet = await context
              .read<CitizenSdk>()
              .getWalletState()
              .result;
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          final signer = await selectCidSigner(verified, wallet, context);
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          return signer.accountId;
        },
        postType: draft.type,
        postVisibility: draft.visibility,
        text: payload.text,
        title: payload.title,
        contentSections: payload.contentSections,
        mediaDrafts: payload.mediaDrafts,
        sessionForAccount: (accountId) async =>
            await sessions.ensureSessionForAccountId(accountId) ??
            (throw StateError('MLS会话不可用')),
        externalSigning: (pending) {
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          return showCitizenSdkQrResponse(
            context,
            request: pending.qrRequest,
            expiresAt: BigInt.from(
              pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
            ),
          );
        },
        replaceId: draft.replaceId,
        onStage: (stage) {
          if (mounted && _current(draft)) setState(() => _stage = stage);
        },
      );
      // 帖子、媒体引用和草稿删除已由服务端结果驱动的本地事务处理。 / Posts, media citations and drafts are deleted by server-driven local transaction processing.
      // 关闭快照，避免 dispose/生物识别生命周期回调把已发布草稿重新写回。 / Turn off snapshots to avoid the dispose/biorecognition lifecycle callback rewriting the published draft.
      draft.published = true;
      draft.snapshot = null;
      draft.saved = false;
      if (!mounted || !_current(draft)) return;
      _autosaveTimer?.cancel();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.completionWarning ?? Language.of(context).published,
          ),
          backgroundColor: AppTheme.primary,
        ),
      );
      Navigator.of(context).pop(result.post);
    } catch (e) {
      // 失败保留已提交草稿；存在发布恢复行时重试只继续确认/收尾，禁止重发。 / On failure, retain the submitted draft. If a publication recovery record exists, retries may only resume confirmation or local completion; never publish it again.
      final cid = identity.cidNumber;
      if (cid != null) {
        final pending = await const SquarePostStore().readPublication(
          cid,
          draft.id,
        );
        draft.recovering = pending != null;
        if (mounted && _current(draft)) setState(() {});
      }
      if (mounted && _current(draft)) _showError('发布未完成：$e');
    } finally {
      _publishingEditor = null;
      if (mounted) setState(() => _stage = SquarePublishStage.idle);
    }
  }

  Future<void> _cancelMediaProcessing() async {
    await _requirePublishService().cancelMediaProcessing();
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppTheme.danger),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.publishing,
    required this.recovering,
    required this.canCancel,
    required this.stageLabel,
    required this.onCancel,
    required this.onDrafts,
    required this.onPublish,
  });

  final String title;
  final bool publishing;
  final bool recovering;
  final bool canCancel;
  final String stageLabel;
  final VoidCallback onCancel;
  final VoidCallback onDrafts;
  final VoidCallback? onPublish;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 54,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 标题以整屏宽度的几何中心定位，不受左右操作区宽度影响。 / The title is positioned at the geometric center of the full screen width, unaffected by the width of the left and right operating areas.
          Transform.translate(
            offset: Offset(0, -AppLayout.scaled(context, 4)),
            child: Center(
              child: Text(
                title,
                key: const ValueKey('compose-centered-title'),
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 18),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: AppLayout.scaled(context, 8)),
              child: TextButton(
                onPressed: canCancel ? onCancel : null,
                child: Text(
                  publishing
                      ? Language.of(context).stop
                      : MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.only(right: AppLayout.scaled(context, 12)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: publishing ? null : onDrafts,
                    child: Text(Language.of(context).uiDraft),
                  ),
                  SizedBox(width: AppLayout.scaled(context, 2)),
                  Tooltip(
                    message: publishing
                        ? stageLabel
                        : recovering
                        ? '恢复上次发布'
                        : '发布',
                    child: FilledButton(
                      key: const ValueKey('compose-publish-button'),
                      onPressed: onPublish,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        disabledBackgroundColor: const Color(0xFFCBD5E1),
                        disabledForegroundColor: Colors.white,
                        minimumSize: const Size(56, 32),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        visualDensity: VisualDensity.standard,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: Text(
                        publishing
                            ? Language.of(context).publishing
                            : recovering
                            ? '恢复'
                            : '发布',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _IdentityBar extends StatelessWidget {
  const _IdentityBar({
    required this.identity,
    required this.avatarPath,
    required this.avatarSet,
    required this.mediaAction,
    required this.visibility,
    required this.onVisibility,
  });

  final SquareIdentityState identity;
  final String? avatarPath;
  final bool avatarSet;
  final Widget? mediaAction;
  final SquarePostVisibility visibility;
  final VoidCallback? onVisibility;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('compose-fixed-identity-bar'),
      height: AppLayout.scaled(context, 50),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            ProfileAvatar(
              key: const ValueKey('compose-user-avatar'),
              imagePath: avatarPath,
              userImageSet: avatarSet,
              size: 40,
              seed: identity.cidNumber ?? identity.accountId,
              borderRadius: 20,
              showBadge: false,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('compose-visibility'),
                  onPressed: onVisibility,
                  style: TextButton.styleFrom(
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    disabledBackgroundColor: Theme.of(
                      context,
                    ).scaffoldBackgroundColor,
                    foregroundColor: AppTheme.primary,
                    disabledForegroundColor: AppTheme.primary,
                    side: const BorderSide(color: AppTheme.primary),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 28),
                    shape: const StadiumBorder(),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        visibility.label,
                        style: visibility == SquarePostVisibility.public
                            ? TextStyle(
                                fontSize:
                                    Theme.of(context)
                                        .inputDecorationTheme
                                        .hintStyle
                                        ?.fontSize ??
                                    Theme.of(
                                      context,
                                    ).textTheme.bodyLarge?.fontSize,
                              )
                            : null,
                      ),
                      const SizedBox(width: 5),
                      const RotatedBox(
                        key: ValueKey('compose-visibility-chevron'),
                        quarterTurns: 1,
                        child: Icon(
                          Icons.chevron_right,
                          color: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            ?mediaAction,
          ],
        ),
      ),
    );
  }
}

// 定义编辑器提交载荷、不可变快照及草稿媒体保存接口。 / Define the editor submission load, immutable snapshot, and draft media storage interface.

/// 选中媒体后把临时文件持久化到当前 CID 草稿目录；null 时沿用原路径。 / After selecting a media, the temporary file is persisted to the current CID draft directory; otherwise, it is used with the original path.
typedef ComposeMediaPersistor =
    Future<SquareLocalMediaDraft> Function(SquareLocalMediaDraft media);

/// 各模式子编辑器交给发布壳的统一载荷：校验失败带 [error]，否则带发布所需字段。 / Each mode sub-editor is given a unified payload to the release shell: error message [error] if validation fails, otherwise include the fields required for release.
class ComposePayload {
  const ComposePayload.ok({
    required this.text,
    this.title,
    required this.mediaDrafts,
    this.contentSections,
  }) : error = null;

  const ComposePayload.invalid(this.error)
    : text = '',
      title = null,
      mediaDrafts = const <SquareLocalMediaDraft>[],
      contentSections = null;

  /// 校验错误文案；null 表示通过。 / Validation error message; null means passed.
  final String? error;

  /// 供 feed 摘要/搜索的正文纯文本（文章为各文本块拼接）。 / The feed summary/search text is a pure text (the article is concatenated from each text block).
  final String text;

  /// 文章标题；公文和视频为 null。 / Article title; official documents and videos are null.
  final String? title;

  /// media_items 顺序（文章=[首图,...正文媒体]；公文=图集；视频=单视频）。 / media_items order (article=[first picture,...main text media]; official document=collection of pictures; video=single video).
  final List<SquareLocalMediaDraft> mediaDrafts;

  /// 文章正文段落单元；公文和视频为 null。 / Article main paragraph unit; public documents and videos are null.
  final List<Map<String, Object?>>? contentSections;

  bool get isValid => error == null;
}

/// 自动保存草稿用的内容快照（不校验，允许不完整，如文章未选首图）。 / Automatic snapshot of the content used for saving the draft (without verification, allowing incomplete content, such as if the article does not select the first picture).
class ComposeSnapshot {
  const ComposeSnapshot({
    required this.text,
    this.title,
    required this.media,
    this.contentSections,
  });

  final String text;
  final String? title;
  final List<SquareLocalMediaDraft> media;
  final List<Map<String, Object?>>? contentSections;

  bool get isEmpty =>
      text.trim().isEmpty && media.isEmpty && (title?.trim().isEmpty ?? true);
}

/// 子编辑器对外暴露的接口（发布壳按当前类型调用）：发布校验 + 自动保存快照。 / Interfaces exposed to the child editor (published shell calls by current type): published verification + automatic snapshot saving.
abstract class ComposeBodyCollector {
  /// 当前编辑内容能否进入发布动作；必须是无副作用的实时检查，不能抢焦点或弹提示。 / Can the current editing content enter the publishing action; it must be a real-time check without side effects, and cannot grab the focus or pop-up prompts.
  bool get isContentValid;

  ComposePayload collect();
  ComposeSnapshot snapshot();
}

/// 右下角发布按钮的三项等半径圆弧菜单；只管理本地动画和类型导航， / The three-item radius arc menu in the publish button in the bottom right corner; only manages local animations and type navigation,
/// 不触发任何网络或链读取。 / Does not trigger any network or chain read.
class SquarePublishMenu extends StatefulWidget {
  const SquarePublishMenu({
    super.key,
    required this.enabled,
    required this.expanded,
    this.onToggle,
    this.onSelected,
  }) : assert(!enabled || (onToggle != null && onSelected != null));

  final bool enabled;
  final bool expanded;
  final VoidCallback? onToggle;
  final ValueChanged<SquarePostType>? onSelected;

  static const _duration = Duration(milliseconds: 220);

  @override
  State<SquarePublishMenu> createState() => _SquarePublishMenuState();
}

class _SquarePublishMenuState extends State<SquarePublishMenu> {
  bool _itemsVisible = false;

  @override
  void initState() {
    super.initState();
    _itemsVisible = widget.enabled && widget.expanded;
  }

  @override
  void didUpdateWidget(covariant SquarePublishMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _itemsVisible = false;
      return;
    }
    if (widget.expanded) {
      // 本轮 build 会立即把入口挂回主按钮位置，再沿圆弧展开。 / This round of build will immediately hang the entrance back to the main button position and then unfold along the arc.
      _itemsVisible = true;
      return;
    }
    if (oldWidget.expanded) {
      // 先播放归位/淡出动画，结束后再移出命中测试与语义树。 / First play the return/fade animation, then move out of the hit test and semantic tree after that.
      Future<void>.delayed(SquarePublishMenu._duration, () {
        if (!mounted || widget.expanded) return;
        setState(() => _itemsVisible = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = AppLayout.scaled(context, 190);
    final mainSize = AppLayout.scaled(context, 56);
    final itemSize = AppLayout.scaled(context, 46);
    final radius = AppLayout.scaled(context, 100);
    final origin = size - mainSize / 2;
    final labelGap = AppLayout.scaled(context, 2);
    final labelSize = AppLayout.scaled(context, 12);
    // 公文入口的完整下缘包含文字；圆弧整体上移同等高度后，其完整下边距才与 / The complete lower edge of the official document entrance contains the text; after the whole arc moves up to the same height, its complete lower margin is
    // 视频圆形入口的右边距一致。三个圆心仍使用同一虚拟圆心和标准等分角度。 / The distance from the right side of the video circular entrance is consistent. The three centers still use the same virtual center and standard equal-angle spacing.
    final arcOriginY = origin - labelGap - labelSize;
    const entries = <({SquarePostType postType, IconData icon})>[
      (postType: SquarePostType.document, icon: Icons.description_outlined),
      (postType: SquarePostType.article, icon: Icons.article_outlined),
      (postType: SquarePostType.video, icon: Icons.videocam_outlined),
    ];
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        // 水平端点的标签允许使用主按钮下方既有安全空白，圆心无需为避让文字偏离圆弧。 / The labels at the horizontal endpoints allow the use of existing safe space below the main button, with the center not needed to avoid the text from deviating from the arc.
        clipBehavior: Clip.none,
        children: [
          for (var index = 0; index < entries.length; index++)
            _item(
              context,
              postType: entries[index].postType,
              icon: entries[index].icon,
              // 标准四分之一圆弧按 0° / 45° / 90° 等分，两个相邻弦长必然相同。 / The standard quarter-circle is divided into 0° / 45° / 90° etc., and the lengths of two adjacent chords are necessarily equal.
              angleDegrees: 90 * index / (entries.length - 1),
              originX: origin,
              originY: arcOriginY,
              collapsedOrigin: origin,
              radius: radius,
              size: itemSize,
              labelGap: labelGap,
              labelSize: labelSize,
            ),
          Positioned(
            right: 0,
            bottom: 0,
            child: SizedBox(
              width: mainSize,
              height: mainSize,
              child: FloatingActionButton(
                key: const ValueKey('square-publish-main-button'),
                heroTag: 'square-publish-main',
                shape: const CircleBorder(),
                onPressed: widget.enabled ? widget.onToggle : null,
                tooltip: widget.expanded ? '收起发布菜单' : '发布',
                backgroundColor: widget.enabled
                    ? AppTheme.primary
                    : AppTheme.surfaceMuted,
                foregroundColor: widget.enabled
                    ? Colors.white
                    : AppTheme.textTertiary,
                child: AnimatedRotation(
                  turns: widget.expanded ? 0.125 : 0,
                  duration: SquarePublishMenu._duration,
                  child: Icon(
                    widget.expanded ? Icons.close : Icons.edit_rounded,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(
    BuildContext context, {
    required SquarePostType postType,
    required IconData icon,
    required double angleDegrees,
    required double originX,
    required double originY,
    required double collapsedOrigin,
    required double radius,
    required double size,
    required double labelGap,
    required double labelSize,
  }) {
    // 角度从主按钮正左方向向上递增；三个圆心到主按钮圆心的距离完全相同。 / The angle increases upwards from the left direction of the main button; the distance between the three centers and the center of the main button is exactly the same.
    final radians = angleDegrees * math.pi / 180;
    final left = originX - radius * math.cos(radians) - size / 2;
    final top = originY - radius * math.sin(radians) - size / 2;
    final collapsed = collapsedOrigin - size / 2;
    return AnimatedPositioned(
      duration: SquarePublishMenu._duration,
      curve: Curves.easeOutCubic,
      left: widget.expanded ? left : collapsed,
      top: widget.expanded ? top : collapsed,
      child: Offstage(
        offstage: !_itemsVisible,
        child: ExcludeSemantics(
          excluding: !widget.enabled || !widget.expanded,
          child: IgnorePointer(
            ignoring: !widget.enabled || !widget.expanded,
            child: AnimatedScale(
              duration: SquarePublishMenu._duration,
              scale: widget.expanded ? 1 : 0.72,
              child: AnimatedOpacity(
                duration: SquarePublishMenu._duration,
                opacity: widget.expanded ? 1 : 0,
                child: Semantics(
                  button: true,
                  label: '发布${postType.label}',
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Material(
                        key: ValueKey('square-publish-${postType.workerValue}'),
                        color: AppTheme.surfaceCard,
                        elevation: 3,
                        shadowColor: Colors.black26,
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: widget.enabled
                              ? () => widget.onSelected?.call(postType)
                              : null,
                          child: SizedBox(
                            width: size,
                            height: size,
                            child: Icon(
                              icon,
                              size: AppLayout.scaled(context, 22),
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: labelGap),
                      Text(
                        postType.label,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: labelSize,
                          height: 1,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
