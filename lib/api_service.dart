import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/config/app_environment.dart';
import 'core/config/app_variant.dart';
import 'core/models/verification_result.dart';
import 'core/models/workspace_profile.dart';
import 'core/models/workspace_code.dart';
import 'core/models/ethiopian_phone.dart';
import 'core/services/payment_verification_client.dart';
import 'core/services/receipt_upload_response.dart';
import 'core/services/owner_registration_recovery.dart';
import 'core/services/dashboard_polling.dart';
import 'core/session/session_controller.dart';
import 'core/widgets/dashboard_refresh_status.dart';

export 'core/models/verification_result.dart';

class ApiService {
  static String get baseUrl => AppEnvironment.apiBaseUrl;

  static SupabaseClient get _ownerClient => Supabase.instance.client;
  static bool get hasOwnerAuth => _ownerClient.auth.currentSession != null;

  static Future<bool> signUpOwner(String email, String password) async {
    final response = await _ownerClient.auth.signUp(
      email: email.trim().toLowerCase(),
      password: password,
    );
    return response.session != null;
  }

  static Future<bool> signUpOwnerPhone(String phone, String password) async {
    if (!AppVariant.phoneOwnerAuthAvailable ||
        !AppVariant.selfRegistrationAvailable) {
      throw StateError('Phone registration is not available yet.');
    }
    final response = await _ownerClient.auth.signUp(
      phone: normalizeEthiopianPhone(phone),
      password: password,
    );
    return response.session != null;
  }

  static Future<void> verifyOwnerPhoneOtp(String phone, String token) async {
    if (!AppVariant.phoneOwnerAuthAvailable ||
        !AppVariant.selfRegistrationAvailable) {
      throw StateError('Phone verification is not available yet.');
    }
    if (!RegExp(r'^\d{6}$').hasMatch(token.trim())) {
      throw const FormatException('Enter the six-digit code.');
    }
    final response = await _ownerClient.auth.verifyOTP(
      phone: normalizeEthiopianPhone(phone),
      token: token.trim(),
      type: OtpType.sms,
    );
    if (response.session == null) {
      throw StateError('Phone verification is still pending.');
    }
  }

  static Future<void> signInOwner(String email, String password) async {
    await _ownerClient.auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
  }

  static Future<void> signInOwnerPhone(String phone, String password) async {
    if (!AppVariant.phoneOwnerAuthAvailable) {
      throw StateError('Phone sign-in is not available yet.');
    }
    await _ownerClient.auth.signInWithPassword(
      phone: normalizeEthiopianPhone(phone),
      password: password,
    );
  }

  static Future<void> sendOwnerRecovery(String email) =>
      _ownerClient.auth.resetPasswordForEmail(
        email.trim().toLowerCase(),
        redirectTo: 'chekmi://auth/recovery',
      );

  static Future<void> updateOwnerPassword(String password) async {
    await _ownerClient.auth.updateUser(UserAttributes(password: password));
  }

  static Future<void> signOutOwner() async {
    await logoutStaff();
    await _ownerClient.auth.signOut();
  }

  static Future<Map<String, dynamic>?> getOwnerRegistration() async {
    if (!hasOwnerAuth) return null;
    final response = await _ownerClient.rpc('my_owner_registration');
    return response == null ? null : Map<String, dynamic>.from(response as Map);
  }

  static Future<List<Map<String, dynamic>>> ownerHistoricalReceipts() async {
    if (!AppVariant.ownerArchiveAvailable || !hasOwnerAuth) {
      throw StateError('Read-only history is not available yet.');
    }
    final response = await _ownerClient.rpc('owner_historical_receipts');
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<Map<String, dynamic>?> ownerHistoricalReceiptDetail(
    String ticketId,
  ) async {
    if (!AppVariant.ownerArchiveAvailable || !hasOwnerAuth) {
      throw StateError('Read-only history is not available yet.');
    }
    final response = await _ownerClient.rpc(
      'owner_historical_receipt_detail',
      params: {'p_ticket_id': ticketId},
    );
    return response == null ? null : Map<String, dynamic>.from(response as Map);
  }

  static Future<Map<String, dynamic>> requestOwnerWorkspace({
    required String businessName,
    required String ownerName,
    required String ownerPhone,
    required String useCase,
    required String referenceKind,
    required String reviewPolicy,
    required bool team,
    required String plan,
    required String billingPeriod,
    required String provider,
    required String receivingAccount,
  }) async {
    return requestOwnerWorkspaceIdempotently(
      lookup: getOwnerRegistration,
      create: () async {
        final response = await _ownerClient.rpc(
          'request_owner_workspace',
          params: {
            'p_name': businessName,
            'p_owner_name': ownerName,
            'p_owner_phone': ownerPhone,
            'p_use_case': useCase,
            'p_reference_kind': referenceKind,
            'p_review_policy': reviewPolicy,
            'p_team': team,
            'p_plan': plan,
            'p_billing_period': billingPeriod,
            'p_provider': provider,
            'p_receiving_account': receivingAccount,
          },
        );
        return Map<String, dynamic>.from(response as Map);
      },
    );
  }

  static Future<bool> startOwnerWorkspaceSession() async {
    if (!hasOwnerAuth) return false;
    final registration = await getOwnerRegistration();
    if (registration == null || registration['is_active'] != true) return false;
    final response = await _ownerClient.rpc('start_owner_workspace_session');
    return _acceptStaffSession(response);
  }

  // CHEKMI uses its own short-lived backend sessions. A bare public client is
  // sufficient for the remaining tenant RPCs and avoids an unused browser auth
  // restoration step delaying app startup.
  static final _supabase = SupabaseClient(
    AppEnvironment.supabaseUrl,
    AppEnvironment.supabasePublishableKey,
  );
  static SessionController? _session;

  static void configureSession(SessionController session) {
    _session = session;
  }

  static String? currentBusinessId;
  static String? currentStaffNumber;
  static String? currentUserRole;
  static String? _staffSessionToken;
  static DateTime? _staffSessionExpiresAt;
  static int? currentBusinessMaxStaff;
  static bool? currentBusinessHasCashier;
  static String? currentBusinessPlan;
  static WorkspaceProfile? currentWorkspaceProfile;
  static final Map<String, Stream<List<Map<String, dynamic>>>>
  _ticketStreamCache = {};
  static Stream<List<Map<String, dynamic>>>? _withdrawalRequestsStream;
  static Stream<List<Map<String, dynamic>>>? _staffRosterStream;
  static Stream<Map<String, dynamic>>? _businessStream;
  static final StreamController<void> _dashboardRefreshes =
      StreamController<void>.broadcast(sync: true);
  static final ValueNotifier<DashboardRefreshState> dashboardRefreshState =
      ValueNotifier(const DashboardRefreshState());
  static Timer? _refreshTimeout;
  static bool _appIsForeground = true;

  /// Wakes every active dashboard poll immediately without creating duplicate
  /// polling streams or resetting the user's current tab.
  static void refreshDashboardData() {
    if (_staffSessionToken == null) return;
    dashboardRefreshState.value = dashboardRefreshState.value.copyWith(
      isRefreshing: true,
    );
    _refreshTimeout?.cancel();
    _refreshTimeout = Timer(const Duration(seconds: 18), () {
      dashboardRefreshState.value = dashboardRefreshState.value.copyWith(
        isRefreshing: false,
      );
    });
    _dashboardRefreshes.add(null);
  }

  static void _recordDashboardUpdate() {
    _refreshTimeout?.cancel();
    dashboardRefreshState.value = DashboardRefreshState(
      lastUpdated: DateTime.now(),
    );
  }

  static void _recordDashboardFailure() {
    if (!dashboardRefreshState.value.isRefreshing) return;
    _refreshTimeout?.cancel();
    dashboardRefreshState.value = dashboardRefreshState.value.copyWith(
      isRefreshing: false,
    );
  }

  static Future<void> _waitForRefresh(Duration duration) {
    final completer = Completer<void>();
    late final Timer timer;
    late final StreamSubscription<void> subscription;

    void complete() {
      if (completer.isCompleted) return;
      timer.cancel();
      unawaited(subscription.cancel());
      completer.complete();
    }

    subscription = _dashboardRefreshes.stream.listen((_) => complete());
    timer = Timer(duration, complete);
    return completer.future;
  }

  static void setAppForeground(bool isForeground) {
    if (_appIsForeground == isForeground) return;
    _appIsForeground = isForeground;
    if (_staffSessionToken != null) _dashboardRefreshes.add(null);
  }

  static Future<void> _waitForPollingWindow(Duration duration) async {
    if (_appIsForeground) await _waitForRefresh(duration);
    while (!_appIsForeground && _staffSessionToken != null) {
      await _waitForRefresh(const Duration(hours: 12));
    }
  }

  // --- 1. AUTHENTICATION & BUSINESS LAYER ---

  static Future<Map<String, dynamic>?> verifyBusinessCode(String code) async {
    final normalizedCode = WorkspaceCode.normalize(code);
    if (normalizedCode == null) return null;
    dynamic response;
    try {
      response = await _supabase.rpc(
        'lookup_business',
        params: {'p_code': normalizedCode},
      );
    } on PostgrestException catch (error) {
      final lookupRpcMissing =
          error.code == 'PGRST202' && error.message.contains('lookup_business');
      if (!lookupRpcMissing) rethrow;

      throw Exception('Workspace service is unavailable.');
    }

    if (response == null) throw Exception("Invalid Business Code.");
    final business = Map<String, dynamic>.from(response as Map);
    if (business['is_active'] != true) {
      throw Exception("This business account is currently suspended.");
    }

    return business;
  }

  static Future<String?> loginStaffUnderBusiness(
    String lockedBusinessId,
    String phone,
    String password,
  ) async {
    final response = await _supabase.rpc(
      'login_staff',
      params: {
        'p_business_id': lockedBusinessId,
        'p_phone': phone,
        'p_password': password,
      },
    );
    if (response == null) return null;

    if (!await _acceptStaffSession(response)) return null;
    return currentUserRole;
  }

  static Future<bool> _acceptStaffSession(dynamic response) async {
    final staff = Map<String, dynamic>.from(response as Map);
    final businessId = staff['business_id']?.toString();
    final staffNumber = staff['staff_number']?.toString();
    final role = staff['role']?.toString();
    final token = staff['token']?.toString();
    final expiry = DateTime.tryParse(staff['expires_at']?.toString() ?? '');
    if (businessId == null ||
        businessId.isEmpty ||
        staffNumber == null ||
        staffNumber.isEmpty ||
        role == null ||
        role.isEmpty ||
        token == null ||
        token.length < 32 ||
        expiry == null ||
        !DateTime.now().isBefore(expiry)) {
      return false;
    }
    currentBusinessId = businessId;
    currentStaffNumber = staffNumber;
    currentUserRole = role;
    _staffSessionToken = token;
    _staffSessionExpiresAt = expiry;
    _resetStreamCaches();
    currentBusinessMaxStaff = (staff['max_staff_limit'] as num?)?.toInt() ?? 0;
    currentBusinessHasCashier = staff['has_cashier_module'] == true;
    currentBusinessPlan = staff['subscription_tier']?.toString();
    _session?.startStaffSession(
      businessId: businessId,
      staffNumber: staffNumber,
      role: role,
      maxStaff: currentBusinessMaxStaff!,
      hasCashier: currentBusinessHasCashier!,
      expiresAt: expiry,
    );
    // An older deployment has no profile RPC. Keep its restaurant navigation
    // until the additive migration is available, without granting permissions
    // from a client-side fallback.
    try {
      currentWorkspaceProfile = await getWorkspaceProfile();
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202') {
        unbindSession();
        rethrow;
      }
      currentWorkspaceProfile = null;
    } catch (_) {
      unbindSession();
      rethrow;
    }
    return true;
  }

  static Future<WorkspaceProfile> getWorkspaceProfile() async {
    final response = await _supabase.rpc(
      'get_workspace_profile',
      params: {'p_token': _requireSessionToken()},
    );
    final data = Map<String, dynamic>.from(response as Map);
    final profile = WorkspaceProfile.fromJson(data);
    // The profile is authoritative for package entitlements, so a session
    // opened before the three-package migration still renders correctly.
    // Older deployments do not send these keys; keep the login values then.
    if (data.containsKey('plan_tier')) {
      currentBusinessPlan = profile.planTier;
    }
    if (data.containsKey('has_cashier_module')) {
      currentBusinessHasCashier = profile.hasCashierModule;
      _session?.updateCashierModule(profile.hasCashierModule);
    }
    return profile;
  }

  static Future<Map<String, dynamic>> getCurrentBusiness() async {
    final response = await _supabase.rpc(
      'get_current_business',
      params: {'p_token': _requireSessionToken()},
    );
    return Map<String, dynamic>.from(response as Map);
  }

  static Future<List<Map<String, dynamic>>> listWorkspaceMembers() async {
    final response = await _supabase.rpc(
      'list_workspace_members',
      params: {'p_token': _requireSessionToken()},
    );
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<void> setMemberCapability({
    required String staffNumber,
    required String capability,
    required bool allowed,
  }) async {
    await _supabase.rpc(
      'set_member_capability',
      params: {
        'p_token': _requireSessionToken(),
        'p_staff_number': staffNumber,
        'p_capability': capability,
        'p_allowed': allowed,
      },
    );
  }

  static Future<Map<String, dynamic>> allocatePaymentTip({
    required String ticketId,
    required String recipientStaffNumber,
    required double amount,
    required String reason,
  }) async {
    final response = await _supabase.rpc(
      'allocate_payment_tip',
      params: {
        'p_token': _requireSessionToken(),
        'p_ticket_id': ticketId,
        'p_recipient_staff_number': recipientStaffNumber,
        'p_amount': amount,
        'p_reason': reason,
      },
    );
    refreshDashboardData();
    return Map<String, dynamic>.from(response as Map);
  }

  static Future<WorkspaceProfile> updateWorkspaceProfile({
    required String useCase,
    required String defaultReferenceKind,
    required String reviewPolicy,
    required bool tipsEnabled,
    required String overpaymentPolicy,
  }) async {
    final response = await _supabase.rpc(
      'update_workspace_profile',
      params: {
        'p_token': _requireSessionToken(),
        'p_use_case': useCase,
        'p_default_reference_kind': defaultReferenceKind,
        'p_review_policy': reviewPolicy,
        'p_tips_enabled': tipsEnabled,
        'p_overpayment_policy': overpaymentPolicy,
      },
    );
    return currentWorkspaceProfile = WorkspaceProfile.fromJson(
      Map<String, dynamic>.from(response as Map),
    );
  }

  /// Turns the cashier system on or off for the current workspace.
  ///
  /// The server owns the rule: Basic has no cashier system, Restaurant always
  /// keeps it on, and only Pro may switch it off.
  static Future<bool> setCashierModule(bool enabled) async {
    final token = _staffSessionToken;
    if (token == null) {
      throw Exception('Sign in to change the cashier system.');
    }
    final result = await _supabase.rpc(
      'set_cashier_module',
      params: {'p_token': token, 'p_enabled': enabled},
    );
    final hasCashier = result is Map && result['has_cashier_module'] == true;
    currentBusinessHasCashier = hasCashier;
    if (result is Map && result['plan_tier'] != null) {
      currentBusinessPlan = result['plan_tier'].toString();
    }
    _session?.updateCashierModule(hasCashier);
    return hasCashier;
  }

  static Future<void> logoutStaff() async {
    final token = _staffSessionToken;
    if (token != null) {
      try {
        await _supabase.rpc('logout_staff', params: {'p_token': token});
      } catch (_) {
        // Local logout must still complete if the network is unavailable.
      }
    }
    _staffSessionToken = null;
    _staffSessionExpiresAt = null;
    _resetStreamCaches();
    currentStaffNumber = null;
    currentUserRole = null;
    currentBusinessMaxStaff = null;
    currentBusinessHasCashier = null;
    currentBusinessPlan = null;
    currentWorkspaceProfile = null;
    _session?.logoutStaff();
  }

  static void unbindSession() {
    currentBusinessId = null;
    _staffSessionToken = null;
    _staffSessionExpiresAt = null;
    _resetStreamCaches();
    currentStaffNumber = null;
    currentUserRole = null;
    currentBusinessMaxStaff = null;
    currentBusinessHasCashier = null;
    currentBusinessPlan = null;
    currentWorkspaceProfile = null;
    _session?.logoutStaff();
    _session?.unbind();
  }

  // --- 2. API VERIFICATION & TICKETS ---
  /// Verifies a transaction against the backend canonical `/verify` endpoint.
  ///
  /// [providerOrEndpoint] accepts either a raw provider name ("telebirr") or a
  /// legacy endpoint path ("/verify-telebirr", "/verify/telebirr"); it is
  /// normalized to a lowercase provider before the request is sent.
  static Future<VerificationResult> verifyTransaction(
    String transactionId,
    String providerOrEndpoint, {
    required double expectedAmount,
    String? suffix,
    String? phoneNumber,
  }) async {
    try {
      final provider = _normalizeProvider(providerOrEndpoint);
      if (provider == null) {
        return VerificationResult(
          isSuccess: false,
          errorMessage: 'Unknown provider: $providerOrEndpoint',
          errorCode: 'INVALID_PROVIDER',
        );
      }

      final String urlString = '$baseUrl/verify';

      final response = await http
          .post(
            Uri.parse(urlString),
            headers: {
              "Content-Type": "application/json",
              "Accept": "application/json",
              "User-Agent": "VerifyMe/1.0",
            },
            body: jsonEncode({
              "reference": transactionId.trim().toUpperCase(),
              "provider": provider,
              "expectedAmount": expectedAmount,
              if (suffix != null && suffix.trim().isNotEmpty)
                "suffix": suffix.trim(),
              if (phoneNumber != null && phoneNumber.trim().isNotEmpty)
                "phoneNumber": phoneNumber.trim(),
            }),
          )
          .timeout(const Duration(seconds: 20));

      // Handle Success (200 or 201) from the Express routes
      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body);

        if (data['success'] == true || data['status'] == 'success') {
          return VerificationResult(isSuccess: true, data: data);
        }
        return VerificationResult(
          isSuccess: false,
          errorMessage:
              (data['error'] ??
                      data['message'] ??
                      'API rejected the transaction.')
                  .toString(),
          errorCode: data['code']?.toString(),
        );
      }

      // Handle Route and Validation Errors (400, 404, 500)
      try {
        final data = jsonDecode(response.body);
        final serverError =
            (data['error'] ??
                    data['message'] ??
                    'Server error: ${response.statusCode}')
                .toString();
        return VerificationResult(
          isSuccess: false,
          errorMessage: serverError,
          errorCode: data['code']?.toString(),
          retryable: data['retryable'] == true,
          retryAfterSeconds: (data['retryAfterSeconds'] as num?)?.toInt(),
        );
      } catch (_) {
        return VerificationResult(
          isSuccess: false,
          errorMessage:
              'HTTP Error: ${response.statusCode}. Check route paths.',
        );
      }
    } catch (e) {
      return VerificationResult(
        isSuccess: false,
        errorMessage: 'Connection Failed: $e',
        errorCode: 'CONNECTION_FAILED',
        retryable: true,
      );
    }
  }

  /// Server-authoritative production workflow. The backend validates this
  /// staff session, calls the provider, checks the tenant's receiving account,
  /// and atomically commits immutable evidence plus the pending ticket.
  static Future<VerificationResult> verifyAndCreateTicket({
    required String transactionId,
    required String provider,
    required double expectedAmount,
    required String tableNumber,
  }) async {
    final normalizedProvider = _normalizeProvider(provider);
    if (normalizedProvider == null) {
      return VerificationResult(
        isSuccess: false,
        errorMessage: 'Unknown provider: $provider',
        errorCode: 'INVALID_PROVIDER',
      );
    }
    if (!AppVariant.isPaymentProviderEnabled(normalizedProvider)) {
      return VerificationResult(
        isSuccess: false,
        errorMessage: 'This payment provider is not available.',
        errorCode: 'PROVIDER_NOT_AVAILABLE',
      );
    }
    final client = http.Client();
    try {
      final result =
          await PaymentVerificationClient(
            client: client,
            endpoint: Uri.parse(AppEnvironment.verificationUrl),
            supportsStatus: true,
          ).verify(
            token: _requireSessionToken(),
            publicKey: AppEnvironment.usesEdgeVerification
                ? AppEnvironment.supabasePublishableKey
                : '',
            body: {
              'reference': transactionId.trim(),
              'provider': normalizedProvider,
              'expectedAmount': expectedAmount,
              'tableNumber': tableNumber.trim(),
              // The original is uploaded after the bank result is committed.
              // Keeping these operations separate protects a valid payment
              // from image-storage errors.
            },
          );
      refreshDashboardData();
      return result;
    } catch (_) {
      return VerificationResult(
        isSuccess: false,
        errorCode: 'SESSION_REQUIRED',
      );
    } finally {
      client.close();
    }
  }

  /// Normalizes a provider name or legacy endpoint path to a known provider.
  /// Accepts "telebirr", "Telebirr", "/verify-telebirr", "/verify/telebirr".
  static String? _normalizeProvider(String input) {
    final s = input.trim().toLowerCase().replaceAll('-', '/');
    final segments = s
        .split('/')
        .where((p) => p.isNotEmpty && p != 'verify')
        .toList();
    final candidate = segments.isNotEmpty ? segments.last : s;
    switch (candidate) {
      case 'telebirr':
      case 'cbe':
      case 'cbebirr':
      case 'dashen':
      case 'abyssinia':
      case 'mpesa':
        return candidate;
      default:
        return null;
    }
  }

  static Future<Map<String, dynamic>?> fetchReceiptImage(
    String ticketId,
  ) async {
    final response = await _supabase.rpc(
      'get_receipt_image',
      params: {'p_token': _requireSessionToken(), 'p_ticket_id': ticketId},
    );
    return response is Map ? Map<String, dynamic>.from(response) : null;
  }

  static Future<Map<String, dynamic>?> fetchVerifiedReceiptDetail(
    String ticketId,
  ) async {
    final response = await _supabase.rpc(
      'get_verified_receipt_detail',
      params: {'p_token': _requireSessionToken(), 'p_ticket_id': ticketId},
    );
    return response is Map ? Map<String, dynamic>.from(response) : null;
  }

  static Uri _receiptEvidenceUri([String? ticketId]) => Uri.parse(
    '${AppEnvironment.supabaseUrl}/functions/v1/chekmi-receipt-evidence',
  ).replace(queryParameters: ticketId == null ? null : {'ticket': ticketId});

  /// This never changes the bank result. On failure the verified payment
  /// remains in history with an explicit incomplete evidence state.
  static Future<void> uploadReceiptOriginal({
    required String ticketId,
    required Uint8List bytes,
    required String source,
  }) async {
    final response = await http
        .post(
          _receiptEvidenceUri(),
          headers: {
            'authorization': 'Bearer ${_requireSessionToken()}',
            'apikey': AppEnvironment.supabasePublishableKey,
            'content-type': 'application/octet-stream',
            'x-chekmi-ticket-id': ticketId,
            'x-chekmi-source': source,
          },
          body: bytes,
        )
        .timeout(const Duration(seconds: 45));
    requireStoredReceiptResponse(response.statusCode, response.body);
    refreshDashboardData();
  }

  static Future<Uint8List> fetchReceiptOriginalBytes(String ticketId) async {
    final response = await http
        .get(
          _receiptEvidenceUri(ticketId),
          headers: {
            'authorization': 'Bearer ${_requireSessionToken()}',
            'apikey': AppEnvironment.supabasePublishableKey,
          },
        )
        .timeout(const Duration(seconds: 25));
    if (response.statusCode != 200) {
      throw StateError('Original image is unavailable.');
    }
    return response.bodyBytes;
  }

  /// Settlement uses the provider-confirmed amount already stored with the
  /// immutable evidence. The cashier supplies only an auditable reason.
  static Future<void> settleTicket({
    required String ticketId,
    required String reason,
  }) async {
    await _transitionTicket(
      ticketId: ticketId,
      status: 'settled',
      reason: reason,
    );
  }

  static Future<void> rejectTicket({
    required String ticketId,
    required String reason,
  }) async {
    await _transitionTicket(
      ticketId: ticketId,
      status: 'rejected',
      reason: reason,
    );
  }

  // --- 3. BACKEND-FILTERED DATA STREAMS ---
  static Stream<Map<String, dynamic>> streamCurrentBusiness() {
    return _businessStream ??= _replayLatest(_pollCurrentBusiness());
  }

  /// One-shot business lookup for critical workflows. Verification must not
  /// depend on Supabase Realtime being enabled for the businesses table.
  static Future<Map<String, dynamic>> fetchCurrentBusiness() async {
    final response = await _supabase.rpc(
      'get_current_business',
      params: {'p_token': _requireSessionToken()},
    );
    return Map<String, dynamic>.from(response as Map);
  }

  static Stream<List<Map<String, dynamic>>> streamAllBusinesses() {
    throw UnsupportedError(
      'Platform administration requires the protected operator console.',
    );
  }

  static Stream<Map<String, dynamic>> _pollCurrentBusiness() {
    return _pollScoped((token) async {
      final response = await _supabase.rpc(
        'get_current_business',
        params: {'p_token': token},
      );
      return Map<String, dynamic>.from(response as Map);
    }, interval: const Duration(seconds: 30));
  }

  static Stream<List<Map<String, dynamic>>> streamTodayTickets() {
    return _ticketPollingStream('business');
  }

  static Stream<List<Map<String, dynamic>>> streamWaiterTickets() {
    if (currentBusinessId == null || currentStaffNumber == null) {
      return const Stream.empty();
    }
    return _ticketPollingStream('waiter');
  }

  static Stream<List<Map<String, dynamic>>> streamPendingTickets() {
    if (currentBusinessId == null) return const Stream.empty();
    return _ticketPollingStream(
      'business',
    ).map((tickets) => tickets.where((t) => t['status'] == 'pending').toList());
  }

  static Stream<List<Map<String, dynamic>>> streamSettledTickets() {
    if (currentBusinessId == null) return const Stream.empty();
    return _ticketPollingStream(
      'business',
    ).map((tickets) => tickets.where((t) => t['status'] == 'settled').toList());
  }

  static Stream<List<Map<String, dynamic>>> streamTicketReport({
    DateTime? from,
    DateTime? to,
    String? staffNumber,
    String? provider,
  }) {
    return _replayLatest(
      _pollTicketReport(
        from: from,
        to: to,
        staffNumber: staffNumber,
        provider: provider,
      ),
    );
  }

  static Stream<List<Map<String, dynamic>>> _pollTicketReport({
    DateTime? from,
    DateTime? to,
    String? staffNumber,
    String? provider,
  }) => _pollRows(
    'list_ticket_report',
    parameters: {
      'p_from': from?.toUtc().toIso8601String(),
      'p_to': to?.toUtc().toIso8601String(),
      'p_staff_number': staffNumber,
      'p_provider': provider,
    },
  );

  static Future<void> recordVerificationAttempt({
    required String provider,
    required String transactionRef,
    required double expectedAmount,
    double? verifiedAmount,
    double tipAmount = 0,
    required bool verified,
    String? errorMessage,
  }) async {
    await _supabase.rpc(
      'record_verification_attempt',
      params: {
        'p_token': _requireSessionToken(),
        'p_provider': _normalizeProvider(provider) ?? provider.toLowerCase(),
        'p_transaction_ref': transactionRef.trim().toUpperCase(),
        'p_expected_amount': expectedAmount,
        'p_verified_amount': verifiedAmount,
        'p_tip_amount': tipAmount,
        'p_outcome': verified ? 'verified' : 'failed',
        'p_error_message': errorMessage,
      },
    );
  }

  static Stream<List<Map<String, dynamic>>> streamMyVerificationAttempts() {
    return _shareWhileListening(_pollVerificationAttempts());
  }

  static Stream<List<Map<String, dynamic>>> _pollVerificationAttempts() =>
      _pollRows(
        'list_my_verification_attempts',
        interval: const Duration(seconds: 20),
      );

  static String _requireSessionToken() {
    final token = _staffSessionToken;
    if (token == null ||
        _staffSessionExpiresAt == null ||
        !DateTime.now().isBefore(_staffSessionExpiresAt!)) {
      if (token != null) unbindSession();
      throw Exception('Session expired. Please sign in again.');
    }
    return token;
  }

  static Future<void> _transitionTicket({
    required String ticketId,
    required String status,
    required String reason,
  }) async {
    await _supabase.rpc(
      'transition_verified_ticket',
      params: {
        'p_token': _requireSessionToken(),
        'p_ticket_id': ticketId,
        'p_status': status,
        'p_reason': reason.trim(),
      },
    );
  }

  // Dashboard screens intentionally consume the same polling stream in more
  // than one StreamBuilder (for example, summary metrics and the ledger).
  // An async* stream is single-subscription by default, so expose it as a
  // broadcast stream to prevent "Stream has already been listened to" from
  // cascading into Flutter framework lifecycle assertions.
  static Stream<List<Map<String, dynamic>>> _ticketPollingStream(String scope) {
    return _ticketStreamCache.putIfAbsent(
      scope,
      () => _replayLatest(_pollTickets(scope)),
    );
  }

  static Stream<List<Map<String, dynamic>>> _pollTickets(String scope) =>
      _pollRows(
        'list_tickets',
        parameters: {'p_scope': scope},
        needsFastRefresh: (row) => row['status'] == 'pending',
      );

  static Stream<List<Map<String, dynamic>>> _pollRows(
    String rpc, {
    Map<String, dynamic> parameters = const {},
    Duration interval = const Duration(seconds: 15),
    Duration activeInterval = const Duration(seconds: 5),
    bool Function(Map<String, dynamic> row)? needsFastRefresh,
  }) => _pollScoped(
    (token) async {
      final response = await _supabase.rpc(
        rpc,
        params: {'p_token': token, ...parameters},
      );
      return (response as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();
    },
    interval: interval,
    intervalFor: needsFastRefresh == null
        ? null
        : (rows) => adaptivePollingInterval(
            rows,
            needsFastRefresh: needsFastRefresh,
            active: activeInterval,
            idle: interval,
          ),
  );

  static Stream<T> _pollScoped<T>(
    Future<T> Function(String token) fetch, {
    Duration interval = const Duration(seconds: 15),
    Duration Function(T value)? intervalFor,
  }) {
    final token = _staffSessionToken;
    if (token == null) return Stream<T>.empty();
    T? latest;
    var hasLatest = false;
    return dashboardPolling<T>(
      fetch: () async {
        try {
          final value = await fetch(token).timeout(const Duration(seconds: 15));
          latest = value;
          hasLatest = true;
          _recordDashboardUpdate();
          return value;
        } catch (_) {
          _recordDashboardFailure();
          rethrow;
        }
      },
      isActive: () => _staffSessionToken == token,
      wait: () => _waitForPollingWindow(
        hasLatest && intervalFor != null ? intervalFor(latest as T) : interval,
      ),
    );
  }

  // Polling sources now own sharing, cancellation, recovery and per-listener replay.
  static Stream<T> _shareWhileListening<T>(Stream<T> source) => source;
  static Stream<T> _replayLatest<T>(Stream<T> source) => source;

  static void _resetStreamCaches() {
    _dashboardRefreshes.add(null);
    _ticketStreamCache.clear();
    _withdrawalRequestsStream = null;
    _staffRosterStream = null;
    _businessStream = null;
    _refreshTimeout?.cancel();
    dashboardRefreshState.value = const DashboardRefreshState();
  }

  static Future<void> requestTipWithdrawal(double amount) async {
    await _supabase.rpc(
      'request_tip_withdrawal',
      params: {'p_token': _requireSessionToken(), 'p_amount': amount},
    );
  }

  static Future<void> resolveTipWithdrawal(
    String requestId,
    String status,
  ) async {
    await _supabase.rpc(
      'resolve_tip_withdrawal_request',
      params: {
        'p_token': _requireSessionToken(),
        'p_request_id': requestId,
        'p_status': status,
      },
    );
  }

  static Stream<List<Map<String, dynamic>>> streamTipWithdrawalRequests() {
    return _withdrawalRequestsStream ??= _replayLatest(
      _pollTipWithdrawalRequests(),
    );
  }

  static Stream<List<Map<String, dynamic>>> _pollTipWithdrawalRequests() =>
      _pollRows(
        'list_tip_withdrawal_requests',
        interval: const Duration(seconds: 20),
        needsFastRefresh: (row) =>
            row['status'] == 'pending' || row['status'] == 'approved',
      );

  static Stream<List<Map<String, dynamic>>> streamStaffRoster() {
    return _staffRosterStream ??= _replayLatest(_pollStaffRoster());
  }

  static Stream<List<Map<String, dynamic>>> _pollStaffRoster() =>
      _pollRows('list_staff_roster', interval: const Duration(seconds: 30));

  // --- 4. TENANT & STAFF MANAGEMENT ---
  static Future<void> changeCurrentAdminPassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (currentUserRole != 'admin') {
      throw Exception('Only an administrator can change this password.');
    }

    await _supabase.rpc(
      'change_current_admin_password',
      params: {
        'p_token': _requireSessionToken(),
        'p_current_password': currentPassword,
        'p_new_password': newPassword,
      },
    );
  }

  static Future<void> openSupportCase({
    required String category,
    required String subject,
    required String description,
    String priority = 'normal',
  }) async {
    await _supabase.rpc(
      'open_support_case',
      params: {
        'p_token': _requireSessionToken(),
        'p_category': category,
        'p_subject': subject.trim(),
        'p_description': description.trim(),
        'p_priority': priority,
      },
    );
  }

  static Future<List<Map<String, dynamic>>> listMySupportCases() async {
    final response = await _supabase.rpc(
      'list_my_support_cases',
      params: {'p_token': _requireSessionToken()},
    );
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<void> requestBusinessDeletion(String reason) async {
    await _supabase.rpc(
      'request_business_deletion',
      params: {'p_token': _requireSessionToken(), 'p_reason': reason.trim()},
    );
  }

  static Future<void> deleteCurrentStaffAccount(String reason) async {
    await _supabase.rpc(
      'delete_current_staff_account',
      params: {'p_token': _requireSessionToken(), 'p_reason': reason.trim()},
    );
  }

  static Future<void> reportClientError({
    required String area,
    required String errorCode,
    required String platform,
  }) async {
    final token = _staffSessionToken;
    if (token == null) return;
    try {
      await _supabase.rpc(
        'report_client_error',
        params: {
          'p_token': token,
          'p_area': area,
          'p_error_code': errorCode,
          'p_platform': platform,
        },
      );
    } catch (_) {
      // Error reporting must never interrupt the user's active workflow.
    }
  }

  static Future<void> acceptLegalDocument({
    required String type,
    required String version,
  }) async {
    await _supabase.rpc(
      'accept_legal_document',
      params: {
        'p_token': _requireSessionToken(),
        'p_document_type': type,
        'p_version': version,
      },
    );
  }

  static Future<List<Map<String, dynamic>>> listMyLegalConsents() async {
    final response = await _supabase.rpc(
      'list_my_legal_consents',
      params: {'p_token': _requireSessionToken()},
    );
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<List<Map<String, dynamic>>> listBusinessAuditEvents({
    int limit = 200,
  }) async {
    final response = await _supabase.rpc(
      'list_business_audit_events',
      params: {'p_token': _requireSessionToken(), 'p_limit': limit},
    );
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<void> updateBankAccounts(Map<String, dynamic> accounts) async {
    await _supabase.rpc(
      'update_bank_accounts',
      params: {'p_token': _requireSessionToken(), 'p_accounts': accounts},
    );
  }

  static Future<void> provisionNewBusiness({
    required String businessName,
    required String businessCode,
    required String packageTier,
    required int maxStaff,
    required bool hasCashier,
    required String adminName,
    required String adminPhone,
    required String adminPassword,
    required String adminPin,
  }) async {
    throw UnsupportedError(
      'Tenant provisioning is available only in the protected operator console.',
    );
  }

  static Future<void> updateBusinessDetails(
    String businessId,
    String newName,
    String newTier,
    int newLimit,
    bool hasCashier,
  ) async {
    throw UnsupportedError(
      'Tenant changes require the protected operator console.',
    );
  }

  static Future<void> toggleBusinessStatus(
    String businessId,
    bool targetStatus,
  ) async {
    throw UnsupportedError(
      'Tenant status changes require the protected operator console.',
    );
  }

  static Future<void> createStaffMember({
    required String pin,
    required String name,
    required String phone,
    required String password,
    required String role,
  }) async {
    await _supabase.rpc(
      'create_staff_member',
      params: {
        'p_token': _requireSessionToken(),
        'p_staff_number': pin,
        'p_name': name,
        'p_phone': phone,
        'p_password': password,
        'p_role': role,
      },
    );
  }

  static Future<void> updateStaffProfile(
    String pin,
    String newName,
    String newPhone,
    String newPassword,
    String newRole,
  ) async {
    await _supabase.rpc(
      'update_staff_member',
      params: {
        'p_token': _requireSessionToken(),
        'p_staff_number': pin,
        'p_name': newName,
        'p_phone': newPhone,
        'p_new_password': newPassword,
        'p_role': newRole,
      },
    );
  }

  static Future<void> toggleStaffStatus(String pin, bool targetStatus) async {
    await _supabase.rpc(
      'set_staff_active',
      params: {
        'p_token': _requireSessionToken(),
        'p_staff_number': pin,
        'p_active': targetStatus,
      },
    );
  }
}
