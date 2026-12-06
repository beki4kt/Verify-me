enum BillingPeriod { monthly, quarterly }

/// How a package treats the cashier system.
enum CashierModuleMode {
  /// The cashier system is not part of the package.
  none,

  /// The cashier system is included and always on.
  included,

  /// The cashier system is included and the workspace admin can switch it
  /// on or off.
  optional,
}

enum PlanFeature {
  paymentVerification,
  receiptScanning,
  liveTicketQueue,
  transactionHistory,
  dailyRevenueReport,
  advancedFilters,
  bankAnalytics,
  cashierWorkspace,
  tipPayouts,
  receiptEvidence,
  multiDevice,
  prioritySupport,
}

class PlanDefinition {
  const PlanDefinition({
    required this.id,
    required this.name,
    required this.tagline,
    required this.verificationLimit,
    required this.staffLimit,
    required this.monthlyPriceEtb,
    required this.quarterlyPriceEtb,
    required this.features,
    required this.cashierMode,
    required this.highlights,
    required this.shortHighlights,
    this.recommended = false,
    this.badge,
    this.shortBadge,
  });

  final String id;
  final String name;
  final String tagline;
  final int? verificationLimit;

  /// Maximum active staff rows, including the owner admin account.
  final int? staffLimit;
  final int? monthlyPriceEtb;
  final int? quarterlyPriceEtb;
  final Set<PlanFeature> features;
  final CashierModuleMode cashierMode;

  /// Short, user-facing capability bullets shown on the plan card.
  final List<String> highlights;

  /// Ultra-compact bullets for the minimal public-release presentation.
  final List<String> shortHighlights;
  final bool recommended;
  final String? badge;

  /// Badge text that fits the narrow single-column card.
  final String? shortBadge;

  bool get hasUnlimitedVerifications => verificationLimit == null;
  bool get hasUnlimitedStaff => staffLimit == null;
  bool includes(PlanFeature feature) => features.contains(feature);

  /// Whether the workspace admin may switch the cashier system on or off.
  bool get cashierToggleAllowed => cashierMode == CashierModuleMode.optional;

  /// Whether the cashier system is available at all on this package.
  bool get hasCashierSystem => cashierMode != CashierModuleMode.none;

  String get cashierSummary => switch (cashierMode) {
    CashierModuleMode.none => 'Waiter and admin only',
    CashierModuleMode.included => 'Cashier system included',
    CashierModuleMode.optional => 'Cashier system with on/off toggle',
  };

  int? priceFor(BillingPeriod period) => switch (period) {
    BillingPeriod.monthly => monthlyPriceEtb,
    BillingPeriod.quarterly => quarterlyPriceEtb,
  };

  int? get quarterlySavingsEtb {
    final monthly = monthlyPriceEtb;
    final quarterly = quarterlyPriceEtb;
    if (monthly == null || quarterly == null) return null;
    return (monthly * 3) - quarterly;
  }
}

/// The three CHEKMI packages.
///
/// Basic is the waiter-plus-admin workspace. Restaurant adds the cashier
/// system. Pro adds the full operations set and lets the owner switch the
/// cashier system on or off. Prices and seat limits are the single place to
/// change the commercial offer; the server migration mirrors these values.
class PlanCatalog {
  PlanCatalog._();

  static const basic = PlanDefinition(
    id: 'basic',
    name: 'Basic',
    tagline: 'Verification for a single waiter and the owner.',
    verificationLimit: 2500,
    staffLimit: 2,
    monthlyPriceEtb: 1200,
    quarterlyPriceEtb: 3000,
    cashierMode: CashierModuleMode.none,
    badge: 'STARTER',
    shortBadge: 'STARTER',
    highlights: [
      '2,500 verifications each month',
      'Admin plus one waiter seat',
      'Receipt scanning and payment tracking',
      'No cashier system',
    ],
    shortHighlights: [
      '2,500 checks / month',
      'Admin + 1 waiter',
      'No cashier system',
    ],
    features: {
      PlanFeature.paymentVerification,
      PlanFeature.receiptScanning,
      PlanFeature.liveTicketQueue,
      PlanFeature.transactionHistory,
    },
  );

  static const restaurant = PlanDefinition(
    id: 'restaurant',
    name: 'Restaurant',
    tagline: 'The waiter, cashier and table workflow for one venue.',
    verificationLimit: null,
    staffLimit: 10,
    monthlyPriceEtb: 2000,
    quarterlyPriceEtb: 5400,
    cashierMode: CashierModuleMode.included,
    recommended: true,
    badge: 'MOST POPULAR',
    shortBadge: 'POPULAR',
    highlights: [
      'Unlimited verifications',
      'Up to 10 staff seats',
      'Cashier system always on',
      'Table, tip and settlement controls',
    ],
    shortHighlights: [
      'Unlimited checks',
      '10 staff seats',
      'Cashier always on',
    ],
    features: {
      PlanFeature.paymentVerification,
      PlanFeature.receiptScanning,
      PlanFeature.liveTicketQueue,
      PlanFeature.transactionHistory,
      PlanFeature.dailyRevenueReport,
      PlanFeature.advancedFilters,
      PlanFeature.cashierWorkspace,
      PlanFeature.tipPayouts,
    },
  );

  static const pro = PlanDefinition(
    id: 'pro',
    name: 'Pro',
    tagline: 'Every workflow, with the cashier system on your terms.',
    verificationLimit: null,
    staffLimit: null,
    monthlyPriceEtb: 3000,
    quarterlyPriceEtb: 8100,
    cashierMode: CashierModuleMode.optional,
    badge: 'COMPLETE',
    shortBadge: 'COMPLETE',
    highlights: [
      'Unlimited verifications and staff',
      'Cashier system with an on/off toggle',
      'Bank analytics and evidence archive',
      'Multi-device and priority support',
    ],
    shortHighlights: [
      'Unlimited checks · staff',
      'Cashier on/off toggle',
      'Analytics · evidence · support',
    ],
    features: {
      PlanFeature.paymentVerification,
      PlanFeature.receiptScanning,
      PlanFeature.liveTicketQueue,
      PlanFeature.transactionHistory,
      PlanFeature.dailyRevenueReport,
      PlanFeature.advancedFilters,
      PlanFeature.bankAnalytics,
      PlanFeature.cashierWorkspace,
      PlanFeature.tipPayouts,
      PlanFeature.receiptEvidence,
      PlanFeature.multiDevice,
      PlanFeature.prioritySupport,
    },
  );

  static const all = [basic, restaurant, pro];

  static PlanDefinition fromTier(String? tier) {
    final normalized = tier?.trim().toLowerCase();
    return switch (normalized) {
      'pro' => pro,
      'restaurant' => restaurant,
      _ => basic,
    };
  }
}
