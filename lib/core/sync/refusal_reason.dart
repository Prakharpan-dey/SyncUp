/// Why the server turned a change down, in words for the person who made it.
///
/// The server's own text is written for developers ("Too big: expected string
/// to have <=255 characters"), so only its limits are taken from it.
String refusalReason(int? status, Object? body) {
  final map = body is Map ? body : const {};

  final errors = map['errors'];
  if (errors is Map) {
    for (final MapEntry(key: field, value: problems) in errors.entries) {
      final name = _fields[field];
      if (name == null) continue;
      final problem = problems is List ? '${problems.firstOrNull}' : '$problems';
      return _problem(field as String, name, problem);
    }
  }

  // Written for people: "You have reached the limit of 500 subjects".
  final message = map['message'];
  if (map['code'] == 'LIMIT_REACHED' && message is String) return '$message.';

  return switch (status) {
    404 => 'It is no longer on your account. '
        'It may have been deleted on another device.',
    _ => 'The server did not accept this change.',
  };
}

String _problem(String field, String name, String problem) {
  final max = RegExp(r'<=(\d+)').firstMatch(problem)?.group(1);
  if (max != null) {
    return switch (field) {
      'tags' => 'There are too many tags, or one is too long.',
      'threshold_pct' => 'The attendance target cannot be over $max.',
      _ => 'The $name is too long. The limit is ${_grouped(max)} characters.',
    };
  }
  if (problem.contains('>=1 characters')) return 'The $name is empty.';
  return 'The $name is not valid.';
}

/// `5000` as `5,000`.
String _grouped(String digits) => digits.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

const _fields = {
  'title': 'title',
  'description': 'description',
  'name': 'name',
  'code': 'subject code',
  'tags': 'tags',
  'due_date': 'due date',
  'due_time': 'time',
  'threshold_pct': 'attendance target',
  'weekdays': 'choice of days',
  'starts_on': 'start date',
  'ends_on': 'end date',
  'session_date': 'class date',
};
