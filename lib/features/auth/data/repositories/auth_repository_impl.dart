import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:fpdart/fpdart.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:syncup/features/auth/domain/repositories/auth_repositories.dart';
import '../../../../core/auth/device_label.dart';
import '../../../../core/auth/pending_sign_outs.dart';
import '../../../../core/network/auth_interceptor.dart';
import '../../../../core/notifications/push_service.dart';
import '../../../../core/error/error_mapper.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/utils/token_subject.dart';
import '../../domain/entities/auth_session.dart';
import '../../domain/entities/user.dart';
import '../datasources/auth_remote_datasource.dart';
import '../models/auth_session_dto.dart';
import '../models/user_dto.dart';

class AuthRepositoryImpl implements AuthRepository {
  final AuthRemoteDataSource _remote;
  final FlutterSecureStorage _storage;
  final DeviceLabelService _deviceLabel;

  /// Owns the in-memory access token as well as the stored one, so the two
  /// cannot drift apart.
  final AuthInterceptor _interceptor;
  final PendingSignOuts _signOuts;


  AuthRepositoryImpl(
    this._remote,
    this._storage,
    this._deviceLabel,
    this._interceptor,
    this._signOuts,
  );


  @override
  Future<Either<Failure, User>> signIn({
    required String email,
    required String password,
  }) async {
    try {
      final data = await _remote.signIn(
        email: email,
        password: password,
        deviceLabel: await _deviceLabel.resolve(),
      );
      await _interceptor.saveTokens(
        accessToken: data['access_token'] as String,
        refreshToken: data['refresh_token'] as String,
      );
      return Right(await _remember(data['user'] as Map<String, dynamic>));
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, User>> signUp({
    required String email,
    required String password,
    required String username,
    required String displayName,
  }) async {
    try {
      final data = await _remote.signUp(
        email: email,
        password: password,
        username: username,
        displayName: displayName,
        deviceLabel: await _deviceLabel.resolve(),
      );
      await _interceptor.saveTokens(
        accessToken: data['access_token'] as String,
        refreshToken: data['refresh_token'] as String,
      );
      return Right(await _remember(data['user'] as Map<String, dynamic>));
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }


  @override
  Future<Either<Failure, void>> logout() async {
    try {
      // Noted first: if the app closes halfway, they asked to be signed out, and
      // this sees to it.
      final refreshToken = await _storage.read(key: 'refresh_token');
      if (refreshToken != null) {
        await _signOuts.add(
          refreshToken: refreshToken,
          accessToken: await _storage.read(key: 'access_token'),
        );
      }
    } catch (e) {
      // Better a session the server ends by itself in time than a phone that
      // cannot be signed out.
      debugPrint('Auth: could not note the sign-out: $e');
    }
    await _interceptor.clearTokens();
    unawaited(_tellServer());
    return const Right(null);
  }

  /// With the push token, so a signed-out phone stops getting this account's
  /// notifications. On a shared phone the next person would see them.
  Future<void> _tellServer() async {
    final pushToken = await currentPushToken()
        .timeout(const Duration(seconds: 5), onTimeout: () => null);
    await _signOuts.deliver(pushToken: pushToken);
  }

  @override
  Future<Either<Failure, void>> deleteAccount(String password) async {
    try {
      await _remote.deleteAccount(password);
      await _interceptor.clearTokens();
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, bool>> requestEmailVerification() async {
    try {
      final data = await _remote.requestEmailVerification();
      return Right(data['already_verified'] == true);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> confirmEmailVerification(String token) async {
    try {
      await _remote.confirmEmailVerification(token);
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> forgotPassword(String email) async {
    try {
      await _remote.forgotPassword(email);
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> resetPassword({
    required String token,
    required String password,
  }) async {
    try {
      await _remote.resetPassword(token: token, password: password);
      // The server revokes every session on reset, so anything cached locally
      // is already dead.
      await _interceptor.clearTokens();
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<void> registerDevice({
    required String fcmToken,
    required String platform,
  }) =>
      // Deliberately not Either: the caller is a background push setup step
      // that already treats failure as "no push on this device".
      _remote.registerDevice(fcmToken: fcmToken, platform: platform);

  @override
  Future<Either<Failure, List<AuthSession>>> getSessions() async {
    try {
      // Sent so the server can mark which entry is this device.
      final refreshToken = await _storage.read(key: 'refresh_token');
      final rows = await _remote.getSessions(refreshToken: refreshToken);
      return Right(
        rows.map((j) => AuthSessionDto.fromJson(j).toDomain()).toList(),
      );
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> revokeSession(String sessionId) async {
    try {
      await _remote.revokeSession(sessionId);
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> logoutAll() async {
    try {
      await _remote.logoutAll();
      await _interceptor.clearTokens();
      return const Right(null);
    } on DioException catch (e) {
      // Still signed in, and told so. Signing out only this phone would look
      // like it had worked, with the others, the reason for asking, still in.
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, void>> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      await _remote.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      return const Right(null);
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, User>> changeEmail({
    required String newEmail,
    required String password,
  }) async {
    try {
      final data = await _remote.changeEmail(newEmail: newEmail, password: password);
      final json = data['user'] as Map<String, dynamic>? ?? data;
      return Right(await _remember(json));
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  @override
  Future<Either<Failure, User>> updateProfile(Map<String, dynamic> fields) async {
    try {
      final data = await _remote.updateProfile(fields);
      // PATCH /users/me returns the user object directly, unlike /auth/* which
      // wraps it in {user: …}. Reading data['user'] here got null and the cast
      // threw, so every profile save failed after the server had already
      // committed it — the write landed, the response parse did not.
      final json = data['user'] as Map<String, dynamic>? ?? data;
      return Right(await _remember(json));
    } on DioException catch (e) {
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }

  static const _profileKey = 'profile';

  /// Keeps the signed-in user's profile beside the session, so the app can open
  /// as them without the server.
  Future<User> _remember(Map<String, dynamic> json) async {
    final dto = UserDto.fromJson(json);
    try {
      // The reply may land after they signed out, and must not outlive that.
      final signedInAs =
          tokenSubject(await _storage.read(key: 'access_token'));
      if (signedInAs == dto.id) {
        await _storage.write(key: _profileKey, value: jsonEncode(dto.toJson()));
      }
    } catch (e) {
      debugPrint('Auth: could not save the profile: $e');
    }
    return dto.toDomain();
  }

  @override
  Future<User?> savedSession() async {
    try {
      final id = tokenSubject(await _storage.read(key: 'access_token'));
      if (id == null) return null;
      return _savedProfile(id, await _storage.read(key: _profileKey)) ??
          // Signed in before profiles were saved. The id is all it takes to show
          // their work, and the rest arrives with the next connection. Marked as
          // verified so as not to be told otherwise on a guess: the server is
          // what enforces it. Sharing is off until it is known.
          User(
            id: id,
            username: '',
            displayName: 'You',
            email: '',
            emailVerifiedAt: DateTime.fromMillisecondsSinceEpoch(0),
            privacySharingDefault: 'none',
          );
    } catch (e) {
      debugPrint('Auth: could not read the saved session: $e');
      return null;
    }
  }

  /// The profile in [saved], if it is [id]'s. Never someone else's: a shared
  /// phone would open as the last person to use it.
  User? _savedProfile(String id, String? saved) {
    if (saved == null) return null;
    try {
      final user =
          UserDto.fromJson(jsonDecode(saved) as Map<String, dynamic>).toDomain();
      return user.id == id ? user : null;
    } catch (e) {
      debugPrint('Auth: saved profile is unreadable: $e');
      return null;
    }
  }

  @override
  Future<Either<Failure, User?>> getCurrentUser() async {
    try {
      final token = await _storage.read(key: 'access_token');
      if (token == null) {
        return const Right(null);
      }
      final data = await _remote.getMe();
      return Right(await _remember(data['user'] as Map<String, dynamic>));
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        return const Right(null);
      }
      return Left(ErrorMapper.fromDioException(e));
    } catch (e) {
      return Left(ServerFailure(e.toString()));
    }
  }
}
