import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../constants/app_constants.dart';
import '../utils/token_subject.dart';

/// A request tagged with [AuthInterceptor.ownerKey] was about to go out under
/// a different account, or none. Nothing was sent.
class SessionChangedException implements Exception {
  const SessionChangedException();
}

/// How an attempt to renew the session went.
sealed class _Refresh {
  const _Refresh();
}

class _Refreshed extends _Refresh {
  final String accessToken;
  const _Refreshed(this.accessToken);
}

/// The server says the session is over.
class _Rejected extends _Refresh {
  const _Rejected();
}

/// The server could not be asked, or gave no usable answer. The session may be
/// perfectly good.
class _Unavailable extends _Refresh {
  final Object cause;
  const _Unavailable(this.cause);
}

/// Someone signed out or in while it was under way, so its result is for a
/// session this phone no longer has.
class _Overtaken extends _Refresh {
  const _Overtaken();
}

class AuthInterceptor extends Interceptor {
  /// `Options.extra` key naming the account a request is made for.
  ///
  /// The account can change while a queued change waits its turn, so whoever
  /// queues it cannot settle this beforehand. Checked here, at the moment the
  /// token is attached.
  static const ownerKey = 'owner_id';

  final FlutterSecureStorage _storage;
  final Dio _refreshDio;
  String? _accessToken;

  /// Fires when the session ends server-side and cannot be recovered.
  ///
  /// Without this the interceptor would clear the tokens and say nothing: the
  /// auth state would still read as signed in, the router would never redirect,
  /// and every later request would go out unauthenticated. The user would sit
  /// in a working-looking app where nothing loads, with no way back short of
  /// finding Log Out or force-quitting.
  final _sessionExpired = StreamController<void>.broadcast();
  Stream<void> get onSessionExpired => _sessionExpired.stream;

  /// The refresh currently in flight, shared by every request waiting on it.
  Future<_Refresh>? _refreshFuture;

  /// Counts sign-ins and sign-outs, so a slow refresh can tell it was overtaken.
  int _session = 0;

  /// [refreshDio] exists so tests can supply a client with a stub adapter.
  ///
  /// The refresh call deliberately goes out on its own Dio rather than the one
  /// this interceptor is attached to — otherwise a 401 on the refresh would
  /// re-enter this same interceptor and recurse.
  AuthInterceptor(this._storage, {Dio? refreshDio})
    : _refreshDio =
          refreshDio ??
          Dio(
            BaseOptions(
              baseUrl: AppConstants.apiBaseUrl,
              connectTimeout: const Duration(seconds: 10),
              // Without these a server that accepts the call and never answers
              // leaves every waiting request waiting for ever.
              sendTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 30),
            ),
          );

  void dispose() => _sessionExpired.close();

  Future<void> loadToken() async {
    try {
      _accessToken = await _storage.read(key: 'access_token');
    } catch (_) {
      // Unreadable, as after a restore onto another phone. Launch waits on this,
      // so throwing left the app on its splash screen for good.
      _accessToken = null;
    }
  }

  /// Persists a freshly issued token pair and puts the access token into use.
  ///
  /// Single entry point on purpose. Writing to secure storage alone used to
  /// leave `_accessToken` holding whatever was loaded at startup — null on a
  /// fresh install — so every request after a sign-in went out with no
  /// Authorization header and came back 401 until the app was restarted.
  Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    _newSession();
    await _store(accessToken: accessToken, refreshToken: refreshToken);
  }

  Future<void> _store({
    required String accessToken,
    required String refreshToken,
  }) async {
    _accessToken = accessToken;
    // The refresh token first: it is the one that cannot be had again. If the
    // app closes in between, an old access token is simply renewed.
    await _storage.write(key: 'refresh_token', value: refreshToken);
    await _storage.write(key: 'access_token', value: accessToken);
  }

  void _newSession() {
    _session++;
    // Whoever signs in next must not be handed the last session's refresh.
    _refreshFuture = null;
  }

  /// Clears the session locally, in memory and on disk.
  Future<void> clearTokens() async {
    _newSession();
    _accessToken = null;
    // By name. Deleting everything also forgot which reminders had been cleared,
    // whether this phone had been asked about notifications, and the sign-outs
    // still waiting to reach the server.
    for (final key in const ['access_token', 'refresh_token', 'profile']) {
      await _storage.delete(key: key);
    }
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!_isFor(options, _accessToken)) {
      handler.reject(_sessionChanged(options));
      return;
    }
    if (_accessToken != null) {
      options.headers['Authorization'] = 'Bearer $_accessToken';
    }
    handler.next(options);
  }

  /// Whether [token] belongs to the account [options] is for, if it names one.
  bool _isFor(RequestOptions options, String? token) {
    final owner = options.extra[ownerKey];
    return owner == null || owner == tokenSubject(token);
  }

  DioException _sessionChanged(RequestOptions options) => DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        error: const SessionChangedException(),
      );

  /// What a request reports when its session could not be renewed for now.
  ///
  /// Not the 401 that started it, which callers read as signed out. Nor the
  /// refresh's own status, which would look like the server's verdict on this
  /// request. It was never judged, so it carries no response at all.
  DioException _couldNotRefresh(RequestOptions options, Object cause) =>
      DioException(
        requestOptions: options,
        type: cause is DioException && cause.response == null
            ? cause.type
            : DioExceptionType.unknown,
        error: cause,
        message: 'SyncUp is not responding. Please try again.',
      );

  /// Refreshes the token pair, collapsing concurrent callers onto one request.
  ///
  /// A screen typically fires several requests at once, so when the access
  /// token expires they all 401 together. Refreshing per-request meant each one
  /// posted the same refresh token separately, and since the server rotates on
  /// every call the chain forked: the client kept whichever reply landed last,
  /// while the others had already revoked it. The next refresh then presented a
  /// revoked token well outside the server's reuse grace window, which revokes
  /// the session — the app appeared to sign itself out after a few hours.
  ///
  /// Only [_Rejected] means the session is over.
  Future<_Refresh> _refreshTokens() {
    final running = _refreshFuture;
    if (running != null) return running;

    late final Future<_Refresh> refresh;
    refresh = _performRefresh().whenComplete(() {
      if (identical(_refreshFuture, refresh)) _refreshFuture = null;
    });
    return _refreshFuture = refresh;
  }

  Future<_Refresh> _performRefresh() async {
    final session = _session;
    try {
      final refreshToken = await _storage.read(key: 'refresh_token');
      if (session != _session) return const _Overtaken();
      if (refreshToken == null) return const _Rejected();

      final response = await _postRefresh(refreshToken);
      // Before touching storage: saving these would sign the last user back in.
      if (session != _session) return const _Overtaken();

      // A Wi-Fi login page answers 200 to anything, and fails here.
      final newAccess = response.data['access_token'] as String;
      final newRefresh = response.data['refresh_token'] as String;
      await _store(accessToken: newAccess, refreshToken: newRefresh);
      return _Refreshed(newAccess);
    } on DioException catch (e) {
      if (session != _session) return const _Overtaken();
      final status = e.response?.statusCode;
      if (status == 401 || status == 422) {
        // Revoked, expired, or the account is gone.
        await clearTokens();
        return const _Rejected();
      }
      return _Unavailable(e);
    } catch (e) {
      return session == _session ? _Unavailable(e) : const _Overtaken();
    }
  }

  /// Asks once more if no answer came back. The server may already have replaced
  /// the token, and it takes the old one again only for the next minute.
  Future<Response<dynamic>> _postRefresh(String refreshToken) async {
    Future<Response<dynamic>> post() => _refreshDio.post(
          '/auth/refresh',
          data: {'refresh_token': refreshToken},
        );
    try {
      return await post();
    } on DioException catch (e) {
      if (e.response != null) rethrow;
      return post();
    }
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    if (err.response?.statusCode == 401 &&
        !err.requestOptions.path.contains('/auth/refresh')) {
      final String newAccess;
      switch (await _refreshTokens()) {
        case _Refreshed(:final accessToken):
          newAccess = accessToken;
        case _Rejected():
          _endSession();
          handler.next(err);
          return;
        case _Unavailable(:final cause):
          handler.next(_couldNotRefresh(err.requestOptions, cause));
          return;
        case _Overtaken():
          handler.reject(_sessionChanged(err.requestOptions));
          return;
      }

      // Someone else may have signed in while this was on the wire.
      if (!_isFor(err.requestOptions, newAccess)) {
        handler.reject(_sessionChanged(err.requestOptions));
        return;
      }

      err.requestOptions.headers['Authorization'] = 'Bearer $newAccess';
      try {
        handler.resolve(await _refreshDio.fetch(err.requestOptions));
      } on DioException catch (e) {
        handler.next(e);
      }
      return;
    }
    handler.next(err);
  }

  void _endSession() {
    if (!_sessionExpired.isClosed) _sessionExpired.add(null);
  }
}
