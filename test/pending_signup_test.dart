import 'package:elan/core/cache/cache_manager.dart';
import 'package:elan/core/cache/cache_manager_impl.dart';
import 'package:elan/core/cache/key.dart';
import 'package:elan/core/signup/pending_signup.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/presentation/bloc/auth_bloc/auth_bloc.dart';
import 'package:elan/presentation/navigation/launch_destination.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cover for "kill the app on the OTP step, reopen, land back on the OTP step".
///
/// What actually happened to the admin who couldn't sign up: register returned
/// 200 and texted a code, he never entered it, and every retry after that hit
/// "already exists" until he was throttled. The pending step now survives a
/// process death and wins the launch over login/onboarding.

class _MemoryCache extends CacheManager {
  final Map<String, String> data = {};

  @override
  Future<void> setString(String key, String value) async => data[key] = value;

  @override
  Future<String?> getString(String key) async => data[key];

  @override
  Future<void> remove(String key) async => data.remove(key);
}

void main() {
  final t0 = DateTime.utc(2026, 12, 28, 10);

  group('PendingSignup', () {
    test('round-trips through JSON', () {
      final p = PendingSignup(
          email: 'jo@x.ca',
          phoneHint: '•••• 4757',
          createdAt: t0,
          lastSentAt: t0.add(const Duration(minutes: 1)));
      expect(PendingSignup.decode(p.encode()), p);
    });

    test('unreadable records are "nothing pending", never a crash', () {
      for (final raw in [
        null,
        '',
        'not json',
        '[]',
        '{"email":""}',
        '{"email":"a@b.ca"}',
        '{"created_at":"2026-01-01"}'
      ]) {
        expect(PendingSignup.decode(raw), isNull, reason: raw);
      }
    });

    test('expires after 24h', () {
      final p = PendingSignup(email: 'a@b.ca', createdAt: t0);
      expect(
          p.isExpired(t0.add(const Duration(hours: 23, minutes: 59))), isFalse);
      expect(p.isExpired(t0.add(const Duration(hours: 24))), isTrue);
    });

    test('resend cooldown mirrors the server\'s 60s and rounds up', () {
      expect(cooldownRemaining(null, t0), 0);
      expect(cooldownRemaining(t0, t0), 60);
      expect(cooldownRemaining(t0, t0.add(const Duration(milliseconds: 59500))),
          1);
      expect(cooldownRemaining(t0, t0.add(const Duration(seconds: 60))), 0);
      expect(cooldownRemaining(t0, t0.add(const Duration(hours: 1))), 0);
    });

    test('code is "likely expired" after the server\'s 5 minutes', () {
      final p = PendingSignup(email: 'a@b.ca', createdAt: t0, lastSentAt: t0);
      expect(p.codeLikelyExpired(t0.add(const Duration(minutes: 4))), isFalse);
      expect(p.codeLikelyExpired(t0.add(const Duration(minutes: 5))), isTrue);
    });
  });

  group('PendingSignupStore', () {
    late _MemoryCache cache;
    late PendingSignupStore store;

    setUp(() {
      cache = _MemoryCache();
      store = PendingSignupStore(CacheManagerImpl(cache));
    });

    test('register 200 is persisted under Key.pendingSignup', () async {
      await store.recordCodeSent(
          email: ' jo@x.ca ', phoneHint: '•••• 4757', now: t0);
      expect(cache.data.containsKey(Key.pendingSignup.keyValue), isTrue);
      final p = await store.read();
      expect(p!.email, 'jo@x.ca');
      expect(p.phoneHint, '•••• 4757');
      expect(p.lastSentAt, t0);
    });

    test('a resend keeps createdAt (no endless 24h window), updates the rest',
        () async {
      await store.recordCodeSent(email: 'jo@x.ca', phoneHint: null, now: t0);
      final later = t0.add(const Duration(hours: 2));
      await store.recordCodeSent(
          email: 'JO@x.ca', phoneHint: '•••• 1111', now: later);
      final p = (await store.read())!;
      expect(p.createdAt, t0);
      expect(p.lastSentAt, later);
      expect(p.phoneHint, '•••• 1111');
    });

    test('a different email replaces the record', () async {
      await store.recordCodeSent(email: 'a@x.ca', now: t0);
      await store.recordCodeSent(
          email: 'b@x.ca', now: t0.add(const Duration(hours: 1)));
      expect((await store.read())!.email, 'b@x.ca');
    });

    test('recordPending does not claim a code was sent', () async {
      await store.recordPending(email: 'a@x.ca', now: t0);
      final p = (await store.read())!;
      expect(p.lastSentAt, isNull);
      expect(p.resendCooldownRemaining(t0), 0);
    });

    test('clear removes it', () async {
      await store.recordCodeSent(email: 'a@x.ca', now: t0);
      await store.clear();
      expect(await store.read(), isNull);
    });
  });

  group('launch routing with a pending signup', () {
    const signedOut = [
      AuthStatus.refreshFailed,
      AuthStatus.error,
      AuthStatus.logout,
    ];

    for (final status in signedOut) {
      test('$status + resumable → OTP, whatever the onboarding flag', () {
        for (final seen in [true, false, null]) {
          expect(
            resolveLaunchDestination(
              authStatus: status,
              hasSeenOnboarding: seen,
              pendingSignup: PendingSignupLaunchState.resumable,
            ),
            LaunchDestination.verifySignup,
          );
        }
      });

      test('$status + expired → normal routing', () {
        expect(
          resolveLaunchDestination(
            authStatus: status,
            hasSeenOnboarding: true,
            pendingSignup: PendingSignupLaunchState.expired,
          ),
          LaunchDestination.login,
        );
      });

      test('$status waits while the pending record is still being read', () {
        expect(
          resolveLaunchDestination(
            authStatus: status,
            hasSeenOnboarding: true,
            pendingSignup: PendingSignupLaunchState.unknown,
          ),
          LaunchDestination.undecided,
        );
      });
    }

    test('a signed-in instructor still goes to the dashboard', () {
      for (final status in [
        AuthStatus.success,
        AuthStatus.restoredUnverified
      ]) {
        expect(
          resolveLaunchDestination(
            authStatus: status,
            hasSeenOnboarding: true,
            pendingSignup: PendingSignupLaunchState.resumable,
          ),
          LaunchDestination.dashboard,
        );
      }
    });

    test('auth still loading → undecided even with a pending signup', () {
      expect(
        resolveLaunchDestination(
          authStatus: AuthStatus.loading,
          hasSeenOnboarding: true,
          pendingSignup: PendingSignupLaunchState.resumable,
        ),
        LaunchDestination.undecided,
      );
    });
  });
}
