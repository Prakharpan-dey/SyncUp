import 'package:dio/dio.dart';

import '../network/auth_interceptor.dart';

/// Sends one queued change to its endpoint, as [ownerId] or not at all: the
/// interceptor refuses it if that account is no longer the one signed in.
///
/// Every request here may be repeated, when the app closed or the connection
/// dropped before the reply came back.
Future<void> sendChange(
  Dio dio, {
  required String ownerId,
  required String operationType,
  required String entityType,
  required String id,
  required Map<String, dynamic> payload,
}) async {
  final options = Options(extra: {AuthInterceptor.ownerKey: ownerId});

  switch ((entityType, operationType)) {
    case ('task', 'CREATE'):
      await dio.post('/tasks', data: payload, options: options);
    case ('task', 'UPDATE'):
      await dio.patch('/tasks/$id', data: payload, options: options);
    case ('task', 'TOGGLE'):
      // Names the state wanted, so sending it twice does not flip it back.
      await dio.post('/tasks/$id/toggle', data: payload, options: options);
    case ('task', 'DELETE'):
      await dio.delete('/tasks/$id', options: options);

    case ('task_series', 'CREATE'):
      await dio.post('/task-series', data: payload, options: options);
    case ('task_series', 'UPDATE'):
      await dio.patch('/task-series/$id', data: payload, options: options);
    case ('task_series', 'DELETE'):
      // A permanent delete carries its flag in the payload, so replaying
      // it offline still takes the pending days with it.
      await dio.delete('/task-series/$id',
          options: options,
          queryParameters: payload['pending'] == 'delete'
              ? const {'pending': 'delete'}
              : null);

    case ('subject', 'CREATE'):
      await dio.post('/subjects', data: payload, options: options);
    case ('subject', 'UPDATE'):
      await dio.patch('/subjects/$id', data: payload, options: options);
    case ('subject', 'DELETE'):
      await dio.delete('/subjects/$id', options: options);

    case ('attendance_session', 'CREATE'):
      final subjectId = payload['subject_id'] as String;
      await dio.post('/subjects/$subjectId/sessions', data: payload, options: options);
    case ('attendance_session', 'DELETE'):
      final subjectId = payload['subject_id'] as String;
      await dio.delete('/subjects/$subjectId/sessions/$id', options: options);

    default:
      throw StateError(
        'Unhandled sync operation: $entityType/$operationType',
      );
  }
}
