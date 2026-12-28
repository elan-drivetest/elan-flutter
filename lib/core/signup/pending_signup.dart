import 'dart:convert';

/// A signup that has been accepted by the server (`POST .../email/register`
/// returned 200 and a code was texted) but whose OTP has not been verified yet.
///
/// Why this exists: an instructor who closes or kills the app on the OTP step
/// used to lose the step entirely. Their account then sat in
/// `PENDING_VERIFICATION`, and every retry of the signup form hit
/// `emailAlreadyExists` / `phoneNumberAlreadyExists` until the throttle 429'd
/// them. Persisting the step lets the next launch put them straight back on the
/// code screen.
///
/// Stored as JSON through `CacheManagerImpl` (secure storage). Holds no secrets:
/// the email they typed and the masked phone the server echoed.
class PendingSignup {
  const PendingSignup({
    required this.email,
    required this.createdAt,
    this.phoneHint,
    this.lastSentAt,
  });

  final String email;

  /// Masked number exactly as the server returned it (`•••• 4757`). Null when
  /// the step was entered from a path that hasn't had a send response yet
  /// (e.g. login's `userIsNotActive`, before its resend has answered).
  final String? phoneHint;

  /// When this signup was first recorded on the device. Drives [ttl].
  final DateTime createdAt;

  /// When the server last confirmed it texted a code. Drives the resend
  /// cooldown and the "your code has probably expired" hint. Null = unknown.
  final DateTime? lastSentAt;

  /// After this long the launch no longer jumps to the OTP screen. The server
  /// still holds the pending account, so the signup form's live email check
  /// (status `pending_verification`) offers "Continue verification" instead.
  static const Duration ttl = Duration(hours: 24);

  /// Server-side `RESEND_COOLDOWN_MS` (`otp.service.ts`).
  static const Duration resendCooldown = Duration(seconds: 60);

  /// Server-side `DEFAULT_EXPIRES_MS` (`otp.service.ts`).
  static const Duration codeLifetime = Duration(minutes: 5);

  bool isExpired(DateTime now) => now.difference(createdAt) >= ttl;

  /// Seconds left before the server will accept another resend, from the last
  /// confirmed send. 0 when unknown or elapsed.
  int resendCooldownRemaining(DateTime now) =>
      cooldownRemaining(lastSentAt, now);

  /// Whether the last code we know about has outlived the server's 5 minutes.
  bool codeLikelyExpired(DateTime now) =>
      lastSentAt != null && now.difference(lastSentAt!) >= codeLifetime;

  PendingSignup copyWith({String? phoneHint, DateTime? lastSentAt}) =>
      PendingSignup(
        email: email,
        createdAt: createdAt,
        phoneHint: phoneHint ?? this.phoneHint,
        lastSentAt: lastSentAt ?? this.lastSentAt,
      );

  Map<String, dynamic> toJson() => {
        'email': email,
        'phone_hint': phoneHint,
        'created_at': createdAt.toUtc().toIso8601String(),
        'last_sent_at': lastSentAt?.toUtc().toIso8601String(),
      };

  String encode() => jsonEncode(toJson());

  /// Tolerant: anything unreadable (an older shape, a corrupted write) is
  /// treated as "no pending signup" rather than crashing the launch.
  static PendingSignup? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final email = map['email'];
      final created = DateTime.tryParse('${map['created_at']}');
      if (email is! String || email.trim().isEmpty || created == null) {
        return null;
      }
      final hint = map['phone_hint'];
      return PendingSignup(
        email: email.trim(),
        createdAt: created,
        phoneHint: hint is String && hint.isNotEmpty ? hint : null,
        lastSentAt: map['last_sent_at'] == null
            ? null
            : DateTime.tryParse('${map['last_sent_at']}'),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PendingSignup &&
      other.email == email &&
      other.phoneHint == phoneHint &&
      other.createdAt == createdAt &&
      other.lastSentAt == lastSentAt;

  @override
  int get hashCode => Object.hash(email, phoneHint, createdAt, lastSentAt);
}

/// Seconds until [PendingSignup.resendCooldown] has passed since [lastSentAt].
int cooldownRemaining(DateTime? lastSentAt, DateTime now) {
  if (lastSentAt == null) return 0;
  final left = PendingSignup.resendCooldown - now.difference(lastSentAt);
  if (left.isNegative || left == Duration.zero) return 0;
  // Round up so the button never enables a second before the server would.
  return (left.inMilliseconds / 1000).ceil();
}
