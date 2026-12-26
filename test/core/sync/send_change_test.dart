import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/network/auth_interceptor.dart';
import 'package:syncup/core/sync/send_change.dart';
import 'package:syncup/core/sync/send_outcome.dart';

void main() {
  late Dio dio;
  late List<RequestOptions> sent;

  setUp(() {
    sent = [];
    dio = Dio(BaseOptions(baseUrl: 'https://api.test'))
      ..interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        sent.add(options);
        handler.resolve(Response(requestOptions: options, statusCode: 200));
      }));
  });

  Future<String> send(String type, String op,
      [Map<String, dynamic> payload = const {}]) async {
    await sendChange(dio,
        ownerId: 'a',
        operationType: op,
        entityType: type,
        id: 'x',
        payload: payload);
    return '${sent.last.method} ${sent.last.uri.toString().substring(16)}';
  }

  test('every kind of change goes to its own endpoint, as its owner', () async {
    const inSubject = {'subject_id': 's'};
    expect(await send('task', 'CREATE'), 'POST /tasks');
    expect(await send('task', 'UPDATE'), 'PATCH /tasks/x');
    expect(await send('task', 'DELETE'), 'DELETE /tasks/x');
    expect(await send('task_series', 'CREATE'), 'POST /task-series');
    expect(await send('task_series', 'UPDATE'), 'PATCH /task-series/x');
    expect(await send('task_series', 'DELETE'), 'DELETE /task-series/x');
    expect(await send('task_series', 'DELETE', {'pending': 'delete'}),
        'DELETE /task-series/x?pending=delete');
    expect(await send('subject', 'CREATE'), 'POST /subjects');
    expect(await send('subject', 'UPDATE'), 'PATCH /subjects/x');
    expect(await send('subject', 'DELETE'), 'DELETE /subjects/x');
    expect(await send('attendance_session', 'CREATE', inSubject),
        'POST /subjects/s/sessions');
    expect(await send('attendance_session', 'DELETE', inSubject),
        'DELETE /subjects/s/sessions/x');

    expect(sent.map((r) => r.extra[AuthInterceptor.ownerKey]).toSet(), {'a'});
  });

  /// A PATCH cannot do this: `updateTaskSchema` has no `status` field, so the
  /// server's copy stayed pending and no completion ever reached the feed.
  test('a tick says which state it wants, so it can be sent twice', () async {
    const tick = {'completed': true, 'completed_at': '2026-12-25T10:00:00Z'};

    expect(await send('task', 'TOGGLE', tick), 'POST /tasks/x/toggle');
    expect(sent.single.data, tick);
  });

  test('a tick queued by an older version still has a body', () async {
    // The route answers 400 to a POST with none.
    await send('task', 'TOGGLE');
    expect(sent.single.data, isNotNull);
  });

  group('what an answer means', () {
    SendOutcome on(int? status, [String op = 'CREATE']) =>
        sendOutcome(operationType: op, status: status);

    test('success', () => expect(on(201), SendOutcome.done));

    test('no answer, signed out or told to wait keeps everything', () {
      for (final s in [null, 401, 408, 429]) {
        expect(on(s), SendOutcome.stop, reason: '$s');
      }
    });

    test('a server fault holds back only that change', () {
      for (final s in [500, 502, 503]) {
        expect(on(s), SendOutcome.skip, reason: '$s');
      }
    });

    test('deleting what is already gone counts as deleted', () {
      expect(on(404, 'DELETE'), SendOutcome.done);
      expect(on(404, 'UPDATE'), SendOutcome.refused);
    });

    test('a refusal is final', () {
      for (final s in [400, 403, 409, 422]) {
        expect(on(s), SendOutcome.refused, reason: '$s');
      }
    });
  });
}
