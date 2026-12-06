# Packages and the cashier system

CHEKMI sells three packages. The package decides the seat limit, which
features are visible, and whether the cashier system exists. The server owns
these rules; the app only renders them.

| | **Basic** | **Restaurant** | **Pro** |
| --- | --- | --- | --- |
| Who it is for | One waiter and the owner admin | One venue with a cashier | Teams that need everything |
| Seats (including the owner admin) | 2 | 10 | Unlimited |
| Verifications per month | 2,500 | Unlimited | Unlimited |
| Waiter verification | Included | Included | Included |
| Cashier system | **Not included** | **Included, always on** | **Included, on/off toggle** |
| Tips and settlement | — | Included | Included |
| Daily revenue report, filters | — | Included | Included |
| Bank analytics, evidence archive | — | — | Included |
| Multi-device, priority support | — | — | Included |
| Monthly / 3 months (ETB) | 1,200 / 3,000 | 2,000 / 5,400 | 3,000 / 8,100 |

Prices and seat limits live in `lib/plan_catalog.dart` and are mirrored by
`public.plan_entitlements(text)` in
`supabase/migrations/202612060001_three_plan_cashier_module.sql`. Change both
together.

## What "cashier system" means

The cashier system is the review and settlement workspace: the cashier role,
`review_payment` and `view_ledger` capabilities, table settlement and cashier
tips. It is controlled by `businesses.has_cashier_module`.

- **Basic** never has it. `set_cashier_module` rejects enabling it, and the
  member screen hides the Cashier role.
- **Restaurant** always has it. The toggle is shown locked on, and the server
  rejects an attempt to switch it off.
- **Pro** starts with it on and the owner admin may switch it off in
  **Payment settings → Cashier system**. Turning it off immediately makes
  `staff_can` return false for every cashier in a restaurant workspace, so
  existing cashier sessions lose review and ledger access without needing to
  be revoked. Waiters and admins keep working.

Every change writes a `cashier_module_updated` entry to
`security_audit_log` with the actor, the before/after value and the plan.

## Where it is enforced

| Layer | Rule |
| --- | --- |
| `request_owner_workspace` | Accepts `basic`, `restaurant` or `pro`; seats and cashier entitlement come from `plan_entitlements`; Basic cannot register a team. |
| `login_staff`, `start_owner_workspace_session` | Return `subscription_tier`, `has_cashier_module` and the seat limit so the client can render the right controls. |
| `get_workspace_profile` | Returns `plan_tier`, `has_cashier_module` and `cashier_toggle_allowed`. |
| `set_cashier_module` | Admin-only (`manage_workspace`); Basic rejected, Restaurant cannot disable, Pro may toggle; audited. |
| `staff_can` | A cashier in a restaurant workspace has no capabilities while the module is off. |
| `create_staff_member`, `update_staff_member` | A cashier preset is rejected for restaurant workspaces without the module. |

## Client surfaces

- `lib/plan_catalog.dart` — the three packages, prices, seat limits, cashier
  mode and display bullets.
- `lib/pricing_screen.dart` — three-card comparison, responsive from one to
  three columns.
- `lib/business_registration_screen.dart` — package rows show price, cashier
  summary and seat count; a team workflow defaults to Restaurant and Basic is
  rejected with an explicit message.
- `lib/workspace_settings_screen.dart` — the cashier switch (locked on for
  Restaurant, disabled for Basic, toggleable for Pro).
- `lib/api_service.dart` — `setCashierModule` and the cached plan/entitlement
  fields.
