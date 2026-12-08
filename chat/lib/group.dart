part of 'chat.dart';

// 展示创建群与管理群页面，保留原导航合同。 / Display the page of creating groups and managing groups, and keep the original navigation contract.

// 选择聊天联系人并返回确定目标，由原入口复核身份后创建会话。 / Select the chat contact and return to determine the target. After reviewing the identity from the original entrance, create a session.

/// 只传回已确定的聊天目标；原导航入口负责身份复核及打开会话。 / Only send back the determined chat target; the original navigation entrance is responsible for identity review and opening the session.
typedef ChatCreateResult = ({
  String targetId,
  String title,
  bool isGroup,
  ChatOwner owner,
});

class ChatCreatePage extends StatefulWidget {
  const ChatCreatePage({super.key, this.runtime, this.contactService});

  final ChatRuntime? runtime;
  final UserContactService? contactService;

  @override
  State<ChatCreatePage> createState() => _ChatCreatePageState();
}

class _ChatCreatePageState extends State<ChatCreatePage> {
  final TextEditingController _nameController = TextEditingController();
  List<UserContact> _selected = const [];
  ChatOwner? _owner;
  bool _ownerInitialized = false;
  bool _ownerLoading = false;
  bool _ownerInvalid = false;
  Listenable? _ownerRevision;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ownerInitialized) return;
    _ownerInitialized = true;
    _ownerRevision = context.read<AccountSecurityService?>()?.revision;
    _ownerRevision?.addListener(_invalidateOwner);
    unawaited(_captureOwner());
  }

  Future<void> _captureOwner() async {
    if (_ownerLoading || _ownerInvalid || !mounted) return;
    _ownerLoading = true;
    try {
      final owner = _chatOwner(
        await context.read<CurrentUserContext>().resolve(),
      );
      if (mounted && !_ownerInvalid) {
        setState(() {
          _owner = owner;
          _error = null;
        });
      }
    } on Object catch (error) {
      if (mounted && !_ownerInvalid) {
        setState(() => _error = chatUserErrorMessage(error));
      }
    } finally {
      _ownerLoading = false;
    }
  }

  void _invalidateOwner() {
    if (_ownerInvalid) return;
    _ownerInvalid = true;
    // 先同步禁用提交；移除旧选择页延到帧末，不能误弹出其上的其它页面。 / Synchronously disable submission first; remove the old selection page to the end of the frame, and do not accidentally pop up other pages on it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  Future<bool> _sameOwner(ChatOwner owner) async {
    final current = _chatOwner(
      await context.read<CurrentUserContext>().resolve(),
    );
    return mounted && !_ownerInvalid && owner == current;
  }

  bool _creating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ownerRevision?.removeListener(_invalidateOwner);
    _nameController.dispose();
    super.dispose();
  }

  /// 选择只由原通讯录页面交付；群名不作为发起条件。 / The selection is only delivered by the original address book page; the group name is not used as a condition for initiation.
  bool get _canCreate =>
      !_ownerInvalid && _owner != null && _selected.isNotEmpty;

  Future<void> _create() async {
    if (!_canCreate || _creating) return;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final owner = _owner!;
      final ownerMatches = await _sameOwner(owner);
      if (!mounted) {
        return;
      }
      if (!ownerMatches) {
        _invalidateOwner();
        return;
      }
      if (_selected.length == 1) {
        final contact = _selected.single;
        Navigator.of(context).pop<ChatCreateResult>((
          targetId: contact.cidNumber,
          title: contact.contactRemark.isEmpty
              ? _shortCreateContact(contact.cidNumber)
              : contact.contactRemark,
          isGroup: false,
          owner: owner,
        ));
        return;
      }
      final runtime = widget.runtime ?? context.read<ChatRuntime>();
      final group = await runtime.createGroup(
        name: _nameController.text.trim().isEmpty
            ? '群聊'
            : _nameController.text.trim(),
        inviteeUserIds: _selected
            .map((contact) => contact.cidNumber)
            .toList(growable: false),
      );
      if (!mounted) {
        return;
      }
      final ownerStillMatches = await _sameOwner(owner);
      if (!mounted) {
        return;
      }
      if (!ownerStillMatches) {
        _invalidateOwner();
        return;
      }
      Navigator.of(context).pop<ChatCreateResult>((
        targetId: group.groupId,
        title: group.name,
        isGroup: true,
        owner: owner,
      ));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = chatUserErrorMessage(error);
        _creating = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChatCreateView(
      nameController: _nameController,
      selectedCount: _selected.length,
      contacts: ContactBookPage(
        mode: ContactPickMode.pickForChat,
        service: widget.contactService ?? _contactServiceFromContext(context),
        currentUserContext: context.read<CurrentUserContext>(),
        sessionProvider: context.read<SquareSessionProvider>(),
        identityRevision: context.read<AccountSecurityService?>()?.revision,
        selectionEnabled: !_creating,
        onSelectionChanged: (contacts) {
          if (mounted && !_ownerInvalid) {
            setState(() => _selected = contacts);
            if (_owner == null) unawaited(_captureOwner());
          }
        },
      ),
      canCreate: _canCreate,
      onCreate: _create,
      creating: _creating,
      error: _error,
    );
  }
}

String _shortCreateContact(String address) {
  if (address.length <= 14) return address;
  return '${address.substring(0, 8)}…${address.substring(address.length - 6)}';
}

// 展示群成员和管理操作，并提供共用联系人选择界面。 / Display group members and management operations, and provide a shared contact selection interface.

class GroupManagePage extends StatefulWidget {
  const GroupManagePage({
    super.key,
    required this.groupId,
    this.runtime,
    this.store,
    this.cidNumber,
  });

  final String groupId;
  final ChatRuntime? runtime;
  final ChatStore? store;
  final String? cidNumber;

  @override
  State<GroupManagePage> createState() => _GroupManagePageState();
}

class _GroupManagePageState extends State<GroupManagePage> {
  ChatRuntime? _runtime;
  late final ChatStore _store = widget.store ?? ChatStore();
  bool _dependenciesReady = false;

  ChatGroup? _group;
  String _myCidNumber = '';
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _runtime = widget.runtime ?? context.read<ChatRuntime?>();
    _dependenciesReady = true;
    _load();
  }

  Future<void> _load() async {
    try {
      final identity = widget.cidNumber != null
          ? null
          : await context.read<CurrentUserContext>().resolve();
      final ownerUserId = widget.cidNumber ?? identity?.cidNumber ?? '';
      final group = await _store.readGroup(ownerUserId, widget.groupId);
      if (!mounted) return;
      setState(() {
        _myCidNumber = ownerUserId;
        _group = group;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = chatUserErrorMessage(error);
        _loading = false;
      });
    }
  }

  bool get _isAdmin => _group?.adminSet.contains(_myCidNumber) ?? false;

  ChatRuntime get _activeRuntime => _runtime ?? (throw StateError('聊天运行实例不可用'));

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = chatUserErrorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename() async {
    final name = await showChatRenameGroupDialog(
      context,
      currentName: _group?.name ?? '',
    );
    if (name != null && name.isNotEmpty) {
      await _run(
        () => _activeRuntime.renameGroup(groupId: widget.groupId, name: name),
      );
    }
  }

  Future<void> _addMembers() async {
    final existing = _group?.memberUserIds.toSet() ?? <String>{};
    final selected = await _pickContacts(existing);
    if (selected != null && selected.isNotEmpty) {
      await _run(
        () => _activeRuntime.addGroupMembers(
          groupId: widget.groupId,
          inviteeUserIds: selected,
        ),
      );
    }
  }

  Future<void> _leave() async {
    if (await showChatLeaveGroupDialog(context)) {
      await _run(() => _activeRuntime.leaveGroup(widget.groupId));
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<List<String>?> _pickContacts(Set<String> exclude) async {
    List<UserContact> contacts;
    try {
      contacts = await _contactServiceFromContext(context).getContacts();
    } catch (_) {
      contacts = const <UserContact>[];
    }
    if (!mounted) return null;
    return showChatUserPickerDialog(
      context,
      users: [
        for (final contact in contacts)
          if (!exclude.contains(contact.cidNumber))
            ChatSelectableUser(
              userId: contact.cidNumber,
              displayName: contact.contactRemark.isEmpty
                  ? _shortManageContact(contact.cidNumber)
                  : contact.contactRemark,
              subtitle: _shortManageContact(contact.cidNumber),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final group = _group;
    return ChatGroupManageView(
      title: group?.name ?? '群聊',
      members: [
        if (group != null)
          for (final member in group.roster)
            ChatGroupMemberItem(
              userId: member.userId,
              displayName: _shortManageContact(member.userId),
              isAdmin: member.isAdmin,
              canRemove:
                  _isAdmin &&
                  member.userId != _myCidNumber &&
                  member.userId != group.creatorUserId,
              onRemove: () => _run(
                () => _activeRuntime.removeGroupMembers(
                  groupId: widget.groupId,
                  targetUserIds: [member.userId],
                ),
              ),
            ),
      ],
      isAdmin: _isAdmin,
      onRename: _rename,
      onAddMembers: _addMembers,
      onLeave: _leave,
      loading: _loading,
      busy: _busy,
      groupAvailable: group != null,
      error: _error,
    );
  }
}

String _shortManageContact(String address) {
  final cid = formatIdentityCidText(address);
  if (cid != address) return cid;
  if (address.length <= 14) return address;
  return '${address.substring(0, 8)}…${address.substring(address.length - 6)}';
}

class ChatSelectableUser {
  const ChatSelectableUser({
    required this.userId,
    required this.displayName,
    this.subtitle,
  });

  final String userId;
  final String displayName;
  final String? subtitle;
}

/// 统一聊天联系人选择表单；联系人和创建动作由App提供。 / Unified chat contact selection form; contacts and creation actions are provided by the App.
class ChatCreateView extends StatelessWidget {
  const ChatCreateView({
    super.key,
    required this.nameController,
    required this.contacts,
    required this.selectedCount,
    required this.canCreate,
    required this.onCreate,
    this.creating = false,
    this.error,
  });

  final TextEditingController nameController;
  final Widget contacts;
  final int selectedCount;
  final bool canCreate;
  final VoidCallback onCreate;
  final bool creating;
  final String? error;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiStartAChat),
        actions: [
          TextButton(
            onPressed: canCreate && !creating ? onCreate : null,
            child: creating
                ? SizedBox(
                    width: AppLayout.scaled(context, 18),
                    height: AppLayout.scaled(context, 18),
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      ),
      body: Column(
        children: [
          if (selectedCount > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                controller: nameController,
                maxLength: 40,
                decoration: InputDecoration(
                  labelText: Language.of(context).uiGroupNameOptional,
                  counterText: '',
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaled(context, 16),
            ),
            child: Row(
              children: [
                Text(
                  Language.of(context).uiSelectContact,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                Text(
                  Language.of(context).uiSelected((selectedCount).toString()),
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              child: Text(error!, style: TextStyle(color: AppTheme.danger)),
            ),
          Expanded(child: contacts),
        ],
      ),
    );
  }
}

class ChatGroupMemberItem {
  const ChatGroupMemberItem({
    required this.userId,
    required this.displayName,
    required this.isAdmin,
    required this.canRemove,
    this.onRemove,
  });

  final String userId;
  final String displayName;
  final bool isAdmin;
  final bool canRemove;
  final VoidCallback? onRemove;
}

/// 通用群成员列表及管理页面。 / General group member list and management page.
class ChatGroupManageView extends StatelessWidget {
  const ChatGroupManageView({
    super.key,
    required this.title,
    required this.members,
    required this.isAdmin,
    required this.onLeave,
    this.onRename,
    this.onAddMembers,
    this.loading = false,
    this.busy = false,
    this.groupAvailable = true,
    this.error,
    this.memberLimit = 1989,
  });

  final String title;
  final List<ChatGroupMemberItem> members;
  final bool isAdmin;
  final VoidCallback onLeave;
  final VoidCallback? onRename;
  final VoidCallback? onAddMembers;
  final bool loading;
  final bool busy;
  final bool groupAvailable;
  final String? error;
  final int memberLimit;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (isAdmin)
            IconButton(
              tooltip: Language.of(context).uiRenameGroup,
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy ? null : onRename,
            ),
        ],
      ),
      body: Column(
        children: [
          if (loading)
            LinearProgressIndicator(
              key: const ValueKey('group-manage-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          if (error != null)
            Padding(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              child: Text(error!, style: TextStyle(color: AppTheme.danger)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                Text(
                  Language.of(context).uiMembers(
                    (groupAvailable ? members.length : '--').toString(),
                    (memberLimit).toString(),
                  ),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                if (isAdmin)
                  TextButton.icon(
                    onPressed: busy ? null : onAddMembers,
                    icon: const Icon(Icons.person_add_alt_1),
                    label: Text(Language.of(context).uiAdd),
                  ),
              ],
            ),
          ),
          Expanded(
            child: !groupAvailable
                ? Center(
                    child: Text(
                      loading
                          ? Language.of(context).loadingGroupInformation
                          : Language.of(context).theGroupNoLonger,
                    ),
                  )
                : ListView(
                    children: [
                      for (final member in members)
                        ListTile(
                          leading: CircleAvatar(
                            child: Text(
                              member.userId.isEmpty
                                  ? '?'
                                  : member.userId.substring(0, 1),
                            ),
                          ),
                          title: Text(member.displayName),
                          subtitle: member.isAdmin
                              ? Text(Language.of(context).uiAdministrator)
                              : null,
                          trailing: member.canRemove
                              ? IconButton(
                                  tooltip: Language.of(context).uiRemove,
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: busy ? null : member.onRemove,
                                )
                              : null,
                        ),
                    ],
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              child: OutlinedButton.icon(
                onPressed: loading || !groupAvailable || busy ? null : onLeave,
                icon: const Icon(Icons.exit_to_app),
                label: Text(Language.of(context).uiExitGroupChat),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.danger,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<String?> showChatRenameGroupDialog(
  BuildContext context, {
  required String currentName,
}) async {
  final controller = TextEditingController(text: currentName);
  try {
    return await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(Language.of(context).uiModifyGroupName),
        content: TextField(
          controller: controller,
          maxLength: 40,
          decoration: const InputDecoration(counterText: ''),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
    );
  } finally {
    controller.dispose();
  }
}

Future<bool> showChatLeaveGroupDialog(BuildContext context) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(Language.of(context).uiExitGroupChat),
          content: Text(Language.of(context).uiAfterLeavingTheGroup),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(Language.of(context).exitApp),
            ),
          ],
        ),
      ) ??
      false;
}

Future<List<String>?> showChatUserPickerDialog(
  BuildContext context, {
  required List<ChatSelectableUser> users,
}) {
  final selected = <String>{};
  return showDialog<List<String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) => AlertDialog(
        title: Text(Language.of(context).uiAddMember),
        content: SizedBox(
          width: double.maxFinite,
          child: users.isEmpty
              ? Text(Language.of(context).uiNoContactsToAdd)
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final user in users)
                      CheckboxListTile(
                        value: selected.contains(user.userId),
                        onChanged: (value) => setLocal(() {
                          if (value ?? false) {
                            selected.add(user.userId);
                          } else {
                            selected.remove(user.userId);
                          }
                        }),
                        title: Text(user.displayName),
                        subtitle: user.subtitle == null
                            ? null
                            : Text(user.subtitle!),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(selected.toList(growable: false)),
            child: Text(Language.of(context).uiAdd),
          ),
        ],
      ),
    ),
  );
}

// 定义群成员、角色、上限及成员校验。 / Define group members, roles, upper limits and member verification.

// 定义以MLS名册为真源的群、成员及角色镜像。 / Define the mirror image of groups, members and roles with the MLS roster as the true source.

enum GroupMemberRole {
  admin('admin'),
  member('member');

  const GroupMemberRole(this.wireName);

  final String wireName;

  static GroupMemberRole fromName(String value) {
    for (final role in values) {
      if (role.wireName == value) {
        return role;
      }
    }
    return GroupMemberRole.member;
  }
}

/// 群成员镜像（user ID + 角色）。 / Group member mirror image (user ID + role).
class GroupMember {
  const GroupMember({required this.userId, this.role = GroupMemberRole.member});

  final String userId;
  final GroupMemberRole role;

  bool get isAdmin => role == GroupMemberRole.admin;
}

/// 群会话镜像。 / Group conversation mirroring.
class ChatGroup {
  const ChatGroup({
    required this.groupId,
    required this.name,
    required this.creatorUserId,
    required this.epoch,
    required this.roster,
    this.leftLocally = false,
  });

  /// 群 ID = conversation_id,形如 `grp:<creator>:<nonce>`。 / Group ID = conversation_id, such as `grp:<creator>:<nonce>`.
  final String groupId;
  final String name;
  final String creatorUserId;

  /// MLS 当前 epoch 的本地镜像(UI/调试用)。 / The local mirror image of the current epoch of MLS (UI/debugging).
  final int epoch;

  /// 名册镜像(以 MLS `group_state` 对账)。 / Mirroring the roster (reconciliation with MLS `group_state`).
  final List<GroupMember> roster;

  /// 本机是否已退群/被移除。 / Whether this machine has been withdrawn from the group/removed.
  final bool leftLocally;

  /// admin user ID 集合。 / Admin user ID collection.
  Set<String> get adminSet => roster
      .where((member) => member.isAdmin)
      .map((member) => member.userId)
      .toSet();

  /// 全体成员 user ID（去重）。 / All members user ID (re-weighted).
  List<String> get memberUserIds =>
      roster.map((member) => member.userId).toList(growable: false);
}

// 声明Dart与原生MLS共同约束的单群成员上限。 / Declare the upper limit of single group members constrained by Dart and native MLS.

const int kMaxGroupMembers = 1989;

// 校验群成员容量及仅管理员可执行的增删操作。 / Check the capacity of group members and add and delete operations that only administrators can perform.

// 名册守卫:≤1989 上限 + 权限(仅 admin 加/删),纯函数可测。 / Register guard: ≤1989 upper limit + permission (only admin add/delete), pure function can be measured.
//
// 上限双拦的 Dart 一侧;另一侧在 Rust `group_add_members`(以 MLS 实际成员数为准)。 / One side of Dart with upper double blocking; the other side is in Rust `group_add_members` (subject to the actual number of MLS members).

/// 群成员操作被拒。 / The operation of the group member was rejected.
class GroupMembershipException implements Exception {
  const GroupMembershipException(this.message);

  final String message;

  @override
  String toString() => message;
}

class GroupMembership {
  const GroupMembership._();

  /// 建群:创建者 + 邀请数不得超上限。 / Build a group: The number of creators + invitations should not exceed the upper limit.
  static void ensureCanCreate({required int inviteeCount}) {
    if (inviteeCount < 0) {
      throw const GroupMembershipException('邀请人数不能为负');
    }
    if (1 + inviteeCount > kMaxGroupMembers) {
      throw GroupMembershipException(
        '群成员将达 ${1 + inviteeCount}，超过上限 $kMaxGroupMembers',
      );
    }
  }

  /// 加人:当前成员数 + 新增数不得超上限;至少加一人。 / Add people: the current number of members + the number of new members shall not exceed the upper limit; at least one person shall be added.
  static void ensureCanAdd({
    required int currentCount,
    required int addingCount,
  }) {
    if (addingCount <= 0) {
      throw const GroupMembershipException('至少添加一名成员');
    }
    if (currentCount + addingCount > kMaxGroupMembers) {
      throw GroupMembershipException(
        '群成员将达 ${currentCount + addingCount}，超过上限 $kMaxGroupMembers',
      );
    }
  }

  /// 加/删成员权限:仅 admin。 / Add/delete member permissions: only admin.
  static void ensureAdmin({
    required Set<String> adminSet,
    required String actorUserId,
  }) {
    if (!adminSet.contains(actorUserId)) {
      throw const GroupMembershipException('只有群管理员可以添加或移除成员');
    }
  }
}

// 编码群控制消息，保留顺序缓冲与成员投递扇出。 / Encode the group to control the message, keep the sequence buffer and the member delivery fan out.

// 严格编解码经现有端到端通道传输的群控制消息。 / Strictly code and decode group control messages transmitted through existing end-to-end channels.

// 群控制消息(走既有 E2E application 通道,不改 proto、不进 ChatMessageKind)。 / Group control message (go through the existing E2E application channel, do not change proto, do not enter ChatMessageKind).
//
// 用户载荷以 `kind` 为唯一判别字段，控制载荷以 `op` 为唯一判别字段； / The user load takes `kind` as the unique discrimination field, and the control load takes `op` as the unique discrimination field;
// 两者都没有额外 type/version 别名。出现 `op` 后必须精确匹配目标结构， / Neither of them has additional type/version alias. After `op` appears, it must exactly match the target structure,
// 坏数据或未知操作失败关闭，绝不伪装成普通消息。 / Bad data or unknown operation failure is closed, never disguised as an ordinary message.

/// 群控制操作。 / Group control operation.
enum GroupControlOp {
  /// 创建者/管理员广播群名(补 Welcome 不带名的缺口)。 / Creator/administrator broadcast group name (make up the gap of Welcome without name).
  rename('rename'),

  /// 退群者请求群 admin 代提交移除(密码学后向保密由 admin 的 removeMembers 保证)。 / The withdrawer requests the group admin to submit and remove it on behalf of the group (the confidentiality is guaranteed by the removeMembers of the admin after the password is learned).
  leaveRequest('leave_request');

  const GroupControlOp(this.wireName);

  final String wireName;

  static GroupControlOp? fromWireName(String value) {
    for (final op in values) {
      if (op.wireName == value) {
        return op;
      }
    }
    return null;
  }
}

/// 群控制消息。 / Group control messages.
class GroupControl {
  const GroupControl._(this.op, this.groupName);

  factory GroupControl.rename(String name) =>
      GroupControl._(GroupControlOp.rename, name);

  const GroupControl.leaveRequest() : this._(GroupControlOp.leaveRequest, null);

  final GroupControlOp op;

  /// op=rename 携带的群名。 / The group name carried by op=rename.
  final String? groupName;
}

class GroupControlCodec {
  GroupControlCodec._();

  static String encode(GroupControl control) {
    final map = <String, Object?>{'op': control.op.wireName};
    if (control.op == GroupControlOp.rename) {
      map['name'] = control.groupName ?? '';
    }
    final encoded = jsonEncode(map);
    tryDecode(encoded);
    return encoded;
  }

  /// 用户消息（无 `op`）返回 null 交给 [ChatPayloadCodec]；一旦存在 / User message (no `op`) returns null to [ChatPayloadCodec]; once it exists
  /// `op`，未知操作、多字段、缺字段和类型错误都抛 [FormatException]。 / `op`, unknown operations, multi-fields, missing fields and type errors all throw [FormatException].
  static GroupControl? tryDecode(String raw) {
    // 公民聊天 第一类消息是 protobuf 的规范 base64url；只有 JSON 对象前缀才可能 / The first type of message in citizen chat is the norm of protobuf base64url; only JSON object prefix is possible.
    // 是群控制或媒体载荷，避免控制解码器抢先拒绝合法 basic 消息。 / It is a group control or media load to avoid the control decoder from rejecting legitimate basic messages.
    if (!raw.startsWith('{')) return null;
    late final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('群消息载荷必须是完整 JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('群消息载荷必须是 JSON 对象');
    }
    if (!decoded.containsKey('op')) return null;
    final opRaw = decoded['op'];
    if (opRaw is! String) {
      throw const FormatException('群控制 op 必须是字符串');
    }
    final op = GroupControlOp.fromWireName(opRaw);
    if (op == null) {
      throw FormatException('未知群控制 op：$opRaw');
    }
    return switch (op) {
      GroupControlOp.rename => _decodeRename(decoded),
      GroupControlOp.leaveRequest => _decodeLeaveRequest(decoded),
    };
  }

  static GroupControl _decodeRename(Map<String, dynamic> map) {
    _requireExactFieldSet(map, const <String>{'op', 'name'});
    final name = map['name'];
    if (name is! String || name.isEmpty) {
      throw const FormatException('群改名 name 必须是非空字符串');
    }
    return GroupControl.rename(name);
  }

  static GroupControl _decodeLeaveRequest(Map<String, dynamic> map) {
    _requireExactFieldSet(map, const <String>{'op'});
    return const GroupControl.leaveRequest();
  }

  // 严格要求群控制载荷字段集合完全一致，拒绝缺失字段和未声明字段。 / It is strictly required that the set of group control load fields is completely consistent, and missing fields and undeclared fields are rejected.
  static void _requireExactFieldSet(
    Map<String, dynamic> map,
    Set<String> expected,
  ) {
    if (map.length != expected.length ||
        !map.keys.toSet().containsAll(expected)) {
      throw const FormatException('群控制载荷字段集不匹配');
    }
  }
}

// 按MLS epoch缓冲和回放乱序Commit，维持群解密顺序。 / Commit in random order according to MLS epoch buffering and playback to maintain the order of group decryption.

// epoch 有序处理:乱序 Commit 缓冲 + 回放(纯逻辑,注入 process/buffer seam,可测)。 / Epoch orderly processing: random order Commit buffer + playback (pure logic, injection process/buffer seam, measurable).
//
// MLS 群解密链要求 Commit 按 epoch 顺序应用;零存储瞬时中转不保证到达序。 / The MLS group decryption chain requires Commit to be applied in epoch order; zero storage instantaneous transit does not guarantee the order of arrival.
// 规则(Rust `group_process` 已给出 status 判定): / Rules (Rust `group_process` has given a status judgment):
//   applied    + welcome/commit → 成功应用,epoch 前进;回放缓冲中"下一个 epoch"的项 / Applied + welcome/commit → successful application, epoch forward; replay the item of "next epoch" in the buffer
//   out_of_order        → 该消息 epoch > 当前 epoch,缓冲待补 / out_of_order → The message epoch > the current epoch, buffer to be supplemented
//   stale               → epoch 已过(密钥已 ratchet),丢弃 / Stale → epoch has passed (the key has been ratchet), discarded
// epoch 状态机由本模块测试固定。 / The epoch state machine is tested and fixed by this module.

/// 处理一条 wire,返回 [GroupInbound]。 / Process a wire and return [GroupInbound].
typedef GroupProcessSeam = Future<GroupInbound> Function(MlsWireMessage wire);

/// 缓冲一条乱序 message(键:groupId + messageEpoch)。 / Buffer a random message (key: groupId + messageEpoch).
typedef GroupBufferPut =
    Future<void> Function(
      String groupId,
      int messageEpoch,
      EncryptedMessage message,
    );

/// 读取某 (groupId, messageEpoch) 下本轮尚未处理的最早密文。 / Read the earliest cidtext of a (groupId, messageEpoch) that has not been processed in this round.
typedef GroupBufferTake =
    Future<EncryptedMessage?> Function(String groupId, int messageEpoch);

/// 从 message 还原 wire(用于回放)。 / Restore wire from message (for playback).
typedef WireFromMessage = MlsWireMessage Function(EncryptedMessage message);

/// 每条 message 完成 epoch 判定后的串行回调；调用方只对 applied 内容落库， / A serial callback for each message after its epoch decision; the caller persists only applied content,
/// 并可把 applied/stale 记录为已处理以回复内部设备确认。 / And applied/stale can be recorded as processed to reply to the internal device confirmation.
typedef GroupProcessedCallback =
    Future<void> Function(EncryptedMessage message, GroupInbound result);

class GroupEpochOrdering {
  const GroupEpochOrdering._();

  /// 有序处理一条入站 message: / Process an inbound message in an orderly manner:
  /// - out_of_order → 缓冲,返回该结果(调用方据此提示"等待前序") / - out_of_order → buffer, return the result (the caller prompts "wait for the previous order")
  /// - applied 且是 Commit → 应用后回放缓冲(填补 epoch 缺口) / - applied and Commit → Replay buffer after application (fill in the epoch gap)
  /// - 其余 → 直接返回 / - The rest → Return directly
  static Future<GroupInbound> processOrdered({
    required MlsWireMessage wire,
    required EncryptedMessage message,
    required GroupProcessSeam process,
    required GroupBufferPut bufferPut,
    required GroupBufferTake bufferTake,
    required WireFromMessage wireFromMessage,
    GroupProcessedCallback? onProcessed,
  }) async {
    final result = await process(wire);
    if (result.status == GroupProcessStatus.outOfOrder) {
      await bufferPut(result.groupId, result.messageEpoch, message);
      await onProcessed?.call(message, result);
      return result;
    }
    await onProcessed?.call(message, result);
    if (result.isApplied &&
        !result.selfRemoved &&
        (result.kind == GroupInboundKind.welcome ||
            result.kind == GroupInboundKind.commit)) {
      await _drain(
        groupId: result.groupId,
        fromEpoch: result.groupEpoch,
        process: process,
        bufferPut: bufferPut,
        bufferTake: bufferTake,
        wireFromMessage: wireFromMessage,
        onProcessed: onProcessed,
      );
    }
    return result;
  }

  /// 回放缓冲:从 [fromEpoch] 起,取该 epoch 下缓冲项依次重放。 / Replay buffer: Starting from [fromEpoch], the buffer items under the epoch are replayed in turn.
  /// application 应用后 epoch 不变(继续取同 epoch);Commit 应用后 epoch+1 / Epoch remains unchanged after application application (continue to take the same epoch); commit epoch+1 after application
  /// (移到下一 epoch 继续)。调用方在处理成功后确认原缓冲。 / (Move to the next epoch to continue). The caller confirms the original buffer after the processing is successful.
  static Future<void> _drain({
    required String groupId,
    required int fromEpoch,
    required GroupProcessSeam process,
    required GroupBufferPut bufferPut,
    required GroupBufferTake bufferTake,
    required WireFromMessage wireFromMessage,
    GroupProcessedCallback? onProcessed,
  }) async {
    var current = fromEpoch;
    while (true) {
      final buffered = await bufferTake(groupId, current);
      if (buffered == null) {
        break;
      }
      final GroupInbound result;
      try {
        result = await process(wireFromMessage(buffered));
      } catch (_) {
        // 失败密文仍由原队列保留，同 epoch 的其他密文可以继续。 / The failed ciphertext is still retained by the original queue, and other ciphertexts with the epoch can continue.
        continue;
      }
      switch (result.status) {
        case GroupProcessStatus.applied:
          await onProcessed?.call(buffered, result);
          // Commit 前进 epoch;application 不变。 / Commit forward epoch; application unchanged.
          current = result.groupEpoch;
        case GroupProcessStatus.outOfOrder:
          // 理论上不会发生(取的就是当前 epoch);稳妥起见放回并停止,避免丢失。 / Theoretically, it will not happen (take the current epoch); put it back and stop for the sake of stability to avoid loss.
          await bufferPut(result.groupId, result.messageEpoch, buffered);
          await onProcessed?.call(buffered, result);
          return;
        case GroupProcessStatus.stale:
          await onProcessed?.call(buffered, result);
          continue;
        case GroupProcessStatus.unknown:
          // 丢弃,继续取同 epoch 下一条。 / Discard and continue to take the same epoch to the next article.
          await onProcessed?.call(buffered, result);
          break;
      }
    }
  }
}

// 将同一群OpenMLS密文分配为每成员独立投递路由。 / Assign the same group of OpenMLS texts to each member's independent delivery route.

/// 一份群 OpenMLS 密文按成员生成独立路由消息，密文绝不重复加密。 / A group OpenMLS ciphertext generates independent routing messages by members, and the ciphertext is never encrypted repeatedly.
final class GroupMessageFanout {
  GroupMessageFanout._();

  static List<EncryptedMessage> fanOut({
    required MlsWireMessage wire,
    required Iterable<MlsMemberIdentity> recipients,
    required String senderUserId,
    required String senderDeviceId,
    required int createdAtMillis,
  }) {
    if (senderUserId.isEmpty || senderDeviceId.isEmpty) {
      throw ArgumentError('群消息发送身份不完整');
    }
    final unique = <String, MlsMemberIdentity>{};
    for (final recipient in recipients) {
      if (recipient.userId.isEmpty ||
          recipient.deviceId.isEmpty ||
          (recipient.userId == senderUserId &&
              recipient.deviceId == senderDeviceId)) {
        continue;
      }
      unique[recipient.wireValue] = recipient;
    }
    return unique.values
        .map((recipient) {
          final messageId = MessageId.derive(
            conversationId: wire.conversationId,
            senderUserId: senderUserId,
            recipientUserId: '${recipient.userId}:${recipient.deviceId}',
            createdAtMillis: createdAtMillis,
            encryptedMessage: wire.wireBytes,
          );
          return wire.toEncryptedMessage(
            messageId: messageId,
            senderUserId: senderUserId,
            recipientUserId: recipient.userId,
            senderDeviceId: senderDeviceId,
            recipientDeviceId: recipient.deviceId,
            createdAtMillis: createdAtMillis,
          );
        })
        .toList(growable: false);
  }
}

// 协调群聊天收发、提交与原成员围栏。 / Coordinate the sending and receiving of group chats, submissions and fences with the original members.

// 协调群加解密、成员扇出、epoch顺序及本地提交和可靠投递。 / Coordinate group addition decryption, member fan out, epoch order and local submission and reliable delivery.

// 私密小群收发编排。串起 MlsGroupCrypto(密码学)、GroupFanout(扇出)、 / Private small group sending and receiving arrangement. String MlsGroupCrypto (cryptography), GroupFanout (fan out),
// GroupEpochOrdering(有序)、ChatFlowStore<TBindingToken>(落库)与 deliverer(投递)。 / GroupEpochOrdering for ordering, ChatFlowStore<TBindingToken> for persistence, and the deliverer for delivery.
// 本层不实现密码学;核心可注入 fake 单测。 / This layer does not realize cryptography; the core can be injected into fake single test.
// 群消息流程由本模块测试固定。 / The group message process is fixed by this module test.

/// 群 ID 形如 `grp:<creator user ID>:<nonce>`。 / The group ID is like `grp:<creator user ID>:<nonce>`.
String creatorUserIdFromGroupId(String groupId) {
  final parts = groupId.split(':');
  return parts.length >= 2 ? parts[1] : '';
}

/// 生成群 ID（创建者 user ID + 随机 nonce）。 / Generate group ID (creator user ID + random nonce).
String newGroupId(String creatorUserId) {
  return 'grp:$creatorUserId:${_nonce()}';
}

/// 登记/清除某成员的待投递群媒体(离线补发按成员;键 attachmentId+成员 user ID)。 / Register/clear a member's pending group media (offline reissue by member; key attachmentId + member user ID).
class ChatGroupFlow<TBindingToken> {
  const ChatGroupFlow({
    required MlsGroupCrypto crypto,
    required ChatFlowStore<TBindingToken> store,
    required EncryptedMessageDeliverer deliverer,
    required Future<void> Function(SubmitCommit) submitCommit,
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String userId,
    required String currentAccountId,
    required String localDeviceId,
    this.deliveryScheduler,
    this.afterIncomingStore,
  }) : _crypto = crypto,
       _store = store,
       _deliverer = deliverer,
       _submitCommit = submitCommit,
       _bindingToken = bindingToken,
       _ownerUserId = ownerUserId,
       _userId = userId,
       _currentAccountId = currentAccountId,
       _localDeviceId = localDeviceId;

  final MlsGroupCrypto _crypto;
  final ChatFlowStore<TBindingToken> _store;
  final EncryptedMessageDeliverer _deliverer;
  final Future<void> Function(SubmitCommit) _submitCommit;
  final TBindingToken _bindingToken;

  final String _ownerUserId;

  /// 本机聊天 user ID 与设备 ID（入站处理判定自身、代提交退群移除的 fanout 发送者）。 / Local chat user ID and device ID (inbound processing determines itself, submits the fanout sender to withdraw from the group and removes).
  final String _userId;
  final String _currentAccountId;
  final String _localDeviceId;
  final EncryptedMessageDeliveryScheduler? deliveryScheduler;

  /// 群消息已经落库后的独立附件任务；不得阻塞群 epoch 与后续消息。 / An independent attachment task after the group message has been persisted; it must not block group epochs or subsequent messages.
  final ChatIncomingContentHandler? afterIncomingStore;

  /// 建群:创建者为唯一成员(admin),可选带初始邀请。 / Build a group: The creator is the only member (admin), and you can choose to bring the initial invitation.
  Future<ChatGroup> createGroup({
    required String groupId,
    required String name,
    required String userId,
    required String localDeviceId,
    List<MlsKeyPackage> invitees = const [],
  }) async {
    GroupMembership.ensureCanCreate(inviteeCount: invitees.length);
    final createMessageId = '$groupId:create';
    final created = await _crypto.withMessage(
      createMessageId,
      () => _crypto.createGroup(groupId),
    );
    await _store.upsertGroupShell(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      currentAccountId: _currentAccountId,
      groupId: groupId,
      groupName: name,
      creatorUserId: userId,
      epoch: created.epoch,
    );
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: groupId,
      members: {userId: GroupMemberRole.admin},
      epoch: created.epoch,
    );
    await _crypto.acknowledgeMessage(createMessageId);
    if (invitees.isNotEmpty) {
      await _addMembersInternal(
        groupId: groupId,
        actorUserId: userId,
        actorDeviceId: localDeviceId,
        creatorUserId: userId,
        invitees: invitees,
      );
    }
    final group = await _store.readGroup(_ownerUserId, groupId);
    return group!;
  }

  /// 加人(仅 admin)。 / Add people (admin only).
  Future<void> addMembers({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required List<MlsKeyPackage> invitees,
  }) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(
      adminSet: group.adminSet,
      actorUserId: actorUserId,
    );
    GroupMembership.ensureCanAdd(
      currentCount: group.roster.length,
      addingCount: invitees.length,
    );
    await _addMembersInternal(
      groupId: groupId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
      creatorUserId: group.creatorUserId,
      invitees: invitees,
    );
  }

  Future<void> _addMembersInternal({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required String creatorUserId,
    required List<MlsKeyPackage> invitees,
  }) async {
    final nativeId = '$groupId:add:${(await _requireGroup(groupId)).epoch}';
    final bundle = await _crypto.withMessage(
      nativeId,
      () => _crypto.addMembers(groupId, invitees),
    );
    if (bundle.welcome == null) throw StateError('群邀请缺少 Welcome');
    await _commitMembership(
      nativeId: nativeId,
      bundle: bundle,
      creatorUserId: creatorUserId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
    );
  }

  /// 删人（仅 admin，按 user ID）。 / Delete people (only admin, by user ID).
  Future<void> removeMembers({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required List<String> targetUserIds,
  }) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(
      adminSet: group.adminSet,
      actorUserId: actorUserId,
    );
    final nativeId = '$groupId:remove:${group.epoch}';
    final receipts = await _crypto.pendingMessageResults(nativeId);
    final members = receipts.isEmpty
        ? (await _crypto.groupState(groupId)).memberIdentities
        : ((receipts.single['request'] as Map)['member_identities'] as List)
              .cast<String>();
    final bundle = await _crypto.withMessage(
      nativeId,
      () => _crypto.removeMembers(
        groupId,
        members
            .where(
              (identity) =>
                  targetUserIds.contains(userIdFromMemberIdentity(identity)),
            )
            .toList(),
      ),
    );
    await _commitMembership(
      nativeId: nativeId,
      bundle: bundle,
      creatorUserId: group.creatorUserId,
      actorUserId: actorUserId,
      actorDeviceId: actorDeviceId,
    );
  }

  Future<void> _commitMembership({
    required String nativeId,
    required GroupCommitBundle bundle,
    required String creatorUserId,
    required String actorUserId,
    required String actorDeviceId,
  }) async {
    final groupId = bundle.groupId;
    final operationId = sha256.convert(utf8.encode(nativeId)).toString();
    final commit = bundle.commit.wireBytes;
    try {
      await _submitCommit(
        SubmitCommit(
          conversationId: groupId,
          groupId: utf8.encode(groupId),
          epoch: Int64(bundle.epoch),
          operationId: operationId,
          commit: commit,
          messages: mlsCommitMessages(
            operationId: operationId,
            conversationId: groupId,
            groupId: const [],
            senderUserId: actorUserId,
            senderDeviceId: actorDeviceId,
            createdAtMillis: bundle.createdAtMillis,
            commit: commit,
            priorMembers: bundle.priorMemberIdentities,
            welcome: bundle.welcome?.wireBytes,
            invitees: bundle.welcomeMemberIdentities,
          ),
        ),
      );
    } on ChatConnectionException catch (error) {
      if (error.code == 'commit_conflict') {
        await _crypto.settlePendingCommit(nativeId, accepted: false);
      }
      rethrow;
    }
    await _crypto.settlePendingCommit(nativeId, accepted: true);
    await _reconcileFromChain(groupId, creatorUserId);
    await _crypto.acknowledgeMessage(nativeId);
  }

  /// 退群:先发退群请求(群 admin 收到后自动 removeMembers 重钥,保证后向保密), / Withdraw from the group: send a request to leave the group first (after the group admin receives it, it will automatically removeMembers re-key to ensure confidentiality),
  /// 再本机即刻标记已退、停止参与。发送失败不阻断本机退出。 / Then this machine will immediately mark it as withdrawn and stop participating. Sending failure does not prevent the local machine from exiting.
  Future<void> leaveGroup(String groupId) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group != null && !group.leftLocally) {
      try {
        await sendGroupControl(groupId, const GroupControl.leaveRequest());
      } catch (_) {
        // 控制消息发送失败(离线等)不阻断本机退出;后向保密待 admin 后续收敛。 / Control the failure of sending messages (offline, etc.) does not block the exit of the local machine; the back is confidential and waits for the admin to converge.
      }
    }
    await _store.markGroupLeft(
      _ownerUserId,
      groupId,
      bindingToken: _bindingToken,
    );
  }

  /// 改群名(仅 admin):本机改 + 广播 rename 让全员同步(补 Welcome 不带名的缺口)。 / Change the group name (admin only): change the local machine + broadcast rename so that all members can be synchronized (make up for the gap of Welcome without name).
  Future<void> renameGroup(String groupId, String name) async {
    final group = await _requireGroup(groupId);
    GroupMembership.ensureAdmin(adminSet: group.adminSet, actorUserId: _userId);
    await _store.renameGroup(
      _ownerUserId,
      groupId,
      name,
      bindingToken: _bindingToken,
    );
    await sendGroupControl(groupId, GroupControl.rename(name));
  }

  /// 广播群控制消息(改名/退群请求):走 E2E application 扇出,**不落聊天消息行**。 / Broadcast group control message (name change/group withdrawal request): go to E2E application fan out, **not drop chat message line**.
  Future<void> sendGroupControl(String groupId, GroupControl control) async {
    final group = await _requireGroup(groupId);
    if (control.op == GroupControlOp.rename) {
      GroupMembership.ensureAdmin(
        adminSet: group.adminSet,
        actorUserId: _userId,
      );
    }
    final recipients =
        membersFromMemberIdentities(
              (await _crypto.groupState(groupId)).memberIdentities,
            )
            .where(
              (member) =>
                  member.userId != _userId || member.deviceId != _localDeviceId,
            )
            .toList(growable: false);
    if (recipients.isEmpty) {
      return;
    }
    final nativeMessageId = '$groupId:control:${_nonce()}';
    final wire = await _crypto.withMessage(
      nativeMessageId,
      () => _crypto.groupCreateMessage(
        groupId,
        utf8.encode(GroupControlCodec.encode(control)),
      ),
    );
    final committedRecipients =
        membersFromMemberIdentities(
              await _crypto.messageMemberIdentities(groupId, nativeMessageId),
            )
            .where(
              (member) =>
                  member.userId != _userId || member.deviceId != _localDeviceId,
            )
            .toList(growable: false);
    final persisted = await _crypto.pendingMessageResults(nativeMessageId);
    final created = persisted
        .where(
          (entry) => (entry['result'] as Map)['application_wire_hex'] is String,
        )
        .firstOrNull;
    await _fanoutControl(
      wire: wire,
      recipients: committedRecipients,
      senderUserId: _userId,
      senderDeviceId: _localDeviceId,
      groupId: groupId,
      nowMillis: created == null
          ? DateTime.now().millisecondsSinceEpoch
          : ((created['result'] as Map)['created_at_millis'] as num).toInt(),
    );
    await _crypto.acknowledgeMessage(nativeMessageId);
  }

  /// 群发文本:单次加密 → 扇 N 条设备消息 → 1 条逻辑消息 + N 出站队列。 / Group text: single encryption → fan N device messages → 1 logical message + N outbound queues.
  Future<List<ChatDeliveryResult>> sendGroupText({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String text,
  }) {
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text(text)),
    );
  }

  /// 群发内置贴纸(零字节,收端本地渲染;复用群发用户消息编排)。 / Built-in stickers for group sending (zero bytes, local rendering at the receiving end; reuse group sending user message arrangement).
  Future<List<ChatDeliveryResult>> sendGroupSticker({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String packId,
    required String stickerId,
  }) {
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: ChatMessageKind.sticker,
      payload: ChatPayloadCodec.encode(
        ChatContent.sticker(packId: packId, stickerId: stickerId),
      ),
    );
  }

  /// 返回某个云端加密对象的当前群收件人。 / Returns the current group recipients for one encrypted cloud object.
  Future<List<String>> recipientUserIds({
    required String groupId,
    required String senderUserId,
  }) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group == null || group.leftLocally) {
      throw StateError('群聊不存在或已退出');
    }
    return group.memberUserIds
        .where((userId) => userId != senderUserId)
        .toList(growable: false);
  }

  /// 文件独立MLS组上传后只投递普通聊天MLS控制描述；不携带应用密钥。 / After the file is uploaded to the independent MLS group, only the ordinary chat MLS control description is delivered; the application key is not carried.
  Future<List<ChatDeliveryResult>> sendGroupAttachmentControl({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required ChatContent content,
    ChatMediaLocalCommitNotifier? onApplicationStored,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) {
    if (!content.isMedia) {
      throw ArgumentError.value(content.kind, 'content', '必须是媒体消息');
    }
    return _sendGroupUserMessage(
      groupId: groupId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      messageKind: content.kind,
      payload: ChatPayloadCodec.encode(content),
      onApplicationStored: onApplicationStored,
      pendingLocalMessageId: pendingLocalMessageId,
      createdAtMillis: createdAtMillis,
    );
  }

  /// 群发用户消息(文本/贴纸)共用编排:单次加密 → 扇 N → 1 逻辑消息 + N 出站队列。 / Group user messages (text/stickers) shared arrangement: single encryption → fan N → 1 logical message + N outbound queue.
  Future<List<ChatDeliveryResult>> _sendGroupUserMessage({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required ChatMessageKind messageKind,
    required String payload,
    ChatMediaLocalCommitNotifier? onApplicationStored,
    String? pendingLocalMessageId,
    int? createdAtMillis,
  }) async {
    final group = await _requireGroup(groupId);
    if (group.leftLocally) {
      throw StateError('已退出该群，无法发送');
    }
    final nowMillis = createdAtMillis ?? DateTime.now().millisecondsSinceEpoch;
    final nativeMessageId = pendingLocalMessageId ?? '$groupId:$nowMillis';
    final wire = await _crypto.withMessage(
      nativeMessageId,
      () => _crypto.groupCreateMessage(groupId, utf8.encode(payload)),
    );
    final recipients =
        membersFromMemberIdentities(
              await _crypto.messageMemberIdentities(groupId, nativeMessageId),
            )
            .where(
              (member) =>
                  member.userId != senderUserId ||
                  member.deviceId != senderDeviceId,
            )
            .toList(growable: false);
    if (pendingLocalMessageId != null &&
        !pendingLocalMessageId.startsWith('pending:')) {
      throw StateError('Chat 群待发送消息编号不合法');
    }
    final messages = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      createdAtMillis: nowMillis,
    );
    // 群逻辑行直接由本次 OpenMLS 密文的既有字段确定，不再生成另一套消息编号。 / The group logic line is directly determined by the existing fields of the OpenMLS ciric text, and no other set of message numbers is generated.
    final logicalMessageId = MessageId.derive(
      conversationId: groupId,
      senderUserId: senderUserId,
      recipientUserId: senderUserId,
      createdAtMillis: nowMillis,
      encryptedMessage: wire.wireBytes,
    );
    await _store.saveOutgoingGroupMessage(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      currentAccountId: _currentAccountId,
      groupId: groupId,
      senderUserId: senderUserId,
      logicalMessageId: logicalMessageId,
      messageKind: messageKind,
      payload: payload,
      createdAtMillis: nowMillis,
      messages: messages,
      pendingLocalMessageId: pendingLocalMessageId,
    );
    await _crypto.acknowledgeMessage(nativeMessageId);
    await onApplicationStored?.call();
    Future<List<ChatDeliveryResult>> deliverQueued() async {
      final results = <ChatDeliveryResult>[];
      for (final message in messages) {
        final result = await _deliverer(
          message,
          message.writeToBuffer(),
          message.recipientUserId,
          message.recipientDeviceId,
        );
        await _store.markOutgoingDelivery(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          messageId: message.messageId,
          state: result.state,
          errorMessage: result.errorMessage,
        );
        results.add(result);
      }
      // 逻辑消息态:任一投出即 sent,否则维持 queued。 / Logical message state: any throw is sent, otherwise it is maintained queued.
      final anySent = results.any(
        (result) => result.state == ChatMessageDeliveryState.sent,
      );
      await _store.markOutgoingDelivery(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        messageId: logicalMessageId,
        state: anySent
            ? ChatMessageDeliveryState.sent
            : ChatMessageDeliveryState.queued,
      );
      return results;
    }

    final scheduler = deliveryScheduler;
    if (scheduler != null) {
      scheduler(groupId, () async {
        await deliverQueued();
      });
      return const <ChatDeliveryResult>[];
    }
    return deliverQueued();
  }

  /// 处理入站群 message:经 epoch 有序处理后落地。 / Process the inbound group message: land after epoch is processed in an orderly manner.
  ///
  /// 入群前或跨 epoch 的消息只有在精确收据已落库后才确认。 / A message from before joining or from another epoch may be acknowledged only after its exact receipt has been persisted.
  Future<List<EncryptedMessage>> processIncomingGroupMessage(
    List<int> messageBytes, {
    bool replayPending = true,
  }) async {
    final message = EncryptedMessage.fromBuffer(messageBytes);
    validateChatEnvelope(message);
    if (!message.conversationId.startsWith('grp:')) {
      throw const FormatException('群流程只接受群聊信封');
    }
    final wire = mlsWireMessageFromEncryptedMessage(message);
    final acceptedMessages = <EncryptedMessage>[];
    final messageIds = <String, String>{wire.wireHex: message.messageId};
    final processed = <String>{message.messageId};
    try {
      await GroupEpochOrdering.processOrdered(
        wire: wire,
        message: message,
        process: (current) => _crypto.withMessage(
          messageIds[current.wireHex]!,
          () => _crypto.groupProcess(current),
        ),
        bufferPut: (groupId, messageEpoch, bufferedMessage) =>
            _store.bufferGroupCommit(
              bindingToken: _bindingToken,
              ownerUserId: _ownerUserId,
              groupId: groupId,
              messageEpoch: messageEpoch,
              message: bufferedMessage,
              messageBytes: bufferedMessage.writeToBuffer(),
            ),
        bufferTake: (groupId, messageEpoch) async {
          final next = await _store.readGroupPendingCommit(
            _ownerUserId,
            groupId,
            messageEpoch,
            bindingToken: _bindingToken,
            processed: processed,
          );
          if (next != null) processed.add(next.messageId);
          return next;
        },
        wireFromMessage: (buffered) {
          final current = mlsWireMessageFromEncryptedMessage(buffered);
          messageIds[current.wireHex] = buffered.messageId;
          return current;
        },
        onProcessed: (processedMessage, result) async {
          if (result.groupId != processedMessage.conversationId) {
            throw const FormatException('MLS实际组与群聊信封不一致');
          }
          if (result.status == GroupProcessStatus.applied) {
            await _applyInbound(
              processedMessage,
              processedMessage.writeToBuffer(),
              result,
            );
            await _crypto.acknowledgeMessage(processedMessage.messageId);
          } else if (result.status != GroupProcessStatus.stale ||
              !result.committed) {
            return;
          }
          await _store.acknowledgePendingInbound(
            bindingToken: _bindingToken,
            ownerUserId: _ownerUserId,
            messageIds: [processedMessage.messageId],
          );
          acceptedMessages.add(processedMessage);
          if (replayPending &&
              result.isApplied &&
              !result.selfRemoved &&
              (result.kind == GroupInboundKind.welcome ||
                  result.kind == GroupInboundKind.commit)) {
            acceptedMessages.addAll(
              await _store.replayPendingInbound(
                bindingToken: _bindingToken,
                ownerUserId: _ownerUserId,
                after: processedMessage,
                process: (bytes) =>
                    processIncomingGroupMessage(bytes, replayPending: false),
              ),
            );
          }
        },
      );
      return List<EncryptedMessage>.unmodifiable(acceptedMessages);
    } catch (error) {
      if (_needsWelcomeFirst(error)) {
        await _store.savePendingInbound(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          message: message,
          messageBytes: messageBytes,
        );
        return const <EncryptedMessage>[];
      }
      rethrow;
    }
  }

  Future<void> _applyInbound(
    EncryptedMessage message,
    List<int> messageBytes,
    GroupInbound result,
  ) async {
    if (!result.isApplied) {
      return; // out_of_order 已缓冲;stale 丢弃。 / out_of_order has been buffered; stale discarded.
    }
    // 所有业务载荷和控制均绑定OpenMLS实际发送设备，不能信任外层自报身份。 / All business loads and controls are bound to the actual sending device of OpenMLS, and the external self-reporting identity cannot be trusted.
    if (result.senderMemberIdentity !=
        '${message.senderUserId}:${message.senderDeviceId}') {
      throw StateError('群消息实际MLS发送者不一致');
    }
    final creator = creatorUserIdFromGroupId(result.groupId);
    switch (result.kind) {
      case GroupInboundKind.welcome:
        await _store.upsertGroupShell(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          currentAccountId: _currentAccountId,
          groupId: result.groupId,
          groupName: '群聊',
          creatorUserId: creator,
          epoch: result.groupEpoch,
        );
        await _reconcileRosterFrom(result, creator);
      case GroupInboundKind.commit:
        if (result.selfRemoved) {
          await _store.markGroupLeft(
            _ownerUserId,
            result.groupId,
            bindingToken: _bindingToken,
          );
          return;
        }
        await _reconcileRosterFrom(result, creator);
      case GroupInboundKind.application:
        final plaintext = utf8.decode(result.plaintext ?? const []);
        // 群控制消息先判别:是控制则处理、绝不当聊天消息显示;否则落普通消息。 / Group control messages should be identified first: if it is controlled, it will be processed, and the chat message should never be displayed; otherwise, it will be an ordinary message.
        final control = GroupControlCodec.tryDecode(plaintext);
        if (control != null) {
          await _handleGroupControl(message, control);
          return;
        }
        final content = ChatPayloadCodec.decode(plaintext);
        if (content.kind == ChatMessageKind.transfer) {
          throw const FormatException('链上转账卡片仅用于私聊');
        }
        if (content.isMedia &&
            (result.senderMemberIdentity !=
                    '${message.senderUserId}:${message.senderDeviceId}' ||
                content.senderIdentity != result.senderMemberIdentity)) {
          throw StateError('群附件控制实际MLS发送者不一致');
        }
        await _store.saveIncomingGroupMessage(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          currentAccountId: _currentAccountId,
          message: message,
          messageBytes: messageBytes,
          messageKind: content.kind,
          plaintext: plaintext,
        );
        final postStore = afterIncomingStore?.call(message, content);
        if (postStore != null) {
          // 群附件失败只影响该附件；控制消息已落库，后续群 epoch 必须继续推进。 / A group attachment failure affects only that attachment. The control message is already persisted, so subsequent group epochs must continue advancing.
          unawaited(postStore.catchError((Object _) {}));
        }
      case GroupInboundKind.unknown:
        throw StateError('OpenMLS 未生成可接受的群消息');
    }
  }

  Future<void> _handleGroupControl(
    EncryptedMessage message,
    GroupControl control,
  ) async {
    final groupId = message.conversationId;
    switch (control.op) {
      case GroupControlOp.rename:
        final group = await _requireGroup(groupId);
        GroupMembership.ensureAdmin(
          adminSet: group.adminSet,
          actorUserId: message.senderUserId,
        );
        await _store.renameGroup(
          _ownerUserId,
          groupId,
          control.groupName ?? '',
          bindingToken: _bindingToken,
        );
      case GroupControlOp.leaveRequest:
        final group = await _store.readGroup(_ownerUserId, groupId);
        if (group == null || group.leftLocally) {
          return;
        }
        // 仅本机是 admin 时代提交移除退群者;其余成员忽略,靠 admin 的 Commit 收敛。 / Only the local machine submits the removal of the group in the admin era; the rest of the members ignore it and rely on the admin's Commit to converge.
        if (group.adminSet.contains(_userId)) {
          await removeMembers(
            groupId: groupId,
            actorUserId: _userId,
            actorDeviceId: _localDeviceId,
            targetUserIds: [message.senderUserId],
          );
        }
    }
  }

  Future<void> _reconcileFromChain(String groupId, String creatorUserId) async {
    final state = await _crypto.groupState(groupId);
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: groupId,
      members: _rolesFor(state.memberIdentities, creatorUserId),
      epoch: state.epoch,
    );
  }

  Future<void> _reconcileRosterFrom(
    GroupInbound result,
    String creatorUserId,
  ) async {
    final identities = result.memberIdentities ?? const [];
    await _store.reconcileGroupRoster(
      bindingToken: _bindingToken,
      ownerUserId: _ownerUserId,
      groupId: result.groupId,
      members: _rolesFor(identities, creatorUserId),
      epoch: result.groupEpoch,
    );
  }

  Map<String, GroupMemberRole> _rolesFor(
    Iterable<String> identities,
    String creatorUserId,
  ) {
    final userIds = userIdsFromMemberIdentities(identities);
    return {
      for (final userId in userIds)
        userId: userId == creatorUserId
            ? GroupMemberRole.admin
            : GroupMemberRole.member,
    };
  }

  Future<void> _fanoutControl({
    required MlsWireMessage wire,
    required List<MlsMemberIdentity> recipients,
    required String senderUserId,
    required String senderDeviceId,
    required String groupId,
    required int nowMillis,
  }) async {
    final messages = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      createdAtMillis: nowMillis,
    );
    for (final message in messages) {
      final bytes = message.writeToBuffer();
      final recipientUserId = message.recipientUserId;
      await _store.queueOutgoingMessage(
        bindingToken: _bindingToken,
        ownerUserId: _ownerUserId,
        message: message,
        messageBytes: bytes,
        recipientUserId: recipientUserId,
      );
    }
    // 先持久化全部收件人；网络失败不能丢掉尚未轮到的设备。 / Persistent all recipients first; if the network fails, you can't lose the device that hasn't been turned yet.
    Future<void> deliver() async {
      for (final message in messages) {
        final result = await _deliverer(
          message,
          message.writeToBuffer(),
          message.recipientUserId,
          message.recipientDeviceId,
        );
        await _store.markOutgoingDelivery(
          bindingToken: _bindingToken,
          ownerUserId: _ownerUserId,
          messageId: message.messageId,
          state: result.state,
          errorMessage: result.errorMessage,
        );
      }
    }

    final scheduler = deliveryScheduler;
    if (scheduler == null) {
      await deliver();
    } else {
      scheduler(groupId, deliver);
    }
  }

  Future<ChatGroup> _requireGroup(String groupId) async {
    final group = await _store.readGroup(_ownerUserId, groupId);
    if (group == null) {
      throw StateError('群不存在: $groupId');
    }
    return group;
  }
}

bool _needsWelcomeFirst(Object error) {
  return error is MlsException && error.code == MlsErrorCode.groupMissing;
}

String _nonce() {
  final random = Random.secure();
  final bytes = List<int>.generate(8, (_) => random.nextInt(256));
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
