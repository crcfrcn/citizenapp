// 展示创建群与管理群页面，保留原导航合同。 / Display the page of creating groups and managing groups, and keep the original navigation contract.

part of '../chat.dart';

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
                  Language.of(
                    context,
                  ).uiSelected((selectedCount).toString()),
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
