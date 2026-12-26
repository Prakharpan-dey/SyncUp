import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/sync/failed_change.dart';
import 'package:syncup/core/sync/refusal_reason.dart';
import 'package:syncup/core/sync/send_outcome.dart';

RefusedItem _item(String id, String type, String op,
        {String? subject, int status = 422}) =>
    (
      entityId: id,
      entityType: type,
      operationType: op,
      subjectId: subject,
      status: status,
    );

Map<String, Object> _invalid(String field, String problem) => {
      'message': 'Validation error',
      'code': 'VALIDATION_ERROR',
      'errors': {
        field: [problem],
      },
    };

void main() {
  test('retries slow down and then keep going', () {
    final waits = [for (var i = 0; i < 9; i++) retryDelay(i)];
    expect(waits.first, const Duration(seconds: 30));
    expect(waits.last, const Duration(minutes: 15));
    for (var i = 1; i < waits.length; i++) {
      expect(waits[i] >= waits[i - 1], isTrue);
    }
  });

  group('grouping', () {
    test('a new task and its edits are one entry', () {
      final groups = groupRefused([
        _item('t', 'task', 'CREATE'),
        _item('other', 'task', 'UPDATE'),
        _item('t', 'task', 'TOGGLE', status: 404),
      ]);
      expect(groups.keys, ['t', 'other']);
      expect(groups['t'], hasLength(2));
    });

    test('classes go under a subject that was refused too', () {
      final groups = groupRefused([
        _item('s', 'subject', 'CREATE'),
        _item('c1', 'attendance_session', 'CREATE', subject: 's', status: 404),
        _item('c2', 'attendance_session', 'CREATE', subject: 'fine'),
      ]);
      expect(groups.keys, ['s', 'c2']);
    });
  });

  test('what the server never had is told apart from a refused edit', () {
    expect(missingOnServer([_item('t', 'task', 'CREATE')]), isTrue);
    expect(missingOnServer([_item('t', 'task', 'UPDATE', status: 404)]), isTrue);
    expect(missingOnServer([_item('t', 'task', 'UPDATE')]), isFalse);
  });

  group('reasons', () {
    // Bodies as the server really sends them.
    test('are in plain words', () {
      expect(
        refusalReason(422,
            _invalid('title', 'Too big: expected string to have <=255 characters')),
        'The title is too long. The limit is 255 characters.',
      );
      expect(
        refusalReason(422,
            _invalid('description', 'Too big: expected string to have <=5000 characters')),
        'The description is too long. The limit is 5,000 characters.',
      );
      expect(
        refusalReason(422,
            _invalid('name', 'Too small: expected string to have >=1 characters')),
        'The name is empty.',
      );
      expect(
        refusalReason(
            422, _invalid('tags', 'Too big: expected array to have <=20 items')),
        'There are too many tags, or one is too long.',
      );
      expect(refusalReason(404, {'message': 'Task not found'}),
          contains('no longer on your account'));
      expect(
        refusalReason(403, {
          'code': 'LIMIT_REACHED',
          'message': 'You have reached the limit of 500 subjects',
        }),
        'You have reached the limit of 500 subjects.',
      );
    });

    test('never show the server\'s own wording, whatever it sends', () {
      for (final body in [
        null,
        'Bad gateway',
        const <Object>[],
        {'errors': 'x'},
        {'errors': const <String, Object>{}},
        _invalid('mystery_field', 'Invalid input: expected nonoptional'),
        {'errors': {'title': <String>[]}},
        {'errors': {'title': 'Invalid input'}},
      ]) {
        final reason = refusalReason(400, body);
        expect(reason, endsWith('.'));
        expect(reason, isNot(anyOf(contains('expected'), contains('null'),
            contains('_'))));
      }
    });
  });
}
