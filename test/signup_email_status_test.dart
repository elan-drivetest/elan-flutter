import 'package:dio/dio.dart';
import 'package:elan/core/signup/email_status.dart';
import 'package:elan/data/repository/auth_repository.dart';
import 'package:elan/presentation/bloc/email_check_cubit/email_check_cubit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cover for the signup form's live email check
/// (`GET /v1/auth/instructor/email/status`).
///
/// The admin who couldn't sign up retried a form that kept saying
/// "already exists" without telling him *why* (his own unverified signup). The
/// check now tells the user up front which of four situations they're in. It
/// must never block the form when it can't answer.

class _FakeRepo implements AuthRepository {
  final List<String> asked = [];
  final List<CancelToken?> tokens = [];
  EmailStatusResponse Function(String email) answer = (e) =>
      EmailStatusResponse(
          EmailStatusResult.fromJson(e, {'status': 'available'}));
  Duration latency = Duration.zero;

  @override
  Future<EmailStatusResponse> checkEmailStatus(
      {required String email, CancelToken? cancelToken}) async {
    asked.add(email);
    tokens.add(cancelToken);
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    return answer(email);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not stubbed');
}

void main() {
  group('EmailStatusResult.fromJson', () {
    test('maps each contract status', () {
      expect(
          EmailStatusResult.fromJson('a@b.ca', {'status': 'available'}).status,
          EmailStatus.available);
      expect(EmailStatusResult.fromJson('a@b.ca', {'status': 'active'}).status,
          EmailStatus.active);
      final pending = EmailStatusResult.fromJson('a@b.ca',
          {'status': 'pending_verification', 'phone_hint': '•••• 4757'});
      expect(pending.status, EmailStatus.pendingVerification);
      expect(pending.phoneHint, '•••• 4757');
      expect(pending.message, contains('•••• 4757'));
      final other = EmailStatusResult.fromJson('a@b.ca',
          {'status': 'other_account_type', 'account_type': 'customer'});
      expect(other.status, EmailStatus.otherAccountType);
      expect(other.accountType, 'customer');
      expect(other.message, contains('a customer account'));
    });

    test('tolerates casing / separators and a wrapped `data` body', () {
      expect(EmailStatusResult.parseStatus('PENDING-VERIFICATION'),
          EmailStatus.pendingVerification);
      expect(EmailStatusResult.parseStatus('pendingVerification'),
          EmailStatus.pendingVerification);
      expect(
          EmailStatusResult.fromJson('a@b.ca', {
            'data': {'status': 'active'}
          }).status,
          EmailStatus.active);
    });

    test('anything unreadable is unknown and shows nothing', () {
      for (final body in [
        null,
        'oops',
        42,
        {},
        {'status': 'banana'}
      ]) {
        final r = EmailStatusResult.fromJson('a@b.ca', body);
        expect(r.status, EmailStatus.unknown, reason: '$body');
        expect(r.message, isNull);
        expect(r.blocksSignup, isFalse);
      }
    });

    test('only active and other-account-type block step 1', () {
      bool blocks(String s) =>
          EmailStatusResult.fromJson('a@b.ca', {'status': s}).blocksSignup;
      expect(blocks('active'), isTrue);
      expect(blocks('other_account_type'), isTrue);
      // Re-submitting a pending email is resumable server-side.
      expect(blocks('pending_verification'), isFalse);
      expect(blocks('available'), isFalse);
    });

    test('isCheckableEmail matches the form validator', () {
      expect(isCheckableEmail('jo@x.ca'), isTrue);
      expect(isCheckableEmail('name+tag@school.academy'), isTrue);
      expect(isCheckableEmail('jo@x'), isFalse);
      expect(isCheckableEmail('jo@x.c'), isFalse);
      expect(isCheckableEmail(''), isFalse);
    });
  });

  group('EmailCheckCubit', () {
    late _FakeRepo repo;
    late EmailCheckCubit cubit;

    setUp(() {
      repo = _FakeRepo();
      cubit = EmailCheckCubit(repo);
    });

    tearDown(() => cubit.close());

    Future<void> wait([int ms = 700]) =>
        Future<void>.delayed(Duration(milliseconds: ms));

    test('debounces typing into a single request for the final text', () async {
      cubit.emailChanged('jo@x.c');
      cubit.emailChanged('jo@x.ca');
      cubit.emailChanged('jo@x.cab');
      cubit.emailChanged('jo@x.ca');
      expect(repo.asked, isEmpty);
      await wait();
      expect(repo.asked, ['jo@x.ca']);
      expect(cubit.state.result?.status, EmailStatus.available);
    });

    test('blur checks immediately; invalid emails are never sent', () async {
      cubit.emailChanged('not-an-email');
      cubit.emailBlurred('not-an-email');
      await wait(50);
      expect(repo.asked, isEmpty);
      expect(cubit.state.result, isNull);

      cubit.emailBlurred('jo@x.ca');
      await wait(50);
      expect(repo.asked, ['jo@x.ca']);
    });

    test('a reply for text the user has since changed is dropped', () async {
      repo.latency = const Duration(milliseconds: 200);
      repo.answer = (e) => EmailStatusResponse(
          EmailStatusResult.fromJson(e, {'status': 'active'}));
      cubit.emailBlurred('old@x.ca');
      await wait(50);
      cubit.emailChanged('new@x.ca'); // cancels + clears
      expect(repo.tokens.single!.isCancelled, isTrue);
      await wait(250);
      expect(cubit.state.result, isNull,
          reason: 'the old@ answer must not paint under new@');
    });

    test('429 backs off quietly; no further requests during the back-off',
        () async {
      repo.answer = (e) => EmailStatusResponse(EmailStatusResult.unknown(e),
          failure: EmailStatusFailure.rateLimited,
          retryAfter: const Duration(minutes: 2));
      cubit.emailBlurred('a@x.ca');
      await wait(20);
      expect(cubit.state.result, isNull);
      expect(cubit.state.checking, isFalse);

      cubit.emailBlurred('b@x.ca');
      await wait(20);
      expect(repo.asked, ['a@x.ca'], reason: 'suspended after 429');

      cubit.now = () => DateTime.now().add(const Duration(minutes: 3));
      cubit.emailBlurred('c@x.ca');
      await wait(20);
      expect(repo.asked, ['a@x.ca', 'c@x.ca']);
    });

    test('network / 404 failures show nothing and do not block', () async {
      repo.answer = (e) => EmailStatusResponse(EmailStatusResult.unknown(e),
          failure: EmailStatusFailure.server);
      cubit.emailBlurred('a@x.ca');
      await wait(20);
      expect(cubit.state.result, isNull);
      expect(cubit.state.checking, isFalse);
    });

    test('answers are cached per email, case-insensitively', () async {
      cubit.emailBlurred('Jo@X.ca');
      await wait(20);
      cubit.emailChanged('jo@x.ca');
      await wait();
      expect(repo.asked, ['Jo@X.ca']);
      expect(cubit.state.result?.status, EmailStatus.available);

      cubit.invalidate('jo@x.ca');
      cubit.emailChanged('jo@x.cb');
      cubit.emailChanged('jo@x.ca');
      await wait();
      expect(repo.asked.length, 2);
    });
  });
}
