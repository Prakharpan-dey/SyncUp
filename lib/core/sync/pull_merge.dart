/// What a device row looks like to a pull.
typedef LocalRow = ({String id, bool isSynced, DateTime updatedAt});

/// What a server row looks like to a pull.
typedef RemoteRow = ({String id, DateTime updatedAt});

/// What a pull does to the device.
typedef PullPlan = ({
  Set<String> take,
  Set<String> remove,

  /// Something was left alone because this phone has a change to it that the
  /// server does not. It has to be offered again once that is settled.
  bool skipped,
});

/// Decides what a pull from the server changes on the device.
///
/// The app is local-first and never read the server back, so a reinstall — or
/// signing in on a second phone — started from nothing: no tasks, no repeating
/// rules, no completion history, and with it no streak or weekly recap.
///
/// - Takes every server row, except where the device holds a newer change the
///   server has not seen yet: one still [queued] for upload, or an unsynced row
///   edited after the server's copy.
/// - Removes device rows the server no longer has, but only ones known to have
///   been uploaded. A row that never made it up is the only copy there is.
///
/// With [full], [remote] is everything the account has, so whatever is not in it
/// is gone. Without, it is only what changed: a row not in it is merely
/// unchanged, and what is gone is listed in [deleted]. Mixing the two up would
/// clear the phone.
PullPlan planPull({
  required Iterable<LocalRow> local,
  required Iterable<RemoteRow> remote,
  required Set<String> queued,
  bool full = true,
  Set<String> deleted = const {},
}) {
  final localById = {for (final l in local) l.id: l};
  final remoteIds = <String>{};
  final take = <String>{};
  var skipped = false;

  for (final r in remote) {
    remoteIds.add(r.id);
    if (queued.contains(r.id)) {
      skipped = true;
      continue;
    }
    final mine = localById[r.id];
    if (mine != null) {
      // Already here. Recent changes are sent more than once, to be safe.
      if (mine.isSynced && mine.updatedAt.isAtSameMomentAs(r.updatedAt)) {
        continue;
      }
      if (!mine.isSynced && mine.updatedAt.isAfter(r.updatedAt)) continue;
    }
    take.add(r.id);
  }

  final remove = <String>{};
  for (final l in local) {
    final gone = full ? !remoteIds.contains(l.id) : deleted.contains(l.id);
    if (!gone || take.contains(l.id)) continue;
    if (queued.contains(l.id)) {
      skipped = true;
    } else if (l.isSynced) {
      remove.add(l.id);
    }
  }

  return (take: take, remove: remove, skipped: skipped);
}

/// What applying a pull came to.
typedef PullResult = ({bool changed, bool skipped});
