// 汇集现有Protobuf JSON及二进制描述符，保持全部协议描述字节原样。 / Gather the existing Protobuf JSON and binary descriptors, and keep all protocol description bytes as they are.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:convert' as $convert;
import 'dart:core' as $core;
import 'dart:typed_data' as $typed_data;

@$core.Deprecated('Use attachmentChunkDescriptor instead')
const AttachmentChunk$json = {
  '1': 'AttachmentChunk',
  '2': [
    {'1': 'chunk_index', '3': 1, '4': 1, '5': 13, '10': 'chunkIndex'},
    {'1': 'cipher_byte_size', '3': 2, '4': 1, '5': 4, '10': 'cipherByteSize'},
    {'1': 'cipher_sha256', '3': 3, '4': 1, '5': 9, '10': 'cipherSha256'},
  ],
};

/// Descriptor for `AttachmentChunk`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachmentChunkDescriptor = $convert.base64Decode(
    'Cg9BdHRhY2htZW50Q2h1bmsSHwoLY2h1bmtfaW5kZXgYASABKA1SCmNodW5rSW5kZXgSKAoQY2'
    'lwaGVyX2J5dGVfc2l6ZRgCIAEoBFIOY2lwaGVyQnl0ZVNpemUSIwoNY2lwaGVyX3NoYTI1NhgD'
    'IAEoCVIMY2lwaGVyU2hhMjU2');

@$core.Deprecated('Use attachmentMetadataDescriptor instead')
const AttachmentMetadata$json = {
  '1': 'AttachmentMetadata',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
    {'1': 'sender_user_id', '3': 2, '4': 1, '5': 9, '10': 'senderUserId'},
    {
      '1': 'recipient_user_ids',
      '3': 3,
      '4': 3,
      '5': 9,
      '10': 'recipientUserIds'
    },
    {
      '1': 'chunks',
      '3': 4,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.AttachmentChunk',
      '10': 'chunks'
    },
    {'1': 'cipher_byte_size', '3': 5, '4': 1, '5': 4, '10': 'cipherByteSize'},
    {'1': 'cipher_sha256', '3': 6, '4': 1, '5': 9, '10': 'cipherSha256'},
    {'1': 'created_at_millis', '3': 7, '4': 1, '5': 4, '10': 'createdAtMillis'},
  ],
};

/// Descriptor for `AttachmentMetadata`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachmentMetadataDescriptor = $convert.base64Decode(
    'ChJBdHRhY2htZW50TWV0YWRhdGESIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobWVudE'
    'lkEiQKDnNlbmRlcl91c2VyX2lkGAIgASgJUgxzZW5kZXJVc2VySWQSLAoScmVjaXBpZW50X3Vz'
    'ZXJfaWRzGAMgAygJUhByZWNpcGllbnRVc2VySWRzEjYKBmNodW5rcxgEIAMoCzIeLmNoYXQucH'
    'JvdG9jb2wuQXR0YWNobWVudENodW5rUgZjaHVua3MSKAoQY2lwaGVyX2J5dGVfc2l6ZRgFIAEo'
    'BFIOY2lwaGVyQnl0ZVNpemUSIwoNY2lwaGVyX3NoYTI1NhgGIAEoCVIMY2lwaGVyU2hhMjU2Ei'
    'oKEWNyZWF0ZWRfYXRfbWlsbGlzGAcgASgEUg9jcmVhdGVkQXRNaWxsaXM=');

@$core.Deprecated('Use basicPayloadDescriptor instead')
const BasicPayload$json = {
  '1': 'BasicPayload',
  '2': [
    {
      '1': 'text',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.TextContent',
      '9': 0,
      '10': 'text'
    },
    {
      '1': 'emoji',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.EmojiContent',
      '9': 0,
      '10': 'emoji'
    },
    {
      '1': 'sticker',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.StickerContent',
      '9': 0,
      '10': 'sticker'
    },
    {
      '1': 'transfer',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.TransferContent',
      '9': 0,
      '10': 'transfer'
    },
  ],
  '8': [
    {'1': 'content'},
  ],
};

/// Descriptor for `BasicPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List basicPayloadDescriptor = $convert.base64Decode(
    'CgxCYXNpY1BheWxvYWQSMAoEdGV4dBgBIAEoCzIaLmNoYXQucHJvdG9jb2wuVGV4dENvbnRlbn'
    'RIAFIEdGV4dBIzCgVlbW9qaRgCIAEoCzIbLmNoYXQucHJvdG9jb2wuRW1vamlDb250ZW50SABS'
    'BWVtb2ppEjkKB3N0aWNrZXIYAyABKAsyHS5jaGF0LnByb3RvY29sLlN0aWNrZXJDb250ZW50SA'
    'BSB3N0aWNrZXISPAoIdHJhbnNmZXIYBCABKAsyHi5jaGF0LnByb3RvY29sLlRyYW5zZmVyQ29u'
    'dGVudEgAUgh0cmFuc2ZlckIJCgdjb250ZW50');

@$core.Deprecated('Use textContentDescriptor instead')
const TextContent$json = {
  '1': 'TextContent',
  '2': [
    {'1': 'value', '3': 1, '4': 1, '5': 9, '10': 'value'},
  ],
};

/// Descriptor for `TextContent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List textContentDescriptor =
    $convert.base64Decode('CgtUZXh0Q29udGVudBIUCgV2YWx1ZRgBIAEoCVIFdmFsdWU=');

@$core.Deprecated('Use emojiContentDescriptor instead')
const EmojiContent$json = {
  '1': 'EmojiContent',
  '2': [
    {'1': 'value', '3': 1, '4': 1, '5': 9, '10': 'value'},
  ],
};

/// Descriptor for `EmojiContent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List emojiContentDescriptor =
    $convert.base64Decode('CgxFbW9qaUNvbnRlbnQSFAoFdmFsdWUYASABKAlSBXZhbHVl');

@$core.Deprecated('Use stickerContentDescriptor instead')
const StickerContent$json = {
  '1': 'StickerContent',
  '2': [
    {'1': 'pack_id', '3': 1, '4': 1, '5': 9, '10': 'packId'},
    {'1': 'sticker_id', '3': 2, '4': 1, '5': 9, '10': 'stickerId'},
  ],
};

/// Descriptor for `StickerContent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List stickerContentDescriptor = $convert.base64Decode(
    'Cg5TdGlja2VyQ29udGVudBIXCgdwYWNrX2lkGAEgASgJUgZwYWNrSWQSHQoKc3RpY2tlcl9pZB'
    'gCIAEoCVIJc3RpY2tlcklk');

@$core.Deprecated('Use transferContentDescriptor instead')
const TransferContent$json = {
  '1': 'TransferContent',
  '2': [
    {'1': 'genesis_hash', '3': 1, '4': 1, '5': 9, '10': 'genesisHash'},
    {'1': 'tx_hash', '3': 2, '4': 1, '5': 9, '10': 'txHash'},
    {'1': 'payer_account', '3': 3, '4': 1, '5': 9, '10': 'payerAccount'},
    {
      '1': 'recipient_account',
      '3': 4,
      '4': 1,
      '5': 9,
      '10': 'recipientAccount'
    },
    {'1': 'amount_fen', '3': 5, '4': 1, '5': 9, '10': 'amountFen'},
  ],
};

/// Descriptor for `TransferContent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List transferContentDescriptor = $convert.base64Decode(
    'Cg9UcmFuc2ZlckNvbnRlbnQSIQoMZ2VuZXNpc19oYXNoGAEgASgJUgtnZW5lc2lzSGFzaBIXCg'
    'd0eF9oYXNoGAIgASgJUgZ0eEhhc2gSIwoNcGF5ZXJfYWNjb3VudBgDIAEoCVIMcGF5ZXJBY2Nv'
    'dW50EisKEXJlY2lwaWVudF9hY2NvdW50GAQgASgJUhByZWNpcGllbnRBY2NvdW50Eh0KCmFtb3'
    'VudF9mZW4YBSABKAlSCWFtb3VudEZlbg==');

@$core.Deprecated('Use chatFrameDescriptor instead')
const ChatFrame$json = {
  '1': 'ChatFrame',
  '2': [
    {
      '1': 'resource_usage',
      '3': 50,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.ResourceUsage',
      '10': 'resourceUsage'
    },
    {
      '1': 'ready',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Ready',
      '9': 0,
      '10': 'ready'
    },
    {
      '1': 'failure',
      '3': 2,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Failure',
      '9': 0,
      '10': 'failure'
    },
    {
      '1': 'success',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Success',
      '9': 0,
      '10': 'success'
    },
    {
      '1': 'ping',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Ping',
      '9': 0,
      '10': 'ping'
    },
    {
      '1': 'pong',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Pong',
      '9': 0,
      '10': 'pong'
    },
    {
      '1': 'publish_key_package',
      '3': 10,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.PublishKeyPackage',
      '9': 0,
      '10': 'publishKeyPackage'
    },
    {
      '1': 'resolve_key_packages',
      '3': 11,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.ResolveKeyPackages',
      '9': 0,
      '10': 'resolveKeyPackages'
    },
    {
      '1': 'key_package_batch',
      '3': 12,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.KeyPackageBatch',
      '9': 0,
      '10': 'keyPackageBatch'
    },
    {
      '1': 'send_message',
      '3': 20,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.SendMessage',
      '9': 0,
      '10': 'sendMessage'
    },
    {
      '1': 'sync_messages',
      '3': 21,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.SyncMessages',
      '9': 0,
      '10': 'syncMessages'
    },
    {
      '1': 'message_batch',
      '3': 22,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MessageBatch',
      '9': 0,
      '10': 'messageBatch'
    },
    {
      '1': 'acknowledge_messages',
      '3': 23,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.AcknowledgeMessages',
      '9': 0,
      '10': 'acknowledgeMessages'
    },
    {
      '1': 'message_available',
      '3': 24,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MessageAvailable',
      '9': 0,
      '10': 'messageAvailable'
    },
    {
      '1': 'resolve_group',
      '3': 25,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.ResolveGroup',
      '9': 0,
      '10': 'resolveGroup'
    },
    {
      '1': 'group_binding',
      '3': 26,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.GroupBinding',
      '9': 0,
      '10': 'groupBinding'
    },
    {
      '1': 'submit_commit',
      '3': 27,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.SubmitCommit',
      '9': 0,
      '10': 'submitCommit'
    },
    {
      '1': 'begin_attachment',
      '3': 30,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.BeginAttachment',
      '9': 0,
      '10': 'beginAttachment'
    },
    {
      '1': 'complete_attachment',
      '3': 31,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.CompleteAttachment',
      '9': 0,
      '10': 'completeAttachment'
    },
    {
      '1': 'attachment_ready',
      '3': 32,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.AttachmentReady',
      '9': 0,
      '10': 'attachmentReady'
    },
    {
      '1': 'acknowledge_attachment',
      '3': 33,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.AcknowledgeAttachment',
      '9': 0,
      '10': 'acknowledgeAttachment'
    },
    {
      '1': 'abort_attachment',
      '3': 34,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.AbortAttachment',
      '9': 0,
      '10': 'abortAttachment'
    },
    {
      '1': 'register_push',
      '3': 40,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.RegisterPush',
      '9': 0,
      '10': 'registerPush'
    },
    {
      '1': 'remove_push',
      '3': 41,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.RemovePush',
      '9': 0,
      '10': 'removePush'
    },
  ],
  '8': [
    {'1': 'body'},
  ],
};

/// Descriptor for `ChatFrame`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chatFrameDescriptor = $convert.base64Decode(
    'CglDaGF0RnJhbWUSQwoOcmVzb3VyY2VfdXNhZ2UYMiABKAsyHC5jaGF0LnByb3RvY29sLlJlc2'
    '91cmNlVXNhZ2VSDXJlc291cmNlVXNhZ2USLAoFcmVhZHkYASABKAsyFC5jaGF0LnByb3RvY29s'
    'LlJlYWR5SABSBXJlYWR5EjIKB2ZhaWx1cmUYAiABKAsyFi5jaGF0LnByb3RvY29sLkZhaWx1cm'
    'VIAFIHZmFpbHVyZRIyCgdzdWNjZXNzGAMgASgLMhYuY2hhdC5wcm90b2NvbC5TdWNjZXNzSABS'
    'B3N1Y2Nlc3MSKQoEcGluZxgEIAEoCzITLmNoYXQucHJvdG9jb2wuUGluZ0gAUgRwaW5nEikKBH'
    'BvbmcYBSABKAsyEy5jaGF0LnByb3RvY29sLlBvbmdIAFIEcG9uZxJSChNwdWJsaXNoX2tleV9w'
    'YWNrYWdlGAogASgLMiAuY2hhdC5wcm90b2NvbC5QdWJsaXNoS2V5UGFja2FnZUgAUhFwdWJsaX'
    'NoS2V5UGFja2FnZRJVChRyZXNvbHZlX2tleV9wYWNrYWdlcxgLIAEoCzIhLmNoYXQucHJvdG9j'
    'b2wuUmVzb2x2ZUtleVBhY2thZ2VzSABSEnJlc29sdmVLZXlQYWNrYWdlcxJMChFrZXlfcGFja2'
    'FnZV9iYXRjaBgMIAEoCzIeLmNoYXQucHJvdG9jb2wuS2V5UGFja2FnZUJhdGNoSABSD2tleVBh'
    'Y2thZ2VCYXRjaBI/CgxzZW5kX21lc3NhZ2UYFCABKAsyGi5jaGF0LnByb3RvY29sLlNlbmRNZX'
    'NzYWdlSABSC3NlbmRNZXNzYWdlEkIKDXN5bmNfbWVzc2FnZXMYFSABKAsyGy5jaGF0LnByb3Rv'
    'Y29sLlN5bmNNZXNzYWdlc0gAUgxzeW5jTWVzc2FnZXMSQgoNbWVzc2FnZV9iYXRjaBgWIAEoCz'
    'IbLmNoYXQucHJvdG9jb2wuTWVzc2FnZUJhdGNoSABSDG1lc3NhZ2VCYXRjaBJXChRhY2tub3ds'
    'ZWRnZV9tZXNzYWdlcxgXIAEoCzIiLmNoYXQucHJvdG9jb2wuQWNrbm93bGVkZ2VNZXNzYWdlc0'
    'gAUhNhY2tub3dsZWRnZU1lc3NhZ2VzEk4KEW1lc3NhZ2VfYXZhaWxhYmxlGBggASgLMh8uY2hh'
    'dC5wcm90b2NvbC5NZXNzYWdlQXZhaWxhYmxlSABSEG1lc3NhZ2VBdmFpbGFibGUSQgoNcmVzb2'
    'x2ZV9ncm91cBgZIAEoCzIbLmNoYXQucHJvdG9jb2wuUmVzb2x2ZUdyb3VwSABSDHJlc29sdmVH'
    'cm91cBJCCg1ncm91cF9iaW5kaW5nGBogASgLMhsuY2hhdC5wcm90b2NvbC5Hcm91cEJpbmRpbm'
    'dIAFIMZ3JvdXBCaW5kaW5nEkIKDXN1Ym1pdF9jb21taXQYGyABKAsyGy5jaGF0LnByb3RvY29s'
    'LlN1Ym1pdENvbW1pdEgAUgxzdWJtaXRDb21taXQSSwoQYmVnaW5fYXR0YWNobWVudBgeIAEoCz'
    'IeLmNoYXQucHJvdG9jb2wuQmVnaW5BdHRhY2htZW50SABSD2JlZ2luQXR0YWNobWVudBJUChNj'
    'b21wbGV0ZV9hdHRhY2htZW50GB8gASgLMiEuY2hhdC5wcm90b2NvbC5Db21wbGV0ZUF0dGFjaG'
    '1lbnRIAFISY29tcGxldGVBdHRhY2htZW50EksKEGF0dGFjaG1lbnRfcmVhZHkYICABKAsyHi5j'
    'aGF0LnByb3RvY29sLkF0dGFjaG1lbnRSZWFkeUgAUg9hdHRhY2htZW50UmVhZHkSXQoWYWNrbm'
    '93bGVkZ2VfYXR0YWNobWVudBghIAEoCzIkLmNoYXQucHJvdG9jb2wuQWNrbm93bGVkZ2VBdHRh'
    'Y2htZW50SABSFWFja25vd2xlZGdlQXR0YWNobWVudBJLChBhYm9ydF9hdHRhY2htZW50GCIgAS'
    'gLMh4uY2hhdC5wcm90b2NvbC5BYm9ydEF0dGFjaG1lbnRIAFIPYWJvcnRBdHRhY2htZW50EkIK'
    'DXJlZ2lzdGVyX3B1c2gYKCABKAsyGy5jaGF0LnByb3RvY29sLlJlZ2lzdGVyUHVzaEgAUgxyZW'
    'dpc3RlclB1c2gSPAoLcmVtb3ZlX3B1c2gYKSABKAsyGS5jaGF0LnByb3RvY29sLlJlbW92ZVB1'
    'c2hIAFIKcmVtb3ZlUHVzaEIGCgRib2R5');

@$core.Deprecated('Use resourceUsageDescriptor instead')
const ResourceUsage$json = {
  '1': 'ResourceUsage',
  '2': [
    {'1': 'user_id', '3': 1, '4': 1, '5': 9, '10': 'userId'},
    {'1': 'device_id', '3': 2, '4': 1, '5': 9, '10': 'deviceId'},
    {'1': 'account_id', '3': 3, '4': 1, '5': 9, '10': 'accountId'},
    {'1': 'binding_revision', '3': 4, '4': 1, '5': 4, '10': 'bindingRevision'},
    {
      '1': 'server_time_millis',
      '3': 5,
      '4': 1,
      '5': 4,
      '10': 'serverTimeMillis'
    },
    {
      '1': 'counters',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.ResourceCounter',
      '10': 'counters'
    },
  ],
};

/// Descriptor for `ResourceUsage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List resourceUsageDescriptor = $convert.base64Decode(
    'Cg1SZXNvdXJjZVVzYWdlEhcKB3VzZXJfaWQYASABKAlSBnVzZXJJZBIbCglkZXZpY2VfaWQYAi'
    'ABKAlSCGRldmljZUlkEh0KCmFjY291bnRfaWQYAyABKAlSCWFjY291bnRJZBIpChBiaW5kaW5n'
    'X3JldmlzaW9uGAQgASgEUg9iaW5kaW5nUmV2aXNpb24SLAoSc2VydmVyX3RpbWVfbWlsbGlzGA'
    'UgASgEUhBzZXJ2ZXJUaW1lTWlsbGlzEjoKCGNvdW50ZXJzGAYgAygLMh4uY2hhdC5wcm90b2Nv'
    'bC5SZXNvdXJjZUNvdW50ZXJSCGNvdW50ZXJz');

@$core.Deprecated('Use resourceCounterDescriptor instead')
const ResourceCounter$json = {
  '1': 'ResourceCounter',
  '2': [
    {'1': 'metric', '3': 1, '4': 1, '5': 9, '10': 'metric'},
    {
      '1': 'window_start_millis',
      '3': 2,
      '4': 1,
      '5': 4,
      '10': 'windowStartMillis'
    },
    {'1': 'charged', '3': 3, '4': 1, '5': 4, '10': 'charged'},
    {'1': 'used', '3': 4, '4': 1, '5': 4, '10': 'used'},
    {'1': 'limit', '3': 5, '4': 1, '5': 4, '9': 0, '10': 'limit', '17': true},
  ],
  '8': [
    {'1': '_limit'},
  ],
};

/// Descriptor for `ResourceCounter`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List resourceCounterDescriptor = $convert.base64Decode(
    'Cg9SZXNvdXJjZUNvdW50ZXISFgoGbWV0cmljGAEgASgJUgZtZXRyaWMSLgoTd2luZG93X3N0YX'
    'J0X21pbGxpcxgCIAEoBFIRd2luZG93U3RhcnRNaWxsaXMSGAoHY2hhcmdlZBgDIAEoBFIHY2hh'
    'cmdlZBISCgR1c2VkGAQgASgEUgR1c2VkEhkKBWxpbWl0GAUgASgESABSBWxpbWl0iAEBQggKBl'
    '9saW1pdA==');

@$core.Deprecated('Use readyDescriptor instead')
const Ready$json = {
  '1': 'Ready',
  '2': [
    {
      '1': 'server_time_millis',
      '3': 1,
      '4': 1,
      '5': 4,
      '10': 'serverTimeMillis'
    },
  ],
};

/// Descriptor for `Ready`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List readyDescriptor = $convert.base64Decode(
    'CgVSZWFkeRIsChJzZXJ2ZXJfdGltZV9taWxsaXMYASABKARSEHNlcnZlclRpbWVNaWxsaXM=');

@$core.Deprecated('Use failureDescriptor instead')
const Failure$json = {
  '1': 'Failure',
  '2': [
    {'1': 'code', '3': 1, '4': 1, '5': 9, '10': 'code'},
    {'1': 'message', '3': 2, '4': 1, '5': 9, '10': 'message'},
  ],
};

/// Descriptor for `Failure`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List failureDescriptor = $convert.base64Decode(
    'CgdGYWlsdXJlEhIKBGNvZGUYASABKAlSBGNvZGUSGAoHbWVzc2FnZRgCIAEoCVIHbWVzc2FnZQ'
    '==');

@$core.Deprecated('Use successDescriptor instead')
const Success$json = {
  '1': 'Success',
  '2': [
    {'1': 'kind', '3': 1, '4': 1, '5': 9, '10': 'kind'},
    {'1': 'ids', '3': 2, '4': 3, '5': 9, '10': 'ids'},
  ],
};

/// Descriptor for `Success`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List successDescriptor = $convert.base64Decode(
    'CgdTdWNjZXNzEhIKBGtpbmQYASABKAlSBGtpbmQSEAoDaWRzGAIgAygJUgNpZHM=');

@$core.Deprecated('Use pingDescriptor instead')
const Ping$json = {
  '1': 'Ping',
  '2': [
    {'1': 'sent_at_millis', '3': 1, '4': 1, '5': 4, '10': 'sentAtMillis'},
  ],
};

/// Descriptor for `Ping`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List pingDescriptor = $convert.base64Decode(
    'CgRQaW5nEiQKDnNlbnRfYXRfbWlsbGlzGAEgASgEUgxzZW50QXRNaWxsaXM=');

@$core.Deprecated('Use pongDescriptor instead')
const Pong$json = {
  '1': 'Pong',
  '2': [
    {'1': 'sent_at_millis', '3': 1, '4': 1, '5': 4, '10': 'sentAtMillis'},
    {
      '1': 'server_time_millis',
      '3': 2,
      '4': 1,
      '5': 4,
      '10': 'serverTimeMillis'
    },
  ],
};

/// Descriptor for `Pong`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List pongDescriptor = $convert.base64Decode(
    'CgRQb25nEiQKDnNlbnRfYXRfbWlsbGlzGAEgASgEUgxzZW50QXRNaWxsaXMSLAoSc2VydmVyX3'
    'RpbWVfbWlsbGlzGAIgASgEUhBzZXJ2ZXJUaW1lTWlsbGlz');

@$core.Deprecated('Use keyPackageDescriptor instead')
const KeyPackage$json = {
  '1': 'KeyPackage',
  '2': [
    {'1': 'user_id', '3': 1, '4': 1, '5': 9, '10': 'userId'},
    {'1': 'device_id', '3': 2, '4': 1, '5': 9, '10': 'deviceId'},
    {'1': 'key_package_ref', '3': 3, '4': 1, '5': 9, '10': 'keyPackageRef'},
    {'1': 'key_package', '3': 4, '4': 1, '5': 12, '10': 'keyPackage'},
    {'1': 'cipher_suite', '3': 5, '4': 1, '5': 9, '10': 'cipherSuite'},
    {'1': 'not_before', '3': 6, '4': 1, '5': 4, '10': 'notBefore'},
    {'1': 'not_after', '3': 7, '4': 1, '5': 4, '10': 'notAfter'},
    {'1': 'last_resort', '3': 8, '4': 1, '5': 8, '10': 'lastResort'},
  ],
};

/// Descriptor for `KeyPackage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List keyPackageDescriptor = $convert.base64Decode(
    'CgpLZXlQYWNrYWdlEhcKB3VzZXJfaWQYASABKAlSBnVzZXJJZBIbCglkZXZpY2VfaWQYAiABKA'
    'lSCGRldmljZUlkEiYKD2tleV9wYWNrYWdlX3JlZhgDIAEoCVINa2V5UGFja2FnZVJlZhIfCgtr'
    'ZXlfcGFja2FnZRgEIAEoDFIKa2V5UGFja2FnZRIhCgxjaXBoZXJfc3VpdGUYBSABKAlSC2NpcG'
    'hlclN1aXRlEh0KCm5vdF9iZWZvcmUYBiABKARSCW5vdEJlZm9yZRIbCglub3RfYWZ0ZXIYByAB'
    'KARSCG5vdEFmdGVyEh8KC2xhc3RfcmVzb3J0GAggASgIUgpsYXN0UmVzb3J0');

@$core.Deprecated('Use publishKeyPackageDescriptor instead')
const PublishKeyPackage$json = {
  '1': 'PublishKeyPackage',
  '2': [
    {
      '1': 'key_package',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.KeyPackage',
      '10': 'keyPackage'
    },
  ],
};

/// Descriptor for `PublishKeyPackage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List publishKeyPackageDescriptor = $convert.base64Decode(
    'ChFQdWJsaXNoS2V5UGFja2FnZRI6CgtrZXlfcGFja2FnZRgBIAEoCzIZLmNoYXQucHJvdG9jb2'
    'wuS2V5UGFja2FnZVIKa2V5UGFja2FnZQ==');

@$core.Deprecated('Use resolveKeyPackagesDescriptor instead')
const ResolveKeyPackages$json = {
  '1': 'ResolveKeyPackages',
  '2': [
    {'1': 'user_id', '3': 1, '4': 1, '5': 9, '10': 'userId'},
    {'1': 'device_id', '3': 2, '4': 1, '5': 9, '10': 'deviceId'},
    {'1': 'limit', '3': 3, '4': 1, '5': 13, '10': 'limit'},
  ],
};

/// Descriptor for `ResolveKeyPackages`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List resolveKeyPackagesDescriptor = $convert.base64Decode(
    'ChJSZXNvbHZlS2V5UGFja2FnZXMSFwoHdXNlcl9pZBgBIAEoCVIGdXNlcklkEhsKCWRldmljZV'
    '9pZBgCIAEoCVIIZGV2aWNlSWQSFAoFbGltaXQYAyABKA1SBWxpbWl0');

@$core.Deprecated('Use keyPackageBatchDescriptor instead')
const KeyPackageBatch$json = {
  '1': 'KeyPackageBatch',
  '2': [
    {
      '1': 'key_packages',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.KeyPackage',
      '10': 'keyPackages'
    },
  ],
};

/// Descriptor for `KeyPackageBatch`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List keyPackageBatchDescriptor = $convert.base64Decode(
    'Cg9LZXlQYWNrYWdlQmF0Y2gSPAoMa2V5X3BhY2thZ2VzGAEgAygLMhkuY2hhdC5wcm90b2NvbC'
    '5LZXlQYWNrYWdlUgtrZXlQYWNrYWdlcw==');

@$core.Deprecated('Use sendMessageDescriptor instead')
const SendMessage$json = {
  '1': 'SendMessage',
  '2': [
    {
      '1': 'message',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.EncryptedMessage',
      '10': 'message'
    },
  ],
};

/// Descriptor for `SendMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List sendMessageDescriptor = $convert.base64Decode(
    'CgtTZW5kTWVzc2FnZRI5CgdtZXNzYWdlGAEgASgLMh8uY2hhdC5wcm90b2NvbC5FbmNyeXB0ZW'
    'RNZXNzYWdlUgdtZXNzYWdl');

@$core.Deprecated('Use syncMessagesDescriptor instead')
const SyncMessages$json = {
  '1': 'SyncMessages',
  '2': [
    {'1': 'limit', '3': 1, '4': 1, '5': 13, '10': 'limit'},
    {'1': 'cursor', '3': 2, '4': 1, '5': 9, '10': 'cursor'},
  ],
};

/// Descriptor for `SyncMessages`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List syncMessagesDescriptor = $convert.base64Decode(
    'CgxTeW5jTWVzc2FnZXMSFAoFbGltaXQYASABKA1SBWxpbWl0EhYKBmN1cnNvchgCIAEoCVIGY3'
    'Vyc29y');

@$core.Deprecated('Use messageBatchDescriptor instead')
const MessageBatch$json = {
  '1': 'MessageBatch',
  '2': [
    {
      '1': 'messages',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.EncryptedMessage',
      '10': 'messages'
    },
    {'1': 'next_cursor', '3': 2, '4': 1, '5': 9, '10': 'nextCursor'},
  ],
};

/// Descriptor for `MessageBatch`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List messageBatchDescriptor = $convert.base64Decode(
    'CgxNZXNzYWdlQmF0Y2gSOwoIbWVzc2FnZXMYASADKAsyHy5jaGF0LnByb3RvY29sLkVuY3J5cH'
    'RlZE1lc3NhZ2VSCG1lc3NhZ2VzEh8KC25leHRfY3Vyc29yGAIgASgJUgpuZXh0Q3Vyc29y');

@$core.Deprecated('Use acknowledgeMessagesDescriptor instead')
const AcknowledgeMessages$json = {
  '1': 'AcknowledgeMessages',
  '2': [
    {'1': 'message_ids', '3': 1, '4': 3, '5': 9, '10': 'messageIds'},
  ],
};

/// Descriptor for `AcknowledgeMessages`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List acknowledgeMessagesDescriptor = $convert.base64Decode(
    'ChNBY2tub3dsZWRnZU1lc3NhZ2VzEh8KC21lc3NhZ2VfaWRzGAEgAygJUgptZXNzYWdlSWRz');

@$core.Deprecated('Use messageAvailableDescriptor instead')
const MessageAvailable$json = {
  '1': 'MessageAvailable',
  '2': [
    {
      '1': 'message',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.EncryptedMessage',
      '10': 'message'
    },
    {'1': 'expires_at_millis', '3': 5, '4': 1, '5': 4, '10': 'expiresAtMillis'},
  ],
  '9': [
    {'1': 1, '2': 2},
    {'1': 2, '2': 3},
    {'1': 3, '2': 4},
  ],
  '10': ['message_id', 'conversation_id', 'server_time_millis'],
};

/// Descriptor for `MessageAvailable`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List messageAvailableDescriptor = $convert.base64Decode(
    'ChBNZXNzYWdlQXZhaWxhYmxlEjkKB21lc3NhZ2UYBCABKAsyHy5jaGF0LnByb3RvY29sLkVuY3'
    'J5cHRlZE1lc3NhZ2VSB21lc3NhZ2USKgoRZXhwaXJlc19hdF9taWxsaXMYBSABKARSD2V4cGly'
    'ZXNBdE1pbGxpc0oECAEQAkoECAIQA0oECAMQBFIKbWVzc2FnZV9pZFIPY29udmVyc2F0aW9uX2'
    'lkUhJzZXJ2ZXJfdGltZV9taWxsaXM=');

@$core.Deprecated('Use resolveGroupDescriptor instead')
const ResolveGroup$json = {
  '1': 'ResolveGroup',
  '2': [
    {'1': 'conversation_id', '3': 1, '4': 1, '5': 9, '10': 'conversationId'},
  ],
};

/// Descriptor for `ResolveGroup`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List resolveGroupDescriptor = $convert.base64Decode(
    'CgxSZXNvbHZlR3JvdXASJwoPY29udmVyc2F0aW9uX2lkGAEgASgJUg5jb252ZXJzYXRpb25JZA'
    '==');

@$core.Deprecated('Use groupBindingDescriptor instead')
const GroupBinding$json = {
  '1': 'GroupBinding',
  '2': [
    {'1': 'conversation_id', '3': 1, '4': 1, '5': 9, '10': 'conversationId'},
    {'1': 'group_id', '3': 2, '4': 1, '5': 12, '10': 'groupId'},
  ],
};

/// Descriptor for `GroupBinding`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List groupBindingDescriptor = $convert.base64Decode(
    'CgxHcm91cEJpbmRpbmcSJwoPY29udmVyc2F0aW9uX2lkGAEgASgJUg5jb252ZXJzYXRpb25JZB'
    'IZCghncm91cF9pZBgCIAEoDFIHZ3JvdXBJZA==');

@$core.Deprecated('Use submitCommitDescriptor instead')
const SubmitCommit$json = {
  '1': 'SubmitCommit',
  '2': [
    {'1': 'conversation_id', '3': 1, '4': 1, '5': 9, '10': 'conversationId'},
    {'1': 'group_id', '3': 2, '4': 1, '5': 12, '10': 'groupId'},
    {'1': 'epoch', '3': 3, '4': 1, '5': 4, '10': 'epoch'},
    {'1': 'operation_id', '3': 4, '4': 1, '5': 9, '10': 'operationId'},
    {'1': 'commit', '3': 5, '4': 1, '5': 12, '10': 'commit'},
    {
      '1': 'messages',
      '3': 6,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.EncryptedMessage',
      '10': 'messages'
    },
  ],
};

/// Descriptor for `SubmitCommit`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List submitCommitDescriptor = $convert.base64Decode(
    'CgxTdWJtaXRDb21taXQSJwoPY29udmVyc2F0aW9uX2lkGAEgASgJUg5jb252ZXJzYXRpb25JZB'
    'IZCghncm91cF9pZBgCIAEoDFIHZ3JvdXBJZBIUCgVlcG9jaBgDIAEoBFIFZXBvY2gSIQoMb3Bl'
    'cmF0aW9uX2lkGAQgASgJUgtvcGVyYXRpb25JZBIWCgZjb21taXQYBSABKAxSBmNvbW1pdBI7Cg'
    'htZXNzYWdlcxgGIAMoCzIfLmNoYXQucHJvdG9jb2wuRW5jcnlwdGVkTWVzc2FnZVIIbWVzc2Fn'
    'ZXM=');

@$core.Deprecated('Use beginAttachmentDescriptor instead')
const BeginAttachment$json = {
  '1': 'BeginAttachment',
  '2': [
    {
      '1': 'attachment',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.AttachmentMetadata',
      '10': 'attachment'
    },
  ],
};

/// Descriptor for `BeginAttachment`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List beginAttachmentDescriptor = $convert.base64Decode(
    'Cg9CZWdpbkF0dGFjaG1lbnQSQQoKYXR0YWNobWVudBgBIAEoCzIhLmNoYXQucHJvdG9jb2wuQX'
    'R0YWNobWVudE1ldGFkYXRhUgphdHRhY2htZW50');

@$core.Deprecated('Use completeAttachmentDescriptor instead')
const CompleteAttachment$json = {
  '1': 'CompleteAttachment',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
  ],
};

/// Descriptor for `CompleteAttachment`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List completeAttachmentDescriptor = $convert.base64Decode(
    'ChJDb21wbGV0ZUF0dGFjaG1lbnQSIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobWVudE'
    'lk');

@$core.Deprecated('Use attachmentReadyDescriptor instead')
const AttachmentReady$json = {
  '1': 'AttachmentReady',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
  ],
};

/// Descriptor for `AttachmentReady`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachmentReadyDescriptor = $convert.base64Decode(
    'Cg9BdHRhY2htZW50UmVhZHkSIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobWVudElk');

@$core.Deprecated('Use acknowledgeAttachmentDescriptor instead')
const AcknowledgeAttachment$json = {
  '1': 'AcknowledgeAttachment',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
    {'1': 'owner_cid', '3': 2, '4': 1, '5': 9, '10': 'ownerCid'},
  ],
};

/// Descriptor for `AcknowledgeAttachment`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List acknowledgeAttachmentDescriptor = $convert.base64Decode(
    'ChVBY2tub3dsZWRnZUF0dGFjaG1lbnQSIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobW'
    'VudElkEhsKCW93bmVyX2NpZBgCIAEoCVIIb3duZXJDaWQ=');

@$core.Deprecated('Use abortAttachmentDescriptor instead')
const AbortAttachment$json = {
  '1': 'AbortAttachment',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
  ],
};

/// Descriptor for `AbortAttachment`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List abortAttachmentDescriptor = $convert.base64Decode(
    'Cg9BYm9ydEF0dGFjaG1lbnQSIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobWVudElk');

@$core.Deprecated('Use registerPushDescriptor instead')
const RegisterPush$json = {
  '1': 'RegisterPush',
  '2': [
    {'1': 'platform', '3': 1, '4': 1, '5': 9, '10': 'platform'},
    {'1': 'token', '3': 2, '4': 1, '5': 9, '10': 'token'},
    {'1': 'apns_env', '3': 3, '4': 1, '5': 9, '10': 'apnsEnv'},
  ],
};

/// Descriptor for `RegisterPush`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List registerPushDescriptor = $convert.base64Decode(
    'CgxSZWdpc3RlclB1c2gSGgoIcGxhdGZvcm0YASABKAlSCHBsYXRmb3JtEhQKBXRva2VuGAIgAS'
    'gJUgV0b2tlbhIZCghhcG5zX2VudhgDIAEoCVIHYXBuc0Vudg==');

@$core.Deprecated('Use removePushDescriptor instead')
const RemovePush$json = {
  '1': 'RemovePush',
  '2': [
    {'1': 'platform', '3': 1, '4': 1, '5': 9, '10': 'platform'},
  ],
};

/// Descriptor for `RemovePush`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List removePushDescriptor = $convert
    .base64Decode('CgpSZW1vdmVQdXNoEhoKCHBsYXRmb3JtGAEgASgJUghwbGF0Zm9ybQ==');

@$core.Deprecated('Use mediaDescriptorDescriptor instead')
const MediaDescriptor$json = {
  '1': 'MediaDescriptor',
  '2': [
    {'1': 'attachment_id', '3': 1, '4': 1, '5': 9, '10': 'attachmentId'},
    {'1': 'file_name', '3': 2, '4': 1, '5': 9, '10': 'fileName'},
    {'1': 'mime', '3': 3, '4': 1, '5': 9, '10': 'mime'},
    {'1': 'byte_size', '3': 4, '4': 1, '5': 4, '10': 'byteSize'},
    {'1': 'width', '3': 5, '4': 1, '5': 13, '10': 'width'},
    {'1': 'height', '3': 6, '4': 1, '5': 13, '10': 'height'},
    {'1': 'duration_ms', '3': 7, '4': 1, '5': 13, '10': 'durationMs'},
    {'1': 'blurhash', '3': 8, '4': 1, '5': 9, '10': 'blurhash'},
    {'1': 'cipher_byte_size', '3': 10, '4': 1, '5': 4, '10': 'cipherByteSize'},
    {'1': 'cipher_sha256', '3': 11, '4': 1, '5': 12, '10': 'cipherSha256'},
    {
      '1': 'attachment_group_id',
      '3': 12,
      '4': 1,
      '5': 9,
      '10': 'attachmentGroupId'
    },
    {
      '1': 'attachment_welcome',
      '3': 13,
      '4': 1,
      '5': 12,
      '10': 'attachmentWelcome'
    },
    {
      '1': 'attachment_member_identities',
      '3': 14,
      '4': 3,
      '5': 9,
      '10': 'attachmentMemberIdentities'
    },
    {'1': 'sender_identity', '3': 15, '4': 1, '5': 9, '10': 'senderIdentity'},
    {
      '1': 'attachment_chunk_count',
      '3': 16,
      '4': 1,
      '5': 13,
      '10': 'attachmentChunkCount'
    },
    {'1': 'plain_sha256', '3': 17, '4': 1, '5': 12, '10': 'plainSha256'},
    {
      '1': 'attachment_chat_epoch',
      '3': 18,
      '4': 1,
      '5': 4,
      '10': 'attachmentChatEpoch'
    },
  ],
  '9': [
    {'1': 9, '2': 10},
  ],
};

/// Descriptor for `MediaDescriptor`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List mediaDescriptorDescriptor = $convert.base64Decode(
    'Cg9NZWRpYURlc2NyaXB0b3ISIwoNYXR0YWNobWVudF9pZBgBIAEoCVIMYXR0YWNobWVudElkEh'
    'sKCWZpbGVfbmFtZRgCIAEoCVIIZmlsZU5hbWUSEgoEbWltZRgDIAEoCVIEbWltZRIbCglieXRl'
    'X3NpemUYBCABKARSCGJ5dGVTaXplEhQKBXdpZHRoGAUgASgNUgV3aWR0aBIWCgZoZWlnaHQYBi'
    'ABKA1SBmhlaWdodBIfCgtkdXJhdGlvbl9tcxgHIAEoDVIKZHVyYXRpb25NcxIaCghibHVyaGFz'
    'aBgIIAEoCVIIYmx1cmhhc2gSKAoQY2lwaGVyX2J5dGVfc2l6ZRgKIAEoBFIOY2lwaGVyQnl0ZV'
    'NpemUSIwoNY2lwaGVyX3NoYTI1NhgLIAEoDFIMY2lwaGVyU2hhMjU2Ei4KE2F0dGFjaG1lbnRf'
    'Z3JvdXBfaWQYDCABKAlSEWF0dGFjaG1lbnRHcm91cElkEi0KEmF0dGFjaG1lbnRfd2VsY29tZR'
    'gNIAEoDFIRYXR0YWNobWVudFdlbGNvbWUSQAocYXR0YWNobWVudF9tZW1iZXJfaWRlbnRpdGll'
    'cxgOIAMoCVIaYXR0YWNobWVudE1lbWJlcklkZW50aXRpZXMSJwoPc2VuZGVyX2lkZW50aXR5GA'
    '8gASgJUg5zZW5kZXJJZGVudGl0eRI0ChZhdHRhY2htZW50X2NodW5rX2NvdW50GBAgASgNUhRh'
    'dHRhY2htZW50Q2h1bmtDb3VudBIhCgxwbGFpbl9zaGEyNTYYESABKAxSC3BsYWluU2hhMjU2Ej'
    'IKFWF0dGFjaG1lbnRfY2hhdF9lcG9jaBgSIAEoBFITYXR0YWNobWVudENoYXRFcG9jaEoECAkQ'
    'Cg==');

@$core.Deprecated('Use mediaPayloadDescriptor instead')
const MediaPayload$json = {
  '1': 'MediaPayload',
  '2': [
    {
      '1': 'image',
      '3': 16,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MediaDescriptor',
      '9': 0,
      '10': 'image'
    },
    {
      '1': 'video',
      '3': 17,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MediaDescriptor',
      '9': 0,
      '10': 'video'
    },
    {
      '1': 'file',
      '3': 18,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MediaDescriptor',
      '9': 0,
      '10': 'file'
    },
    {
      '1': 'audio',
      '3': 19,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.MediaDescriptor',
      '9': 0,
      '10': 'audio'
    },
  ],
  '8': [
    {'1': 'content'},
  ],
};

/// Descriptor for `MediaPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List mediaPayloadDescriptor = $convert.base64Decode(
    'CgxNZWRpYVBheWxvYWQSNgoFaW1hZ2UYECABKAsyHi5jaGF0LnByb3RvY29sLk1lZGlhRGVzY3'
    'JpcHRvckgAUgVpbWFnZRI2CgV2aWRlbxgRIAEoCzIeLmNoYXQucHJvdG9jb2wuTWVkaWFEZXNj'
    'cmlwdG9ySABSBXZpZGVvEjQKBGZpbGUYEiABKAsyHi5jaGF0LnByb3RvY29sLk1lZGlhRGVzY3'
    'JpcHRvckgAUgRmaWxlEjYKBWF1ZGlvGBMgASgLMh4uY2hhdC5wcm90b2NvbC5NZWRpYURlc2Ny'
    'aXB0b3JIAFIFYXVkaW9CCQoHY29udGVudA==');

@$core.Deprecated('Use recipientDescriptor instead')
const Recipient$json = {
  '1': 'Recipient',
  '2': [
    {'1': 'user_id', '3': 1, '4': 1, '5': 9, '10': 'userId'},
    {'1': 'device_id', '3': 2, '4': 1, '5': 9, '10': 'deviceId'},
  ],
};

/// Descriptor for `Recipient`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List recipientDescriptor = $convert.base64Decode(
    'CglSZWNpcGllbnQSFwoHdXNlcl9pZBgBIAEoCVIGdXNlcklkEhsKCWRldmljZV9pZBgCIAEoCV'
    'IIZGV2aWNlSWQ=');

@$core.Deprecated('Use encryptedDeliveryDescriptor instead')
const EncryptedDelivery$json = {
  '1': 'EncryptedDelivery',
  '2': [
    {
      '1': 'recipient',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.chat.protocol.Recipient',
      '10': 'recipient'
    },
    {
      '1': 'openmls_ciphertext',
      '3': 2,
      '4': 1,
      '5': 12,
      '10': 'openmlsCiphertext'
    },
  ],
};

/// Descriptor for `EncryptedDelivery`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List encryptedDeliveryDescriptor = $convert.base64Decode(
    'ChFFbmNyeXB0ZWREZWxpdmVyeRI2CglyZWNpcGllbnQYASABKAsyGC5jaGF0LnByb3RvY29sLl'
    'JlY2lwaWVudFIJcmVjaXBpZW50Ei0KEm9wZW5tbHNfY2lwaGVydGV4dBgCIAEoDFIRb3Blbm1s'
    'c0NpcGhlcnRleHQ=');

@$core.Deprecated('Use encryptedMessageDescriptor instead')
const EncryptedMessage$json = {
  '1': 'EncryptedMessage',
  '2': [
    {'1': 'message_id', '3': 1, '4': 1, '5': 9, '10': 'messageId'},
    {'1': 'conversation_id', '3': 2, '4': 1, '5': 9, '10': 'conversationId'},
    {'1': 'sender_user_id', '3': 3, '4': 1, '5': 9, '10': 'senderUserId'},
    {'1': 'sender_device_id', '3': 4, '4': 1, '5': 9, '10': 'senderDeviceId'},
    {
      '1': 'deliveries',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.chat.protocol.EncryptedDelivery',
      '10': 'deliveries'
    },
    {'1': 'created_at_millis', '3': 6, '4': 1, '5': 4, '10': 'createdAtMillis'},
    {'1': 'group_id', '3': 7, '4': 1, '5': 12, '10': 'groupId'},
  ],
};

/// Descriptor for `EncryptedMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List encryptedMessageDescriptor = $convert.base64Decode(
    'ChBFbmNyeXB0ZWRNZXNzYWdlEh0KCm1lc3NhZ2VfaWQYASABKAlSCW1lc3NhZ2VJZBInCg9jb2'
    '52ZXJzYXRpb25faWQYAiABKAlSDmNvbnZlcnNhdGlvbklkEiQKDnNlbmRlcl91c2VyX2lkGAMg'
    'ASgJUgxzZW5kZXJVc2VySWQSKAoQc2VuZGVyX2RldmljZV9pZBgEIAEoCVIOc2VuZGVyRGV2aW'
    'NlSWQSQAoKZGVsaXZlcmllcxgFIAMoCzIgLmNoYXQucHJvdG9jb2wuRW5jcnlwdGVkRGVsaXZl'
    'cnlSCmRlbGl2ZXJpZXMSKgoRY3JlYXRlZF9hdF9taWxsaXMYBiABKARSD2NyZWF0ZWRBdE1pbG'
    'xpcxIZCghncm91cF9pZBgHIAEoDFIHZ3JvdXBJZA==');

@$core.Deprecated('Use chatRouteDescriptor instead')
const ChatRoute$json = {
  '1': 'ChatRoute',
  '2': [
    {'1': 'peer_user_id', '3': 1, '4': 1, '5': 9, '10': 'peerUserId'},
    {'1': 'device_id', '3': 2, '4': 1, '5': 9, '10': 'deviceId'},
    {'1': 'created_at_millis', '3': 3, '4': 1, '5': 4, '10': 'createdAtMillis'},
    {'1': 'expires_at_millis', '3': 4, '4': 1, '5': 4, '10': 'expiresAtMillis'},
  ],
};

/// Descriptor for `ChatRoute`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List chatRouteDescriptor = $convert.base64Decode(
    'CglDaGF0Um91dGUSIAoMcGVlcl91c2VyX2lkGAEgASgJUgpwZWVyVXNlcklkEhsKCWRldmljZV'
    '9pZBgCIAEoCVIIZGV2aWNlSWQSKgoRY3JlYXRlZF9hdF9taWxsaXMYAyABKARSD2NyZWF0ZWRB'
    'dE1pbGxpcxIqChFleHBpcmVzX2F0X21pbGxpcxgEIAEoBFIPZXhwaXJlc0F0TWlsbGlz');
