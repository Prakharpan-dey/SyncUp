import 'package:objectbox/objectbox.dart';

@Entity()
class SyncQueueItemOB {
  @Id()
  int obId = 0;
  String operationType; // 'CREATE' | 'UPDATE' | 'DELETE'
  String entityType; // 'task' | 'subject' | 'attendance_session'
  String entityId;
  String payloadJson;
  int retryCount;

  /// The account (or guest) whose change this is. Only that account may send it.
  ///
  /// Null on rows queued before owners were recorded, which are held rather than
  /// guessed at: sending one under whoever is signed in is the bug this fixes.
  String? ownerId;

  /// The server's status code and a plain reason, when it refused this. For the
  /// "couldn't sync" list.
  int? errorStatus;
  String? errorReason;
  String status; // 'pending' | 'in_flight' | 'failed'
  @Property(type: PropertyType.date)
  DateTime createdAt;

  SyncQueueItemOB({
    this.obId = 0,
    required this.operationType,
    required this.entityType,
    required this.entityId,
    required this.payloadJson,
    this.retryCount = 0,
    this.ownerId,
    this.errorStatus,
    this.errorReason,
    this.status = 'pending',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
}
