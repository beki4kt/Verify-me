import 'package:flutter_test/flutter_test.dart';
import 'package:verify_me/plan_catalog.dart';

void main() {
  test('the catalog exposes exactly the three packages in order', () {
    expect(PlanCatalog.all.map((plan) => plan.id), [
      'basic',
      'restaurant',
      'pro',
    ]);
    expect(PlanCatalog.all.map((plan) => plan.name), [
      'Basic',
      'Restaurant',
      'Pro',
    ]);
  });

  test('Basic covers a waiter and an admin with no cashier system', () {
    expect(PlanCatalog.basic.monthlyPriceEtb, 1200);
    expect(PlanCatalog.basic.quarterlyPriceEtb, 3000);
    expect(PlanCatalog.basic.quarterlySavingsEtb, 600);
    expect(PlanCatalog.basic.verificationLimit, 2500);
    expect(PlanCatalog.basic.staffLimit, 2);
    expect(PlanCatalog.basic.cashierMode, CashierModuleMode.none);
    expect(PlanCatalog.basic.hasCashierSystem, isFalse);
    expect(PlanCatalog.basic.cashierToggleAllowed, isFalse);
    expect(PlanCatalog.basic.includes(PlanFeature.cashierWorkspace), isFalse);
    expect(PlanCatalog.basic.includes(PlanFeature.paymentVerification), isTrue);
  });

  test('Restaurant always includes the cashier system', () {
    expect(PlanCatalog.restaurant.monthlyPriceEtb, 2000);
    expect(PlanCatalog.restaurant.quarterlyPriceEtb, 5400);
    expect(PlanCatalog.restaurant.quarterlySavingsEtb, 600);
    expect(PlanCatalog.restaurant.staffLimit, 10);
    expect(PlanCatalog.restaurant.cashierMode, CashierModuleMode.included);
    expect(PlanCatalog.restaurant.hasCashierSystem, isTrue);
    expect(PlanCatalog.restaurant.cashierToggleAllowed, isFalse);
    expect(
      PlanCatalog.restaurant.includes(PlanFeature.cashierWorkspace),
      isTrue,
    );
    expect(PlanCatalog.restaurant.recommended, isTrue);
  });

  test('Pro keeps every feature and toggles the cashier system', () {
    expect(PlanCatalog.pro.monthlyPriceEtb, 3000);
    expect(PlanCatalog.pro.quarterlyPriceEtb, 8100);
    expect(PlanCatalog.pro.quarterlySavingsEtb, 900);
    expect(PlanCatalog.pro.hasUnlimitedStaff, isTrue);
    expect(PlanCatalog.pro.hasUnlimitedVerifications, isTrue);
    expect(PlanCatalog.pro.cashierMode, CashierModuleMode.optional);
    expect(PlanCatalog.pro.cashierToggleAllowed, isTrue);
    expect(PlanCatalog.pro.includes(PlanFeature.cashierWorkspace), isTrue);
    expect(PlanCatalog.pro.includes(PlanFeature.prioritySupport), isTrue);
    expect(PlanCatalog.pro.includes(PlanFeature.dailyRevenueReport), isTrue);
    expect(
      PlanCatalog.restaurant.includes(PlanFeature.receiptEvidence),
      isFalse,
    );
  });

  test('tier strings resolve to the three packages', () {
    expect(PlanCatalog.fromTier('basic').id, 'basic');
    expect(PlanCatalog.fromTier('restaurant').id, 'restaurant');
    expect(PlanCatalog.fromTier(' Restaurant ').id, 'restaurant');
    expect(PlanCatalog.fromTier('pro').id, 'pro');
    expect(PlanCatalog.fromTier('starter').id, 'basic');
    expect(PlanCatalog.fromTier(null).id, 'basic');
  });
}
