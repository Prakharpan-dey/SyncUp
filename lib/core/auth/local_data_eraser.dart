import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../objectbox.g.dart';
import '../di/core_providers.dart';
import '../storage/models/subject_ob.dart';
import '../storage/object_box_store.dart';

/// Deletes what one person has on this phone, for good.
///
/// "Erase local data" used to only forget the guest's id, and deleting an
/// account only its session. Everything stayed in the database, out of sight,
/// after the app had said it was gone.
class LocalDataEraser {
  final ObjectBoxStore _store;

  LocalDataEraser(this._store);

  /// Removes [userId]'s tasks, repeating tasks, subjects, classes and unsent
  /// changes. Anyone else's on this phone are left alone.
  void erase(String userId) {
    _store.store.runInTransaction(TxMode.write, () {
      final subjects = _ids(SubjectOB_.userId.equals(userId),
          (List<SubjectOB> rows) => [for (final s in rows) s.id]);
      // Classes name their subject, not their owner, so they go first.
      if (subjects.isNotEmpty) {
        _remove(AttendanceSessionOB_.subjectId.oneOf(subjects));
      }
      _remove(SubjectOB_.userId.equals(userId));
      _remove(TaskOB_.userId.equals(userId));
      _remove(TaskSeriesOB_.userId.equals(userId));
      _remove(SyncQueueItemOB_.ownerId.equals(userId));
      _remove(SyncStateOB_.userId.equals(userId));
    });
  }

  List<String> _ids<T>(
      Condition<T> where, List<String> Function(List<T>) read) {
    final q = _store.box<T>().query(where).build();
    final ids = read(q.find());
    q.close();
    return ids;
  }

  void _remove<T>(Condition<T> where) {
    final q = _store.box<T>().query(where).build();
    q.remove();
    q.close();
  }
}

final localDataEraserProvider = Provider<LocalDataEraser>(
    (ref) => LocalDataEraser(ref.watch(objectBoxStoreProvider)));
