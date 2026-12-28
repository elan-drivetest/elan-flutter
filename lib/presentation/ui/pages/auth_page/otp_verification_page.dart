import 'dart:async';

import 'package:elan/core/signup/otp_error.dart';
import 'package:elan/core/signup/pending_signup.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/injection.dart';
import 'package:elan/presentation/bloc/otp_verification_bloc/otp_verification_bloc.dart';
import 'package:elan/presentation/bloc/auth_bloc/auth_bloc.dart';
import 'package:elan/presentation/navigation/page_name.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:pinput/pinput.dart';

enum VerificationType { registration, forgotPassword }

/// The 6-digit code screen, for signup and for forgot-password.
///
/// Signup edge cases this handles (see `PendingSignup`):
///  * Reached from register (code just sent), from a relaunch with an
///    unfinished signup ([resumed]), from login's `userIsNotActive`, or from
///    the signup form's "Continue verification" ([sendOnOpen] — asks for a
///    fresh code first).
///  * Resend honours the server's 60s cooldown, counted from the last
///    confirmed send, so a relaunch doesn't offer a resend the server refuses.
///  * Wrong / expired / exhausted codes, throttling and "no longer pending"
///    each get their own message and next step.
///  * Back keeps the pending signup (relaunch returns here); "Start over" is
///    the explicit way to drop it.
class OtpVerificationPage extends StatefulWidget {
  final String email;
  final VerificationType verificationType;
  final String? message;
  final String? phoneHint;

  /// When the server last texted a code for this email, if known.
  final DateTime? lastSentAt;

  /// Opened by a relaunch rather than by the user's last action.
  final bool resumed;

  /// Request a fresh code as soon as the screen opens.
  final bool sendOnOpen;

  const OtpVerificationPage({
    super.key,
    required this.email,
    required this.verificationType,
    this.message,
    this.phoneHint,
    this.lastSentAt,
    this.resumed = false,
    this.sendOnOpen = false,
  });

  @override
  State<OtpVerificationPage> createState() => _OtpVerificationPageState();
}

class _OtpVerificationPageState extends State<OtpVerificationPage> {
  static const primaryColor = Color(0xFF4CAF50);

  final _pinController = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _cooldownTimer;
  int _cooldownSeconds = 0;

  String? _phoneHint;
  DateTime? _lastSentAt;

  /// Shown under the boxes; replaces the old snackbars, which vanished before
  /// they could be read.
  String? _inlineError;

  /// Neutral guidance (e.g. "your code has probably expired").
  String? _info;

  /// The current code is dead (expired / too many attempts): highlight Resend.
  bool _needsNewCode = false;

  bool get _isSignup =>
      widget.verificationType == VerificationType.registration;

  @override
  void initState() {
    super.initState();
    _phoneHint = widget.phoneHint;
    _lastSentAt = widget.lastSentAt;

    if (widget.email.trim().isEmpty) {
      // Nothing to verify (e.g. a stale route with no extra). Don't strand
      // the user on a screen that can only fail.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go(PagesName.loginPage.path);
      });
      return;
    }

    _startCooldownFrom(_lastSentAt);

    if (widget.sendOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resendOtp();
      });
    } else if (widget.resumed && _lastSentAt == null) {
      // The record exists but no send was ever confirmed (register's SMS
      // failed, too many codes, or the app died mid-resend). Don't claim a
      // text went out.
      _info = "We couldn't confirm a code was sent. Tap Resend to get one.";
      _needsNewCode = true;
    } else if (widget.resumed &&
        _lastSentAt != null &&
        DateTime.now().difference(_lastSentAt!) >= PendingSignup.codeLifetime) {
      _info = 'Your last code has probably expired. Tap Resend to get a new '
          'one.';
      _needsNewCode = true;
    } else if (widget.resumed) {
      _info = 'Welcome back — finish verifying to activate your account.';
    }
    _initDone = true;
  }

  @override
  void dispose() {
    _pinController.dispose();
    _focusNode.dispose();
    _cooldownTimer?.cancel();
    super.dispose();
  }

  void _startCooldownFrom(DateTime? sentAt) {
    _startCooldown(cooldownRemaining(sentAt, DateTime.now()));
  }

  /// setState is illegal inside initState, so the first cooldown is assigned
  /// directly.
  bool _initDone = false;

  void _setCooldown(int v) {
    if (_initDone && mounted) {
      setState(() => _cooldownSeconds = v);
    } else {
      _cooldownSeconds = v;
    }
  }

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    if (seconds <= 0) {
      _setCooldown(0);
      return;
    }
    _setCooldown(seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds > 1) {
        setState(() => _cooldownSeconds--);
      } else {
        setState(() => _cooldownSeconds = 0);
        timer.cancel();
      }
    });
  }

  bool _busy(OtpVerificationState s) =>
      s.status == OtpVerificationStatus.loading ||
      s.status == OtpVerificationStatus.success;

  void _verifyOtp(String pin) {
    final bloc = context.read<OtpVerificationBloc>();
    if (_busy(bloc.state)) return;
    setState(() => _inlineError = null);
    bloc.add(
      OtpVerificationEvent.verify(
        email: widget.email,
        otp: pin,
        isForgotPassword: !_isSignup,
      ),
    );
  }

  void _resendOtp() {
    final bloc = context.read<OtpVerificationBloc>();
    if (bloc.state.status == OtpVerificationStatus.resendLoading ||
        _busy(bloc.state) ||
        _cooldownSeconds > 0) {
      return;
    }
    bloc.add(OtpVerificationEvent.resend(
      email: widget.email,
      isForgotPassword: !_isSignup,
    ));
  }

  void _leave() {
    // Keeps the pending signup: the next launch brings them back here, and
    // login / the signup email check can resume it too.
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go(PagesName.loginPage.path);
    }
  }

  Future<void> _startOver() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start over?'),
        content: const Text(
          "We'll stop waiting for this code. To change your phone number, "
          'sign up again with the same email. A number that is already on '
          'another sign-up (e.g. one with a mistyped email) cannot be reused.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Start over')),
        ],
      ),
    );
    if (confirmed != true) return;
    await getIt<PendingSignupStore>().clear();
    if (!mounted) return;
    context
        .go('${PagesName.loginPage.path}/${PagesName.registrationPage.path}');
  }

  Future<void> _handleNotPending(OtpErrorKind kind) async {
    // The server has no pending instructor for this email any more. Most
    // likely they already verified (another device / an earlier attempt), so
    // send them to sign in with the email filled in.
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(switch (kind) {
          OtpErrorKind.alreadyVerified => 'Already verified',
          OtpErrorKind.accountSuspended => 'Account not active',
          _ => 'Nothing to verify',
        }),
        content: Text(switch (kind) {
          OtpErrorKind.alreadyVerified =>
            'This account is already verified. Sign in with your email and '
                'password.',
          OtpErrorKind.accountSuspended =>
            "This account isn't active, so it can't be verified. Please "
                'contact support.',
          _ => 'This sign-up is no longer waiting for a code. If you already '
              'verified it, sign in with your email and password. If your '
              'account was deactivated, please contact support.',
        }),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Go to sign in')),
        ],
      ),
    );
    if (!mounted) return;
    context.go(PagesName.loginPage.path, extra: {'email': widget.email});
  }

  void _onState(BuildContext context, OtpVerificationState state) {
    switch (state.status) {
      case OtpVerificationStatus.success:
        if (!_isSignup) {
          context.go(
            '${PagesName.loginPage.path}/${PagesName.resetPasswordPage.path}',
            extra: {'token': state.token},
          );
          return;
        }
        // Verify issues auth cookies (same as a login), so they are signed in
        // now. Adopt the session — same marker + refresh timer as login — and
        // continue down the normal post-login path (welcome → dashboard, where
        // the agreements / location-disclosure gates run). No second login.
        TextInput.finishAutofillContext();
        context.read<AuthBloc>().add(const AuthEvent.sessionEstablished());
        context.go(PagesName.welcomePage.path);

      case OtpVerificationStatus.error:
        final kind = classifyOtpError(state.errorResponse);
        if (_isSignup && otpErrorEndsSignup(kind)) {
          unawaited(_handleNotPending(kind));
          return;
        }
        setState(() {
          _inlineError = otpErrorMessage(kind, state.errorResponse);
          _needsNewCode = kind == OtpErrorKind.needsNewCode;
          _info = null;
        });
        // Only a wrong or dead code is worth wiping; after a network blip or
        // throttle the same digits can simply be retried.
        if (kind == OtpErrorKind.invalidCode ||
            kind == OtpErrorKind.needsNewCode) {
          _pinController.clear();
        }
        if (kind == OtpErrorKind.invalidCode) _focusNode.requestFocus();

      case OtpVerificationStatus.resendSuccess:
        _pinController.clear();
        setState(() {
          _phoneHint = state.phoneHint ?? _phoneHint;
          _lastSentAt = state.sentAt ?? DateTime.now();
          _inlineError = null;
          _needsNewCode = false;
          _info = null;
        });
        _startCooldownFrom(_lastSentAt);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_phoneHint != null
                ? 'New code sent to $_phoneHint.'
                : (state.message ?? 'A new code is on its way.')),
            backgroundColor: primaryColor,
          ),
        );

      case OtpVerificationStatus.resendError:
        final kind = classifyOtpError(state.errorResponse);
        if (_isSignup && otpErrorEndsSignup(kind)) {
          unawaited(_handleNotPending(kind));
          return;
        }
        if (kind == OtpErrorKind.resendCooldown) {
          // A code went out under a minute ago (e.g. "Continue verification"
          // right after register). That code is valid — just wait it out.
          _startCooldown(_cooldownSeconds > 0
              ? _cooldownSeconds
              : PendingSignup.resendCooldown.inSeconds);
          setState(() {
            _inlineError = null;
            _info = 'A code was sent recently — enter it below, or request a '
                'new one when the timer runs out.';
          });
          return;
        }
        setState(
            () => _inlineError = otpErrorMessage(kind, state.errorResponse));

      case OtpVerificationStatus.initial:
      case OtpVerificationStatus.loading:
      case OtpVerificationStatus.resendLoading:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final defaultPinTheme = PinTheme(
      width: 50,
      height: 58,
      textStyle: const TextStyle(
        fontSize: 22,
        color: Colors.black87,
        fontWeight: FontWeight.w600,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
    );

    final focusedPinTheme = defaultPinTheme.copyDecorationWith(
      border: Border.all(color: primaryColor, width: 2),
      borderRadius: BorderRadius.circular(12),
    );

    final submittedPinTheme = defaultPinTheme.copyWith(
      decoration: defaultPinTheme.decoration?.copyWith(
        color: Colors.grey.shade50,
      ),
    );

    final errorPinTheme = defaultPinTheme.copyDecorationWith(
      border: Border.all(color: Colors.redAccent),
      borderRadius: BorderRadius.circular(12),
    );

    final destination = _phoneHint ?? 'your phone';

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.black87),
          onPressed: _leave,
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: BlocConsumer<OtpVerificationBloc, OtpVerificationState>(
        listenWhen: (p, c) =>
            p.status != c.status || p.errorResponse != c.errorResponse,
        listener: _onState,
        builder: (context, state) {
          final verifying = state.status == OtpVerificationStatus.loading ||
              state.status == OtpVerificationStatus.success;
          final resending = state.status == OtpVerificationStatus.resendLoading;
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 12),
                  Center(
                    child: Image.asset(
                      'assets/eclan_color_logo.png',
                      width: 100,
                      height: 100,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    _isSignup
                        ? 'Verify your phone'
                        : (widget.message ?? 'Enter your code'),
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                      letterSpacing: -0.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    resending && _phoneHint == null
                        ? 'Sending a code to the phone on your account…'
                        : _lastSentAt == null && widget.resumed
                            ? 'Enter the 6-digit code sent to $destination.'
                            : 'Enter the 6-digit code we texted to $destination.',
                    style: TextStyle(
                      fontSize: 16,
                      color: Colors.grey[600],
                      height: 1.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.email,
                    key: const Key('otp_email'),
                    style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                    textAlign: TextAlign.center,
                  ),
                  if (_info != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _info!,
                      key: const Key('otp_info'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey[800], fontSize: 14),
                    ),
                  ],
                  const SizedBox(height: 32),
                  Center(
                    child: Pinput(
                      length: 6,
                      controller: _pinController,
                      focusNode: _focusNode,
                      autofocus: !widget.sendOnOpen,
                      defaultPinTheme: defaultPinTheme,
                      focusedPinTheme: focusedPinTheme,
                      submittedPinTheme: submittedPinTheme,
                      errorPinTheme: errorPinTheme,
                      forceErrorState: _inlineError != null,
                      keyboardType: TextInputType.number,
                      // iOS QuickType / Android keyboards offer the texted
                      // code from this hint. (Android SMS Retriever would also
                      // need an app-hash in the SMS body — not set up.)
                      autofillHints: const [AutofillHints.oneTimeCode],
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      readOnly: verifying,
                      pinputAutovalidateMode: PinputAutovalidateMode.disabled,
                      showCursor: true,
                      onChanged: (_) {
                        if (_inlineError != null) {
                          setState(() => _inlineError = null);
                        }
                      },
                      onCompleted: _verifyOtp,
                    ),
                  ),
                  if (_inlineError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _inlineError!,
                        key: const Key('otp_error'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  const SizedBox(height: 32),
                  SizedBox(
                    height: 56,
                    child: ElevatedButton(
                      onPressed: verifying
                          ? null
                          : () {
                              if (_pinController.text.length == 6) {
                                _verifyOtp(_pinController.text);
                              } else {
                                setState(() => _inlineError =
                                    'Please enter the 6-digit code.');
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primaryColor,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                            primaryColor.withValues(alpha: 0.6),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: verifying
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                  color: Colors.white, strokeWidth: 2),
                            )
                          : const Text(
                              'Verify Code',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _needsNewCode
                            ? 'Need a new code?'
                            : "Didn't receive the code?",
                        style: TextStyle(color: Colors.grey[700]),
                      ),
                      TextButton(
                        key: const Key('otp_resend'),
                        onPressed:
                            (resending || verifying || _cooldownSeconds > 0)
                                ? null
                                : _resendOtp,
                        child: resending
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: primaryColor),
                              )
                            : Text(
                                _cooldownSeconds > 0
                                    ? 'Resend in ${(_cooldownSeconds ~/ 60)}:${(_cooldownSeconds % 60).toString().padLeft(2, '0')}'
                                    : 'Resend',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: _cooldownSeconds > 0
                                      ? Colors.grey
                                      : primaryColor,
                                ),
                              ),
                      ),
                    ],
                  ),
                  if (_isSignup)
                    Center(
                      child: TextButton(
                        key: const Key('otp_start_over'),
                        onPressed: verifying ? null : _startOver,
                        child: Text(
                          'Wrong details? Start over',
                          style: TextStyle(color: Colors.grey[700]),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
