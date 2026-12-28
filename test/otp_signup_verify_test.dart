import 'package:cookie_jar/cookie_jar.dart';
import 'package:dartz/dartz.dart';
import 'package:dio/dio.dart';
import 'package:elan/core/cache/cache_manager.dart';
import 'package:elan/core/cache/cache_manager_impl.dart';
import 'package:elan/core/cache/key.dart' as cache_key;
import 'package:elan/core/signup/otp_error.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/data/repository/auth_repository.dart';
import 'package:elan/data/service/cookie_refresh_service.dart';
import 'package:elan/domain/verification_error_response/verification_error_response.dart';
import 'package:elan/presentation/bloc/auth_bloc/auth_bloc.dart';
import 'package:elan/presentation/bloc/otp_verification_bloc/otp_verification_bloc.dart';
import 'package:elan/presentation/ui/pages/auth_page/otp_verification_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Cover for "enter the code → signed in → dashboard path, no second login".
///
/// `POST /v1/auth/instructor/otp/verify` issues auth cookies, so a successful
/// verify *is* a login. These pin that the OTP step adopts the session exactly
/// like login does (hasSession marker + periodic refresh), clears the pending
/// signup, and never double-submits.

class _MemoryCache extends CacheManager {
  final Map<String, String> data = {};

  @override
  Future<void> setString(String key, String value) async => data[key] = value;
  @override
  Future<String?> getString(String key) async => data[key];
  @override
  Future<void> setBool(String key, bool value) async =>
      data[key] = value.toString();
  @override
  Future<bool?> getBool(String key) async =>
      data[key] == null ? null : data[key] == 'true';
  @override
  Future<void> remove(String key) async => data.remove(key);
}

class _FakeRepo implements AuthRepository {
  int verifyCalls = 0;
  int resendCalls = 0;
  int forgotResendCalls = 0;
  Either<VerificationErrorResponse, Response<dynamic>> verifyResult =
      right(_ok({'status': 200, 'message': 'Verification successful'}));
  Either<VerificationErrorResponse, Response<dynamic>> resendResult =
      right(_ok({'message': 'OTP resent', 'phone_hint': '•••• 4757'}));
  Duration latency = Duration.zero;

  @override
  Future<Either<VerificationErrorResponse, Response<dynamic>>> verifyOtp(
      {required String email, required String otp}) async {
    verifyCalls++;
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    return verifyResult;
  }

  @override
  Future<Either<VerificationErrorResponse, Response<dynamic>>> resendOtp(
      {required String email}) async {
    resendCalls++;
    return resendResult;
  }

  @override
  Future<Either<VerificationErrorResponse, Response<dynamic>>>
      resendForgotPasswordOtp({required String email}) async {
    forgotResendCalls++;
    return right(_ok({'message': 'sent'}));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');
}

class _SpyRefresh implements CookieRefreshService {
  int starts = 0;
  @override
  void startPeriodicRefresh() => starts++;
  @override
  void stopPeriodicRefresh() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeJar implements PersistCookieJar {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');
}

Response<dynamic> _ok(Object data) => Response(
    requestOptions: RequestOptions(path: '/'), statusCode: 200, data: data);

VerificationErrorResponse _err(int status, Map<String, List<String>> errors) =>
    VerificationErrorResponse(
      statusCode: status,
      message: 'x',
      errors: VerificationErrors(otp: errors['otp'], email: errors['email']),
    );

void main() {
  late _MemoryCache cache;
  late _FakeRepo repo;
  late PendingSignupStore store;

  setUp(() async {
    cache = _MemoryCache();
    repo = _FakeRepo();
    store = PendingSignupStore(CacheManagerImpl(cache));
    await store.recordCodeSent(email: 'jo@x.ca', phoneHint: '•••• 4757');
  });

  group('OtpVerificationBloc', () {
    test('signup verify success clears the pending signup', () async {
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.verify(
          email: 'jo@x.ca', otp: '123456', isForgotPassword: false));
      await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.success);
      expect(await store.read(), isNull);
      await bloc.close();
    });

    test('a double submit (onCompleted + button) sends one verify', () async {
      repo.latency = const Duration(milliseconds: 50);
      final bloc = OtpVerificationBloc(repo, store);
      const e = OtpVerificationEvent.verify(
          email: 'jo@x.ca', otp: '123456', isForgotPassword: false);
      bloc
        ..add(e)
        ..add(e);
      await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.success);
      bloc.add(e); // after success: ignored, the code is consumed
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repo.verifyCalls, 1);
      expect(bloc.state.status, OtpVerificationStatus.success);
      await bloc.close();
    });

    test('wrong code keeps the pending signup', () async {
      repo.verifyResult = left(_err(422, {
        'otp': ['otpInvalid']
      }));
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.verify(
          email: 'jo@x.ca', otp: '000000', isForgotPassword: false));
      final s = await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.error);
      expect(classifyOtpError(s.errorResponse), OtpErrorKind.invalidCode);
      expect(await store.read(), isNotNull);
      await bloc.close();
    });

    test('resend success refreshes phone hint + lastSentAt', () async {
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.resend(email: 'jo@x.ca'));
      final s = await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.resendSuccess);
      expect(s.phoneHint, '•••• 4757');
      expect(s.sentAt, isNotNull);
      expect((await store.read())!.lastSentAt, isNotNull);
      await bloc.close();
    });

    test('resend "email notFound" (no longer pending) drops the record',
        () async {
      repo.resendResult = left(_err(422, {
        'email': ['notFound']
      }));
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.resend(email: 'jo@x.ca'));
      await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.resendError);
      expect(await store.read(), isNull);
      await bloc.close();
    });

    test('verify "alreadyActive" drops the record (send to sign in)', () async {
      repo.verifyResult = left(_err(422, {
        'email': ['alreadyActive']
      }));
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.verify(
          email: 'jo@x.ca', otp: '123456', isForgotPassword: false));
      await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.error);
      expect(await store.read(), isNull);
      await bloc.close();
    });

    test('forgot-password resend uses the forgot-password endpoint', () async {
      final bloc = OtpVerificationBloc(repo, store);
      bloc.add(const OtpVerificationEvent.resend(
          email: 'jo@x.ca', isForgotPassword: true));
      await bloc.stream
          .firstWhere((s) => s.status == OtpVerificationStatus.resendSuccess);
      expect(repo.forgotResendCalls, 1);
      expect(repo.resendCalls, 0);
      await bloc.close();
    });
  });

  group('classifyOtpError', () {
    test('maps the server codes', () {
      expect(
          classifyOtpError(_err(422, {
            'otp': ['otpInvalid']
          })),
          OtpErrorKind.invalidCode);
      for (final c in ['otpExpired', 'otpNotFound', 'otpMaxAttempts']) {
        expect(
            classifyOtpError(_err(422, {
              'otp': [c]
            })),
            OtpErrorKind.needsNewCode,
            reason: c);
      }
      expect(
          classifyOtpError(_err(422, {
            'otp': ['otpResendCooldown']
          })),
          OtpErrorKind.resendCooldown);
      expect(
          classifyOtpError(_err(422, {
            'otp': ['otpTooManyRequests']
          })),
          OtpErrorKind.tooManyRequests);
      expect(classifyOtpError(_err(429, {})), OtpErrorKind.tooManyRequests);
      expect(classifyOtpError(_err(0, {})), OtpErrorKind.network);
      expect(
          classifyOtpError(_err(422, {
            'email': ['notFound']
          })),
          OtpErrorKind.accountNotPending);
      expect(
          classifyOtpError(_err(422, {
            'email': ['alreadyActive']
          })),
          OtpErrorKind.alreadyVerified);
      expect(
          classifyOtpError(_err(503, {
            'otp': ['otpSendFailed']
          })),
          OtpErrorKind.sendFailed);
      expect(
          classifyOtpError(const VerificationErrorResponse(
              statusCode: 422,
              errors: VerificationErrors(active: ['userIsNotActive']))),
          OtpErrorKind.accountSuspended);
      for (final k in [
        OtpErrorKind.accountNotPending,
        OtpErrorKind.alreadyVerified,
        OtpErrorKind.accountSuspended,
      ]) {
        expect(otpErrorEndsSignup(k), isTrue, reason: '$k');
      }
      expect(otpErrorEndsSignup(OtpErrorKind.invalidCode), isFalse);
      expect(otpErrorEndsSignup(OtpErrorKind.sendFailed), isFalse);
    });
  });

  testWidgets('entering the code signs in and continues to the welcome route',
      (tester) async {
    final refresh = _SpyRefresh();
    final authBloc =
        AuthBloc(repo, _FakeJar(), refresh, CacheManagerImpl(cache));

    final router = GoRouter(
      initialLocation: '/otp',
      routes: [
        GoRoute(
          path: '/otp',
          builder: (_, __) => BlocProvider(
            create: (_) => OtpVerificationBloc(repo, store),
            child: const OtpVerificationPage(
              email: 'jo@x.ca',
              verificationType: VerificationType.registration,
              phoneHint: '•••• 4757',
            ),
          ),
        ),
        GoRoute(
            path: '/welcome-page',
            builder: (_, __) => const Scaffold(body: Text('WELCOME'))),
        GoRoute(
            path: '/login-page',
            builder: (_, __) => const Scaffold(body: Text('LOGIN'))),
      ],
    );

    await tester.pumpWidget(BlocProvider.value(
      value: authBloc,
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pump();

    expect(find.textContaining('•••• 4757'), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '123456');
    await tester.pump(); // onCompleted → verify
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 500));

    expect(repo.verifyCalls, 1);
    expect(find.text('WELCOME'), findsOneWidget);
    expect(authBloc.state.status, AuthStatus.success);
    expect(authBloc.state.status.isAuthenticated, isTrue);
    expect(cache.data[cache_key.Key.hasSession.keyValue], 'true');
    expect(
        cache.data.containsKey(cache_key.Key.pendingSignup.keyValue), isFalse);
    expect(refresh.starts, 1);

    // Closing a bloc awaits stream teardown that never runs under the
    // widget tester's fake clock; do it on the real one.
    await tester.runAsync(authBloc.close);
  });
}
