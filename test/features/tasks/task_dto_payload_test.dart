import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/features/tasks/data/models/task_dto.dart';
import 'package:syncup/features/tasks/data/models/task_series_dto.dart';
import 'package:syncup/features/tasks/domain/entities/task.dart';
import 'package:syncup/features/tasks/domain/entities/task_series.dart';

/// Creates leave empty fields out. The API used to reject an explicit null with
/// a 422, which failed every task without a description and due date (the default
/// path) and the repository's silent catch hid it. Edits need the null: there, a
/// missing field means "unchanged".
void main() {
  Task taskWith({String? description, DateTime? dueDate}) => Task(
        id: 't1',
        userId: 'u1',
        title: 'Finish DBMS assignment',
        description: description,
        dueDate: dueDate,
        priority: TaskPriority.medium,
        status: TaskStatus.pending,
        createdAt: DateTime(2026, 9, 1),
        updatedAt: DateTime(2026, 9, 1),
      );

  group('optional fields the API would reject as null', () {
    test('omits description and due date when unset', () {
      final json = TaskDto.fromDomain(taskWith()).toJson();

      expect(json.containsKey('description'), isFalse);
      expect(json.containsKey('due_date'), isFalse);
    });

    test('omits completed_at while the task is pending', () {
      expect(
        TaskDto.fromDomain(taskWith()).toJson().containsKey('completed_at'),
        isFalse,
      );
    });

    test('sends them when they are set', () {
      final json = TaskDto.fromDomain(
        taskWith(description: 'Chapter 4', dueDate: DateTime(2026, 9, 10)),
      ).toJson();

      expect(json['description'], 'Chapter 4');
      expect(json['due_date'], '2026-09-10');
    });

    test('never carries a null value at all', () {
      final json = TaskDto.fromDomain(taskWith()).toJson();

      expect(json.values.where((v) => v == null), isEmpty);
    });
  });

  group('the fields the API always requires', () {
    test('are present even on the barest task', () {
      final json = TaskDto.fromDomain(taskWith()).toJson();

      expect(json['title'], 'Finish DBMS assignment');
      expect(json['priority'], 'medium');
      expect(json['tags'], isEmpty);
    });
  });

  group('an edit', () {
    test('names the fields that were cleared', () {
      final json = TaskDto.fromDomain(taskWith()).toEditJson();

      for (final field in ['description', 'due_date', 'due_time']) {
        expect(json.containsKey(field), isTrue, reason: field);
        expect(json[field], isNull, reason: field);
      }
    });

    test('sends the ones that are set as they are', () {
      final json = TaskDto.fromDomain(
        taskWith(description: 'Chapter 4', dueDate: DateTime(2026, 9, 10))
            .copyWith(dueMinutes: 540),
      ).toEditJson();

      expect(json['description'], 'Chapter 4');
      expect(json['due_date'], '2026-09-10');
      expect(json['due_time'], '09:00');
    });

    /// A blank here can only be a gap in this phone's copy: sent, it would make
    /// a private task public, or cut a day loose from its repeating task.
    test('never clears privacy or the repeating task it belongs to', () {
      final json = TaskDto.fromDomain(taskWith()).toEditJson();

      expect(json.containsKey('sharing_override'), isFalse);
      expect(json.containsKey('series_id'), isFalse);
    });

    test('of a repeating task clears its time and end, never its progress', () {
      final json = TaskSeriesDto.fromDomain(TaskSeries(
        id: 's1',
        userId: 'u1',
        title: 'Gym',
        weekdays: const {1},
        startsOn: DateTime(2026, 9, 1),
        createdAt: DateTime(2026, 9, 1),
        updatedAt: DateTime(2026, 9, 1),
      )).toEditJson();

      expect(json.containsKey('due_time') && json['due_time'] == null, isTrue);
      expect(json.containsKey('ends_on') && json['ends_on'] == null, isTrue);
      expect(json.containsKey('generated_through'), isFalse);
    });
  });
}
