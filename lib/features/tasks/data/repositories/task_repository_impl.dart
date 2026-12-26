import 'package:fpdart/fpdart.dart' hide Task, Order;
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/core/storage/models/task_ob.dart';
import 'package:syncup/core/storage/object_box_store.dart';
import 'package:syncup/core/sync/pull_merge.dart';
import 'package:syncup/core/sync/sync_manager.dart';
import 'package:syncup/features/tasks/data/datasources/task_remote_datasource.dart';
import 'package:syncup/features/tasks/data/models/task_dto.dart';
import 'package:syncup/features/tasks/domain/entities/task.dart';
import 'package:syncup/features/tasks/domain/repositories/task_repository.dart';
import 'package:syncup/objectbox.g.dart';

class TaskRepositoryImpl implements TaskRepository {
  final TaskRemoteDataSource _remote;
  final ObjectBoxStore _store;
  final SyncManager _syncManager;

  TaskRepositoryImpl(this._remote, this._store, this._syncManager);

  // helpers

  Box<TaskOB> get _box => _store.box<TaskOB>();

  Task _obToDomain(TaskOB ob) => Task(
        id: ob.id,
        userId: ob.userId,
        title: ob.title,
        description: ob.description,
        dueDate: ob.dueDate,
        priority: TaskPriority.values.byName(ob.priority),
        status: TaskStatus.values.byName(ob.status),
        tags: ob.tags,
        completedAt: ob.completedAt,
        seriesId: ob.seriesId,
        sharingOverride: ob.sharingOverride,
        dueMinutes: ob.dueMinutes,
        createdAt: ob.createdAt,
        updatedAt: ob.updatedAt,
      );

  TaskOB _domainToOb(Task task, {bool isSynced = false}) {
    // Preserve ObjectBox internal id if the entity already exists locally
    final q = _box.query(TaskOB_.id.equals(task.id)).build();
    final existing = q.findFirst();
    q.close();

    return _toOb(task, obId: existing?.obId ?? 0, isSynced: isSynced);
  }

  TaskOB _toOb(Task task, {required int obId, required bool isSynced}) {
    return TaskOB(
      obId: obId,
      id: task.id,
      userId: task.userId,
      title: task.title,
      description: task.description,
      dueDate: task.dueDate,
      priority: task.priority.name,
      status: task.status.name,
      tags: task.tags,
      completedAt: task.completedAt,
      seriesId: task.seriesId,
      sharingOverride: task.sharingOverride,
      dueMinutes: task.dueMinutes,
      isSynced: isSynced,
      updatedAt: task.updatedAt,
      createdAt: task.createdAt,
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
        entityType: 'task',
        entityId: entityId,
        payload: payload,
      );

  // interface methods 

  @override
  Future<Either<Failure, Task>> createTask(Task task) async {
    try {
      _syncManager.commit(() {
        _box.put(_domainToOb(task));
        _queue('CREATE',
            ownerId: task.userId,
            entityId: task.id,
            payload: TaskDto.fromDomain(task).toJson());
      });
      return Right(task);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  /// Which of [ids] already exist locally.
  ///
  /// One query for the whole batch: occurrence generation checks a fortnight of
  /// candidate ids on every app open, and a lookup each would be 14 round trips
  /// through ObjectBox for nothing.
  @override
  Set<String> existingTaskIds(Iterable<String> ids) {
    final list = ids.toList();
    if (list.isEmpty) return {};
    final q = _box.query(TaskOB_.id.oneOf(list)).build();
    final found = q.find().map((e) => e.id).toSet();
    q.close();
    return found;
  }

  /// Writes a batch of generated occurrences and queues them for upload.
  ///
  /// All in one step, so closing the app partway cannot leave half a fortnight.
  @override
  Future<Either<Failure, List<Task>>> createOccurrences(List<Task> tasks) async {
    if (tasks.isEmpty) return const Right([]);
    try {
      _syncManager.commit(() {
        _box.putMany(tasks.map((t) => _domainToOb(t)).toList());
        for (final task in tasks) {
          _queue('CREATE',
              ownerId: task.userId,
              entityId: task.id,
              payload: TaskDto.fromDomain(task).toJson());
        }
      });

      return Right(tasks);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, List<Task>>> getTasksForToday(String userId) async {
    try {
      // Return ALL tasks for this user (both pending and completed)
      final q = _box
          .query(TaskOB_.userId.equals(userId))
          .order(TaskOB_.createdAt, flags: Order.descending)
          .build();
      final all = q.find();
      q.close();

      return Right(all.map(_obToDomain).toList());
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, List<Task>>> getUpcomingTasks(String userId) async {
    try {
      final now = DateTime.now();
      final endOfToday = DateTime(now.year, now.month, now.day + 1);

      final q = _box
          .query(TaskOB_.userId.equals(userId))
          .order(TaskOB_.dueDate)
          .build();
      final all = q.find();
      q.close();

      final upcoming = all.where((t) {
        return t.dueDate != null &&
            t.dueDate!
                .isAfter(endOfToday.subtract(const Duration(seconds: 1)));
      }).toList();

      return Right(upcoming.map(_obToDomain).toList());
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Task>> updateTask(Task task) async {
    try {
      final updated = task.copyWith(updatedAt: DateTime.now());
      _syncManager.commit(() {
        _box.put(_domainToOb(updated));
        _queue('UPDATE',
            ownerId: task.userId,
            entityId: task.id,
            payload: TaskDto.fromDomain(updated).toEditJson());
      });
      return Right(updated);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Task>> toggleCompletion(Task task) async {
    try {
      final isNowCompleted = task.status == TaskStatus.pending;
      final toggled = task.copyWith(
        status: isNowCompleted ? TaskStatus.completed : TaskStatus.pending,
        completedAt: isNowCompleted ? DateTime.now() : null,
        updatedAt: DateTime.now(),
      );

      // TOGGLE, not UPDATE: the update endpoint cannot change status, so a
      // PATCH here left the server's copy pending forever. It says which state
      // is wanted rather than "flip it", because the queue may send it twice,
      // and when it was ticked, because that may be long before it is sent.
      _syncManager.commit(() {
        _box.put(_domainToOb(toggled));
        _queue('TOGGLE',
            ownerId: task.userId,
            entityId: task.id,
            payload: {
              'completed': isNowCompleted,
              if (toggled.completedAt != null)
                'completed_at': toggled.completedAt!.toUtc().toIso8601String(),
            });
      });
      return Right(toggled);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> removeSeriesLocally(String seriesId) async {
    try {
      final q = _box.query(TaskOB_.seriesId.equals(seriesId)).build();
      final rows = q.find();
      q.close();

      final pending = <int>[];
      final completed = <TaskOB>[];
      for (final row in rows) {
        if (row.status == TaskStatus.completed.name) {
          row.seriesId = null;
          completed.add(row);
        } else {
          pending.add(row.obId);
        }
      }
      _box.removeMany(pending);
      _box.putMany(completed);
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> deleteTask(String taskId) async {
    try {
      final q = _box.query(TaskOB_.id.equals(taskId)).build();
      final local = q.findFirst();
      q.close();

      _syncManager.commit(() {
        if (local != null) _box.remove(local.obId);
        _queue('DELETE',
            ownerId: local?.userId, entityId: taskId, payload: {'id': taskId});
      });
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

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
      for (final json in await _remote.getTasks(userId))
        TaskDto.fromJson(json).toDomain(),
    ];
    return applyRemote(userId, remote, full: true).changed;
  }

  @override
  PullResult applyRemote(
    String userId,
    List<Task> all, {
    required bool full,
    Set<String> deleted = const {},
  }) {
    final remote = all.where((t) => t.userId == userId).toList();

    _syncManager.claimDeletes(userId, 'task', remote.map((t) => t.id));
    _syncManager.claimDeletes(userId, 'task_series',
        remote.map((t) => t.seriesId).whereType<String>());
    final q = _box.query(TaskOB_.userId.equals(userId)).build();
    final local = q.find();
    q.close();

    // The days of a deleted repeating task are removed here with no upload of
    // their own: the server drops them when it hears about the series. Until
    // then they are still in its list, and taking them would bring them back.
    final deletedSeries = _syncManager.queuedDeletes('task_series');

    final plan = planPull(
      local: [
        for (final o in local)
          (id: o.id, isSynced: o.isSynced, updatedAt: o.updatedAt),
      ],
      remote: [for (final t in remote) (id: t.id, updatedAt: t.updatedAt)],
      queued: {
        ..._syncManager.queuedEntityIds('task'),
        for (final t in remote)
          if (deletedSeries.contains(t.seriesId)) t.id,
      },
      full: full,
      deleted: deleted,
    );
    if (plan.take.isEmpty && plan.remove.isEmpty) {
      return (changed: false, skipped: plan.skipped);
    }

    final taken = remote.where((t) => plan.take.contains(t.id)).toList();
    final existing = _obIdsFor(taken.map((t) => t.id));
    _store.store.runInTransaction(TxMode.write, () {
      _box.putMany([
        for (final t in taken)
          _toOb(t, obId: existing[t.id] ?? 0, isSynced: true),
      ]);
      _box.removeMany([
        for (final o in local)
          if (plan.remove.contains(o.id)) o.obId,
      ]);
    });
    return (changed: true, skipped: plan.skipped);
  }

  /// ObjectBox ids of the rows already stored under [ids], in one query.
  Map<String, int> _obIdsFor(Iterable<String> ids) {
    final list = ids.toList();
    if (list.isEmpty) return const {};
    final q = _box.query(TaskOB_.id.oneOf(list)).build();
    final found = {for (final o in q.find()) o.id: o.obId};
    q.close();
    return found;
  }
}