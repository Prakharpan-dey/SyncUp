import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:syncup/objectbox.g.dart';

import '../storage/models/attendance_session_ob.dart';
import '../storage/models/subject_ob.dart';
import '../storage/models/sync_queue_item_ob.dart';
import '../storage/models/sync_state_ob.dart';
import '../storage/models/task_ob.dart';
import '../storage/models/task_series_ob.dart';
import '../storage/object_box_store.dart';
import '../constants/app_constants.dart';
import '../utils/token_subject.dart';
import 'connectivity_service.dart';
import 'failed_change.dart';
import 'old_queue.dart';
import 'refusal_reason.dart';
import 'row_payloads.dart';
import 'send_change.dart';
import 'send_outcome.dart';

/// The one route every change takes to the server.
///
/// A change is saved on the device and queued in the same step (see [commit]),
/// then sent from the queue, oldest first, and taken off it only once the
/// server has it. Closing the app at any point loses nothing: whatever is still
/// queued goes out next time. That can mean sending something twice, so every
/// operation has to be safe to repeat.
class SyncManager {
  final ObjectBoxStore _store;
  final ConnectivityService _connectivity;
  final Dio _dio;
  final FlutterSecureStorage _storage;

  /// The run under way, if any. One at a time.
  Future<void>? _run;

  /// Something asked for a run while one was under way.
  bool _runAgain = false;

  /// Downloads waiting for their turn.
  final _downloads = <Future<void> Function()>[];

  /// Tries again by itself after a run that left something behind.
  Timer? _retryTimer;
  int _retries = 0;
  final Duration Function(int attempt) _retryDelay;

  StreamSubscription? _sub;

  SyncManager(
    this._store,
    this._connectivity,
    this._dio,
    this._storage, {
    Duration Function(int attempt) retryDelay = retryDelay,
  }) : _retryDelay = retryDelay {
    _adoptOldQueue();
    _sub = _connectivity.onConnectivityChanged.listen((online) {
      if (online) processQueue();
    });
  }

  /// Saves a change on the device and queues its upload as one step, then starts
  /// sending. [change] does both, through [enqueue].
  ///
  /// They used to be separate, with the upload tried first and queued only if it
  /// failed. Closing the app in between kept the change on the phone and never
  /// told the server.
  void commit(void Function() change) {
    _store.store.runInTransaction(TxMode.write, change);
    unawaited(processQueue());
  }

  /// Queues a change made by [ownerId], for that account alone to send.
  ///
  /// Take the owner from the row that changed, not from who is signed in: a
  /// failed upload can be queued after someone else has signed in. Null holds
  /// the change instead of sending it.
  void enqueue({
    required String? ownerId,
    required String operationType,
    required String entityType,
    required String entityId,
    required Map<String, dynamic> payload,
  }) {
    // The last version of this was turned down. Sending only the latest change
    // would fail too, so send the whole thing as it is now: shortening a title
    // that was too long is all it takes to fix it.
    if (ownerId != null && _refused(ownerId, entityId).isNotEmpty) {
      if (operationType != 'DELETE') {
        _requeue(ownerId, entityType, entityId, also: operationType);
        return;
      }
      _dropRefused(ownerId, entityId);
    }
    _put(ownerId, operationType, entityType, entityId, payload);
  }

  void _put(
    String? ownerId,
    String operationType,
    String entityType,
    String entityId,
    Map<String, dynamic> payload, {
    DateTime? since,
  }) {
    _store.box<SyncQueueItemOB>().put(
          SyncQueueItemOB(
            operationType: operationType,
            entityType: entityType,
            entityId: entityId,
            payloadJson: jsonEncode(payload),
            ownerId: ownerId,
            createdAt: since,
          ),
        );
  }

  /// Gives what 1.0.1 and earlier left queued an owner, and replaces it with the
  /// items as they are now: see [opsToSend].
  ///
  /// Runs before anything is sent or downloaded. Afterwards only changes whose
  /// owner cannot be told are left without one, so it has nothing more to do.
  void _adoptOldQueue() {
    try {
      final old = _itemsFor(SyncQueueItemOB_.ownerId.isNull());
      if (old.isEmpty) return;
      final byEntity = <String, List<SyncQueueItemOB>>{};
      for (final i in old) {
        byEntity.putIfAbsent(i.entityId, () => []).add(i);
      }
      // Subjects before their classes, and rules before their days.
      const order = ['task_series', 'task', 'subject', 'attendance_session'];
      _store.store.runInTransaction(TxMode.write, () {
        for (final type in order) {
          for (final items in byEntity.values) {
            if (items.first.entityType == type) _adopt(items);
          }
        }
      });
    } catch (e) {
      // The app has to open either way, and nothing has been lost: they stay
      // queued as they were.
      debugPrint('SyncManager: could not take over the old queue: $e');
    }
  }

  void _adopt(List<SyncQueueItemOB> items) {
    final type = items.first.entityType;
    final id = items.first.entityId;
    final payloads = [
      for (final i in items) jsonDecode(i.payloadJson) as Map<String, dynamic>,
    ];

    final TaskOB? task =
        type == 'task' ? _row<TaskOB>(TaskOB_.id.equals(id)) : null;
    final TaskSeriesOB? series = type == 'task_series'
        ? _row<TaskSeriesOB>(TaskSeriesOB_.id.equals(id))
        : null;
    final SubjectOB? subject =
        type == 'subject' ? _row<SubjectOB>(SubjectOB_.id.equals(id)) : null;
    final AttendanceSessionOB? session = type == 'attendance_session'
        ? _row<AttendanceSessionOB>(AttendanceSessionOB_.id.equals(id))
        : null;

    // The row first: a guest's was handed to their account when they signed in,
    // while the queued copy still names the guest.
    final subjectId = session?.subjectId ??
        payloads.map((p) => p['subject_id']).whereType<String>().firstOrNull;
    final owner = task?.userId ??
        series?.userId ??
        subject?.userId ??
        (subjectId == null
            ? null
            : _row<SubjectOB>(SubjectOB_.id.equals(subjectId))?.userId) ??
        payloads.map((p) => p['user_id']).whereType<String>().firstOrNull;
    // Held. If it is a delete, [claimDeletes] may still find its owner.
    if (owner == null) return;

    final ops = opsToSend(
      [
        for (final i in items)
          (operationType: i.operationType, failed: i.status == 'failed'),
      ],
      exists: (task ?? series ?? subject ?? session) != null,
      isSynced: task?.isSynced ??
          series?.isSynced ??
          subject?.isSynced ??
          session?.isSynced ??
          false,
      completed: task?.status == 'completed',
    );

    Map<String, dynamic> payload(String op) {
      if (op == 'DELETE') {
        return payloads[items.lastIndexWhere((i) => i.operationType == op)];
      }
      if (op == 'TOGGLE') return togglePayload(task!);
      final edit = op == 'UPDATE';
      if (task != null) return taskPayload(task, edit: edit);
      if (series != null) return seriesPayload(series, edit: edit);
      if (subject != null) return subjectPayload(subject);
      return sessionPayload(session!);
    }

    final replacements = [for (final op in ops) (op, payload(op))];
    _store
        .box<SyncQueueItemOB>()
        .removeMany([for (final i in items) i.obId]);
    for (final (op, p) in replacements) {
      _put(owner, op, type, id, p, since: items.first.createdAt);
    }
  }

  /// Settles whose old deletes these are. With the item gone from this phone
  /// nothing here says, but if [ownerId]'s account still lists it, it is theirs.
  void claimDeletes(
    String ownerId,
    String entityType,
    Iterable<String> onServer,
  ) {
    final held = _itemsFor(SyncQueueItemOB_.ownerId
        .isNull()
        .and(SyncQueueItemOB_.entityType.equals(entityType))
        .and(SyncQueueItemOB_.operationType.equals('DELETE')));
    if (held.isEmpty) return;
    final ids = onServer.toSet();
    final mine = held.where((i) => ids.contains(i.entityId)).toList();
    for (final i in mine) {
      i
        ..ownerId = ownerId
        ..status = 'pending';
    }
    _store.box<SyncQueueItemOB>().putMany(mine);
  }

  /// Hands everything [from] queued to [to]. For a guest who signs in; two real
  /// accounts never share a queue. Returns how many changes moved.
  int reassign({required String from, required String to}) {
    final box = _store.box<SyncQueueItemOB>();
    final q = box.query(SyncQueueItemOB_.ownerId.equals(from)).build();
    final items = q.find();
    q.close();
    for (final item in items) {
      item.ownerId = to;
    }
    box.putMany(items);
    return items.length;
  }

  /// Sends the signed-in account's queued changes. Anyone else's stay put.
  ///
  /// Safe to call at any time: a call during a run makes that run go round
  /// again, so a change queued as it was finishing is not left behind.
  /// Completes when the run does.
  Future<void> processQueue() {
    final running = _run;
    if (running != null) {
      _runAgain = true;
      return running;
    }
    return _run = _process();
  }

  Future<void> _process() async {
    var unfinished = false;
    try {
      do {
        _runAgain = false;
        unfinished = await _sendWaiting();
        if (_downloads.isNotEmpty) {
          await _downloads.removeAt(0)();
          // For what was changed meanwhile, and any other download.
          _runAgain = true;
        }
      } while (_runAgain);
    } finally {
      // Here and not in a callback: anything between this and the check above
      // would be a moment when a new change is told a run is coming and it isn't.
      _run = null;
    }

    _retryTimer?.cancel();
    if (!unfinished || _disposed) {
      _retries = 0;
      return;
    }
    _retryTimer = Timer(_retryDelay(_retries), () {
      _retries++;
      processQueue();
    });
  }

  /// Runs [fetch], which brings the server's copy down, with nothing being sent
  /// meanwhile. What is waiting goes first, so the copy includes it.
  ///
  /// The two used to overlap. A change could be made and uploaded while a slow
  /// reply was on its way, and the reply, older than the change but no longer
  /// told apart from it, put everything back as it was. Now such a change is
  /// still in the queue when the reply arrives, and [queuedEntityIds] has it.
  ///
  /// [fetch] is handed a way to send what it queues itself. Calling
  /// [processQueue] or this from inside it and waiting would wait for ever.
  Future<T> download<T>(
    Future<T> Function(Future<void> Function() send) fetch,
  ) {
    final result = Completer<T>();
    _downloads.add(() async {
      try {
        result.complete(await fetch(_sendWaiting));
      } catch (e, st) {
        result.completeError(e, st);
      }
    });
    unawaited(processQueue());
    return result.future;
  }

  /// One pass over the queue. Whether something is left to try again later.
  Future<bool> _sendWaiting() async {
    try {
      return await _drain();
    } catch (e) {
      debugPrint('SyncManager: run ended early: $e');
      return true;
    }
  }

  /// Returns whether something is worth trying again in a while. Being offline
  /// or signed out is not: reconnecting and signing in start a run themselves.
  Future<bool> _drain() async {
    if (!_connectivity.isOnline) return false;

    // Guests have no token. Their changes wait until they sign in, at which
    // point they are handed to the new account.
    final owner = tokenSubject(await _storage.read(key: 'access_token'));
    if (owner == null) return false;

    final box = _store.box<SyncQueueItemOB>();
    // By id, which is the order they were queued in. Two changes can share a
    // timestamp, and the phone's clock can be set back.
    final query = box
        .query(SyncQueueItemOB_.status
            .equals('pending')
            .and(SyncQueueItemOB_.ownerId.equals(owner)))
        .order(SyncQueueItemOB_.obId)
        .build();
    final pending = query.findIds();
    query.close();

    // Items the server failed on. What was queued after them for the same item
    // has to wait too, or it would arrive out of order.
    final stuck = <String>{};
    var sent = 0;

    for (final id in pending) {
      // Read now, not at the start: it may have been replaced or discarded
      // while the ones before it were being sent.
      final item = box.get(id);
      if (item == null || item.status != 'pending') continue;

      final payload = jsonDecode(item.payloadJson) as Map<String, dynamic>;
      if (stuck.contains(item.entityId) ||
          stuck.contains(payload['subject_id'])) {
        stuck.add(item.entityId);
        continue;
      }
      if (sent > 0 && sent % AppConstants.syncBatchSize == 0) {
        await Future<void>.delayed(AppConstants.syncMinDelay);
      }

      switch (await _attempt(item, payload)) {
        case SendOutcome.done:
          sent++;
          _finish(item);
        case SendOutcome.refused:
          _refuse(item);
        case SendOutcome.skip:
          stuck.add(item.entityId);
        case SendOutcome.stop:
          return true;
      }
    }
    return stuck.isNotEmpty;
  }

  Future<SendOutcome> _attempt(
    SyncQueueItemOB item,
    Map<String, dynamic> payload,
  ) async {
    try {
      await sendChange(
        _dio,
        ownerId: item.ownerId!,
        operationType: item.operationType,
        entityType: item.entityType,
        id: item.entityId,
        payload: payload,
      );
      return SendOutcome.done;
    } on DioException catch (e) {
      final outcome = sendOutcome(
        operationType: item.operationType,
        status: e.response?.statusCode,
      );
      debugPrint(
        'SyncManager: ${item.operationType} ${item.entityType} '
        '${item.entityId}: ${e.response?.statusCode ?? e.type.name}, '
        '${outcome.name}',
      );
      if (outcome == SendOutcome.refused) {
        item.errorStatus = e.response?.statusCode;
        item.errorReason =
            refusalReason(e.response?.statusCode, e.response?.data);
      }
      return outcome;
    } catch (e) {
      // Not something the network can do, so it would fail the same way again.
      debugPrint('SyncManager: cannot send ${item.entityId}: $e');
      item.errorReason = refusalReason(null, null);
      return SendOutcome.refused;
    }
  }

  /// Sets aside a change the server turned down, unless a later edit has already
  /// replaced it. Made offline, both reach the server together: the version that
  /// was refused, and the one that fixes it.
  void _refuse(SyncQueueItemOB item) {
    _store.store.runInTransaction(TxMode.write, () {
      final box = _store.box<SyncQueueItemOB>();
      if (!box.contains(item.obId)) return;

      final later = _itemsFor(SyncQueueItemOB_.entityId
              .equals(item.entityId)
              .and(SyncQueueItemOB_.status.equals('pending'))
              .and(SyncQueueItemOB_.obId.greaterThan(item.obId)))
          .map((i) => i.operationType);
      if (later.contains('DELETE')) {
        box.remove(item.obId);
        return;
      }

      item.status = 'failed';
      box.put(item);
      // Edits only. Each is folded into the new attempt, so this ends; a tick
      // is queued again beside it, and would go round for ever.
      if (later.contains('UPDATE')) {
        _requeue(item.ownerId!, item.entityType, item.entityId);
        _runAgain = true;
      }
    });
  }

  /// Takes a sent change off the queue and marks its row as uploaded, unless a
  /// newer change to the same row is still waiting.
  void _finish(SyncQueueItemOB item) {
    _store.store.runInTransaction(TxMode.write, () {
      final box = _store.box<SyncQueueItemOB>();
      box.remove(item.obId);

      final q = box
          .query(SyncQueueItemOB_.entityId.equals(item.entityId))
          .build();
      final more = q.count() > 0;
      q.close();
      if (!more) _markSynced(item.entityType, item.entityId);
    });
  }

  void _markSynced(String entityType, String id) {
    void mark<T>(Condition<T> isRow, void Function(T) setSynced) {
      final box = _store.box<T>();
      final q = box.query(isRow).build();
      final row = q.findFirst();
      q.close();
      if (row == null) return;
      setSynced(row);
      box.put(row);
    }

    switch (entityType) {
      case 'task':
        mark<TaskOB>(TaskOB_.id.equals(id), (r) => r.isSynced = true);
      case 'task_series':
        mark<TaskSeriesOB>(
            TaskSeriesOB_.id.equals(id), (r) => r.isSynced = true);
      case 'subject':
        mark<SubjectOB>(SubjectOB_.id.equals(id), (r) => r.isSynced = true);
      case 'attendance_session':
        mark<AttendanceSessionOB>(
            AttendanceSessionOB_.id.equals(id), (r) => r.isSynced = true);
    }
  }

  /// Ids of [entityType] with a change the server does not have: waiting to be
  /// sent, or turned down and not yet given up on.
  ///
  /// A pull must leave these alone: the server's copy is older than the
  /// device's, and taking it would undo the change, or bring back a delete.
  Set<String> queuedEntityIds(String entityType) => {
        for (final i
            in _itemsFor(SyncQueueItemOB_.entityType.equals(entityType)))
          i.entityId,
      };

  /// Ids of [entityType] deleted here, which the server has yet to be told.
  Set<String> queuedDeletes(String entityType) => {
        for (final i in _itemsFor(SyncQueueItemOB_.entityType
            .equals(entityType)
            .and(SyncQueueItemOB_.operationType.equals('DELETE'))))
          i.entityId,
      };

  // ── How far downloads have got ──

  /// Where [userId]'s next download can start from, or null for the beginning.
  String? cursorFor(String userId) =>
      _row<SyncStateOB>(SyncStateOB_.userId.equals(userId))?.cursor;

  /// Call in the same transaction as saving what came with it.
  void saveCursor(String userId, String cursor) {
    final row = _row<SyncStateOB>(SyncStateOB_.userId.equals(userId)) ??
        SyncStateOB(userId: userId, cursor: cursor);
    _store.box<SyncStateOB>().put(row..cursor = cursor);
  }

  /// Makes [userId]'s next download a complete one.
  void forgetCursor(String userId) {
    final row = _row<SyncStateOB>(SyncStateOB_.userId.equals(userId));
    if (row != null) _store.box<SyncStateOB>().remove(row.obId);
  }

  /// Runs [save] as one step: all of it is kept, or none.
  T saveTogether<T>(T Function() save) =>
      _store.store.runInTransaction(TxMode.write, save);

  // ── What the server turned down ──

  List<SyncQueueItemOB> _itemsFor(Condition<SyncQueueItemOB> where) {
    final q = (_store.box<SyncQueueItemOB>().query(where)
          ..order(SyncQueueItemOB_.obId))
        .build();
    final items = q.find();
    q.close();
    return items;
  }

  Condition<SyncQueueItemOB> _isRefused(String ownerId) =>
      SyncQueueItemOB_.status
          .equals('failed')
          .and(SyncQueueItemOB_.ownerId.equals(ownerId));

  List<SyncQueueItemOB> _refused(String ownerId, String entityId) => _itemsFor(
      _isRefused(ownerId).and(SyncQueueItemOB_.entityId.equals(entityId)));

  /// Classes of [subjectId] with anything queued, refused or not.
  Set<String> _queuedClasses(String ownerId, String subjectId) => {
        for (final i in _itemsFor(SyncQueueItemOB_.ownerId
            .equals(ownerId)
            .and(SyncQueueItemOB_.entityType.equals('attendance_session'))))
          if (_brief(i).subjectId == subjectId) i.entityId,
      };

  RefusedItem _brief(SyncQueueItemOB i) => (
        entityId: i.entityId,
        entityType: i.entityType,
        operationType: i.operationType,
        subjectId: i.entityType == 'attendance_session'
            ? (jsonDecode(i.payloadJson) as Map)['subject_id'] as String?
            : null,
        status: i.errorStatus,
      );

  void _dropRefused(String ownerId, String entityId) =>
      _store.box<SyncQueueItemOB>().removeMany(
          [for (final i in _refused(ownerId, entityId)) i.obId]);

  /// [ownerId]'s changes the server turned down, now and whenever that changes.
  Stream<List<FailedChange>> watchFailed(String ownerId) => _store
      .box<SyncQueueItemOB>()
      .query(_isRefused(ownerId))
      .watch(triggerImmediately: true)
      .map((_) => failedFor(ownerId));

  List<FailedChange> failedFor(String ownerId) {
    final items = _itemsFor(_isRefused(ownerId))
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final reasons = <String, String?>{};
    for (final i in items) {
      reasons.putIfAbsent(i.entityId, () => i.errorReason);
    }
    return [
      for (final MapEntry(key: id, value: group)
          in groupRefused(items.map(_brief)).entries)
        () {
          final own = group.where((i) => i.entityId == id).toList();
          final type = own.first.entityType;
          final title = _titleOf(type, id);
          return FailedChange(
            id: id,
            entityType: type,
            title: title ?? 'Deleted ${_noun(type)}',
            reason: reasons[id] ?? refusalReason(null, null),
            onlyHere: title != null && missingOnServer(own),
            isDelete: title == null,
            classes: {
              for (final i in group)
                if (i.entityId != id) i.entityId,
            }.length,
          );
        }(),
    ];
  }

  static String _noun(String entityType) => switch (entityType) {
        'task' => 'task',
        'task_series' => 'repeating task',
        'subject' => 'subject',
        _ => 'class',
      };

  T? _row<T>(Condition<T> isRow) {
    final q = _store.box<T>().query(isRow).build();
    final row = q.findFirst();
    q.close();
    return row;
  }

  /// What to call it on screen. Null when it is no longer on this phone.
  String? _titleOf(String entityType, String id) {
    switch (entityType) {
      case 'task':
        return _row<TaskOB>(TaskOB_.id.equals(id))?.title;
      case 'task_series':
        return _row<TaskSeriesOB>(TaskSeriesOB_.id.equals(id))?.title;
      case 'subject':
        return _row<SubjectOB>(SubjectOB_.id.equals(id))?.name;
      default:
        final row =
            _row<AttendanceSessionOB>(AttendanceSessionOB_.id.equals(id));
        if (row == null) return null;
        final subject =
            _row<SubjectOB>(SubjectOB_.id.equals(row.subjectId))?.name;
        return '${subject ?? 'Class'}, '
            '${DateFormat('d MMM').format(row.sessionDate)}';
    }
  }

  /// Queues [id] again as it is now, replacing everything waiting for it.
  /// [also] is a change being made right now.
  void _requeue(String ownerId, String entityType, String id, {String? also}) {
    final box = _store.box<SyncQueueItemOB>();
    final refused = _refused(ownerId, id);
    final all = _itemsFor(SyncQueueItemOB_.ownerId
        .equals(ownerId)
        .and(SyncQueueItemOB_.entityId.equals(id)));

    final create = entityType == 'attendance_session' ||
        missingOnServer(refused.map(_brief));

    void replace(Map<String, dynamic> payload, {Map<String, dynamic>? tick}) {
      final ticked =
          also == 'TOGGLE' || all.any((i) => i.operationType == 'TOGGLE');
      box.removeMany([for (final i in all) i.obId]);
      // Keeps its age, so it does not jump about the list when it is retried.
      _put(ownerId, create ? 'CREATE' : 'UPDATE', entityType, id, payload,
          since: all.firstOrNull?.createdAt);
      if (tick != null && (ticked || (create && tick['completed'] == true))) {
        _put(ownerId, 'TOGGLE', entityType, id, tick);
      }
    }

    switch (entityType) {
      case 'task':
        final row = _row<TaskOB>(TaskOB_.id.equals(id));
        if (row != null) {
          return replace(taskPayload(row, edit: !create), tick: togglePayload(row));
        }
      case 'task_series':
        final row = _row<TaskSeriesOB>(TaskSeriesOB_.id.equals(id));
        if (row != null) return replace(seriesPayload(row, edit: !create));
      case 'subject':
        final row = _row<SubjectOB>(SubjectOB_.id.equals(id));
        if (row != null) {
          replace(subjectPayload(row));
          // Its classes have to come after it, or there is nothing to put
          // them in. Any refused already failed for that reason.
          for (final c in _queuedClasses(ownerId, id)) {
            _requeue(ownerId, 'attendance_session', c);
          }
          return;
        }
      case 'attendance_session':
        final row =
            _row<AttendanceSessionOB>(AttendanceSessionOB_.id.equals(id));
        if (row != null) return replace(sessionPayload(row));
    }

    // Gone from this phone, so the delete is all there is left to say.
    for (final i in refused) {
      if (i.operationType == 'DELETE') {
        i
          ..status = 'pending'
          ..errorStatus = null
          ..errorReason = null;
        box.put(i);
      } else {
        box.remove(i.obId);
      }
    }
  }

  /// Tries a refused change again, sending the item as it is now.
  Future<RetryResult> retryFailed(String ownerId, FailedChange change) async {
    _store.store.runInTransaction(TxMode.write,
        () => _requeue(ownerId, change.entityType, change.id));
    await processQueue();

    if (_refused(ownerId, change.id).isNotEmpty) return RetryResult.refused;
    final waiting = _itemsFor(SyncQueueItemOB_.entityId.equals(change.id));
    return waiting.isEmpty ? RetryResult.synced : RetryResult.waiting;
  }

  /// Gives up on a refused change.
  ///
  /// Something the server never had is removed from this phone. Otherwise the
  /// phone's copy is marked as nothing special, so the next download replaces it
  /// with the server's, or brings back what was deleted.
  void discardFailed(String ownerId, FailedChange change) {
    final id = change.id;
    final box = _store.box<SyncQueueItemOB>();
    _store.store.runInTransaction(TxMode.write, () {
      // It went through after all, so there is nothing left to give up on.
      if (_itemsFor(SyncQueueItemOB_.entityId.equals(id)).isEmpty) return;

      // As the list described it. It may be on its way again by now, and no
      // longer marked as refused.
      if (!change.onlyHere) {
        _dropRefused(ownerId, id);
        if (_itemsFor(SyncQueueItemOB_.entityId.equals(id)).isEmpty) {
          _markSynced(change.entityType, id);
        }
        // The server's version has not changed, so asking for changes would
        // never bring it. Everything will.
        forgetCursor(ownerId);
        return;
      }

      final gone = {id};
      switch (change.entityType) {
        case 'task':
          final row = _row<TaskOB>(TaskOB_.id.equals(id));
          if (row != null) _store.box<TaskOB>().remove(row.obId);
        case 'task_series':
          final row = _row<TaskSeriesOB>(TaskSeriesOB_.id.equals(id));
          if (row != null) _store.box<TaskSeriesOB>().remove(row.obId);
        case 'subject':
          final row = _row<SubjectOB>(SubjectOB_.id.equals(id));
          if (row != null) _store.box<SubjectOB>().remove(row.obId);
          final q = _store
              .box<AttendanceSessionOB>()
              .query(AttendanceSessionOB_.subjectId.equals(id))
              .build();
          final classes = q.find();
          q.close();
          gone.addAll(classes.map((c) => c.id));
          _store
              .box<AttendanceSessionOB>()
              .removeMany([for (final c in classes) c.obId]);
          gone.addAll(_queuedClasses(ownerId, id));
        case 'attendance_session':
          final row =
              _row<AttendanceSessionOB>(AttendanceSessionOB_.id.equals(id));
          if (row != null) _store.box<AttendanceSessionOB>().remove(row.obId);
      }
      final queued =
          _itemsFor(SyncQueueItemOB_.entityId.oneOf(gone.toList()));
      box.removeMany([for (final i in queued) i.obId]);
    });
  }

  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _sub?.cancel();
  }
}
