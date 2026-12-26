import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' hide Task;
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/core/network/auth_interceptor.dart';
import 'package:syncup/core/sync/pull_merge.dart';
import 'package:syncup/core/sync/server_changes.dart';
import 'package:syncup/core/sync/sync_manager.dart';
import 'package:syncup/features/attendance/domain/repositories/attendance_repository.dart';
import 'package:syncup/features/tasks/domain/repositories/task_repository.dart';
import 'package:syncup/features/tasks/domain/repositories/task_series_repository.dart';

class _MockTasks extends Mock implements TaskRepository {}

class _MockSeries extends Mock implements TaskSeriesRepository {}

class _MockAttendance extends Mock implements AttendanceRepository {}

/// Keeps a place, and runs what it is given straight away.
class _FakeSync extends Fake implements SyncManager {
  String? cursor;

  @override
  String? cursorFor(String userId) => cursor;

  @override
  void saveCursor(String userId, String cursor) => this.cursor = cursor;

  @override
  T saveTogether<T>(T Function() save) => save();

  @override
  Future<T> download<T>(Future<T> Function(Future<void> Function() send) fetch) =>
      fetch(() async {});
}

Map<String, dynamic> _answer({bool full = false, List<String> gone = const []}) => {
      'cursor': 'next',
      'full': full,
      'tasks': [
        {'id': 't', 'user_id': 'me', 'title': 'Read', 'priority': 'low'},
      ],
      'task_series': const <Map<String, dynamic>>[],
      'subjects': const <Map<String, dynamic>>[],
      'attendance_sessions': const <Map<String, dynamic>>[],
      'deleted': {
        'task': gone,
        'task_series': const <String>[],
        'subject': const <String>[],
        'attendance_session': const <String>[],
      },
    };

void main() {
  const nothing = (changed: false, skipped: false);
  late _MockTasks tasks;
  late _MockSeries series;
  late _MockAttendance attendance;
  late _FakeSync sync;
  late List<RequestOptions> asked;
  late FutureOr<Response<Map<String, dynamic>>> Function(RequestOptions) answer;
  late ServerChanges changes;

  setUp(() {
    tasks = _MockTasks();
    series = _MockSeries();
    attendance = _MockAttendance();
    sync = _FakeSync();
    asked = [];
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))
      ..interceptors.add(InterceptorsWrapper(onRequest: (o, handler) async {
        asked.add(o);
        try {
          handler.resolve(await answer(o));
        } on DioException catch (e) {
          handler.reject(e);
        }
      }));
    changes = ServerChanges(dio, sync, tasks, series, attendance);

    when(() => tasks.applyRemote(any(), any(),
        full: any(named: 'full'),
        deleted: any(named: 'deleted'))).thenReturn(nothing);
    when(() => series.applyRemote(any(), any(),
        full: any(named: 'full'),
        deleted: any(named: 'deleted'))).thenReturn(nothing);
    when(() => attendance.applyRemote(any(), any(), any(),
        full: any(named: 'full'),
        deletedSubjects: any(named: 'deletedSubjects'),
        deletedSessions: any(named: 'deletedSessions'))).thenReturn(nothing);
  });

  void answers(Map<String, dynamic> body) => answer = (o) =>
      Response(requestOptions: o, statusCode: 200, data: body);
  void taskResult(PullResult result) => when(() => tasks.applyRemote(
      any(), any(),
      full: any(named: 'full'),
      deleted: any(named: 'deleted'))).thenReturn(result);

  test('asks for everything first, then from where it got to', () async {
    answers(_answer(full: true));
    await changes.pull('me');
    answers(_answer());
    await changes.pull('me');

    expect(asked.map((r) => r.queryParameters), [
      <String, dynamic>{},
      {'since': 'next'},
    ]);
    expect(asked.first.extra[AuthInterceptor.ownerKey], 'me');
  });

  test('passes on what kind of answer it was, and what is gone', () async {
    answers(_answer(gone: ['old']));
    taskResult((changed: true, skipped: false));

    expect(await changes.pull('me'), const Right<Failure, bool>(true));
    final call = verify(() => tasks.applyRemote('me', captureAny(),
        full: captureAny(named: 'full'),
        deleted: captureAny(named: 'deleted'))).captured;
    expect((call[0] as List).single.title, 'Read');
    expect(call[1], isFalse);
    expect(call[2], {'old'});
  });

  test('stays where it was if anything had to be passed over', () async {
    sync.cursor = 'before';
    answers(_answer());
    taskResult((changed: true, skipped: true));
    await changes.pull('me');
    expect(sync.cursor, 'before');
  });

  test('saves nothing from an answer it cannot read', () async {
    answers(_answer()..['subjects'] = [<String, dynamic>{'id': 7}]);

    expect((await changes.pull('me')).isLeft(), isTrue);
    expect(sync.cursor, isNull);
    verifyNever(() => tasks.applyRemote(any(), any(),
        full: any(named: 'full'), deleted: any(named: 'deleted')));
  });

  test('one request serves everyone asking at once, but not someone else',
      () async {
    final reply = Completer<void>();
    answer = (o) async {
      await reply.future;
      return Response(requestOptions: o, statusCode: 200, data: _answer());
    };
    final all = [changes.pull('me'), changes.pull('me'), changes.pull('you')];
    reply.complete();
    await Future.wait(all);
    expect(asked, hasLength(2));
  });

  test('a server without it is asked the old way', () async {
    answer = (o) => throw DioException.badResponse(
        statusCode: 404,
        requestOptions: o,
        response: Response(requestOptions: o, statusCode: 404));
    when(() => series.pullFromServer('me'))
        .thenAnswer((_) async => const Right(false));
    when(() => tasks.pullFromServer('me'))
        .thenAnswer((_) async => const Right(true));
    when(() => attendance.pullFromServer('me'))
        .thenAnswer((_) async => const Right(false));

    expect(await changes.pull('me'), const Right<Failure, bool>(true));
    expect(sync.cursor, isNull);
  });

  test('any other failure is just a failure', () async {
    answer = (o) => throw DioException(
        requestOptions: o, type: DioExceptionType.connectionError);
    expect((await changes.pull('me')).isLeft(), isTrue);
    verifyNever(() => tasks.pullFromServer(any()));
  });
}
