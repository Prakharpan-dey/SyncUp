import 'package:fpdart/fpdart.dart' hide Order;
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/core/storage/models/subject_ob.dart';
import 'package:syncup/core/storage/models/attendance_session_ob.dart';
import 'package:syncup/core/storage/object_box_store.dart';
import 'package:syncup/core/sync/pull_merge.dart';
import 'package:syncup/core/sync/row_payloads.dart';
import 'package:syncup/core/sync/sync_manager.dart';
import 'package:syncup/features/attendance/data/datasources/attendance_remote_datasource.dart';
import 'package:syncup/features/attendance/data/models/subject_dto.dart';
import 'package:syncup/features/attendance/data/models/attendance_session_dto.dart';
import 'package:syncup/features/attendance/domain/entities/subject.dart';
import 'package:syncup/features/attendance/domain/entities/attendance_session.dart';
import 'package:syncup/features/attendance/domain/repositories/attendance_repository.dart';
import 'package:syncup/objectbox.g.dart';

class AttendanceRepositoryImpl implements AttendanceRepository {
  final AttendanceRemoteDataSource _remote;
  final ObjectBoxStore _store;
  final SyncManager _syncManager;

  AttendanceRepositoryImpl(this._remote, this._store, this._syncManager);

  // ─── helpers ───

  Box<SubjectOB> get _subjectBox => _store.box<SubjectOB>();
  Box<AttendanceSessionOB> get _sessionBox =>
      _store.box<AttendanceSessionOB>();

  Subject _subjectObToDomain(SubjectOB ob) => Subject(
        id: ob.id,
        userId: ob.userId,
        name: ob.name,
        code: ob.code,
        thresholdPct: ob.thresholdPct,
        createdAt: ob.updatedAt, // SubjectOB only has updatedAt
        updatedAt: ob.updatedAt,
      );

  SubjectOB _subjectDomainToOb(Subject s, {bool isSynced = false}) {
    final q = _subjectBox.query(SubjectOB_.id.equals(s.id)).build();
    final existing = q.findFirst();
    q.close();
    return SubjectOB(
      obId: existing?.obId ?? 0,
      id: s.id,
      userId: s.userId,
      name: s.name,
      code: s.code,
      thresholdPct: s.thresholdPct,
      isSynced: isSynced,
      updatedAt: s.updatedAt,
    );
  }

  AttendanceSession _sessionObToDomain(AttendanceSessionOB ob) =>
      AttendanceSession(
        id: ob.id,
        subjectId: ob.subjectId,
        sessionDate: ob.sessionDate,
        status: AttendanceStatus.values.byName(ob.status),
        createdAt: ob.createdAt,
        updatedAt: ob.updatedAt,
      );

  AttendanceSessionOB _sessionDomainToOb(AttendanceSession s,
      {bool isSynced = false}) {
    final q = _sessionBox.query(AttendanceSessionOB_.id.equals(s.id)).build();
    final existing = q.findFirst();
    q.close();
    return AttendanceSessionOB(
      obId: existing?.obId ?? 0,
      id: s.id,
      subjectId: s.subjectId,
      sessionDate: s.sessionDate,
      status: s.status.name,
      isSynced: isSynced,
      createdAt: s.createdAt,
      updatedAt: s.updatedAt,
    );
  }

  /// Whose subject this is. Classes carry no user of their own.
  String? _ownerOf(String subjectId) {
    final q = _subjectBox.query(SubjectOB_.id.equals(subjectId)).build();
    final owner = q.findFirst()?.userId;
    q.close();
    return owner;
  }

  void _queue(
    String operationType,
    String entityType, {
    required String? ownerId,
    required String entityId,
    required Map<String, dynamic> payload,
  }) =>
      _syncManager.enqueue(
        ownerId: ownerId,
        operationType: operationType,
        entityType: entityType,
        entityId: entityId,
        payload: payload,
      );

  // ─── Subject methods ───

  @override
  Future<Either<Failure, List<Subject>>> getSubjects(String userId) async {
    try {
      final q = _subjectBox
          .query(SubjectOB_.userId.equals(userId))
          .order(SubjectOB_.name)
          .build();
      final all = q.find();
      q.close();
      return Right(all.map(_subjectObToDomain).toList());
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Subject>> createSubject(Subject subject) async {
    try {
      _syncManager.commit(() {
        _subjectBox.put(_subjectDomainToOb(subject));
        _queue('CREATE', 'subject',
            ownerId: subject.userId,
            entityId: subject.id,
            payload: SubjectDto.fromDomain(subject).toJson());
      });
      return Right(subject);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, Subject>> updateSubject(Subject subject) async {
    try {
      final updated = subject.copyWith(updatedAt: DateTime.now());
      _syncManager.commit(() {
        _subjectBox.put(_subjectDomainToOb(updated));
        _queue('UPDATE', 'subject',
            ownerId: subject.userId,
            entityId: subject.id,
            payload: SubjectDto.fromDomain(updated).toJson());
      });
      return Right(updated);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> deleteSubject(String subjectId) async {
    try {
      final q = _subjectBox.query(SubjectOB_.id.equals(subjectId)).build();
      final local = q.findFirst();
      q.close();

      // All sessions for this subject go with it.
      final sq = _sessionBox
          .query(AttendanceSessionOB_.subjectId.equals(subjectId))
          .build();
      final sessions = sq.findIds();
      sq.close();

      _syncManager.commit(() {
        if (local != null) _subjectBox.remove(local.obId);
        _sessionBox.removeMany(sessions);
        _queue('DELETE', 'subject',
            ownerId: local?.userId,
            entityId: subjectId,
            payload: {'id': subjectId});
      });
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  // ─── Session methods ───

  @override
  Future<Either<Failure, List<AttendanceSession>>> getSessionsForSubject(
      String subjectId) async {
    try {
      final q = _sessionBox
          .query(AttendanceSessionOB_.subjectId.equals(subjectId))
          .order(AttendanceSessionOB_.sessionDate, flags: Order.descending)
          .build();
      final all = q.find();
      q.close();
      return Right(all.map(_sessionObToDomain).toList());
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, AttendanceSession>> logSession(
      AttendanceSession session) async {
    try {
      _syncManager.commit(() {
        _sessionBox.put(_sessionDomainToOb(session));
        _queue('CREATE', 'attendance_session',
            ownerId: _ownerOf(session.subjectId),
            entityId: session.id,
            payload: AttendanceSessionDto.fromDomain(session).toJson());
      });
      return Right(session);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> deleteSession(String sessionId) async {
    try {
      final q =
          _sessionBox.query(AttendanceSessionOB_.id.equals(sessionId)).build();
      final local = q.findFirst();
      q.close();
      if (local != null) {
        final subjectId = local.subjectId;
        _syncManager.commit(() {
          _sessionBox.remove(local.obId);
          _queue('DELETE', 'attendance_session',
              ownerId: _ownerOf(subjectId),
              entityId: sessionId,
              // Needed to build the delete's address when it is sent.
              payload: {'id': sessionId, 'subject_id': subjectId});
        });
      }
      return const Right(null);
    } catch (e) {
      return Left(CacheFailure(e.toString()));
    }
  }

  // ─── Pull ───

  List<SubjectOB> _localSubjects(String userId) {
    final q = _subjectBox.query(SubjectOB_.userId.equals(userId)).build();
    final all = q.find();
    q.close();
    return all;
  }

  List<AttendanceSessionOB> _localSessionsFor(Iterable<String> subjectIds) {
    final ids = subjectIds.toList();
    if (ids.isEmpty) return const [];
    final q = _sessionBox
        .query(AttendanceSessionOB_.subjectId.oneOf(ids))
        .build();
    final all = q.find();
    q.close();
    return all;
  }

  Future<List<Subject>> _remoteSubjects(String userId) async => [
        for (final j in await _remote.getSubjects(userId))
          SubjectDto.fromJson(j).toDomain(),
      ];

  static String _norm(String name) => name.trim().toLowerCase();

  /// Before the server kept the app's ids, it gave every subject a new one, so
  /// nothing after the create could find it: classes were never uploaded, and
  /// the server holds an empty copy under an id this phone has never seen.
  ///
  /// Queues every subject and class this phone has (both are idempotent on the
  /// server now), then the removal of server subjects this phone does not have
  /// that are empty and share a name with one it does: the old copies.
  Future<void> _repairIds(
    String userId,
    List<Subject> remote,
    Future<void> Function() send,
  ) async {
    final local = _localSubjects(userId);
    final remoteIds = {for (final r in remote) r.id};

    _syncManager.commit(() {
      for (final ob in local) {
        if (remoteIds.contains(ob.id)) continue;
        _queue('CREATE', 'subject',
            ownerId: userId, entityId: ob.id, payload: subjectPayload(ob));
      }
      for (final ob in _localSessionsFor(local.map((o) => o.id))) {
        _queue('CREATE', 'attendance_session',
            ownerId: userId, entityId: ob.id, payload: sessionPayload(ob));
      }
    });
    await send();

    final localIds = {for (final o in local) o.id};
    final localNames = {for (final o in local) _norm(o.name)};
    for (final r in remote) {
      if (localIds.contains(r.id) || !localNames.contains(_norm(r.name))) {
        continue;
      }
      if ((await _remote.getSessions(userId, r.id)).isEmpty) {
        _syncManager.commit(() => _queue('DELETE', 'subject',
            ownerId: userId, entityId: r.id, payload: {'id': r.id}));
      }
    }
    await send();
  }

  @override
  Future<Either<Failure, bool>> pullFromServer(String userId,
      {bool repairIds = false}) async {
    try {
      return Right(await _syncManager
          .download((send) => _pull(userId, send, repairIds: repairIds)));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  Future<bool> _pull(
    String userId,
    Future<void> Function() send, {
    required bool repairIds,
  }) async {
    var remote = await _remoteSubjects(userId);
    if (repairIds) {
      await _repairIds(userId, remote, send);
      remote = await _remoteSubjects(userId);
    }
    final everySession = <AttendanceSession>[
      for (final s in remote)
        for (final j in await _remote.getSessions(userId, s.id))
          AttendanceSessionDto.fromJson(j).toDomain(),
    ];

    return applyRemote(userId, remote, everySession, full: true).changed;
  }

  @override
  PullResult applyRemote(
    String userId,
    List<Subject> remote,
    List<AttendanceSession> everySession, {
    required bool full,
    Set<String> deletedSubjects = const {},
    Set<String> deletedSessions = const {},
  }) {
    return _store.store.runInTransaction(TxMode.write, () {
      _syncManager.claimDeletes(userId, 'subject', remote.map((s) => s.id));
      _syncManager.claimDeletes(
          userId, 'attendance_session', everySession.map((s) => s.id));
      final before = _localSubjects(userId);
      final subjects = planPull(
        local: [
          for (final o in before)
            (id: o.id, isSynced: o.isSynced, updatedAt: o.updatedAt),
        ],
        remote: [for (final s in remote) (id: s.id, updatedAt: s.updatedAt)],
        queued: _syncManager.queuedEntityIds('subject'),
        full: full,
        deleted: deletedSubjects,
      );
      _subjectBox.putMany([
        for (final s in remote)
          if (subjects.take.contains(s.id))
            _subjectDomainToOb(s, isSynced: true),
      ]);
      _subjectBox.removeMany([
        for (final o in before)
          if (subjects.remove.contains(o.id)) o.obId,
      ]);

      // Only for subjects this phone has now. One deleted here is still on the
      // server until it hears, and its classes would come back without it.
      final present = {for (final o in _localSubjects(userId)) o.id};
      final localSessions =
          _localSessionsFor({...present, for (final o in before) o.id});
      final remoteSessions =
          everySession.where((s) => present.contains(s.subjectId)).toList();
      final sessions = planPull(
        local: [
          for (final o in localSessions)
            (id: o.id, isSynced: o.isSynced, updatedAt: o.updatedAt),
        ],
        remote: [
          for (final s in remoteSessions) (id: s.id, updatedAt: s.updatedAt),
        ],
        queued: _syncManager.queuedEntityIds('attendance_session'),
        full: full,
        deleted: deletedSessions,
      );
      _sessionBox.putMany([
        for (final s in remoteSessions)
          if (sessions.take.contains(s.id))
            _sessionDomainToOb(s, isSynced: true),
      ]);
      _sessionBox.removeMany([
        for (final o in localSessions)
          if (sessions.remove.contains(o.id) || !present.contains(o.subjectId))
            o.obId,
      ]);

      return (
        changed: subjects.take.isNotEmpty ||
            subjects.remove.isNotEmpty ||
            sessions.take.isNotEmpty ||
            sessions.remove.isNotEmpty,
        skipped: subjects.skipped ||
            sessions.skipped ||
            remoteSessions.length < everySession.length,
      );
    });
  }
}
