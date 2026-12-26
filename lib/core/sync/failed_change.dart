/// Something on this phone that the server turned down.
///
/// One per task, repeating task, subject or class, however many changes to it
/// were refused: a new task that is turned down takes its edits with it.
class FailedChange {
  final String id;
  final String entityType;
  final String title;
  final String reason;

  /// The server has no copy, so this phone holds the only one.
  final bool onlyHere;

  /// It was deleted on this phone, and that is what was refused.
  final bool isDelete;

  /// Classes that could not sync because their subject did not.
  final int classes;

  const FailedChange({
    required this.id,
    required this.entityType,
    required this.title,
    required this.reason,
    this.onlyHere = false,
    this.isDelete = false,
    this.classes = 0,
  });
}

/// How a manual retry went.
enum RetryResult {
  synced,

  /// Turned down again.
  refused,

  /// Not sent yet: offline, or the server is not answering. It will go by
  /// itself later.
  waiting,
}

/// A refused item from the queue, reduced to what grouping needs.
typedef RefusedItem = ({
  String entityId,
  String entityType,
  String operationType,
  String? subjectId,
  int? status,
});

/// Whether the server has no copy of what [items] are about: it never accepted
/// the create, or it says there is nothing there.
bool missingOnServer(Iterable<RefusedItem> items) =>
    items.any((i) => i.operationType == 'CREATE' || i.status == 404);

/// Groups refused items by what they are about, oldest first.
///
/// A class is folded into its subject when the subject was refused too: the
/// class only failed because there was no subject to put it in, and retrying it
/// alone would fail again.
Map<String, List<RefusedItem>> groupRefused(Iterable<RefusedItem> items) {
  final ids = {for (final i in items) i.entityId};
  final groups = <String, List<RefusedItem>>{};
  for (final i in items) {
    final key = ids.contains(i.subjectId) ? i.subjectId! : i.entityId;
    groups.putIfAbsent(key, () => []).add(i);
  }
  return groups;
}
