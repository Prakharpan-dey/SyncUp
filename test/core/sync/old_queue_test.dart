import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/sync/old_queue.dart';

OldItem _waiting(String op) => (operationType: op, failed: false);
OldItem _failed(String op) => (operationType: op, failed: true);

List<String> _ops(List<OldItem> items,
        {bool exists = true, bool isSynced = false, bool completed = false}) =>
    opsToSend(items, exists: exists, isSynced: isSynced, completed: completed);

void main() {
  test('sends the item as it is, once, however many copies were queued', () {
    expect(_ops([_waiting('CREATE'), _waiting('UPDATE'), _failed('UPDATE')]),
        ['CREATE', 'UPDATE']);
  });

  test('a tick is sent only if it was ticked here', () {
    expect(_ops([_waiting('TOGGLE'), _waiting('TOGGLE')]), ['CREATE', 'TOGGLE']);
    expect(_ops([_waiting('CREATE')], completed: true), ['CREATE', 'TOGGLE']);
    // Pulled down already ticked, then renamed here.
    expect(_ops([_waiting('UPDATE')], completed: true), ['CREATE', 'UPDATE']);
  });

  test('something gone from the phone is deleted, never put back', () {
    expect(_ops([_waiting('CREATE'), _waiting('DELETE')], exists: false),
        ['DELETE']);
    expect(_ops([_failed('CREATE')], exists: false), isEmpty);
  });

  test('a failed change that a download replaced is let go', () {
    expect(_ops([_failed('TOGGLE')], isSynced: true), isEmpty);
    // Its delete failed, and the download brought it back.
    expect(_ops([_failed('DELETE')], isSynced: true), isEmpty);
  });

  test('but one still waiting is not, whatever the row says', () {
    // A later change went straight through and marked the row as uploaded.
    expect(_ops([_waiting('UPDATE')], isSynced: true), ['CREATE', 'UPDATE']);
    expect(_ops([_failed('CREATE'), _waiting('TOGGLE')], isSynced: true),
        ['CREATE', 'TOGGLE']);
  });
}
