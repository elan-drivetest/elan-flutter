import 'package:elan/domain/verification_error_response/verification_error_response.dart';

/// What the OTP screen should do about a failed verify/resend.
///
/// Codes come from `otp.service.ts` / `auth.service.ts` (`errors.otp`,
/// `errors.email`), passed through raw by `ApiErrorMapper.humanizeBody`.
enum OtpErrorKind {
  /// `otpInvalid` — wrong digits. Clear the boxes, let them retype.
  invalidCode,

  /// `otpExpired` / `otpNotFound` / `otpMaxAttempts` — this code is dead; the
  /// only way forward is Resend.
  needsNewCode,

  /// `otpResendCooldown` — a code was sent < 60s ago.
  resendCooldown,

  /// `otpTooManyRequests` (5 codes/hour/user) or HTTP 429 from the throttler.
  tooManyRequests,

  /// `errors.email: notFound` — no pending instructor with this email (already
  /// verified, deleted, deactivated, or a different account type).
  accountNotPending,

  /// `errors.email: alreadyActive` — this signup was already verified (maybe
  /// on another device). Send them to Sign in.
  alreadyVerified,

  /// `errors.active: userIsNotActive` — suspended / deactivated account.
  accountSuspended,

  /// `503 errors.otp: otpSendFailed` — the SMS provider failed. Retry resend.
  sendFailed,

  /// No connection / timeout (status 0 from `ApiErrorMapper`).
  network,

  other,
}

OtpErrorKind classifyOtpError(VerificationErrorResponse? error) {
  if (error == null) return OtpErrorKind.other;
  final otp = error.errors?.otp?.firstOrNull?.toLowerCase();
  switch (otp) {
    case 'otpinvalid':
      return OtpErrorKind.invalidCode;
    case 'otpexpired':
    case 'otpnotfound':
    case 'otpmaxattempts':
      return OtpErrorKind.needsNewCode;
    case 'otpresendcooldown':
      return OtpErrorKind.resendCooldown;
    case 'otptoomanyrequests':
      return OtpErrorKind.tooManyRequests;
    case 'otpsendfailed':
      return OtpErrorKind.sendFailed;
  }
  if (error.errors?.active?.firstOrNull?.toLowerCase() == 'userisnotactive') {
    return OtpErrorKind.accountSuspended;
  }
  final email = error.errors?.email?.firstOrNull?.toLowerCase();
  if (email == 'alreadyactive') return OtpErrorKind.alreadyVerified;
  if (email == 'notfound' || email == 'emailnotexists') {
    return OtpErrorKind.accountNotPending;
  }
  if (error.statusCode == 429) return OtpErrorKind.tooManyRequests;
  if (error.statusCode == 0) return OtpErrorKind.network;
  return OtpErrorKind.other;
}

/// Failures after which there is nothing left to verify for this email, so
/// the pending signup should be dropped and the user sent elsewhere.
bool otpErrorEndsSignup(OtpErrorKind kind) =>
    kind == OtpErrorKind.accountNotPending ||
    kind == OtpErrorKind.alreadyVerified ||
    kind == OtpErrorKind.accountSuspended;

/// Display copy for an OTP failure. Kept beside the classifier so the screen
/// and the tests agree on it.
String otpErrorMessage(OtpErrorKind kind, VerificationErrorResponse? error) {
  switch (kind) {
    case OtpErrorKind.invalidCode:
      return 'That code is incorrect. Please check it and try again.';
    case OtpErrorKind.needsNewCode:
      final otp = error?.errors?.otp?.firstOrNull?.toLowerCase();
      if (otp == 'otpmaxattempts') {
        return 'Too many incorrect attempts. Tap Resend to get a new code.';
      }
      return 'This code has expired. Tap Resend to get a new one.';
    case OtpErrorKind.resendCooldown:
      return 'A code was just sent. You can request another in a minute.';
    case OtpErrorKind.tooManyRequests:
      return 'Too many attempts. Please wait a few minutes and try again.';
    case OtpErrorKind.accountNotPending:
      return 'This sign-up is no longer waiting for verification. If you '
          'already verified it, please sign in.';
    case OtpErrorKind.alreadyVerified:
      return 'This account is already verified. Please sign in.';
    case OtpErrorKind.accountSuspended:
      return "This account isn't active. Please contact support.";
    case OtpErrorKind.sendFailed:
      return "We couldn't text your code just now. Please tap Resend to try "
          'again.';
    case OtpErrorKind.network:
      return error?.message ??
          'No internet connection. Check your connection and try again.';
    case OtpErrorKind.other:
      return error?.message ?? 'Something went wrong. Please try again.';
  }
}
