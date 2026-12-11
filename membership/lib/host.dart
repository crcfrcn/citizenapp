part of 'membership.dart';

/// 会员使用会话、已核验身份与通用签名能力，由 App 组合根接入。
abstract interface class MembershipHost {
  static late MembershipHost current;

  MembershipClient client();
  MembershipSessionProvider? session(BuildContext context);
  MembershipResolver? identity(BuildContext context);
  MembershipUserContext? user(BuildContext context);
  ValueListenable<int>? revision(BuildContext context);
  Future<({bool ready, bool unregistered, String? cidNumber})> resolveCid(
    BuildContext context,
  );
  Future<MembershipSessionResolution> resolveAction(
    BuildContext context,
    MembershipSessionProvider provider,
  );
  String sessionError(Object error);
  Future<bool> register(BuildContext context);
  Future<bool> ensureRegistered(BuildContext context);
  Widget registration({
    required String description,
    required VoidCallback onRegistered,
  });
  Widget badge({
    Key? key,
    required String? level,
    required String tooltip,
    double? size,
    String? cidNumber,
    String? cidLevel,
  });
  Future<CitizenWalletStateAccount> signer(
    MembershipIdentity identity,
    CitizenWalletState wallet,
    BuildContext? context,
  );
}

abstract interface class MembershipIdentity {
  String get accountId;
  bool get isRegistered;
  CitizenIdentityChainSnapshot? get snapshot;
}

abstract interface class MembershipResolver {
  Future<MembershipIdentity?> resolve();
  Future<void> assertCurrent(covariant MembershipIdentity identity);
}

abstract interface class MembershipBinding {
  String get genesisHash;
  ServiceUserIdentity? get userIdentity;
  String get cidNumber;
  String get accountId;
  int get bindRev;
}

abstract interface class MembershipUser {
  MembershipBinding? get binding;
  bool get isUnregistered;
  String get accountId;
}

abstract interface class MembershipUserContext {
  Future<MembershipUser?> resolve();
}

abstract interface class MembershipSessionResolution {
  SquareSessionStatus get status;
  SquareSession? get session;
  String get message;
  String? get errorCode;
}

abstract interface class MembershipSessionProvider {
  Future<MembershipSessionResolution> resolveSession({bool refresh = false});
  Future<SquareSession?> ensureSession();
}
