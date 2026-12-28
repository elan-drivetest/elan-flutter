import 'package:elan/core/cache/cache_manager_impl.dart';
import 'package:elan/core/log/app_log.dart';
import 'package:injectable/injectable.dart';

import 'pending_signup.dart';

/// Typed access to [PendingSignup] on top of `CacheManagerImpl`.
///
/// Storage failures are logged and swallowed: losing this record only costs
/// the "resume on relaunch" convenience, never the signup itself, so it must
/// not be able to break register/verify.
@lazySingleton
class PendingSignupStore {
  PendingSignupStore(this._cache);

  final CacheManagerImpl _cache;

  Future<PendingSignup?> read() async {
    try {
      return PendingSignup.decode(await _cache.getPendingSignup());
    } catch (e) {
      AppLog.e('pendingSignup read failed: $e');
      return null;
    }
  }

  Future<void> save(PendingSignup value) async {
    try {
      await _cache.setPendingSignup(rawJson: value.encode());
    } catch (e) {
      AppLog.e('pendingSignup save failed: $e');
    }
  }

  /// Records that a code was just sent to [email]. Keeps the original
  /// `createdAt` when the record is for the same email, so resending doesn't
  /// extend the 24h resume window forever.
  Future<PendingSignup> recordCodeSent({
    required String email,
    String? phoneHint,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final existing = await read();
    final sameEmail = existing != null &&
        existing.email.toLowerCase() == email.trim().toLowerCase();
    final next = sameEmail
        ? existing.copyWith(phoneHint: phoneHint, lastSentAt: at)
        : PendingSignup(
            email: email.trim(),
            phoneHint: phoneHint,
            createdAt: at,
            lastSentAt: at,
          );
    await save(next);
    return next;
  }

  /// Records that [email] is waiting for verification without claiming a code
  /// was sent (e.g. we're about to resend and don't know the outcome yet).
  Future<void> recordPending({required String email, DateTime? now}) async {
    final existing = await read();
    if (existing != null &&
        existing.email.toLowerCase() == email.trim().toLowerCase()) {
      return;
    }
    await save(
        PendingSignup(email: email.trim(), createdAt: now ?? DateTime.now()));
  }

  Future<void> clear() async {
    try {
      await _cache.clearPendingSignup();
    } catch (e) {
      AppLog.e('pendingSignup clear failed: $e');
    }
  }
}
