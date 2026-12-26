class Validators {
  static String? email(String? value) {
    if (value == null || value.trim().isEmpty) return 'Email is required';
    final regex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');
    if (!regex.hasMatch(value.trim())) return 'Enter a valid email';
    return null;
  }

  static String? password(String? value) {
    if (value == null || value.isEmpty) return 'Password is required';
    if (value.length < 8) return 'Must be at least 8 characters';
    return null;
  }

  static String? username(String? value) {
    if (value == null || value.trim().isEmpty) return 'Username is required';
    if (value.length < 3) return 'At least 3 characters';
    if (value.length > 40) return 'At most 40 characters';
    final regex = RegExp(r'^[a-zA-Z0-9_]+$');
    if (!regex.hasMatch(value)) return 'Only letters, numbers, underscores';
    return null;
  }

  static String? displayName(String? value) {
    if (value == null || value.trim().isEmpty) return 'Display name is required';
    if (value.length > 80) return 'Too long';
    return null;
  }

  static String? taskTitle(String? value) {
    if (value == null || value.trim().isEmpty) return 'Title is required';
    return _atMost(255, value);
  }

  static String? taskDescription(String? value) => _atMost(5000, value);

  static String? subjectName(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Subject name is required';
    }
    return _atMost(150, value);
  }

  static String? subjectCode(String? value) => _atMost(30, value);

  /// The server's limits. Past them it refuses the whole item, which by then is
  /// already saved here, so it has to be caught in the form.
  static String? _atMost(int max, String? value) {
    final over = (value?.trim().length ?? 0) - max;
    if (over <= 0) return null;
    return 'Too long by $over ${over == 1 ? 'character' : 'characters'}';
  }
}
