import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:elan/core/error/signup_error.dart';
import 'package:elan/core/log/app_log.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/data/repository/auth_repository.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:injectable/injectable.dart';

part 'registration_event.dart';
part 'registration_state.dart';
part 'registration_bloc.freezed.dart';
part 'registration_bloc.g.dart';

@injectable
class RegistrationBloc extends Bloc<RegistrationEvent, RegistrationState> {
  final AuthRepository repository;
  final PendingSignupStore pendingSignupStore;

  RegistrationBloc(this.repository, this.pendingSignupStore)
      : super(const RegistrationState()) {
    // `droppable` ignores a second submit while the first is in flight (a
    // double tap, or the keyboard "done" on the referral field racing the
    // button). Two concurrent registers burn the 5/hour throttle twice and the
    // second one fails with emailAlreadyExists.
    on<_Send>(_onSend, transformer: droppable());
  }

  Future<void> _onSend(
    _Send event,
    Emitter<RegistrationState> emit,
  ) async {
    if (state.status == RegistrationStatus.loading) return;
    emit(state.copyWith(status: RegistrationStatus.loading, error: null));

    try {
      final result = await repository.register(
        fields: {
          "full_name": event.fullName,
          "email": event.email,
          "password": event.password,
          "phone_number": event.phoneNumber,
          "address": event.address,
          "driving_school_name": event.drivingSchoolName,
          "license_number": event.licenseNumber,
          "license_validity_date": event.licenseValidityDate,
          if (event.referralCode != null && event.referralCode!.isNotEmpty)
            "referral_code": event.referralCode!,
        },
      );

      await result.fold(
        (SignupError error) async {
          if (error.accountIsPending) {
            // Server kept the signup (pending) but didn't text a code: make
            // a relaunch resume it, without claiming a code went out.
            await pendingSignupStore.recordPending(email: event.email);
            if (emit.isDone) return;
          }
          emit(
            state.copyWith(
              status: RegistrationStatus.error,
              error: error,
              statusCode: error.statusCode,
            ),
          );
        },
        (response) async {
          final data = response.data;
          final phoneHint =
              data is Map ? data['phone_hint']?.toString() : null;
          // Persist *before* navigating, so killing the app on the OTP screen
          // (or even mid-transition) still resumes there on the next launch.
          // A resumed pending signup (backend re-sends the code for a still
          // pending email) lands here too and simply refreshes the record.
          await pendingSignupStore.recordCodeSent(
              email: event.email, phoneHint: phoneHint);
          if (emit.isDone) return;
          emit(
            state.copyWith(
              status: RegistrationStatus.success,
              error: null,
              message: data is Map ? data['message']?.toString() : null,
              phoneHint: phoneHint,
            ),
          );
        },
      );
    } catch (e, s) {
      // Anything that isn't a DioException (a parse error, a bug) must still
      // end the loading state, or the button spins forever.
      AppLog.e('register failed unexpectedly', error: e, stack: s);
      emit(state.copyWith(
        status: RegistrationStatus.error,
        error: SignupError.unexpected(),
      ));
    }
  }
}
