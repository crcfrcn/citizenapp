// 用独立 sr25519 参考实现生成充值测试签名。

import '../../system/test/sdk.dart' show testCitizenNetwork;
import 'dart:typed_data';
import 'package:sr25519/sr25519.dart' as reference;
import 'package:substrate_bip39/substrate_bip39.dart';
import 'package:citizen_system/sdk.dart';

class ReferenceKeyring {
  static ReferenceKeyring get sr25519 => ReferenceKeyring();
  ReferencePair fromSeed(Uint8List seed) =>
      ReferencePair(reference.MiniSecretKey.fromRawKey(seed).expandEd25519());
  Future<ReferencePair> fromUri(String uri) async {
    if (uri.startsWith('//')) {
      uri =
          'bottom drive obey lake curtain smoke basket hold race lonely fit walk$uri';
    }
    final parsed = SecretUri.fromStr(uri);
    final entropy = Mnemonic.fromSentence(
      parsed.phrase,
      Language.english,
    ).entropy;
    final seed = await CryptoScheme.seedFromEntropy(
      entropy,
      password: parsed.password,
    );
    var secret = reference.MiniSecretKey.fromRawKey(seed).expandEd25519();
    for (final junction in parsed.junctions) {
      secret =
          (junction.isHard
                  ? reference.ExtendedKey.deriveKeyHard(
                      secret,
                      [],
                      junction.junctionId,
                    )
                  : reference.ExtendedKey.deriveKeySimple(
                      secret,
                      [],
                      junction.junctionId,
                    ))
              .secret();
    }
    return ReferencePair(secret);
  }

  String encodeAddress(List<int> bytes, int prefix) =>
      citizenCc58FromAccountIdBytes(testCitizenNetwork, bytes);
}

class ReferencePublicKey {
  ReferencePublicKey(this.bytes);
  final Uint8List bytes;
}

class ReferencePair {
  ReferencePair(this.secret);
  final reference.SecretKey secret;
  int cc58Format = 2027;
  Uint8List bytes() => Uint8List.fromList(secret.public().encode());
  ReferencePublicKey get publicKey => ReferencePublicKey(bytes());
  String get address =>
      citizenCc58FromAccountIdBytes(testCitizenNetwork, bytes());
  Uint8List sign(Uint8List message) =>
      reference.Sr25519.sign(secret, message).encode();
  bool verify(Uint8List message, Uint8List signature) =>
      reference.Sr25519.verify(
        secret.public(),
        reference.Signature.fromBytes(signature),
        message,
      ).$1;
}
