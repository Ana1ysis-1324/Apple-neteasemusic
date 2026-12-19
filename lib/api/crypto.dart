/// 网易云音乐 weapi / eapi 加密实现（纯 Dart，跨平台）
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

const _iv = '0102030405060708';
const _presetKey = '0CoJUm6Qyw8W8jud';
const _eapiKey = 'e82ckenh8dichen8';
const _base62 = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

/// 网易云 weapi 使用的 RSA 公钥（1024 位，模数与指数 e=65537）
const _rsaModulusHex =
    'e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';

Uint8List _aesCbcPkcs7(Uint8List data, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()));
  cipher.init(true, PaddedBlockCipherParameters(ParametersWithIV(KeyParameter(key), iv), null));
  return cipher.process(data);
}

Uint8List _aesEcbPkcs7(Uint8List data, Uint8List key) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), ECBBlockCipher(AESEngine()));
  cipher.init(true, PaddedBlockCipherParameters(KeyParameter(key), null));
  return cipher.process(data);
}

String _toHex(Uint8List bytes, {bool upper = false}) {
  final sb = StringBuffer();
  for (final b in bytes) {
    var h = b.toRadixString(16).padLeft(2, '0');
    if (upper) h = h.toUpperCase();
    sb.write(h);
  }
  return sb.toString();
}

String _aesCbcBase64(String text, String key) {
  final out = _aesCbcPkcs7(Uint8List.fromList(utf8.encode(text)), Uint8List.fromList(utf8.encode(key)), Uint8List.fromList(utf8.encode(_iv)));
  return base64.encode(out);
}

String _aesEcbHex(String text, String key) {
  final out = _aesEcbPkcs7(Uint8List.fromList(utf8.encode(text)), Uint8List.fromList(utf8.encode(key)));
  return _toHex(out, upper: true);
}

String _rsaEncrypt(String str) {
  final engine = PKCS1Encoding(RSAEngine());
  final pubKey = RSAPublicKey(BigInt.parse(_rsaModulusHex, radix: 16), BigInt.from(65537));
  engine.init(true, PublicKeyParameter<RSAPublicKey>(pubKey));
  final out = engine.process(Uint8List.fromList(ascii.encode(str)));
  return _toHex(out);
}

/// weapi：AES-CBC 两次 + RSA
Map<String, String> weapiEncrypt(Map<String, dynamic> object) {
  final text = jsonEncode(object);
  final rnd = Random.secure();
  var secret = '';
  for (var i = 0; i < 16; i++) {
    secret += _base62[rnd.nextInt(62)];
  }
  final first = _aesCbcBase64(text, _presetKey);
  final params = _aesCbcBase64(first, secret);
  final reversed = secret.split('').reversed.join();
  return {'params': params, 'encSecKey': _rsaEncrypt(reversed)};
}

/// eapi：AES-ECB + MD5 校验串
Map<String, String> eapiEncrypt(String apiPath, Object? object) {
  final text = object is String ? object : jsonEncode(object ?? {});
  final message = 'nobody${apiPath}use${text}md5forencrypt';
  final digest = crypto.md5.convert(utf8.encode(message)).toString();
  final data = '$apiPath-36cd479b6b5-$text-36cd479b6b5-$digest';
  return {'params': _aesEcbHex(data, _eapiKey)};
}

String md5Hex(String text) => crypto.md5.convert(utf8.encode(text)).toString();

/// 登录设备 ID 混淆（匿名注册用）
String cloudMusicEncodeId(String id) {
  const key = '3go8&\$8*3*3h0k(2)2';
  final xored = StringBuffer();
  for (var i = 0; i < id.length; i++) {
    xored.writeCharCode(id.codeUnitAt(i) ^ key.codeUnitAt(i % key.length));
  }
  return base64.encode(utf8.encode(xored.toString()));
}
