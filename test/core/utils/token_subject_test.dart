import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/utils/token_subject.dart';

String _token(Object claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part(claims)}.signature';
}

void main() {
  test('reads the account id, whatever the padding', () {
    for (final id in ['a', 'ab', 'abc', 'abcd']) {
      expect(tokenSubject(_token({'sub': id, 'sid': 'x'})), id);
    }
  });

  test('anything else has no account', () {
    for (final bad in [
      null,
      '',
      'nonsense',
      'a.b.c',
      '..',
      _token({'sid': 'x'}),
      _token({'sub': 7}),
      _token({'sub': ''}),
      _token(['sub']),
    ]) {
      expect(tokenSubject(bad), isNull, reason: '$bad');
    }
  });
}
