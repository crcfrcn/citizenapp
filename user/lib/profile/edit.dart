// 编辑本人公开资料、头像和背景。 / Edit my public information, avatar and background.

import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:citizen_user/profile/data.dart'
    show
        CitizenProfile,
        CitizenProfileApi,
        CitizenProfileCache,
        CitizenProfileMediaCache,
        CitizenProfileMediaSnapshot,
        ProfileAssetService,
        ProfilePresentation;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/api.dart'
    show SquareApiException, SquarePreflightException, SquareSession;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 编辑本人公开昵称、签名、头像及背景并提交资料更新。 / Edit your own nickname, signature, avatar and background and submit information updates.

/// 编辑本人公开资料：公开昵称 + 签名 + 头像 + 背景。 / Edit my public information: public nickname + signature + avatar + background.
///
/// 公开昵称唯一真源是按 `cid_number` 寻址的 `display_name`；本机钱包名只是 / The only true source of the public nickname is `display_name` addressed by `cid_number`; the name of the local wallet is only
/// 钱包标签，本页不得读取或修改它。 / Wallet label, this page is not allowed to read or modify it.
/// 头像/背景上传到 R2（不上链），保存时随 `PUT /user/profile` 提交内容哈希。 / The avatar/background is uploaded to R2 (not on the chain), and the content is submitted with `PUT /user/profile` when saving.
class CitizenProfileEditPage extends StatefulWidget {
  const CitizenProfileEditPage({
    super.key,
    required this.cidNumber,
    this.initialProfile,
    this.api,
    this.cache,
    this.sessionProvider,
    this.assetService,
    this.imagePicker,
  });

  /// 主页身份主键 cid_number（默认头像/背景的稳定派生种子，也是资料寻址主键）。 / The main key of the home page identity is cid_number (the stable derived seed of the default avatar/background, which is also the primary key of data addressing).
  final String cidNumber;
  final CitizenProfile? initialProfile;
  final CitizenProfileApi? api;
  final CitizenProfileCache? cache;
  final SquareSessionProvider? sessionProvider;
  final ProfileAssetService? assetService;
  final ImagePicker? imagePicker;

  @override
  State<CitizenProfileEditPage> createState() => _CitizenProfileEditPageState();
}

class _PendingImage {
  const _PendingImage({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

class _CitizenProfileEditPageState extends State<CitizenProfileEditPage> {
  static const int _displayNameMax = 40;
  static const int _bioMax = 160;

  // 与现有服务端一致按UTF-16计长；只校验，不截断表情或改写输入法组合区。 / Consistent with the existing server, it is calculated according to UTF-16; only verify, do not truncate the expression or rewrite the input method combination area.
  String? _bioError(String bio) =>
      bio.length > _bioMax ? '个性签名长度超过$_bioMax，请缩短后保存' : null;

  late final CitizenProfileApi _api;
  late final CitizenProfileCache _cache;
  late final SquareSessionProvider _sessionProvider;
  late final ProfileAssetService _assetService;
  late final ImagePicker _imagePicker;
  late final TextEditingController _nameController;
  late final TextEditingController _bioController;

  _PendingImage? _pendingAvatar;
  _PendingImage? _pendingBanner;
  CitizenProfileMediaSnapshot _media = const CitizenProfileMediaSnapshot();
  CitizenProfile? _savedRemotely;
  bool _saving = false;
  bool _dependenciesReady = false;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? CitizenProfileApi();
    _cache = widget.cache ?? const CitizenProfileCache();
    _assetService = widget.assetService ?? ProfileAssetService();
    _imagePicker = widget.imagePicker ?? ImagePicker();
    // 公开昵称只从资料真源预填；空资料使用稳定默认昵称，不读取本机钱包标签。 / The public nickname is only pre-filled from the real source of the data; the blank data uses a stable default nickname and does not read the local wallet label.
    _nameController = TextEditingController(
      text: widget.initialProfile?.displayName ?? '',
    );
    _bioController = TextEditingController(
      text: widget.initialProfile?.profileBio ?? '',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _dependenciesReady = true;
    _loadLocalMedia();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  Future<void> _loadLocalMedia() async {
    final profile = widget.initialProfile;
    if (profile == null) return;
    try {
      final local = await CitizenProfileMediaCache().read(profile);
      if (mounted) setState(() => _media = local);
    } catch (_) {
      /* 缺失时保持占位，编辑页不自动下载。 / When missing, keep the placeholder, and the editing page will not be downloaded automatically. */
    }
  }

  Future<void> _pickImage(bool isAvatar) async {
    try {
      final picked = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: isAvatar ? 1024 : 1920,
        maxHeight: isAvatar ? 1024 : 720,
        imageQuality: isAvatar ? 70 : 75,
      );
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      final pending = _PendingImage(
        bytes: bytes,
        contentType: _contentTypeForPath(picked.path),
      );
      setState(() {
        if (isAvatar) {
          _pendingAvatar = pending;
        } else {
          _pendingBanner = pending;
        }
      });
    } on Exception catch (error) {
      _snack('选择图片失败：$error');
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final pending = await _cache.readUpdate(widget.cidNumber);
      // 同页已持有成功回执时，只重试本地收尾；重新进入则先核对云端事实。 / If the current page already holds a successful receipt, retry local completion only; when reopening the page, first verify the cloud facts.
      if (pending?.jobState == 'confirmed' &&
          _savedRemotely != null &&
          _cache.updateMatches(pending!, _savedRemotely!)) {
        await _saveLocal();
        return;
      }
      if (pending == null) {
        final error = _bioError(_bioController.text);
        if (error != null) {
          _snack(error);
          return;
        }
      }
      final session = await _sessionProvider.ensureSession();
      if (session == null) {
        _snack('请先在「我的 → 我的钱包」创建热钱包');
        return;
      }
      if (session.cidNumber != widget.cidNumber || !session.isUsable) {
        throw StateError('资料修改身份已变化');
      }
      if (pending != null) {
        // 重启后先读取远端事实；未能证明成功时不自动重放PUT。 / After restarting, read the remote fact first; if it fails to prove success, the PUT will not be automatically replayed.
        final remote = await _api.fetchProfile(
          widget.cidNumber,
          session: session,
        );
        if (_cache.updateMatches(pending, remote)) {
          await _cache.confirmUpdate(remote);
          await _saveLocal();
          return;
        }
        if (!mounted) return;
        final resume = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(Language.of(context).uiRevertLastModification),
            content: Text(Language.of(context).uiTheRemoteDataIs),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(Language.of(context).uiContinueToSave),
              ),
            ],
          ),
        );
        if (resume != true) return;
        final request = Map<String, String>.from(
          jsonDecode(pending.requestData) as Map,
        );
        // 用户确认恢复后重传原始已规范化图片，不能假设旧R2媒体仍存在。 / After the user confirms the recovery, the original standardized picture will be retransmitted. It cannot be assumed that the old R2 media still exists.
        for (final role in ['avatar', 'banner']) {
          final hash = request['${role}_hash'];
          if (hash == null || hash.isEmpty) continue;
          final bytes = role == 'avatar'
              ? pending.avatarBytes
              : pending.bannerBytes;
          if (bytes.isEmpty) {
            throw const SquarePreflightException(
              '原图片不完整，无法恢复上次保存',
              'profile_media_missing',
            );
          }
          final asset = await _assetService.upload(
            session: session,
            uploadKind: role,
            bytes: Uint8List.fromList(bytes),
            contentType: 'image/webp',
          );
          if (asset.contentHash != hash) {
            throw const SquarePreflightException(
              '恢复图片内容与原修改不一致',
              'profile_media_mismatch',
            );
          }
        }
        final updated = await _sendUpdate(session, request);
        await _cache.confirmUpdate(updated);
        _savedRemotely = updated;
        await _saveLocal();
        return;
      }

      String? avatarHash;
      if (_pendingAvatar != null) {
        final result = await _assetService.upload(
          session: session,
          uploadKind: 'avatar',
          bytes: _pendingAvatar!.bytes,
          contentType: _pendingAvatar!.contentType,
        );
        _pendingAvatar = _PendingImage(
          bytes: result.bytes,
          contentType: 'image/webp',
        );
        avatarHash = result.contentHash;
      }

      String? bannerHash;
      if (_pendingBanner != null) {
        final result = await _assetService.upload(
          session: session,
          uploadKind: 'banner',
          bytes: _pendingBanner!.bytes,
          contentType: _pendingBanner!.contentType,
        );
        _pendingBanner = _PendingImage(
          bytes: result.bytes,
          contentType: 'image/webp',
        );
        bannerHash = result.contentHash;
      }

      final nickname = _nameController.text.trim();
      final request = <String, String>{
        'display_name': nickname,
        'profile_bio': _bioController.text.trim(),
        'avatar_hash': ?avatarHash,
        'banner_hash': ?bannerHash,
      };
      await _cache.prepareUpdate(
        widget.cidNumber,
        request: request,
        avatarBytes: _pendingAvatar?.bytes,
        bannerBytes: _pendingBanner?.bytes,
      );
      final updated = await _sendUpdate(session, request);

      // 远端成功后保留响应；本地失败时只重试本地事务，不再次上传或修改远端。 / Retain the response after remote success. If local work fails, retry only the local transaction; do not upload again or modify the remote data again.
      await _cache.confirmUpdate(updated);
      _savedRemotely = updated;
      await _saveLocal();
    } on SquarePreflightException catch (error) {
      if (mounted) {
        _snack(error.message);
      }
    } on SquareApiException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    } catch (_) {
      if (!mounted) return;
      _snack(
        _savedRemotely == null ? '保存未完成，点击保存可恢复上次修改' : '远端已保存，本机收尾未完成，点击保存可恢复',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 远端成功后的本地收尾只提交一次资料和图片，失败保持页面供重试。 / After remote success, local completion commits the profile and images only once; on failure, keep the page available for retry.
  Future<CitizenProfile> _sendUpdate(
    SquareSession session,
    Map<String, String> request,
  ) {
    // 已准备请求的恢复也执行相同校验，不把超限正文再次发送给服务端。 / The recovery that has been prepared to be requested will also perform the same verification, and the over-limit text will not be sent to the server again.
    final error = _bioError(request['profile_bio'] ?? '');
    if (error != null) {
      throw SquarePreflightException(error, 'profile_field_too_long');
    }
    return _api.updateProfile(
      session: session,
      displayName: request['display_name'],
      profileBio: request['profile_bio'],
      avatarHash: request['avatar_hash'],
      bannerHash: request['banner_hash'],
    );
  }

  Future<void> _saveLocal() async {
    final profile = await _cache.finishUpdate(widget.cidNumber);
    if (mounted) Navigator.of(context).pop(profile);
  }

  void _snack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  String _contentTypeForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  @override
  Widget build(BuildContext context) {
    final avatarKey = widget.initialProfile?.avatarKey;
    final bannerKey = widget.initialProfile?.bannerKey;
    final defaults = ProfilePresentation.forIdentityKey(widget.cidNumber);
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiEditProfile),
        centerTitle: true,
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? SizedBox(
                    width: AppLayout.scaled(context, 18),
                    height: AppLayout.scaled(context, 18),
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
      body: IgnorePointer(
        ignoring: _saving || _savedRemotely != null,
        child: ListView(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          children: [
            _AssetRow(
              label: '背景',
              width: double.infinity,
              height: AppLayout.scaled(context, 120),
              radius: AppTheme.radiusMd,
              preview: _pendingBanner?.bytes,
              imagePath: _media.bannerPath,
              userImageSet: bannerKey != null,
              fallbackAsset: defaults.bannerAsset,
              onTap: () => _pickImage(false),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            _AssetRow(
              label: '头像',
              width: AppLayout.scaled(context, 84),
              height: AppLayout.scaled(context, 84),
              radius: AppLayout.scaled(context, 16),
              preview: _pendingAvatar?.bytes,
              imagePath: _media.avatarPath,
              userImageSet: avatarKey != null,
              fallbackAsset: defaults.avatarAsset,
              onTap: () => _pickImage(true),
            ),
            SizedBox(height: AppLayout.scaled(context, 20)),
            TextField(
              controller: _nameController,
              maxLength: _displayNameMax,
              decoration: InputDecoration(
                labelText: Language.of(context).uiPublicNickname,
                hintText: Language.of(context).uiGiveYourselfAName,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _bioController,
              builder: (context, value, child) => TextField(
                controller: _bioController,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: Language.of(context).bio,
                  alignLabelWithHint: true,
                  counterText: '${value.text.length}/$_bioMax',
                  errorText: _bioError(value.text),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssetRow extends StatelessWidget {
  const _AssetRow({
    required this.label,
    required this.width,
    required this.height,
    required this.radius,
    required this.preview,
    required this.imagePath,
    required this.userImageSet,
    required this.fallbackAsset,
    required this.onTap,
  });

  final String label;
  final double width;
  final double height;
  final double radius;
  final Uint8List? preview;
  final String? imagePath;
  final bool userImageSet;
  final String fallbackAsset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 15),
            color: AppTheme.textPrimary,
          ),
        ),
        const Spacer(),
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Container(
            width: width == double.infinity ? 200 : width,
            height: height,
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: AppTheme.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: _buildContent(context),
          ),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    final bytes = preview;
    if (bytes != null) {
      return Image.memory(bytes, fit: BoxFit.cover);
    }
    final path = imagePath;
    if (path != null && File(path).existsSync()) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            Center(child: Text(Language.of(context).couldNotReadThe74)),
      );
    }
    if (userImageSet) {
      return Center(child: Text(Language.of(context).theImageHasNot));
    }
    return _fallback();
  }

  Widget _fallback() {
    return Image.asset(fallbackAsset, fit: BoxFit.cover);
  }
}
