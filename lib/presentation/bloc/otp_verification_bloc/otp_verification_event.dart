part of 'otp_verification_bloc.dart';

@freezed
class OtpVerificationEvent with _$OtpVerificationEvent {
  const factory OtpVerificationEvent.verify({
    required String email,
    required String otp,
    required bool isForgotPassword,
  }) = _Verify;

  /// Asks the server for a fresh code. For signup this is
  /// `POST .../otp/resend`; for forgot-password it re-requests
  /// `POST .../forgot/password` (the signup resend rejects active accounts).
  const factory OtpVerificationEvent.resend({
    required String email,
    @Default(false) bool isForgotPassword,
  }) = _Resend;
}
