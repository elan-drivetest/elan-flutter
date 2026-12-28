part of 'otp_verification_bloc.dart';

enum OtpVerificationStatus { initial, loading, success, error, resendLoading, resendSuccess, resendError }

@freezed
class OtpVerificationState with _$OtpVerificationState {
  const factory OtpVerificationState({
    @Default(OtpVerificationStatus.initial) OtpVerificationStatus status,
    VerificationErrorResponse? errorResponse,
    String? message,
    String? token,

    /// Masked phone from the latest send response (`phone_hint`).
    String? phoneHint,

    /// When the server last confirmed it sent a code, as seen by this bloc.
    DateTime? sentAt,
  }) = _OtpVerificationState;
}
