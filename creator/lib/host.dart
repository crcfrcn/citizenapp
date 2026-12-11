part of 'creator.dart';

/// The App supplies the existing authenticated CitizenServe transport.
abstract interface class CreatorHost {
  static CreatorHost? current;

  Future<SquareSession?> session(BuildContext context);
  ValueListenable<int>? revision(BuildContext context);
  Future<Map<String, dynamic>> request(
    SquareSession session,
    String method,
    String path, {
    Map<String, Object?>? body,
  });
}
