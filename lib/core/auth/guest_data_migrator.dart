import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../di/core_providers.dart';
import '../storage/models/subject_ob.dart';
import '../storage/models/task_ob.dart';
import '../storage/models/task_series_ob.dart';
import '../storage/object_box_store.dart';
import '../sync/row_payloads.dart';
import '../sync/sync_manager.dart';
import '../../objectbox.g.dart';

/// Re-keys locally-created rows from a guest identity to a real account id.
///
/// Tasks and subjects are stored offline-first, keyed by `userId`, and every
/// read is an exact-match query. Without this step a guest who signs up would
/// watch all of their work disappear: the rows survive, but nothing queries for
/// the old guest id any more.
///
/// Rows are also marked unsynced so the sync queue picks them up and pushes them
/// to the server under the new account.
class GuestDataMigrator {
  final ObjectBoxStore _store;
  final SyncManager _syncManager;

  GuestDataMigrator(this._store, this._syncManager);

  /// Moves every task and subject owned by [guestId] over to [accountId] and
  /// queues them for upload. Returns the number of rows moved. Safe to call when
  /// there is nothing to do.
  Future<int> migrate({
    required String guestId,
    required String accountId,
  }) async {
    if (guestId == accountId || guestId.isEmpty || accountId.isEmpty) return 0;

    var moved = 0;
    // One step, so closing the app partway cannot leave rows that belong to the
    // account but were never queued for it.
    _syncManager.commit(() {
      // Changes the guest had already queued: classes and deletes are only
      // there, since nothing below creates an upload for them.
      _syncManager.reassign(from: guestId, to: accountId);

      moved =
          // Series first: occurrences carry seriesId, and a server that has
          // not seen the series yet would hold rows pointing at nothing. There
          // is no foreign key, so this is ordering hygiene, not a hard failure.
          _rekeyTaskSeries(guestId, accountId) +
              _rekeyTasks(guestId, accountId) +
              _rekeySubjects(guestId, accountId);
    });

    if (moved > 0) {
      debugPrint('GuestDataMigrator: moved $moved row(s) to account $accountId');
    }
    return moved;
  }

  int _rekeyTasks(String guestId, String accountId) {
    final box = _store.box<TaskOB>();
    final query = box.query(TaskOB_.userId.equals(guestId)).build();
    final rows = query.find();
    query.close();
    if (rows.isEmpty) return 0;

    for (final row in rows) {
      row.userId = accountId;
      row.isSynced = false;
    }
    box.putMany(rows);

    for (final row in rows) {
      _syncManager.enqueue(
        ownerId: accountId,
        operationType: 'CREATE',
        entityType: 'task',
        entityId: row.id,
        payload: taskPayload(row),
      );
    }
    return rows.length;
  }

  /// Moves the guest's repeating rules onto the new account.
  ///
  /// Runs before [_rekeyTasks] so the series reach the server first.
  int _rekeyTaskSeries(String guestId, String accountId) {
    final box = _store.box<TaskSeriesOB>();
    final query = box.query(TaskSeriesOB_.userId.equals(guestId)).build();
    final rows = query.find();
    query.close();
    if (rows.isEmpty) return 0;

    for (final row in rows) {
      row.userId = accountId;
      row.isSynced = false;
    }
    box.putMany(rows);

    for (final row in rows) {
      _syncManager.enqueue(
        ownerId: accountId,
        operationType: 'CREATE',
        entityType: 'task_series',
        entityId: row.id,
        payload: seriesPayload(row),
      );
    }
    return rows.length;
  }

  int _rekeySubjects(String guestId, String accountId) {
    final box = _store.box<SubjectOB>();
    final query = box.query(SubjectOB_.userId.equals(guestId)).build();
    final rows = query.find();
    query.close();
    if (rows.isEmpty) return 0;

    for (final row in rows) {
      row.userId = accountId;
      row.isSynced = false;
    }
    box.putMany(rows);

    for (final row in rows) {
      _syncManager.enqueue(
        ownerId: accountId,
        operationType: 'CREATE',
        entityType: 'subject',
        entityId: row.id,
        payload: subjectPayload(row),
      );
    }
    return rows.length;
    // Attendance sessions are keyed by subjectId, not userId, so they follow
    // their subject automatically and need no re-keying. They are pushed by
    // whatever queue entries their own writes created.
  }
}

final guestDataMigratorProvider = Provider<GuestDataMigrator>((ref) {
  return GuestDataMigrator(
    ref.watch(objectBoxStoreProvider),
    ref.watch(syncManagerProvider),
  );
});
