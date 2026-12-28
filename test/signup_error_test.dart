import 'package:dio/dio.dart';
import 'package:elan/core/error/signup_error.dart';
import 'package:flutter_test/flutter_test.dart';

DioException _reply(int status, dynamic body, {String? retryAfter}) {
  final req = RequestOptions(path: '/v1/auth/instructor/email/register');
  return DioException(
    requestOptions: req,
    type: DioExceptionType.badResponse,
    response: Response(
      requestOptions: req,
      statusCode: status,
      data: body,
      headers: Headers.fromMap({
        if (retryAfter != null) 'retry-after': [retryAfter],
      }),
    ),
  );
}

void main() {
  // Bodies below are the exact shapes produced by elan-backend's
  // AllExceptionsFilter: `{status_code, message, errors}`.

  group('rate limiting (429)', () {
    final throttled = {
      'status_code': 429,
      'message': 'ThrottlerException: Too Many Requests',
      'errors': 'ThrottlerException: Too Many Requests',
    };

    test('uses Retry-After (seconds) to say how long to wait', () {
      final e = SignupError.fromDioException(
          _reply(429, throttled, retryAfter: '2700'));
      expect(e.kind, SignupErrorKind.rateLimited);
      expect(e.retryAfter, const Duration(seconds: 2700));
      expect(e.message, contains('in about 45 minutes'));
    });

    test('without Retry-After still says rate limited, no fake duration', () {
      final e = SignupError.fromDioException(_reply(429, throttled));
      expect(e.kind, SignupErrorKind.rateLimited);
      expect(e.retryAfter, isNull);
      expect(e.message, contains('Too many sign-up attempts'));
    });

    test('a non-JSON 429 from a proxy/WAF is still rate limited', () {
      final e = SignupError.fromDioException(
          _reply(429, '<html>Too Many Requests</html>'));
      expect(e.kind, SignupErrorKind.rateLimited);
    });
  });

  group('only 429 produces the rate-limit message', () {
    test('timeouts', () {
      for (final t in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
      ]) {
        final e = SignupError.fromDioException(
            DioException(requestOptions: RequestOptions(), type: t));
        expect(e.kind, SignupErrorKind.timeout);
        expect(e.message, SignupError.timeoutMessage);
      }
    });

    test('offline', () {
      final e = SignupError.fromDioException(DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionError));
      expect(e.kind, SignupErrorKind.network);
    });

    test('unknown with no response is treated as offline', () {
      final e = SignupError.fromDioException(DioException(
          requestOptions: RequestOptions(), type: DioExceptionType.unknown));
      expect(e.kind, SignupErrorKind.network);
    });

    test('5xx', () {
      final e = SignupError.fromDioException(_reply(500, {
        'status_code': 500,
        'message': 'Internal server error',
      }));
      expect(e.kind, SignupErrorKind.server);
      expect(e.message, SignupError.serverMessage);
    });

    test('nothing but 429 says "Too many"', () {
      final cases = [
        _reply(400, {'message': 'Instructor not created'}),
        _reply(422, {
          'errors': {'email': 'emailAlreadyExists'}
        }),
        _reply(500, {}),
        _reply(503, 'Service Unavailable'),
      ];
      for (final c in cases) {
        expect(SignupError.fromDioException(c).message,
            isNot(contains('Too many')));
      }
    });
  });

  group('duplicates (422, string values)', () {
    test('email', () {
      final e = SignupError.fromDioException(_reply(422, {
        'status_code': 422,
        'message': 'Unprocessable Entity',
        'errors': {'email': 'emailAlreadyExists'},
      }));
      expect(e.kind, SignupErrorKind.duplicateEmail);
      expect(e.message, SignupError.duplicateEmailMessage);
      expect(
          e.fieldErrors['email'], 'An account with this email already exists.');
      expect(e.belongsToStep1, isTrue);
    });

    test('phone', () {
      final e = SignupError.fromDioException(_reply(422, {
        'status_code': 422,
        'message': 'Unprocessable Entity',
        'errors': {'phone_number': 'phoneNumberAlreadyExists'},
      }));
      expect(e.kind, SignupErrorKind.duplicatePhone);
      expect(e.fieldErrors.keys, ['phone_number']);
      expect(e.belongsToStep1, isTrue);
    });

    test('list-valued errors are accepted too', () {
      final e = SignupError.fromDioException(_reply(422, {
        'errors': {
          'email': ['emailAlreadyExists']
        },
      }));
      expect(e.kind, SignupErrorKind.duplicateEmail);
    });
  });

  group('validation (422 from ValidationPipe)', () {
    test('step-1 field: friendly text on the right field', () {
      final e = SignupError.fromDioException(_reply(422, {
        'status_code': 422,
        'message': 'Unprocessable Entity',
        'errors': {
          'phone_number':
              'phone_number must be a valid phone number, phone_number should not be empty',
        },
      }));
      expect(e.kind, SignupErrorKind.validation);
      expect(
          e.fieldErrors['phone_number'], 'Please enter a valid phone number.');
      expect(e.message, 'Please enter a valid phone number.');
      expect(e.belongsToStep1, isTrue);
    });

    test('step-2 field does not send the user back to step 1', () {
      final e = SignupError.fromDioException(_reply(422, {
        'errors': {
          'license_number':
              'license_number must be shorter than or equal to 100 characters',
        },
      }));
      expect(e.kind, SignupErrorKind.validation);
      expect(e.fieldErrors.keys, ['license_number']);
      expect(e.belongsToStep1, isFalse);
    });

    test('several fields → generic pointer to the highlighted fields', () {
      final e = SignupError.fromDioException(_reply(422, {
        'errors': {
          'email': 'email must be an email',
          'password': 'password must be longer than or equal to 6 characters',
        },
      }));
      expect(e.message, SignupError.validationMessage);
      expect(e.fieldErrors['email'], 'Please enter a valid email address.');
      expect(
          e.fieldErrors['password'], 'Password must be at least 6 characters.');
    });
  });

  group('non-field errors', () {
    test("Nest's own {message,error,statusCode} errors object is not a field",
        () {
      final e = SignupError.fromDioException(_reply(400, {
        'status_code': 400,
        'message': 'Instructor not created',
        'errors': {
          'message': 'Instructor not created',
          'error': 'Bad Request',
          'statusCode': 400,
        },
      }));
      expect(e.fieldErrors, isEmpty);
      expect(e.kind, SignupErrorKind.unknown);
      expect(e.message, 'We couldn\'t create your account. Please try again.');
    });

    test('otp errors surface as a message, not a field', () {
      final e = SignupError.fromDioException(_reply(422, {
        'errors': {'otp': 'otpTooManyRequests'},
      }));
      expect(e.fieldErrors, isEmpty);
      // Register's otpTooManyRequests means "details saved, no code sent":
      // its own copy pointing at Continue verification (Forge final shape).
      expect(e.kind, SignupErrorKind.tooManyCodes);
      expect(e.message, SignupError.tooManyCodesMessage);
    });
  });

  group('describeWait', () {
    test('formats', () {
      expect(
          SignupError.describeWait(const Duration(seconds: 30)), 'in a minute');
      expect(SignupError.describeWait(const Duration(seconds: 61)),
          'in about 2 minutes');
      expect(SignupError.describeWait(const Duration(minutes: 59)),
          'in about 59 minutes');
      expect(SignupError.describeWait(const Duration(minutes: 60)),
          'in about an hour');
      expect(SignupError.describeWait(const Duration(hours: 3)),
          'in about 3 hours');
    });

    test('parseRetryAfter ignores junk', () {
      expect(SignupError.parseRetryAfter(null), isNull);
      expect(SignupError.parseRetryAfter('abc'), isNull);
      expect(SignupError.parseRetryAfter('0'), isNull);
      expect(SignupError.parseRetryAfter(' 90 '), const Duration(seconds: 90));
    });
  });

  group('pending-but-no-code register failures (Forge final shapes)', () {
    test('503 otpSendFailed → codeNotSent, account pending', () {
      final e = SignupError.fromResponse(statusCode: 503, body: {
        'status_code': 503,
        'message': 'x',
        'errors': {'otp': 'otpSendFailed'}
      });
      expect(e.kind, SignupErrorKind.codeNotSent);
      expect(e.accountIsPending, isTrue);
    });

    test('422 otpTooManyRequests → tooManyCodes, account pending', () {
      final e = SignupError.fromResponse(statusCode: 422, body: {
        'errors': {'otp': 'otpTooManyRequests'}
      });
      expect(e.kind, SignupErrorKind.tooManyCodes);
      expect(e.accountIsPending, isTrue);
    });

    test('a plain 503 is still a server error', () {
      final e = SignupError.fromResponse(statusCode: 503, body: null);
      expect(e.kind, SignupErrorKind.server);
      expect(e.accountIsPending, isFalse);
    });
  });
}
