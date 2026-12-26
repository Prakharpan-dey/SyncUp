import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../constants/app_constants.dart';

/// Sessions ended on this phone that the server has yet to be told about.
///
/// Signing out used to ask the server first, so without a connection it never
/// finished. Now the phone is cleared at once and the session's tokens move
/// here, where nothing but [deliver] can use them, until the server confirms.
class PendingSignOuts {
  static const _key = 'pending_sign_outs';

  final FlutterSecureStorage _storage;
  final Dio _dio;

  /// Its own [dio], with no interceptor: these requests are for a session other
  /// than the one signed in now, if there is one.
  PendingSignOuts(this._storage, {Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              baseUrl: AppConstants.apiBaseUrl,
              connectTimeout: const Duration(seconds: 10),
              sendTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 30),
            ));

  Future<void> _writes = Future.value();
  Future<void>? _delivering;

  Future<List<Map<String, dynamic>>> _read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  /// Changes the saved list, one change at a time: signing out while an earlier
  /// one is being delivered must not lose either.
  Future<void> _update(
    void Function(List<Map<String, dynamic>> items) change,
  ) {
    final done = _writes.then((_) async {
      final items = await _read();
      change(items);
      await (items.isEmpty
          ? _storage.delete(key: _key)
          : _storage.write(key: _key, value: jsonEncode(items)));
    });
    _writes = done.catchError((_) {});
    return done;
  }

  Future<void> add({required String refreshToken, String? accessToken}) =>
      _update((items) => items.add({
            'id': const Uuid().v4(),
            'refresh_token': refreshToken,
            'access_token': accessToken,
          }));

  /// Tells the server about each one. Whatever cannot be delivered stays for the
  /// next call, so call it whenever the server may have become reachable.
  ///
  /// [pushToken] stops this phone's notifications too, for registrations that
  /// name no session. Only pass it when signing out just now: later on it may
  /// belong to a new sign-in, whose notifications it would stop.
  Future<void> deliver({String? pushToken}) => _delivering ??=
      _deliver(pushToken).whenComplete(() => _delivering = null);

  Future<void> _deliver(String? pushToken) async {
    try {
      await _writes;
      for (final item in await _read()) {
        final id = item['id'];
        if (await _end(item, pushToken)) {
          await _update((items) => items.removeWhere((i) => i['id'] == id));
        }
      }
    } catch (e) {
      debugPrint('PendingSignOuts: will try again: $e');
    }
  }

  /// Whether the session in [item] is over, by this or any other means.
  Future<bool> _end(Map<String, dynamic> item, String? pushToken) async {
    try {
      final access = item['access_token'] as String?;
      if (access != null) {
        try {
          await _logout(access, item['refresh_token'] as String, pushToken);
          return true;
        } on DioException catch (e) {
          // Access tokens last minutes, so by now it has usually run out.
          if (e.response?.statusCode != 401) rethrow;
        }
      }

      final Response<dynamic> renewed;
      try {
        renewed = await _dio.post('/auth/refresh',
            data: {'refresh_token': item['refresh_token']});
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        // Already ended: signed out from another phone, or expired.
        if (status == 401 || status == 422) return true;
        rethrow;
      }

      final fresh = {
        'access_token': renewed.data['access_token'] as String,
        'refresh_token': renewed.data['refresh_token'] as String,
      };
      // Saved before use: the old token stops working in a minute, and losing
      // the new one would leave a live session nobody could end from here.
      await _update((items) {
        for (final i in items) {
          if (i['id'] == item['id']) i.addAll(fresh);
        }
      });
      await _logout(fresh['access_token']!, fresh['refresh_token']!, pushToken);
      return true;
    } catch (e) {
      debugPrint('PendingSignOuts: not delivered yet: $e');
      return false;
    }
  }

  Future<void> _logout(String access, String refresh, String? pushToken) =>
      _dio.post(
        '/auth/logout',
        data: {
          'refresh_token': refresh,
          'fcm_token': ?pushToken,
        },
        options: Options(headers: {'Authorization': 'Bearer $access'}),
      );
}
