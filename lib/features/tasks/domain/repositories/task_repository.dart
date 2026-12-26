import 'package:fpdart/fpdart.dart' hide Task;
import '../../../../core/error/failures.dart';
import '../../../../core/sync/pull_merge.dart';
import '../entities/task.dart';

abstract interface class TaskRepository {
  Future<Either<Failure, List<Task>>> getTasksForToday(String userId);
  Future<Either<Failure, List<Task>>> getUpcomingTasks(String userId);
  Future<Either<Failure, Task>> createTask(Task task);

  /// Writes a batch of generated occurrences in one local write, queueing each
  /// for upload rather than pushing them individually.
  Future<Either<Failure, List<Task>>> createOccurrences(List<Task> tasks);

  /// Which of [ids] already exist locally. Synchronous: ObjectBox reads are.
  Set<String> existingTaskIds(Iterable<String> ids);
  Future<Either<Failure, Task>> updateTask(Task task);
  Future<Either<Failure, Task>> toggleCompletion(Task task);
  Future<Either<Failure, void>> deleteTask(String taskId);

  /// Local only: removes [seriesId]'s pending days and detaches its completed
  /// ones. No outbox traffic — the server does the same itself when the series
  /// is deleted with its pending days.
  Future<Either<Failure, void>> removeSeriesLocally(String seriesId);

  /// Brings the server's copy of [userId]'s tasks down to the device. For a
  /// signed-in account only. True when anything on the device changed.
  Future<Either<Failure, bool>> pullFromServer(String userId);

  /// Merges what the server sent into this phone's tasks: everything there is
  /// with [full], otherwise only what changed, with what is gone in [deleted].
  PullResult applyRemote(String userId, List<Task> all,
      {required bool full, Set<String> deleted = const {}});
}