import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/auth/current_user.dart';
import 'package:syncup/core/di/core_providers.dart';
import 'package:syncup/core/sync/failed_change.dart';
import 'package:syncup/core/sync/failed_changes_provider.dart';
import 'package:syncup/core/sync/sync_manager.dart';
import 'package:syncup/features/profile/presentation/screens/unsynced_screen.dart';

import '../../helpers/pump.dart';

class _MockSync extends Mock implements SyncManager {}

const _task = FailedChange(
  id: 't',
  entityType: 'task',
  title: 'Write the report',
  reason: 'The description is too long. The limit is 5,000 characters.',
  onlyHere: true,
);
const _edit = FailedChange(
    id: 's', entityType: 'task_series', title: 'Gym', reason: 'Not valid.');
const _subject = FailedChange(
  id: 'm',
  entityType: 'subject',
  title: 'Maths',
  reason: 'The subject code is too long. The limit is 30 characters.',
  onlyHere: true,
  classes: 3,
);

void main() {
  setUpAll(() => registerFallbackValue(_task));

  Future<_MockSync> show(WidgetTester tester, List<FailedChange> changes) async {
    final sync = _MockSync();
    final container = ProviderContainer(overrides: [
      syncManagerProvider.overrideWithValue(sync),
      currentUserIdProvider.overrideWithValue('me'),
      failedChangesProvider.overrideWith((_) => Stream.value(changes)),
    ]);
    addTearDown(container.dispose);
    await pumpScreen(tester, const UnsyncedScreen(), container: container);
    await tester.pumpAndSettle();
    return sync;
  }

  testWidgets('says what and why, and nothing when all is well', (tester) async {
    await show(tester, [_task, _subject]);
    expect(find.text('Write the report'), findsOneWidget);
    expect(find.text(_task.reason), findsOneWidget);
    expect(find.text('Its 3 classes are waiting for it.'), findsOneWidget);
    expect(find.text('RETRY ALL'), findsOneWidget);

    await show(tester, []);
    expect(find.text('NOTHING TO FIX'), findsOneWidget);
    expect(find.text('RETRY'), findsNothing);
  });

  testWidgets('retry reports what happened', (tester) async {
    final sync = await show(tester, [_task]);
    for (final (result, message) in [
      (RetryResult.synced, 'Synced'),
      (RetryResult.refused, 'Still not accepted. ${_task.reason}'),
      (RetryResult.waiting, 'It will sync when you are connected again.'),
    ]) {
      when(() => sync.retryFailed('me', _task)).thenAnswer((_) async => result);
      await tester.tap(find.text('RETRY'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(message), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('discard asks first, and cancelling keeps it', (tester) async {
    final sync = await show(tester, [_task]);
    await tester.tap(find.text('DISCARD'));
    await tester.pumpAndSettle();
    expect(find.textContaining('the only copy of "Write the report"'),
        findsOneWidget);

    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    verifyNever(() => sync.discardFailed(any(), any()));
  });

  test('the warning matches what discarding will do', () {
    expect(discardConsequence(_edit), contains('will be undone'));
    expect(discardConsequence(_subject),
        contains('the only copy of "Maths" and its 3 classes'));
    expect(
      discardConsequence(const FailedChange(
          id: 'x',
          entityType: 'task',
          title: 'Deleted task',
          reason: '',
          isDelete: true)),
      contains('will come back'),
    );
  });
}
