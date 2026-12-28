import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:elan/core/error/signup_error.dart';
import 'package:elan/core/log/app_log.dart';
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

  RegistrationBloc(this.repository) : super(const RegistrationState()) {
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

      result.fold(
        (SignupError error) {
          emit(
            state.copyWith(
              status: RegistrationStatus.error,
              error: error,
              statusCode: error.statusCode,
            ),
          );
        },
        (response) {
          final data = response.data;
          emit(
            state.copyWith(
              status: RegistrationStatus.success,
              error: null,
              message: data is Map ? data['message']?.toString() : null,
              phoneHint: data is Map ? data['phone_hint']?.toString() : null,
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
