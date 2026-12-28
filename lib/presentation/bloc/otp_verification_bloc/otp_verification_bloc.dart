import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:elan/core/signup/otp_error.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/data/repository/auth_repository.dart';
import 'package:elan/domain/verification_error_response/verification_error_response.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:injectable/injectable.dart';

part 'otp_verification_event.dart';
part 'otp_verification_state.dart';
part 'otp_verification_bloc.freezed.dart';

@injectable
class OtpVerificationBloc
    extends Bloc<OtpVerificationEvent, OtpVerificationState> {
  final AuthRepository repository;
  final PendingSignupStore pendingSignupStore;

  OtpVerificationBloc(this.repository, this.pendingSignupStore)
      : super(const OtpVerificationState()) {
    // `droppable`: Pinput's onCompleted and the Verify button can both fire for
    // the same code, and a double-tapped Resend would burn the 3-per-15-min
    // throttle. A second verify after a success would also fail (the code is
    // consumed server-side) and paint an error over a signed-in user.
    on<_Verify>(_onVerify, transformer: droppable());
    on<_Resend>(_onResend, transformer: droppable());
  }

  Future<void> _onVerify(
    _Verify event,
    Emitter<OtpVerificationState> emit,
  ) async {
    if (state.status == OtpVerificationStatus.success) return;
    emit(state.copyWith(status: OtpVerificationStatus.loading));

    final result = event.isForgotPassword
        ? await repository.verifyForgotPasswordOtp(
            email: event.email, otp: event.otp)
        : await repository.verifyOtp(email: event.email, otp: event.otp);

    await result.fold(
      (VerificationErrorResponse error) async {
        if (!event.isForgotPassword &&
            otpErrorEndsSignup(classifyOtpError(error))) {
          await pendingSignupStore.clear();
        }
        if (emit.isDone) return;
        emit(
          state.copyWith(
            status: OtpVerificationStatus.error,
            errorResponse: error,
          ),
        );
      },
      (response) async {
        final data = response.data;
        if (!event.isForgotPassword) {
          // Verified = signed in (the endpoint issues auth cookies). Nothing
          // left to resume.
          await pendingSignupStore.clear();
        }
        if (emit.isDone) return;
        emit(
          state.copyWith(
            status: OtpVerificationStatus.success,
            message: data is Map ? data['message']?.toString() : null,
            token: data is Map ? data['token']?.toString() : null,
          ),
        );
      },
    );
  }

  Future<void> _onResend(
    _Resend event,
    Emitter<OtpVerificationState> emit,
  ) async {
    if (state.status == OtpVerificationStatus.success) return;
    emit(state.copyWith(status: OtpVerificationStatus.resendLoading));

    final result = event.isForgotPassword
        ? await repository.resendForgotPasswordOtp(email: event.email)
        : await repository.resendOtp(email: event.email);

    await result.fold(
      (VerificationErrorResponse error) async {
        if (!event.isForgotPassword &&
            otpErrorEndsSignup(classifyOtpError(error))) {
          // No pending instructor with this email any more (verified
          // elsewhere, deleted, deactivated): stop resuming into this screen.
          await pendingSignupStore.clear();
        }
        if (emit.isDone) return;
        emit(
          state.copyWith(
            status: OtpVerificationStatus.resendError,
            errorResponse: error,
          ),
        );
      },
      (response) async {
        final data = response.data;
        final hint = data is Map ? data['phone_hint']?.toString() : null;
        final now = DateTime.now();
        if (!event.isForgotPassword) {
          await pendingSignupStore.recordCodeSent(
              email: event.email, phoneHint: hint, now: now);
        }
        if (emit.isDone) return;
        emit(
          state.copyWith(
            status: OtpVerificationStatus.resendSuccess,
            message: data is Map && data['message'] != null
                ? data['message'].toString()
                : 'A new code is on its way.',
            phoneHint: hint ?? state.phoneHint,
            sentAt: now,
          ),
        );
      },
    );
  }
}
