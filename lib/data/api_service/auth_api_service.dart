import 'package:dartz/dartz.dart';
import 'package:dio/dio.dart';
import 'package:elan/core/error/signup_error.dart';
import 'package:elan/core/signup/email_status.dart';
import 'package:elan/domain/error_response/error_response.dart';
import 'package:elan/domain/login_error_response/login_error_response.dart';
import 'package:elan/domain/refresh_error_response/refresh_error_response.dart';
import 'package:elan/domain/verification_error_response/verification_error_response.dart';

abstract class AuthApiService {
  Future<Either<LoginErrorResponse, Response<dynamic>>> login({
    required String email,
    required String password,
  });

  Future<Either<SignupError, Response<dynamic>>> register(
      {required Map<String, String> fields});

  Future<Either<RefreshErrorResponse, Response<dynamic>>> refresh();
  Future<Either<ErrorResponse, Response<dynamic>>> logOut();
  Future<Either<ErrorResponse, Response<dynamic>>> deleteAccount();
  Future<Either<ErrorResponse, Response<dynamic>>> confirmEmail({required String hash});
  Future<Either<VerificationErrorResponse, Response<dynamic>>> verifyOtp({required String email, required String otp});
  Future<Either<VerificationErrorResponse, Response<dynamic>>> resendOtp({required String email});
  Future<Either<VerificationErrorResponse, Response<dynamic>>> verifyForgotPasswordOtp({required String email, required String otp});

  /// Re-sends the forgot-password code (`POST .../forgot/password`). The OTP
  /// screen used to call the *signup* resend for this, which rejects every
  /// active instructor with `email: notFound`.
  Future<Either<VerificationErrorResponse, Response<dynamic>>> resendForgotPasswordOtp({required String email});

  /// Never fails: anything other than a readable 200 becomes
  /// [EmailStatus.unknown] (with [EmailStatusFailure] describing why), so the
  /// signup form is never blocked by this check.
  Future<EmailStatusResponse> checkEmailStatus(
      {required String email, CancelToken? cancelToken});
}
