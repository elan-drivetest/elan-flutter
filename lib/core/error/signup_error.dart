import 'dart:convert';

import 'package:dio/dio.dart';

import 'friendly_error_messages.dart';

/// What went wrong with `POST /v1/auth/instructor/email/register`.
///
/// Each kind gets its own copy, so the user can tell "you already have an
/// account" apart from "you're offline" or "slow down". A single "Too many
/// attempts" toast on every failure is what made signup look broken.
enum SignupErrorKind {
  /// `422 { errors: { email: 'emailAlreadyExists' } }`
  duplicateEmail,

  /// `422 { errors: { phone_number: 'phoneNumberAlreadyExists' } }`
  duplicatePhone,

  /// `422` from the global ValidationPipe, or any other field-scoped error.
  validation,

  /// `429` from the route's ThrottlerGuard (5 sign-ups / hour / client IP).
  rateLimited,

  /// No connection / DNS failure — the request never reached the server.
  network,

  /// Connect/send/receive timeout. The server may still have created the
  /// account, so the copy tells the user to try signing in first.
  timeout,

  /// `5xx` — our fault, not the user's.
  server,

  /// `503 { errors: { otp: 'otpSendFailed' } }` — the account was created (or
  /// resumed) and is pending, but the SMS didn't go out. Retrying submit or
  /// "Continue verification" (resend) both work.
  codeNotSent,

  /// `422 { errors: { otp: 'otpTooManyRequests' } }` — 5 codes/user/hour. The
  /// details are saved and the account is pending; only the text is withheld.
  tooManyCodes,

  /// Anything else (unmapped 4xx, unexpected exception).
  unknown,
}

/// A display-ready signup failure.
///
/// Built from the backend's real response shapes (see `elan-backend`):
///  * `AllExceptionsFilter` always replies `{status_code, message, errors}`.
///  * Duplicates are **422**, not 409, with `errors` values as plain strings:
///    `{email: 'emailAlreadyExists'}` / `{phone_number: 'phoneNumberAlreadyExists'}`.
///  * Validation (class-validator) is 422 with `errors: {field: 'msg1, msg2'}`.
///  * Throttling is 429, `message: 'ThrottlerException: Too Many Requests'`,
///    `errors` a plain string, and a `Retry-After` header in **seconds**.
///  * A plain `HttpException` (e.g. 400 'Instructor not created') puts Nest's
///    own `{message, error, statusCode}` object in `errors` — those keys are
///    not form fields, hence the [_formFields] whitelist.
class SignupError {
  const SignupError({
    required this.kind,
    required this.message,
    this.fieldErrors = const {},
    this.retryAfter,
    this.statusCode,
  });

  final SignupErrorKind kind;

  /// Human message for the error banner. Always safe to show.
  final String message;

  /// Backend field key (`email`, `phone_number`, …) → friendly message, for
  /// showing under the matching input. Only contains keys in [_formFields].
  final Map<String, String> fieldErrors;

  /// From the `Retry-After` header on a 429, when present.
  final Duration? retryAfter;

  final int? statusCode;

  /// Backend keys collected on step 1 ("Create Account").
  static const Set<String> step1Fields = {
    'full_name',
    'email',
    'phone_number',
    'address',
    'password',
  };

  /// Backend keys collected on step 2 ("Professional Info").
  static const Set<String> step2Fields = {
    'license_number',
    'license_validity_date',
    'driving_school_name',
    'referral_code',
  };

  static const Set<String> _formFields = {...step1Fields, ...step2Fields};

  /// True when the user has to go back to step 1 to fix something.
  bool get belongsToStep1 => fieldErrors.keys.any(step1Fields.contains);

  static const String duplicateEmailMessage =
      'An account with this email already exists. Sign in instead, or use a '
      'different email.';
  static const String duplicatePhoneMessage =
      'This phone number is already linked to another account. Use a '
      'different number, or sign in to the existing account.';
  static const String networkMessage =
      'You appear to be offline. Check your internet connection and try again.';
  static const String timeoutMessage =
      'The server took too long to respond. Your account may already have '
      'been created — try signing in before registering again.';
  static const String serverMessage =
      'Something went wrong on our side and we couldn\'t finish creating your '
      'account. Please try again in a few minutes.';
  static const String validationMessage =
      'Some details need fixing — check the highlighted fields.';

  static const String codeNotSentMessage =
      "Your details are saved, but we couldn't text your verification code. "
      'Tap "Continue verification" to try sending it again.';

  static const String tooManyCodesMessage =
      'Your details are saved, but too many codes were sent to this account '
      'recently. Please wait up to an hour, then tap "Continue verification".';

  /// Whether the server kept the signup as pending despite the error, so the
  /// right next step is the OTP screen rather than resubmitting.
  bool get accountIsPending =>
      kind == SignupErrorKind.codeNotSent ||
      kind == SignupErrorKind.tooManyCodes;

  static String? _otpCode(dynamic body) {
    final map = _asMap(body);
    final errors = map?['errors'];
    if (errors is! Map) return null;
    return _firstMessage(errors['otp'])?.toLowerCase();
  }

  factory SignupError.unexpected() => const SignupError(
        kind: SignupErrorKind.unknown,
        message: FriendlyErrorMessages.generic,
      );

  factory SignupError.fromDioException(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const SignupError(
            kind: SignupErrorKind.timeout, message: timeoutMessage);
      case DioExceptionType.connectionError:
        return const SignupError(
            kind: SignupErrorKind.network, message: networkMessage);
      case DioExceptionType.badResponse:
      case DioExceptionType.unknown:
      case DioExceptionType.cancel:
      case DioExceptionType.badCertificate:
      case DioExceptionType.transformTimeout:
        break;
    }

    final response = e.response;
    if (response == null) {
      // `unknown` with no response is almost always a socket error.
      return e.type == DioExceptionType.unknown
          ? const SignupError(
              kind: SignupErrorKind.network, message: networkMessage)
          : SignupError.unexpected();
    }

    return fromResponse(
      statusCode: response.statusCode,
      body: response.data,
      retryAfterHeader: response.headers.value('retry-after'),
    );
  }

  /// Pure mapping from an HTTP error reply. Split out for unit tests.
  static SignupError fromResponse({
    required int? statusCode,
    required dynamic body,
    String? retryAfterHeader,
  }) {
    final otpCode = _otpCode(body);
    if (otpCode == 'otpsendfailed') {
      return SignupError(
        kind: SignupErrorKind.codeNotSent,
        statusCode: statusCode,
        message: codeNotSentMessage,
      );
    }
    if (otpCode == 'otptoomanyrequests') {
      return SignupError(
        kind: SignupErrorKind.tooManyCodes,
        statusCode: statusCode,
        message: tooManyCodesMessage,
      );
    }

    if (statusCode == 429) {
      final wait = parseRetryAfter(retryAfterHeader);
      return SignupError(
        kind: SignupErrorKind.rateLimited,
        statusCode: statusCode,
        retryAfter: wait,
        message: wait == null
            ? 'Too many sign-up attempts from this network. Please wait a '
                'while and try again.'
            : 'Too many sign-up attempts from this network. Please try again '
                '${describeWait(wait)}.',
      );
    }

    if (statusCode != null && statusCode >= 500) {
      return SignupError(
        kind: SignupErrorKind.server,
        statusCode: statusCode,
        message: serverMessage,
      );
    }

    final map = _asMap(body);
    final rawErrors = map?['errors'];
    final fieldErrors = <String, String>{};
    final rawCodes = <String, String>{};
    if (rawErrors is Map) {
      rawErrors.forEach((key, value) {
        final k = key.toString();
        if (!_formFields.contains(k)) return;
        final raw = _firstMessage(value);
        if (raw == null) return;
        rawCodes[k] = raw;
        fieldErrors[k] = _friendlyField(k, raw);
      });
    }

    final emailCode = rawCodes['email']?.toLowerCase();
    if (emailCode == 'emailalreadyexists') {
      return SignupError(
        kind: SignupErrorKind.duplicateEmail,
        statusCode: statusCode,
        message: duplicateEmailMessage,
        fieldErrors: fieldErrors,
      );
    }
    final phoneCode = rawCodes['phone_number']?.toLowerCase();
    if (phoneCode == 'phonenumberalreadyexists') {
      return SignupError(
        kind: SignupErrorKind.duplicatePhone,
        statusCode: statusCode,
        message: duplicatePhoneMessage,
        fieldErrors: fieldErrors,
      );
    }

    if (fieldErrors.isNotEmpty) {
      return SignupError(
        kind: SignupErrorKind.validation,
        statusCode: statusCode,
        // One field → say exactly what's wrong; several → point at them.
        message: fieldErrors.length == 1
            ? fieldErrors.values.first
            : validationMessage,
        fieldErrors: fieldErrors,
      );
    }

    // Not field-scoped: `errors.otp`, a flat `message`, or a bare string.
    String? raw;
    if (rawErrors is Map && rawErrors.isNotEmpty) {
      raw = _firstMessage(rawErrors['otp']);
    }
    raw ??= map?['message']?.toString();
    if (raw == null && body is String && body.trim().isNotEmpty) raw = body;

    return SignupError(
      kind: SignupErrorKind.unknown,
      statusCode: statusCode,
      message: FriendlyErrorMessages.resolve(raw) ??
          FriendlyErrorMessages.forStatus(statusCode),
    );
  }

  /// `Retry-After` is delta-seconds from @nestjs/throttler (v6). An HTTP-date
  /// form is not produced by our backend and is ignored.
  static Duration? parseRetryAfter(String? header) {
    if (header == null) return null;
    final seconds = int.tryParse(header.trim());
    if (seconds == null || seconds <= 0) return null;
    return Duration(seconds: seconds);
  }

  /// "in about 45 minutes", "in about 2 hours", "in a minute".
  static String describeWait(Duration wait) {
    final seconds = wait.inSeconds;
    if (seconds <= 60) return 'in a minute';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return 'in about $minutes minutes';
    final hours = (minutes / 60).round();
    return hours <= 1 ? 'in about an hour' : 'in about $hours hours';
  }

  static String _friendlyField(String field, String raw) {
    // class-validator joins several constraints with ', ' — report the first.
    final first = raw.split(', ').first;
    return FriendlyErrorMessages.resolve(first) ?? first;
  }

  static String? _firstMessage(dynamic value) {
    if (value == null) return null;
    if (value is List) {
      for (final v in value) {
        if (v != null && v.toString().trim().isNotEmpty) return v.toString();
      }
      return null;
    }
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  static Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map) return data.map((k, v) => MapEntry(k.toString(), v));
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    return null;
  }

  @override
  String toString() =>
      'SignupError($kind, status: $statusCode, fields: $fieldErrors)';
}
