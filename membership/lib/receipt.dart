// 会员结算共用的 Protobuf 用量回执与计数声明。

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;
import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

/// 中性App计量回执；不包含会员、价格或数据库模型。 / Neutral App measurement receipt; does not include membership, price or database model.
class ResourceUsage extends $pb.GeneratedMessage {
  factory ResourceUsage({
    $core.String? userId,
    $core.String? deviceId,
    $core.String? accountId,
    $fixnum.Int64? bindingRevision,
    $fixnum.Int64? serverTimeMillis,
    $core.Iterable<ResourceCounter>? counters,
  }) {
    final result = create();
    if (userId != null) result.userId = userId;
    if (deviceId != null) result.deviceId = deviceId;
    if (accountId != null) result.accountId = accountId;
    if (bindingRevision != null) result.bindingRevision = bindingRevision;
    if (serverTimeMillis != null) result.serverTimeMillis = serverTimeMillis;
    if (counters != null) result.counters.addAll(counters);
    return result;
  }

  ResourceUsage._();

  factory ResourceUsage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ResourceUsage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ResourceUsage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'userId')
    ..aOS(2, _omitFieldNames ? '' : 'deviceId')
    ..aOS(3, _omitFieldNames ? '' : 'accountId')
    ..a<$fixnum.Int64>(
        4, _omitFieldNames ? '' : 'bindingRevision', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(
        5, _omitFieldNames ? '' : 'serverTimeMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..pPM<ResourceCounter>(6, _omitFieldNames ? '' : 'counters',
        subBuilder: ResourceCounter.create)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResourceUsage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResourceUsage copyWith(void Function(ResourceUsage) updates) =>
      super.copyWith((message) => updates(message as ResourceUsage))
          as ResourceUsage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ResourceUsage create() => ResourceUsage._();
  @$core.override
  ResourceUsage createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ResourceUsage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ResourceUsage>(create);
  static ResourceUsage? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get userId => $_getSZ(0);
  @$pb.TagNumber(1)
  set userId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasUserId() => $_has(0);
  @$pb.TagNumber(1)
  void clearUserId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get deviceId => $_getSZ(1);
  @$pb.TagNumber(2)
  set deviceId($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasDeviceId() => $_has(1);
  @$pb.TagNumber(2)
  void clearDeviceId() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get accountId => $_getSZ(2);
  @$pb.TagNumber(3)
  set accountId($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasAccountId() => $_has(2);
  @$pb.TagNumber(3)
  void clearAccountId() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get bindingRevision => $_getI64(3);
  @$pb.TagNumber(4)
  set bindingRevision($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasBindingRevision() => $_has(3);
  @$pb.TagNumber(4)
  void clearBindingRevision() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get serverTimeMillis => $_getI64(4);
  @$pb.TagNumber(5)
  set serverTimeMillis($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasServerTimeMillis() => $_has(4);
  @$pb.TagNumber(5)
  void clearServerTimeMillis() => $_clearField(5);

  @$pb.TagNumber(6)
  $pb.PbList<ResourceCounter> get counters => $_getList(5);
}

class ResourceCounter extends $pb.GeneratedMessage {
  factory ResourceCounter({
    $core.String? metric,
    $fixnum.Int64? windowStartMillis,
    $fixnum.Int64? charged,
    $fixnum.Int64? used,
    $fixnum.Int64? limit,
  }) {
    final result = create();
    if (metric != null) result.metric = metric;
    if (windowStartMillis != null) result.windowStartMillis = windowStartMillis;
    if (charged != null) result.charged = charged;
    if (used != null) result.used = used;
    if (limit != null) result.limit = limit;
    return result;
  }

  ResourceCounter._();

  factory ResourceCounter.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromBuffer(data, registry);
  factory ResourceCounter.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      create()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ResourceCounter',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'chat.protocol'),
      createEmptyInstance: create)
    ..aOS(1, _omitFieldNames ? '' : 'metric')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'windowStartMillis', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'charged', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(4, _omitFieldNames ? '' : 'used', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..a<$fixnum.Int64>(5, _omitFieldNames ? '' : 'limit', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResourceCounter clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ResourceCounter copyWith(void Function(ResourceCounter) updates) =>
      super.copyWith((message) => updates(message as ResourceCounter))
          as ResourceCounter;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  static ResourceCounter create() => ResourceCounter._();
  @$core.override
  ResourceCounter createEmptyInstance() => create();
  @$core.pragma('dart2js:noInline')
  static ResourceCounter getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ResourceCounter>(create);
  static ResourceCounter? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get metric => $_getSZ(0);
  @$pb.TagNumber(1)
  set metric($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasMetric() => $_has(0);
  @$pb.TagNumber(1)
  void clearMetric() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get windowStartMillis => $_getI64(1);
  @$pb.TagNumber(2)
  set windowStartMillis($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWindowStartMillis() => $_has(1);
  @$pb.TagNumber(2)
  void clearWindowStartMillis() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get charged => $_getI64(2);
  @$pb.TagNumber(3)
  set charged($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCharged() => $_has(2);
  @$pb.TagNumber(3)
  void clearCharged() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get used => $_getI64(3);
  @$pb.TagNumber(4)
  set used($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasUsed() => $_has(3);
  @$pb.TagNumber(4)
  void clearUsed() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get limit => $_getI64(4);
  @$pb.TagNumber(5)
  set limit($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasLimit() => $_has(4);
  @$pb.TagNumber(5)
  void clearLimit() => $_clearField(5);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
