import 'dart:convert';

import 'package:crypto/crypto.dart';

/// COES sorts only the top-level keys. Nested JSON retains its field order.
String createWemustSignature(
  Map<String, String?> params, {
  Object? bodyJson,
  String salt = 'teaching-evaluation',
}) {
  final fields = <String, String>{};
  void add(String key, Object? value) {
    if (value == null) return;
    fields[key] = value is Map || value is List
        ? jsonEncode(value)
        : value.toString();
  }

  params.forEach(add);
  if (bodyJson is Map<String, dynamic>) {
    bodyJson.forEach(add);
  } else if (bodyJson is List) {
    for (final (index, value) in bodyJson.indexed) {
      add('$index', value);
    }
  }

  final input = StringBuffer();
  for (final key in fields.keys.toList()..sort()) {
    input.write('$key=${fields[key]}');
  }
  input.write(salt);
  return md5.convert(utf8.encode(input.toString())).toString();
}
