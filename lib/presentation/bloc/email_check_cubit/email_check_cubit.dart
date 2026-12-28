import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:dio/dio.dart';
import 'package:elan/core/log/app_log.dart';
import 'package:elan/core/signup/email_status.dart';
import 'package:elan/data/repository/auth_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:injectable/injectable.dart';

/// State of the live email check under the signup email field.
@immutable
class EmailCheckState {
  const EmailCheckState({this.checking = false, this.result});

  /// A request for the current text is in flight.
  final bool checking;

  /// Last answer for the current text. Null while typing / after a failure.
  final EmailStatusResult? result;

  @override
  bool operator ==(Object other) =>
      other is EmailCheckState &&
      other.checking == checking &&
      other.result?.email == result?.email &&
      other.result?.status == result?.status &&
      other.result?.phoneHint == result?.phoneHint &&
      other.result?.accountType == result?.accountType;

  @override
  int get hashCode => Object.hash(checking, result?.email, result?.status);
}

/// Debounced, cancellable "is this email usable?" check for the signup form.
///
/// * [emailChanged] on every keystroke → checks 600ms after typing stops.
/// * [emailBlurred] when the field loses focus → checks immediately.
/// * Only syntactically valid emails are checked; anything else clears the
///   line so it never competes with the form validator.
/// * A newer keystroke cancels the in-flight request, and a reply whose email
///   no longer matches the field is dropped.
/// * 429 → back off for Retry-After (default 5 min) and show nothing; network
///   errors and 404 also show nothing. Submit-time errors remain the fallback.
@injectable
class EmailCheckCubit extends Cubit<EmailCheckState> {
  EmailCheckCubit(this._repository) : super(const EmailCheckState());

  final AuthRepository _repository;

  static const Duration debounce = Duration(milliseconds: 600);
  static const Duration defaultBackoff = Duration(minutes: 5);

  @visibleForTesting
  DateTime Function() now = DateTime.now;

  Timer? _timer;
  CancelToken? _inFlight;
  String _current = '';
  DateTime? _suspendedUntil;

  /// Answers already received, by normalized email, so blurring and refocusing
  /// doesn't spend another throttled request.
  final Map<String, EmailStatusResult> _cache = {};

  void emailChanged(String value) {
    // Controllers also notify on cursor moves; only real edits matter.
    if (value.trim() == _current) return;
    _current = value.trim();
    _timer?.cancel();
    _cancelInFlight();
    if (!isCheckableEmail(_current)) {
      _emitSafe(const EmailCheckState());
      return;
    }
    final cached = _cache[normalizeEmail(_current)];
    if (cached != null) {
      _emitSafe(EmailCheckState(result: cached));
      return;
    }
    // Clear the old answer straight away — it's about a different string.
    _emitSafe(const EmailCheckState());
    _timer = Timer(debounce, () => unawaited(_check(_current)));
  }

  void emailBlurred(String value) {
    _current = value.trim();
    _timer?.cancel();
    if (!isCheckableEmail(_current)) return;
    if (_cache.containsKey(normalizeEmail(_current))) {
      _emitSafe(EmailCheckState(result: _cache[normalizeEmail(_current)]));
      return;
    }
    if (_inFlight != null) return; // already asking about this text
    unawaited(_check(_current));
  }

  /// Forget the cached answer for [email] (e.g. after "Continue verification"
  /// resent a code, or after the server disagreed at submit time).
  void invalidate(String email) => _cache.remove(normalizeEmail(email));

  Future<void> _check(String email) async {
    final until = _suspendedUntil;
    if (until != null && now().isBefore(until)) return;

    _cancelInFlight();
    final token = CancelToken();
    _inFlight = token;
    _emitSafe(const EmailCheckState(checking: true));

    EmailStatusResponse response;
    try {
      response =
          await _repository.checkEmailStatus(email: email, cancelToken: token);
    } catch (e) {
      AppLog.d('email check threw: $e');
      response = EmailStatusResponse(EmailStatusResult.unknown(email),
          failure: EmailStatusFailure.server);
    }

    if (identical(_inFlight, token)) _inFlight = null;
    if (isClosed || token.isCancelled) return;
    // Stale: the field changed while we were waiting.
    if (normalizeEmail(email) != normalizeEmail(_current)) return;

    switch (response.failure) {
      case EmailStatusFailure.cancelled:
        return;
      case EmailStatusFailure.rateLimited:
        _suspendedUntil = now().add(response.retryAfter ?? defaultBackoff);
        _emitSafe(const EmailCheckState());
        return;
      case EmailStatusFailure.network:
      case EmailStatusFailure.server:
        _emitSafe(const EmailCheckState());
        return;
      case null:
        break;
    }

    final result = response.result;
    if (result.status != EmailStatus.unknown) {
      _cache[normalizeEmail(email)] = result;
    }
    _emitSafe(EmailCheckState(result: result));
  }

  void _cancelInFlight() {
    final t = _inFlight;
    _inFlight = null;
    if (t != null && !t.isCancelled) t.cancel('superseded');
  }

  void _emitSafe(EmailCheckState s) {
    if (!isClosed) emit(s);
  }

  @override
  Future<void> close() {
    _timer?.cancel();
    _cancelInFlight();
    return super.close();
  }
}
