import 'package:fpdart/fpdart.dart' hide Task, Order;
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/core/storage/models/task_series_ob.dart';
import 'package:syncup/core/storage/object_box_store.dart';
import 'package:syncup/core/sync/pull_merge.dart';
import 'package:syncup/core/sync/sync_manager.dart';
import 'package:syncup/features/tasks/data/datasources/task_series_remote_datasource.dart';
import 'package:syncup/features/tasks/data/models/task_series_dto.dart';
import 'package:syncup/features/tasks/domain/entities/task.dart';
import 'package:syncup/features/tasks/domain/entities/task_series.dart';
import 'package:syncup/features/tasks/domain/repositories/task_series_repository.dart';
import 'package:syncup/objectbox.g.dart';

/// Local-first, exactly like tasks: ObjectBox is the source of truth the UI
/// reads, and the server is a mirror written through the sync outbox.
class TaskSeriesRepositoryImpl implements TaskSeriesRepository {
  final TaskSeriesRemoteDataSource _remote;
  final ObjectBoxStore _store;
  final SyncManager _syncManager;

  TaskSeriesRepositoryImpl(this._remote, this._store, this._syncManager);

  Box<TaskSeriesOB> get _box => _store.box<TaskSeriesOB>();

  TaskSeries _obToDomain(TaskSeriesOB ob) => TaskSeries(
        id: ob.id,
        userId: ob.userId,
        title: ob.title,
        description: ob.description,
        priority: TaskPriority.values.byName(ob.priority),
        tags: ob.tags,
        weekdays: parseWeekdays(ob.weekdaysCsv),
        dueMinutes: ob.dueMinutes,
        startsOn: ob.startsOn,
        endsOn: ob.endsOn,
        active: ob.active,
        generatedThrough: ob.generatedThrough,
        createdAt: ob.createdAt,
        updatedAt: ob.updatedAt,
      );

  TaskSeriesOB _domainToOb(TaskSeries s, {bool isSynced = false}) {
    // Preserve the ObjectBox internal id if this series already exists locally.
    final q = _box.query(TaskSeriesOB_.id.equals(s.id)).build();
    final existing = q.findFirst();
    q.close();

    return _toOb(s, obId: existing?.obId ?? 0, isSynced: isSynced);
  }

  TaskSeriesOB _toOb(TaskSeries s, {required int obId, required bool isSynced}) {
    return TaskSeriesOB(
      obId: obId,
      id: s.id,
      userId: s.userId,
      title: s.title,
      description: s.description,
      priority: s.priority.name,
      tags: s.tags,
      weekdaysCsv: formatWeekdays(s.weekdays),
      dueMinutes: s.dueMinutes,
      startsOn: s.startsOn,
      endsOn: s.endsOn,
      active: s.active,
      generatedThrough: s.generatedThrough,
      isSynced: isSynced,
      updatedAt: s.updatedAt,
      createdAt: s.createdAt,
    );
  }

  void _queue(
    String operationType, {
    required String? ownerId,
    required String entityId,
    required Map<String, dynamic> payload,
  }) =>
      _syncManager.enqueue(
        ownerId: ownerId,
        operationType: operationType,
        entityType: 'task_series',
        entityId: entityId,
        payload: payload,
      );

  @override
  Future<Either<Failure, bool>> pullFromServer(String userId) async {
    try {
      return Right(await _syncManager.download((_) => _pull(userId)));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  Future<bool> _pull(String userId) async {
    final remote = [
      for (final json in await _remote.getSeries(userId))
        TaskSeriesDto.fromJson(json).toDomain(),
    ];
    return applyRemote(userId, remote, full: true).changed;
  }

  @override
  PullResult applyRemote(
    String userId,
    List<TaskSeries> all, {
    required bool full,
    Set<String> deleted = const {},
  }) {
    final remote = all.where((s) => s.userId == userId).toList();

    _syncManager.claimDeletes(userId, 'task_series', remote.map((s) => s.id));
    final q = _box.query(TaskSeriesOB_.userId.equals(userId)).build();
    final local = q.find();
    q.close();

    final plan = planPull(
      local: [
        for (final o in local)
          (id: o.id, isSynced: o.isSynced, updatedAt: o.updatedAt),
      ],
      remote: [for (final s in remote) (id: s.id, updatedAt: s.updatedAt)],
      queued: _syncManager.queuedEntityIds('task_series'),
      full: full,
      deleted: deleted,
    );
    if (plan.take.isEmpty && plan.remove.isEmpty) {
      return (changed: false, skipped: plan.skipped);
    }

    _store.store.runInTransaction(TxMode.write, () {
      for (final s in remote) {
        if (plan.take.contains(s.id)) _box.put(_domainToOb(s, isSynced: true));
      }
      _box.removeMany([
        for (final o in local)
          if (plan.remove.contains(o.id)) o.obId,
      ]);
    });
    return (changed: true, skipped: plan.skipped);
  }

  @override
  Future<Either<Failure, List<TaskSeries>>> getSeries(String userId) async {
    try {
      final q = _box.query(TaskSeriesOB_.userId.equals(userId)).build();
      final all = q.find();
      q.close();
      return Right(all.map(_obToDomain).toList());
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, TaskSeries>> createSeries(TaskSeries series) async {
    try {
      _syncManager.commit(() {
        _box.put(_domainToOb(series));
        _queue('CREATE',
            ownerId: series.userId,
            entityId: series.id,
            payload: TaskSeriesDto.fromDomain(series).toJson());
      });
      return Right(series);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, TaskSeries>> updateSeries(TaskSeries series) async {
    try {
      final updated = series.copyWith(updatedAt: DateTime.now());
      _syncManager.commit(() {
        _box.put(_domainToOb(updated));
        _queue('UPDATE',
            ownerId: series.userId,
            entityId: series.id,
            payload: TaskSeriesDto.fromDomain(updated).toEditJson());
      });
      return Right(updated);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> deleteSeries(String seriesId,
      {bool deletePending = false}) async {
    try {
      final q = _box.query(TaskSeriesOB_.id.equals(seriesId)).build();
      final local = q.findFirst();
      q.close();

      _syncManager.commit(() {
        if (local != null) _box.remove(local.obId);
        _queue('DELETE',
            ownerId: local?.userId,
            entityId: seriesId,
            // The flag rides in the payload, so a delete sent later still takes
            // the pending days with it.
            payload: {'id': seriesId, if (deletePending) 'pending': 'delete'});
      });
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }
}
