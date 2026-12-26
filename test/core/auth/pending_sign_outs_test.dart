import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/auth/pending_sign_outs.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

typedef _Request = ({String path, String? auth, Map<String, dynamic> body});

/// A server with one rule per test, recording what it is asked.
class _Server implements HttpClientAdapter {
  final requests = <_Request>[];
  FutureOr<(int, Map<String, dynamic>)> Function(_Request) answer =
      (_) => (204, const <String, dynamic>{});

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final request = (
      path: options.path,
      auth: options.headers['Authorization'] as String?,
      body: Map<String, dynamic>.from(options.data as Map),
    );
    requests.add(request);
    final (status, body) = await answer(request);
    return ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Map<String, String> stored;
  late _Server server;
  late PendingSignOuts signOuts;

  setUp(() {
    stored = {};
    final storage = _MockStorage();
    when(() => storage.read(key: any(named: 'key')))
        .thenAnswer((i) async => stored[i.namedArguments[#key]]);
    when(() => storage.write(
        key: any(named: 'key'), value: any(named: 'value'))).thenAnswer(
      (i) async => stored[i.namedArguments[#key] as String] =
          i.namedArguments[#value] as String,
    );
    when(() => storage.delete(key: any(named: 'key')))
        .thenAnswer((i) async => stored.remove(i.namedArguments[#key]));
    server = _Server();
    signOuts = PendingSignOuts(storage,
        dio: Dio(BaseOptions(baseUrl: 'https://api.test'))
          ..httpClientAdapter = server);
  });

  Never offline() => throw DioException(
      requestOptions: RequestOptions(), type: DioExceptionType.connectionError);

  test('straight away: one request, as the session being ended', () async {
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver(pushToken: 'phone');

    expect(server.requests, hasLength(1));
    expect(server.requests.single.path, '/auth/logout');
    expect(server.requests.single.auth, 'Bearer a');
    expect(server.requests.single.body,
        {'refresh_token': 'r', 'fcm_token': 'phone'});
    expect(stored, isEmpty);
  });

  test('kept while the server cannot be reached, and gone once it can',
      () async {
    server.answer = (_) => offline();
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver();
    expect(stored, isNotEmpty);

    server.answer = (_) => (503, const <String, dynamic>{});
    await signOuts.deliver();
    expect(stored, isNotEmpty);

    server.answer = (_) => (204, const <String, dynamic>{});
    await signOuts.deliver();
    expect(stored, isEmpty);
  });

  test('late: renews the session just to end it', () async {
    server.answer = (r) => switch ((r.path, r.auth)) {
          ('/auth/refresh', _) => (
              200,
              {'access_token': 'a2', 'refresh_token': 'r2'}
            ),
          ('/auth/logout', 'Bearer a2') => (204, const <String, dynamic>{}),
          _ => (401, const <String, dynamic>{}),
        };
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver();

    expect(server.requests.last.body, {'refresh_token': 'r2'});
    expect(stored, isEmpty);
  });

  test('a renewed token is not lost if the connection drops there', () async {
    var up = false;
    server.answer = (r) {
      if (r.path == '/auth/refresh') {
        return (200, {'access_token': 'a2', 'refresh_token': 'r2'});
      }
      if (r.auth == 'Bearer a') return (401, const <String, dynamic>{});
      return up ? (204, const <String, dynamic>{}) : offline();
    };
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver();
    expect(stored.values.single, contains('r2'));

    up = true;
    server.requests.clear();
    await signOuts.deliver();
    expect(server.requests.single.body['refresh_token'], 'r2');
    expect(stored, isEmpty);
  });

  test('a session that is already over needs nothing more', () async {
    server.answer = (_) => (401, const <String, dynamic>{});
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver();
    expect(stored, isEmpty);
  });

  test('one that fails does not hold up another', () async {
    server.answer =
        (r) => r.auth == 'Bearer a1' ? (500, const <String, dynamic>{}) : (204, const <String, dynamic>{});
    await signOuts.add(refreshToken: 'r1', accessToken: 'a1');
    await signOuts.add(refreshToken: 'r2', accessToken: 'a2');
    await signOuts.deliver();

    expect(stored.values.single, contains('r1'));
    expect(stored.values.single, isNot(contains('r2')));
  });

  test('signing out while an earlier one is being delivered loses neither',
      () async {
    final gate = Completer<void>();
    server.answer = (r) async {
      await gate.future;
      return (204, const <String, dynamic>{});
    };
    await signOuts.add(refreshToken: 'r1', accessToken: 'a1');
    final delivery = signOuts.deliver();
    await pumpEventQueue();
    await signOuts.add(refreshToken: 'r2', accessToken: 'a2');
    gate.complete();
    await delivery;
    expect(stored.values.single, contains('r2'));

    await signOuts.deliver();
    expect(stored, isEmpty);
  });

  /// By then this phone may be signed in again, on the same push token.
  test('a late one never names the push token', () async {
    server.answer = (_) => offline();
    await signOuts.add(refreshToken: 'r', accessToken: 'a');
    await signOuts.deliver(pushToken: 'phone');

    server.answer = (_) => (204, const <String, dynamic>{});
    server.requests.clear();
    await signOuts.deliver();
    expect(server.requests.single.body, {'refresh_token': 'r'});
  });
}
