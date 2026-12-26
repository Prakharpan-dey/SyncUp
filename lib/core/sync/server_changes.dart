import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fpdart/fpdart.dart' hide Task;

import '../../features/attendance/data/models/attendance_session_dto.dart';
import '../../features/attendance/data/models/subject_dto.dart';
import '../../features/attendance/di/attendance_providers.dart';
import '../../features/attendance/domain/repositories/attendance_repository.dart';
import '../../features/tasks/data/models/task_dto.dart';
import '../../features/tasks/data/models/task_series_dto.dart';
import '../../features/tasks/di/task_providers.dart';
import '../../features/tasks/domain/repositories/task_repository.dart';
import '../../features/tasks/domain/repositories/task_series_repository.dart';
import '../di/core_providers.dart';
import '../error/error_mapper.dart';
import '../error/failures.dart';
import '../network/auth_interceptor.dart';
import 'sync_manager.dart';

/// Brings an account's tasks, repeating tasks, subjects and classes down to this
/// phone in one request, asking only for what has changed since the last one.
///
/// It used to fetch everything every time: all tasks, all rules, all subjects,
/// and then each subject's classes with a request of their own.
class ServerChanges {
  final Dio _dio;
  final SyncManager _sync;
  final TaskRepository _tasks;
  final TaskSeriesRepository _series;
  final AttendanceRepository _attendance;

  ServerChanges(
    this._dio,
    this._sync,
    this._tasks,
    this._series,
    this._attendance,
  );

  /// A pull under way. Home wants both tasks and attendance as it opens, and one
  /// answer has both.
  ({String userId, Future<Either<Failure, bool>> result})? _running;

  /// Right(true) when anything on this phone changed.
  Future<Either<Failure, bool>> pull(String userId) {
    final running = _running;
    if (running != null && running.userId == userId) return running.result;

    late final Future<Either<Failure, bool>> result;
    result = _pull(userId).whenComplete(() {
      if (identical(_running?.result, result)) _running = null;
    });
    _running = (userId: userId, result: result);
    return result;
  }

  Future<Either<Failure, bool>> _pull(String userId) async {
    try {
      return Right(await _sync.download((_) => _fetch(userId)));
    } on DioException catch (e) {
      // A server from before this existed, or put back to one.
      if (e.response?.statusCode == 404) return _pullEverything(userId);
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  Future<bool> _fetch(String userId) async {
    final since = _sync.cursorFor(userId);
    final response = await _dio.get<Map<String, dynamic>>(
      '/sync',
      queryParameters: {'since': ?since},
      options: Options(extra: {AuthInterceptor.ownerKey: userId}),
    );

    final data = response.data!;
    List<Map<String, dynamic>> rows(String key) =>
        (data[key] as List).cast<Map<String, dynamic>>();
    final deleted = data['deleted'] as Map<String, dynamic>;
    Set<String> gone(String type) =>
        (deleted[type] as List).cast<String>().toSet();

    // Read before anything is saved, so an answer that makes no sense part way
    // through changes nothing.
    final full = data['full'] as bool;
    final cursor = data['cursor'] as String;
    final series = [
      for (final r in rows('task_series')) TaskSeriesDto.fromJson(r).toDomain(),
    ];
    final tasks = [
      for (final r in rows('tasks')) TaskDto.fromJson(r).toDomain(),
    ];
    final subjects = [
      for (final r in rows('subjects')) SubjectDto.fromJson(r).toDomain(),
    ];
    final sessions = [
      for (final r in rows('attendance_sessions'))
        AttendanceSessionDto.fromJson(r).toDomain(),
    ];

    // Nothing in here waits, so the queue cannot change under it.
    return _sync.saveTogether(() {
      final results = [
        _series.applyRemote(userId, series,
            full: full, deleted: gone('task_series')),
        _tasks.applyRemote(userId, tasks, full: full, deleted: gone('task')),
        _attendance.applyRemote(
          userId,
          subjects,
          sessions,
          full: full,
          deletedSubjects: gone('subject'),
          deletedSessions: gone('attendance_session'),
        ),
      ];

      // Only once all of it is in. What was passed over for a change still
      // waiting to be sent has to be offered again, so the place stays put.
      if (!results.any((r) => r.skipped)) _sync.saveCursor(userId, cursor);
      return results.any((r) => r.changed);
    });
  }

  /// The way it was done before, a list at a time.
  Future<Either<Failure, bool>> _pullEverything(String userId) async {
    var changed = false;
    for (final pull in [
      _series.pullFromServer,
      _tasks.pullFromServer,
      (String id) => _attendance.pullFromServer(id),
    ]) {
      final result = await pull(userId);
      if (result.isLeft()) return result;
      changed |= result.getOrElse((_) => false);
    }
    return Right(changed);
  }
}

final serverChangesProvider = Provider<ServerChanges>((ref) => ServerChanges(
      ref.watch(dioClientProvider).dio,
      ref.watch(syncManagerProvider),
      ref.watch(taskRepositoryProvider),
      ref.watch(taskSeriesRepositoryProvider),
      ref.watch(attendanceRepositoryProvider),
    ));
