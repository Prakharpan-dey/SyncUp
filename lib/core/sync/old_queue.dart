/// A change queued by 1.0.1 or earlier, reduced to what [opsToSend] needs.
typedef OldItem = ({String operationType, bool failed});

/// What to send in place of everything an older version had queued for one item.
///
/// Those versions queued copies: a failed edit could sit there while a newer one
/// went straight through, and sending it now would bring the old text back. A
/// tick was queued as "flip it", which is wrong if it had already arrived. So
/// nothing queued is replayed. The item is sent as it is on this phone.
///
/// [exists] and [isSynced] describe the row; [isSynced] false if there is none.
List<String> opsToSend(
  List<OldItem> items, {
  required bool exists,
  required bool isSynced,
  required bool completed,
}) {
  bool any(String type) => items.any((i) => i.operationType == type);

  // Without a row there is nothing to send but its delete. Anything else was
  // for something that is gone.
  if (!exists) return [if (any('DELETE')) 'DELETE'];

  // Downloads left waiting items alone but not failed ones. This row matches
  // the account's, so the change was either replaced or got there another way,
  // and sending it now could undo something done on another phone since.
  if (isSynced && items.every((i) => i.failed)) return const [];

  return [
    // Changes nothing if the server has it, and if it does not, the rest would
    // fail without it.
    'CREATE',
    if (any('UPDATE')) 'UPDATE',
    // Only when it was ticked here. Otherwise this phone may not know about a
    // tick made on another.
    if (any('TOGGLE') || (any('CREATE') && completed)) 'TOGGLE',
  ];
}
