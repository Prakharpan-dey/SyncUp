import 'package:dio/dio.dart';

import '../../../../core/network/auth_interceptor.dart';

class TaskSeriesRemoteDataSource {
  final Dio _dio;
  TaskSeriesRemoteDataSource(this._dio);

  Future<List<Map<String, dynamic>>> getSeries(String userId) async {
    final res = await _dio.get('/task-series',
        options: Options(extra: {AuthInterceptor.ownerKey: userId}));
    return List<Map<String, dynamic>>.from(res.data ?? []);
  }
}
