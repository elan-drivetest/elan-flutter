import 'dart:async';

import 'package:elan/core/endpoints/api_endpoints.dart';
import 'package:elan/presentation/navigation/page_name.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:elan/presentation/ui/pages/place_picker_page/place_picker_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import 'package:elan/core/error/signup_error.dart';
import 'package:elan/core/signup/email_status.dart';
import 'package:elan/core/signup/pending_signup_store.dart';
import 'package:elan/injection.dart';
import 'package:elan/presentation/bloc/email_check_cubit/email_check_cubit.dart';
import 'package:elan/presentation/bloc/registration_bloc/registration_bloc.dart';
import 'package:elan/presentation/ui/pages/auth_page/otp_verification_page.dart';
import 'package:elan/core/validatator/canadian_phone.dart';
import 'package:elan/presentation/ui/widgets/common/canadian_phone_field.dart';

class RegistrationPage extends StatefulWidget {
  const RegistrationPage({super.key, this.initialEmail});

  /// Prefill for the email field; the live check runs on it immediately.
  final String? initialEmail;

  @override
  State<RegistrationPage> createState() => _RegistrationPageState();
}

class _RegistrationPageState extends State<RegistrationPage>
    with SingleTickerProviderStateMixin {
  int _currentStep = 0;

  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  final _passwordFocusNode = FocusNode();
  final _emailFocusNode = FocusNode();
  final _confirmPasswordFocusNode = FocusNode();

  late AnimationController _shakeController;
  late Animation<Offset> _shakeAnimation;

  final _formKey1 = GlobalKey<FormState>();
  final _formKey2 = GlobalKey<FormState>();

  // Step 1 controllers
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _addressController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  // Step 2 controllers
  final _instructorLicenceController = TextEditingController();
  final _drivingLicenceController = TextEditingController();
  final _licenseNumberController = TextEditingController();
  final _licenseValidityController = TextEditingController();
  final _drivingSchoolController = TextEditingController();
  final _referralCodeController = TextEditingController();

  /// Server-side field errors from the last failed submit, keyed by the
  /// backend field name (`email`, `phone_number`, …). Shown under the matching
  /// input via `forceErrorText` and cleared as soon as that input is edited.
  Map<String, String> _serverFieldErrors = const {};

  /// The last submit failure, shown as a persistent banner rather than a
  /// toast that disappears before it can be read.
  SignupError? _submitError;

  /// Shown under "Continue" when step 1 doesn't validate, so a tap that does
  /// nothing visible never happens.
  String? _stepHint;

  /// Kept outside the FormField so the tick survives a round trip to step 1
  /// (e.g. after the server rejects the email) — step 2 is rebuilt then.
  bool _agreed = false;

  @override
  void initState() {
    super.initState();

    _clearServerErrorOnEdit(_nameController, 'full_name');
    _clearServerErrorOnEdit(_emailController, 'email');
    _clearServerErrorOnEdit(_phoneController, 'phone_number');
    _clearServerErrorOnEdit(_addressController, 'address');
    _clearServerErrorOnEdit(_passwordController, 'password');
    _clearServerErrorOnEdit(_licenseNumberController, 'license_number');
    _clearServerErrorOnEdit(
        _licenseValidityController, 'license_validity_date');
    _clearServerErrorOnEdit(_drivingSchoolController, 'driving_school_name');
    _clearServerErrorOnEdit(_referralCodeController, 'referral_code');

    // Live email check: debounced on typing, immediate on blur. Runs in its
    // own cubit so it never touches the form's validator state.
    final emailCheck = context.read<EmailCheckCubit>();
    _emailController.addListener(
        () => emailCheck.emailChanged(_emailController.text));
    _emailFocusNode.addListener(() {
      if (!_emailFocusNode.hasFocus) {
        emailCheck.emailBlurred(_emailController.text);
      }
    });
    final initial = widget.initialEmail?.trim();
    if (initial != null && initial.isNotEmpty) {
      _emailController.text = initial;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) emailCheck.emailBlurred(initial);
      });
    }

    _passwordFocusNode.addListener(() {
      if (!_passwordFocusNode.hasFocus) {
        if (mounted) setState(() => _obscurePassword = true);
      }
    });

    _confirmPasswordFocusNode.addListener(() {
      if (!_confirmPasswordFocusNode.hasFocus) {
        if (mounted) setState(() => _obscureConfirmPassword = true);
      }
    });

    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );

    _shakeAnimation = TweenSequence<Offset>([
      TweenSequenceItem(
        tween: Tween<Offset>(begin: Offset.zero, end: const Offset(-0.03, 0)),
        weight: 1,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
            begin: const Offset(-0.03, 0), end: const Offset(0.03, 0)),
        weight: 2,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(begin: const Offset(0.03, 0), end: Offset.zero),
        weight: 1,
      ),
    ]).animate(_shakeController);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _instructorLicenceController.dispose();
    _drivingLicenceController.dispose();
    _licenseNumberController.dispose();
    _licenseValidityController.dispose();
    _drivingSchoolController.dispose();
    _referralCodeController.dispose();

    _passwordFocusNode.dispose();
    _emailFocusNode.dispose();
    _confirmPasswordFocusNode.dispose();
    _shakeController.dispose();

    super.dispose();
  }

  void _clearServerErrorOnEdit(TextEditingController c, String key) {
    var last = c.text;
    c.addListener(() {
      // Selection/composing changes also notify; only react to real edits.
      if (c.text == last) return;
      last = c.text;
      if (!_serverFieldErrors.containsKey(key)) return;
      setState(() {
        _serverFieldErrors = Map.of(_serverFieldErrors)..remove(key);
        // The banner was about the fields; once they're all fixed, drop it.
        if (_serverFieldErrors.isEmpty &&
            (_submitError?.fieldErrors.isNotEmpty ?? false)) {
          _submitError = null;
        }
      });
    });
  }

  bool get _isSubmitting =>
      context.read<RegistrationBloc>().state.status ==
      RegistrationStatus.loading;

  void _nextStep() {
    if (_isSubmitting) return;
    FocusScope.of(context).unfocus();
    if (_currentStep == 0) {
      if (_formKey1.currentState!.validate()) {
        final check = _emailCheckFor(_emailController.text);
        if (check != null && check.blocksSignup) {
          setState(() => _stepHint = check.status == EmailStatus.active
              ? 'This email already has an account — sign in instead.'
              : 'Please use a different email to continue.');
          return;
        }
        setState(() {
          _stepHint = null;
          _currentStep = 1;
        });
      } else {
        setState(() =>
            _stepHint = 'Please fix the highlighted fields above to continue.');
      }
    } else {
      if (_formKey2.currentState!.validate()) {
        // The field displays a mask — "(416) 555-0134" — so send the E.164
        // form instead of the raw text.
        final phone = CanadianPhone.toE164(_phoneController.text);
        if (phone == null) {
          // Step 1 validated it, so this only happens if it was edited
          // afterwards; send the user back to fix it rather than crash.
          setState(() => _currentStep = 0);
          return;
        }
        setState(() => _submitError = null);
        context.read<RegistrationBloc>().add(
              RegistrationEvent.send(
                fullName: _nameController.text.trim(),
                email: _emailController.text.trim(),
                password: _passwordController.text,
                phoneNumber: phone,
                address: _addressController.text.trim(),
                drivingSchoolName: _drivingSchoolController.text.trim(),
                licenseNumber: _licenseNumberController.text.trim(),
                licenseValidityDate: _licenseValidityController.text,
                referralCode: _referralCodeController.text.isEmpty
                    ? null
                    : _referralCodeController.text.trim(),
              ),
            );
      }
    }
  }

  /// The live check's answer, only if it is about exactly what's in the field.
  EmailStatusResult? _emailCheckFor(String text) {
    final r = context.read<EmailCheckCubit>().state.result;
    if (r == null) return null;
    return normalizeEmail(r.email) == normalizeEmail(text) ? r : null;
  }

  /// "Continue verification" for a pending email: the OTP screen asks for a
  /// fresh code on open (and handles the 60s cooldown if one just went out).
  void _continueVerification(EmailStatusResult r) {
    final email = _emailController.text.trim();
    unawaited(getIt<PendingSignupStore>().recordPending(email: email));
    context.read<EmailCheckCubit>().invalidate(email);
    context.push(
      '${PagesName.loginPage.path}/${PagesName.otpVerificationPage.path}',
      extra: {
        'email': email,
        'verificationType': VerificationType.registration,
        'phoneHint': r.phoneHint,
        'sendOnOpen': true,
      },
    );
  }

  void _goToSignIn() {
    context.go(PagesName.loginPage.path,
        extra: {'email': _emailController.text.trim()});
  }

  void _previousStep() {
    if (_isSubmitting) return;
    if (_currentStep == 1) {
      setState(() => _currentStep = 0);
    } else {
      if (Navigator.canPop(context)) {
        context.pop();
      } else {
        context.go(PagesName.loginPage.path);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<RegistrationBloc, RegistrationState>(
      listenWhen: (prev, curr) => prev.status != curr.status,
      listener: (context, state) {
        if (state.status == RegistrationStatus.success) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Account created! Enter the code we just texted to your phone.',
              ),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 5),
            ),
          );

          // Navigate to OTP Verification page
          context.go(
            '${PagesName.loginPage.path}/${PagesName.otpVerificationPage.path}',
            extra: {
              'email': _emailController.text.trim(),
              'verificationType': VerificationType.registration,
              'message': state.message,
              'phoneHint': state.phoneHint,
              // A code was just sent: start the resend cooldown from now.
              'lastSentAt': DateTime.now(),
            },
          );
        }

        if (state.status == RegistrationStatus.error) {
          final error = state.error ?? SignupError.unexpected();
          // The server disagreed with (or never answered) the live check;
          // don't keep showing a stale "available".
          context.read<EmailCheckCubit>().invalidate(_emailController.text);
          setState(() {
            _submitError = error;
            _serverFieldErrors = error.fieldErrors;
            // A problem with name/email/phone/address/password can only be
            // fixed on step 1 — take the user there instead of leaving them
            // on step 2 reading about a field they can't see.
            if (error.belongsToStep1) _currentStep = 0;
          });
        }
      },
      child: Scaffold(
        backgroundColor: Colors.grey[50],
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new, color: Colors.black87),
            onPressed: _previousStep,
          ),
          title: Text(
            _currentStep == 0 ? 'Step 1 of 2' : 'Step 2 of 2',
            style: const TextStyle(
              color: Colors.black87,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          centerTitle: true,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(4.0),
            child: LinearProgressIndicator(
              value: _currentStep == 0 ? 0.5 : 1.0,
              backgroundColor: Colors.grey[200],
              valueColor:
                  const AlwaysStoppedAnimation<Color>(Color(0xFF4CAF50)),
            ),
          ),
        ),
        body: SafeArea(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 400),
            switchInCurve: Curves.easeInOut,
            switchOutCurve: Curves.easeInOut,
            transitionBuilder: (Widget child, Animation<double> animation) {
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0.05, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              );
            },
            child: SingleChildScrollView(
              key: ValueKey(_currentStep),
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _currentStep == 0 ? 'Create Account' : 'Professional Info',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _currentStep == 0
                        ? 'Join us and start your journey today'
                        : 'Just a few more details to get you set up',
                    style: TextStyle(
                      fontSize: 16,
                      color: Colors.grey[600],
                    ),
                  ),
                  const SizedBox(height: 32),
                  _currentStep == 0 ? _buildStep1() : _buildStep2(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ================= STEP 1 =================

  Widget _buildStep1() {
    return Form(
      key: _formKey1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_submitError != null) ...[
            _errorBanner(_submitError!),
            const SizedBox(height: 20),
          ],
          _buildSectionTitle('Personal Information'),
          _inputField(
            'Full Name',
            _nameController,
            forceErrorText: _serverFieldErrors['full_name'],
            prefixIcon: Icons.person_outline,
            keyboardType: TextInputType.name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
          ),
          _inputField(
            'Email',
            _emailController,
            focusNode: _emailFocusNode,
            bottomPadding: 6,
            prefixIcon: Icons.email_outlined,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            forceErrorText: _serverFieldErrors['email'],
            validator: (v) {
              if (v == null || v.trim().isEmpty) return 'Please enter Email';
              // Loose on purpose: the server is the real check. The old
              // pattern rejected `name+tag@…` and TLDs longer than 4 letters.
              final emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');
              if (!emailRegex.hasMatch(v.trim())) return 'Enter a valid email';
              return null;
            },
          ),
          _emailStatusLine(),
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: CanadianPhoneField(
              controller: _phoneController,
              forceErrorText: _serverFieldErrors['phone_number'],
            ),
          ),
          _inputField(
            'Address',
            _addressController,
            prefixIcon: Icons.location_on_outlined,
            keyboardType: TextInputType.streetAddress,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            readOnly: true,
            forceErrorText: _serverFieldErrors['address'],
            onTap: () async {
              final result = await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (context) => const PlacePickerPage(),
                ),
              );
              if (result != null && result.isNotEmpty) {
                setState(() {
                  _addressController.text = result;
                  // Re-picking the same place doesn't change the text, so
                  // clear the server error explicitly.
                  _serverFieldErrors = Map.of(_serverFieldErrors)
                    ..remove('address');
                });
              }
            },
          ),
          const SizedBox(height: 8),
          _buildSectionTitle('Security'),
          _inputField(
            'Password',
            _passwordController,
            focusNode: _passwordFocusNode,
            isPassword: _obscurePassword,
            prefixIcon: Icons.lock_outline,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.next,
            forceErrorText: _serverFieldErrors['password'],
            suffixIcon:
                _obscurePassword ? Icons.visibility_off : Icons.visibility,
            onSuffixTap: () =>
                setState(() => _obscurePassword = !_obscurePassword),
            validator: (v) {
              if (v == null || v.isEmpty) return 'Please enter Password';
              if (v.length < 8) return 'Password must be at least 8 characters';
              return null;
            },
          ),
          SlideTransition(
            position: _shakeAnimation,
            child: _inputField(
              'Confirm Password',
              _confirmPasswordController,
              focusNode: _confirmPasswordFocusNode,
              isPassword: _obscureConfirmPassword,
              prefixIcon: Icons.lock_outline,
              keyboardType: TextInputType.visiblePassword,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _nextStep(),
              suffixIcon: _obscureConfirmPassword
                  ? Icons.visibility_off
                  : Icons.visibility,
              onSuffixTap: () => setState(
                  () => _obscureConfirmPassword = !_obscureConfirmPassword),
              validator: (v) {
                if (v == null || v.isEmpty) {
                  return 'Please confirm your password';
                }
                if (v != _passwordController.text) {
                  _shakeController.forward(from: 0);
                  return 'Passwords do not match';
                }
                return null;
              },
            ),
          ),
          const SizedBox(height: 32),
          // Always enabled: a greyed-out button gave no clue what was
          // missing. Tapping it now highlights exactly which fields to fix.
          _primaryButton('Continue', _nextStep, Icons.arrow_forward),
          if (_stepHint != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _stepHint!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ================= STEP 2 =================

  Widget _buildStep2() {
    return Form(
      key: _formKey2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _inputField(
            'Instructor Licence',
            _instructorLicenceController,
            prefixIcon: Icons.badge_outlined,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            validator: (v) {
              if (v == null || v.trim().isEmpty)
                return 'Please enter Instructor Licence';
              // Canadian licenses are generally alphanumeric with hyphens/spaces (5 to 17 chars)
              final licenseRegex = RegExp(r'^[A-Za-z0-9\-\s]{5,17}$');
              if (!licenseRegex.hasMatch(v))
                return 'Enter a valid Canadian license format';
              return null;
            },
          ),
          _inputField(
            'Driving Licence',
            _drivingLicenceController,
            prefixIcon: Icons.card_membership,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            validator: (v) {
              if (v == null || v.trim().isEmpty)
                return 'Please enter Driving Licence';
              final licenseRegex = RegExp(r'^[A-Za-z0-9\-\s]{5,17}$');
              if (!licenseRegex.hasMatch(v))
                return 'Enter a valid Canadian license format';
              return null;
            },
          ),
          _inputField(
            'License Number',
            _licenseNumberController,
            forceErrorText: _serverFieldErrors['license_number'],
            prefixIcon: Icons.numbers,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            validator: (v) {
              if (v == null || v.trim().isEmpty)
                return 'Please enter License Number';
              final licenseRegex = RegExp(r'^[A-Za-z0-9\-\s]{5,17}$');
              if (!licenseRegex.hasMatch(v))
                return 'Enter a valid Canadian license format';
              return null;
            },
          ),
          _datePickerField(),
          _inputField(
            'Driving School Name',
            _drivingSchoolController,
            forceErrorText: _serverFieldErrors['driving_school_name'],
            prefixIcon: Icons.business_outlined,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
          ),
          _inputField(
            'Referral Code (optional)',
            _referralCodeController,
            forceErrorText: _serverFieldErrors['referral_code'],
            required: false,
            prefixIcon: Icons.local_offer_outlined,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _nextStep(),
          ),
          const SizedBox(height: 16),
          _legalConsentField(),
          const SizedBox(height: 16),
          // Next to the button, where the user's eyes are after tapping it.
          if (_submitError != null && !_submitError!.belongsToStep1) ...[
            _errorBanner(_submitError!),
            const SizedBox(height: 16),
          ],
          BlocBuilder<RegistrationBloc, RegistrationState>(
            buildWhen: (p, c) => p.status != c.status,
            builder: (context, state) {
              final loading = state.status == RegistrationStatus.loading;
              return _primaryButton(
                loading ? 'Creating account…' : 'Complete Registration',
                loading ? null : _nextStep,
                Icons.check_circle_outline,
                loading: loading,
              );
            },
          ),
        ],
      ),
    );
  }

  /// Required, never pre-ticked. Part of [_formKey2], so "Complete
  /// Registration" can't submit until it's checked. The binding, versioned
  /// acceptance is recorded after sign-in on the "I Agree and Accept" screen.
  Widget _legalConsentField() {
    Widget link(String label, String url) => GestureDetector(
          onTap: () =>
              launchUrl(Uri.parse(url), mode: LaunchMode.inAppBrowserView),
          child: Text(label,
              style: const TextStyle(
                  color: Color(0xFF0C8B44),
                  decoration: TextDecoration.underline)),
        );

    return FormField<bool>(
      initialValue: _agreed,
      validator: (v) => v == true
          ? null
          : 'Please accept the agreements to create your account',
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: field.value ?? false,
                onChanged: (v) {
                  _agreed = v ?? false;
                  field.didChange(_agreed);
                },
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Wrap(
                    runSpacing: 2,
                    children: [
                      const Text('I have read and agree to the '),
                      link('Independent Vehicle Provider Agreement',
                          ApiEndpoints.providerAgreementPageUrl),
                      const Text(', the '),
                      link('Terms of Service', ApiEndpoints.termsPageUrl),
                      const Text(' and the '),
                      link('Privacy Policy', ApiEndpoints.privacyPolicyPageUrl),
                      const Text('.'),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (field.hasError)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(field.errorText!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12)),
            ),
        ],
      ),
    );
  }

  // ================= COMMON WIDGETS =================

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: const Color(0xFF4CAF50),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    );
  }

  Widget _inputField(
    String label,
    TextEditingController controller, {
    bool isPassword = false,
    int maxLines = 1,
    bool required = true,
    IconData? prefixIcon,
    Widget? prefixWidget,
    IconData? suffixIcon,
    VoidCallback? onSuffixTap,
    FocusNode? focusNode,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
    TextCapitalization textCapitalization = TextCapitalization.none,
    TextInputAction? textInputAction,
    void Function(String)? onFieldSubmitted,
    bool readOnly = false,
    VoidCallback? onTap,
    String? forceErrorText,
    double bottomPadding = 20,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: TextFormField(
        controller: controller,
        forceErrorText: forceErrorText,
        obscureText: isPassword,
        maxLines: maxLines,
        focusNode: focusNode,
        readOnly: readOnly,
        onTap: onTap,
        keyboardType: keyboardType,
        textCapitalization: textCapitalization,
        textInputAction: textInputAction,
        onFieldSubmitted: onFieldSubmitted,
        style: const TextStyle(fontSize: 16, color: Colors.black87),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: Colors.grey[600]),
          alignLabelWithHint: maxLines > 1,
          prefixIcon: prefixWidget ??
              (prefixIcon != null
                  ? Icon(prefixIcon, color: Colors.grey[500], size: 22)
                  : null),
          suffixIcon: suffixIcon != null
              ? IconButton(
                  icon: Icon(suffixIcon, color: Colors.grey[500], size: 22),
                  onPressed: onSuffixTap,
                  splashRadius: 24,
                )
              : null,
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF4CAF50), width: 2),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Colors.redAccent),
          ),
          errorMaxLines: 3,
        ),
        validator: validator ??
            (v) => required && (v == null || v.trim().isEmpty)
                ? 'Please enter $label'
                : null,
      ),
    );
  }

  Widget _datePickerField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: TextFormField(
        controller: _licenseValidityController,
        readOnly: true,
        forceErrorText: _serverFieldErrors['license_validity_date'],
        style: const TextStyle(fontSize: 16, color: Colors.black87),
        decoration: InputDecoration(
          labelText: 'License Validity Date',
          labelStyle: TextStyle(color: Colors.grey[600]),
          prefixIcon: Icon(Icons.calendar_today_outlined,
              color: Colors.grey[500], size: 22),
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF4CAF50), width: 2),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Colors.redAccent),
          ),
        ),
        validator: (v) => v == null || v.isEmpty ? 'Please select date' : null,
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: DateTime.now(),
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
            builder: (context, child) {
              return Theme(
                data: Theme.of(context).copyWith(
                  colorScheme: const ColorScheme.light(
                    primary: Color(0xFF4CAF50), // header background color
                    onPrimary: Colors.white, // header text color
                    onSurface: Colors.black87, // body text color
                  ),
                ),
                child: child!,
              );
            },
          );
          if (picked != null) {
            if (_serverFieldErrors.containsKey('license_validity_date')) {
              setState(() => _serverFieldErrors = Map.of(_serverFieldErrors)
                ..remove('license_validity_date'));
            }
            _licenseValidityController.text =
                "${picked.year.toString().padLeft(4, '0')}-"
                "${picked.month.toString().padLeft(2, '0')}-"
                "${picked.day.toString().padLeft(2, '0')}";
          }
        },
      ),
    );
  }

  /// One line under the email field from the live check, with the obvious
  /// next step where there is one. Hidden while the server-side email error
  /// is showing, so the two never stack.
  Widget _emailStatusLine() {
    return BlocBuilder<EmailCheckCubit, EmailCheckState>(
      builder: (context, state) {
        Widget body = const SizedBox(height: 14);
        final r = state.result;
        if (_serverFieldErrors.containsKey('email')) {
          body = const SizedBox(height: 14);
        } else if (state.checking) {
          body = Row(children: [
            const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5)),
            const SizedBox(width: 8),
            Text('Checking email…',
                style: TextStyle(color: Colors.grey[600], fontSize: 12)),
          ]);
        } else if (r != null &&
            r.message != null &&
            normalizeEmail(r.email) == normalizeEmail(_emailController.text)) {
          final ok = r.status == EmailStatus.available;
          final color = ok
              ? const Color(0xFF2E7D32)
              : r.status == EmailStatus.otherAccountType
                  ? Theme.of(context).colorScheme.error
                  : const Color(0xFF9A6700);
          final action = switch (r.status) {
            EmailStatus.active =>
              TextButton(onPressed: _goToSignIn, child: const Text('Sign in')),
            EmailStatus.pendingVerification => TextButton(
                onPressed: () => _continueVerification(r),
                child: const Text('Continue verification')),
            _ => null,
          };
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(ok ? Icons.check_circle_outline : Icons.info_outline,
                      size: 16, color: color),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(r.message!,
                        key: const Key('email_status_message'),
                        style: TextStyle(color: color, fontSize: 12.5)),
                  ),
                ],
              ),
              if (action != null)
                Align(alignment: Alignment.centerRight, child: action),
            ],
          );
        }
        return Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 14),
          child: body,
        );
      },
    );
  }

  /// Persistent, readable error for the last submit. Offers the obvious next
  /// step where there is one (sign in, for an email that's already registered).
  Widget _errorBanner(SignupError error) {
    final scheme = Theme.of(context).colorScheme;
    final icon = switch (error.kind) {
      SignupErrorKind.network => Icons.wifi_off,
      SignupErrorKind.timeout => Icons.hourglass_bottom,
      SignupErrorKind.rateLimited => Icons.timer_outlined,
      SignupErrorKind.tooManyCodes => Icons.timer_outlined,
      SignupErrorKind.codeNotSent => Icons.sms_failed_outlined,
      _ => Icons.error_outline,
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: scheme.onErrorContainer, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  error.message,
                  style: TextStyle(
                    color: scheme.onErrorContainer,
                    fontSize: 14,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (error.accountIsPending)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _continueVerification(EmailStatusResult(
                    email: _emailController.text.trim(),
                    status: EmailStatus.pendingVerification)),
                child: const Text('Continue verification'),
              ),
            ),
          if (error.kind == SignupErrorKind.duplicateEmail ||
              error.kind == SignupErrorKind.timeout)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => context.go(PagesName.loginPage.path),
                child: const Text('Go to sign in'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _primaryButton(
    String text,
    VoidCallback? onTap,
    IconData icon, {
    bool loading = false,
  }) {
    return Container(
      height: 56,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: onTap != null
            ? [
                BoxShadow(
                  color: const Color(0xFF4CAF50).withValues(alpha: 0.3),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                )
              ]
            : null,
      ),
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF4CAF50),
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.grey.shade300,
          disabledForegroundColor: Colors.grey.shade600,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              text,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(width: 8),
            if (loading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(icon, size: 20),
          ],
        ),
      ),
    );
  }
}
