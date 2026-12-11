part of 'creator.dart';

String _creatorRequestId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _creatorIntentKey(SquareSession session, ServiceUserIdentity creator) =>
    'creator.intent.${jsonEncode([session.userIdentity.toJson(), creator.toJson()])}';

Future<Map<String, dynamic>?> _creatorIntent(
  SquareSession session,
  ServiceUserIdentity creator,
) async {
  await session.validateCurrent();
  final preferences = await SharedPreferences.getInstance();
  await session.validateCurrent();
  final raw = preferences.getString(_creatorIntentKey(session, creator));
  return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>?;
}

Future<void> _saveCreatorIntent(
  SquareSession session,
  ServiceUserIdentity creator,
  Map<String, Object?>? value,
) async {
  await session.validateCurrent();
  final preferences = await SharedPreferences.getInstance();
  await session.validateCurrent();
  final key = _creatorIntentKey(session, creator);
  if (value == null) {
    await preferences.remove(key);
  } else {
    await preferences.setString(key, jsonEncode(value));
  }
}
