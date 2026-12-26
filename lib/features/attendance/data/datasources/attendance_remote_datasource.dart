import 'package:dio/dio.dart';

import '../../../../core/network/auth_interceptor.dart';

class AttendanceRemoteDataSource {
  final Dio _dio;
  AttendanceRemoteDataSource(this._dio);

  /// The API answers list requests with a bare JSON array. These used to read
  /// `res.data['subjects']` / `['sessions']`, an envelope that does not exist,
  /// so any read from the server came back empty.
  static List<Map<String, dynamic>> _list(dynamic data) {
    if (data is! List) return const [];
    return data.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  // --- Subjects ---

  Future<List<Map<String, dynamic>>> getSubjects(String userId) async {
    // The account comes from the token; the interceptor checks it is this one.
    final res = await _dio.get('/subjects',
        options: Options(extra: {AuthInterceptor.ownerKey: userId}));
    return _list(res.data);
  }

  // --- Sessions ---

  Future<List<Map<String, dynamic>>> getSessions(
      String userId, String subjectId) async {
    final res = await _dio.get('/subjects/$subjectId/sessions',
        options: Options(extra: {AuthInterceptor.ownerKey: userId}));
    return _list(res.data);
  }
}
