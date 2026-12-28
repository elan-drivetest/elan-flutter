/// Result of `GET /v1/auth/instructor/email/status?email=` — the signup form's
/// live "is this email usable?" check.
///
/// All parsing of that endpoint lives here (and only here) so the shape can be
/// adjusted in one place once the backend ships. Contract assumed:
///
/// ```json
/// { "status": "available" | "active" | "pending_verification" | "other_account_type",
///   "account_type"?: "customer" | "admin",
///   "phone_hint"?: "•••• 4757" }
/// ```
enum EmailStatus {
  /// Free to sign up with.
  available,

  /// An instructor account already exists and is verified → "Sign in".
  active,

  /// An instructor started signing up and never verified the code →
  /// "Continue verification" (resend + OTP screen).
  pendingVerification,

  /// The email belongs to a customer or admin account → use another email.
  otherAccountType,

  /// Anything we couldn't interpret: unknown status, 404 (endpoint not
  /// deployed), 429, network failure. The form shows nothing and falls back to
  /// submit-time errors.
  unknown,
}

class EmailStatusResult {
  const EmailStatusResult({
    required this.email,
    required this.status,
    this.accountType,
    this.phoneHint,
  });

  /// The email this answer is about (as sent). The UI drops any result whose
  /// email no longer matches the field, so a slow reply for "jo@x.c" can't
  /// paint over the check for "jo@x.ca".
  final String email;
  final EmailStatus status;

  /// `customer` / `admin` when [status] is [EmailStatus.otherAccountType].
  final String? accountType;

  /// Masked phone when [status] is [EmailStatus.pendingVerification].
  final String? phoneHint;

  const EmailStatusResult.unknown(this.email)
      : status = EmailStatus.unknown,
        accountType = null,
        phoneHint = null;

  /// Tolerant pure mapping. Accepts the status either at the top level or
  /// under `data` (in case the response is wrapped), case- and
  /// separator-insensitive (`pending_verification`, `pendingVerification`,
  /// `PENDING-VERIFICATION`).
  factory EmailStatusResult.fromJson(String email, dynamic body) {
    Map? map = body is Map ? body : null;
    if (map != null && map['status'] == null && map['data'] is Map) {
      map = map['data'] as Map;
    }
    if (map == null) return EmailStatusResult.unknown(email);

    final status = parseStatus(map['status']);
    String? str(dynamic v) =>
        v is String && v.trim().isNotEmpty ? v.trim() : null;
    return EmailStatusResult(
      email: email,
      status: status,
      accountType: str(map['account_type'] ?? map['accountType']),
      phoneHint: str(map['phone_hint'] ?? map['phoneHint']),
    );
  }

  static EmailStatus parseStatus(dynamic raw) {
    if (raw is! String) return EmailStatus.unknown;
    final key = raw.toLowerCase().replaceAll(RegExp(r'[_\-\s]'), '');
    switch (key) {
      case 'available':
        return EmailStatus.available;
      case 'active':
        return EmailStatus.active;
      case 'pendingverification':
      case 'pending':
        return EmailStatus.pendingVerification;
      case 'otheraccounttype':
        return EmailStatus.otherAccountType;
      default:
        return EmailStatus.unknown;
    }
  }

  /// One line shown under the email field. Null = show nothing.
  String? get message {
    switch (status) {
      case EmailStatus.available:
        return 'Email is available.';
      case EmailStatus.active:
        return 'You already have an instructor account with this email.';
      case EmailStatus.pendingVerification:
        return phoneHint == null
            ? 'You started signing up with this email but haven\'t verified '
                'your phone yet.'
            : 'You started signing up with this email but haven\'t verified '
                'your phone ($phoneHint) yet.';
      case EmailStatus.otherAccountType:
        final who = switch (accountType?.toLowerCase()) {
          'customer' => 'a customer',
          'admin' => 'an admin',
          _ => 'another',
        };
        return 'This email is used by $who account. Please use a different '
            'email for your instructor account.';
      case EmailStatus.unknown:
        return null;
    }
  }

  /// Whether this status should stop step 1 from advancing. Pending does not
  /// block: re-submitting a pending email is resumable server-side.
  bool get blocksSignup =>
      status == EmailStatus.active || status == EmailStatus.otherAccountType;
}

/// Same loose rule as the signup form's validator: only syntactically plausible
/// emails are worth a network check.
bool isCheckableEmail(String value) =>
    RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(value.trim());

/// Emails are compared case-insensitively (assumed to match the server).
String normalizeEmail(String value) => value.trim().toLowerCase();

/// Why a status check produced no answer.
enum EmailStatusFailure {
  /// Superseded by a newer keystroke; ignore silently.
  cancelled,

  /// 429 from the endpoint's throttle. The checker backs off for a while.
  rateLimited,

  /// No response at all (offline, DNS, timeout).
  network,

  /// Any other HTTP status, including 404 while the endpoint isn't deployed.
  server,
}

/// What the api service returns for a status check: always a result (possibly
/// [EmailStatus.unknown]), plus the failure reason when there was one.
class EmailStatusResponse {
  const EmailStatusResponse(this.result, {this.failure, this.retryAfter});

  final EmailStatusResult result;
  final EmailStatusFailure? failure;
  final Duration? retryAfter;
}
