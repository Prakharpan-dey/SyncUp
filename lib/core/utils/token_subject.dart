import 'dart:convert';

/// The account id an access token was issued to, or null if it has none.
///
/// Read from the token itself rather than from auth state, because the token is
/// what the server goes by: whatever is sent with it lands in this account. The
/// signature is not checked — that is the server's job, and nothing here grants
/// access.
String? tokenSubject(String? token) {
  final parts = token?.split('.');
  if (parts == null || parts.length != 3) return null;
  try {
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final subject = claims is Map ? claims['sub'] : null;
    return subject is String && subject.isNotEmpty ? subject : null;
  } on FormatException {
    return null;
  }
}
