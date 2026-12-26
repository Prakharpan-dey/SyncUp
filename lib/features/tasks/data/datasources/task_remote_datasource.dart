import 'package:dio/dio.dart';

import '../../../../core/network/auth_interceptor.dart';

class TaskRemoteDataSource {
  final Dio _dio;
  TaskRemoteDataSource(this._dio);

  /// Every task on [userId]'s account, or nothing at all if someone else is
  /// signed in by now: their list would read as everything here being deleted. The API answers with a bare array; a wrapped
  /// `{tasks: [...]}` is still accepted.
  Future<List<Map<String, dynamic>>> getTasks(String userId) async {
    final res = await _dio.get('/tasks',
        options: Options(extra: {AuthInterceptor.ownerKey: userId}));
    final data = res.data;
    final list = data is List
        ? data
        : data is Map && data['tasks'] is List
            ? data['tasks'] as List
            : const [];
    return [
      for (final item in list)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }
}
