import '../../features/tasks/data/models/task_dto.dart';
import '../storage/models/attendance_session_ob.dart';
import '../storage/models/subject_ob.dart';
import '../storage/models/task_ob.dart';
import '../storage/models/task_series_ob.dart';
import '../utils/date_helpers.dart';

/// What the server is sent for each kind of row, built from the row as it is
/// now. For uploading something afresh, rather than one change to it.
///
/// [edit] is for something the server already has, and names the empty fields.

Map<String, dynamic> taskPayload(TaskOB row, {bool edit = false}) {
  // Built through TaskDto rather than by hand: this map used to mirror
  // TaskDto.toJson() by convention and drifted from it, sending nulls the
  // API rejects. One source for the wire shape means it cannot drift again.
  final dto = TaskDto(
      id: row.id,
      userId: row.userId,
      title: row.title,
      description: row.description,
      dueDate:
          row.dueDate != null ? DateHelpers.formatApiDate(row.dueDate!) : null,
      priority: row.priority,
      status: row.status,
      tags: row.tags,
      completedAt: row.completedAt?.toIso8601String(),
      seriesId: row.seriesId,
      sharingOverride: row.sharingOverride,
      dueTime: row.dueMinutes != null
          ? DateHelpers.formatApiTime(row.dueMinutes!)
          : null,
  );
  return edit ? dto.toEditJson() : dto.toJson();
}

Map<String, dynamic> togglePayload(TaskOB row) => {
      'completed': row.status == 'completed',
      if (row.status == 'completed' && row.completedAt != null)
        'completed_at': row.completedAt!.toUtc().toIso8601String(),
    };

Map<String, dynamic> seriesPayload(TaskSeriesOB row, {bool edit = false}) => {
      if (edit) ...{'description': null, 'due_time': null, 'ends_on': null},
      'id': row.id,
      'title': row.title,
      'priority': row.priority,
      'tags': row.tags,
      'weekdays': row.weekdaysCsv,
      'starts_on': DateHelpers.formatApiDate(row.startsOn),
      'active': row.active,
      if (row.description != null) 'description': row.description,
      if (row.dueMinutes != null)
        'due_time': DateHelpers.formatApiTime(row.dueMinutes!),
      if (row.endsOn != null) 'ends_on': DateHelpers.formatApiDate(row.endsOn!),
      if (row.generatedThrough != null)
        'generated_through': DateHelpers.formatApiDate(row.generatedThrough!),
    };

Map<String, dynamic> subjectPayload(SubjectOB row) => {
      'id': row.id,
      'user_id': row.userId,
      'name': row.name,
      'code': row.code,
      'threshold_pct': row.thresholdPct,
    };

Map<String, dynamic> sessionPayload(AttendanceSessionOB row) => {
      'id': row.id,
      'subject_id': row.subjectId,
      'session_date': DateHelpers.formatApiDate(row.sessionDate),
      'status': row.status,
    };
