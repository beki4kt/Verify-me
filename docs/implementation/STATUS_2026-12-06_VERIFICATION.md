# Chekmi release verification and reconciliation — 6 December 2026

**Scope:** read-only verification of the published release
`chekmi-latest-20261101`, its two binary assets, the live production services,
and the `main` branch. No payment, SMS, migration, or customer-data write was
performed. Two code fixes were merged to restore a green `main`.

**Verdict:** the source tree is green and reproducible; the *shipped artifacts*
are not the current source. The Android asset is a September development build,
the iPhone asset is unsigned and predates the pricing change, and the live demo
service is not configured. Controlled internal testing remains the correct
posture; public store release still needs the items in "Open blockers".

## 1. Release identity

| Item | Value |
| --- | --- |
| Tag | `chekmi-latest-20261101` |
| Tagged commit | `0b3e726` — identical tree to `build/iphone-altstore-cbe-20261101` (`e884ea4`) |
| Published | 2026-12-06 10:23 UTC |
| iPhone asset | `Chekmi-iPhone-CBE-20261101.ipa`, 24,487,389 bytes |
| iPhone SHA-256 | `64e74446fcb0c1742fc90afbae111d8a8c57380e603f07b19d68219cdca37fd0` ✅ matches the release notes |
| Android asset | `CHEKMI-1.0.0-build3-android-final-20260923.apk`, 92,222,308 bytes |
| Android SHA-256 | `9893e216572b0f13216a5f7c7a1974dd7ad8ed18666fa151f9d516b4f2a49bdd` ✅ matches the release notes |

Both downloads were fetched and hashed locally; both match.

## 2. Artifact inspection

### iPhone IPA

- `com.chekmi.app`, `CFBundleShortVersionString` 1.0.0, build 18, display name `Chekmi`.
- Minimum iOS 15.5, built against the iOS 26.5 SDK, arm64 only.
- **Unsigned**: no `Payload/Runner.app/_CodeSignature`, no `embedded.mobileprovision`.
  It is an AltStore re-signing input, not an App Store build.
- Embedded configuration: `https://api.chekmiverifier.com.et/api`, Supabase
  project `lpbdxtzyzlaioggefscc`, `chekmi-verify` Edge function, the four
  GitHub Pages legal URLs.
- Contains the receipt-evidence client path (post-Phase 2 source).
- Custom URL scheme `chekmi`; camera and photo-library usage strings present.

### Android APK

- `com.chekmi.app`, versionName 1.0.0, versionCode 3, minSdk 24, targetSdk 36.
- Signed **v2 only** (no v1, no v3), certificate `CN=CHEKMI, O=CHEKMI, L=Addis Ababa, C=ET`.
- Built 2026-09-23, i.e. **before** Phase 1 (20 Oct), Phase 2 receipt evidence
  (20 Oct) and Phase 3 owner registration (27 Oct).
- **Embedded API is the development LAN address `http://172.20.10.2:3000/api`**,
  not the production HTTPS backend. Off that Wi-Fi the build cannot verify.
- Contains **zero** receipt-evidence strings, confirming it predates that work.
- arm64-only (`lib/arm64-v8a`), so it is not installable on 32-bit devices.

Conclusion: the "android-final" asset is a development-configured build and must
not be distributed as the current Android release.

## 3. Live production services (read-only probes, 6 Dec 2026)

| Check | Result |
| --- | --- |
| `https://api.chekmiverifier.com.et/health` | 200 `{"status":"ok"}` |
| `…/ready` | 200 `ready`, verifierMode `live`, engine `owned`, mode `proxy`, relays telebirr/cbe/mpesa all true, **`operatorConfigured: false`** |
| `…/connectivity` | running, `PASS egress 213.55.96.152 (ET)`, Dashen/Abyssinia/CBE Birr TLS pass |
| Edge `chekmi-verify` | 200 `ready`, verifierMode `live`, engine **`veritas`**, version `2026-09-08.2` |
| Edge `chekmi-demo` | **503 `not_ready`** (POST returns `DEMO_NOT_CONFIGURED`; version string `2026-10-29.1`) |
| Edge `chekmi-receipt-evidence` | 401 `SESSION_REQUIRED` (deployed and correctly gated) |
| `POST /api/verify-and-create` without session | 401 `SESSION_REQUIRED` |
| `POST /api/operator/login` with bad body | 400 `OPERATOR_CREDENTIALS_REQUIRED` |
| RPC `logout_staff` (bogus token) | 204 |
| RPC `list_my_sessions` (bogus token) | 403 `28000` |
| RPC `my_owner_registration`, `owner_historical_receipts`, `start_owner_workspace_session` | 401 `42501` (exist, not granted to anon) |
| RPC `delete_current_staff_account`, `report_client_error` | 403 `28000` (exist) |
| Legal pages (privacy/terms/support/delete-account) | 200 |

`scripts/check_production_health.mjs` scores **9/10**: only "demo verification"
fails. This is a large improvement over the 20 October audit, where the demo and
receipt-evidence endpoints both returned 404.

Two live drifts to note:

1. The deployed `chekmi-demo` reports version `2026-10-29.1`; the repository
   source says `2026-10-15.1`, and the deployed string appears nowhere in git
   history. The function was edited outside the repository.
2. The public client path still uses the Supabase `chekmi-verify` (Veritas)
   engine, while the self-hosted Node relay reports `owned`/`proxy` as ready.
   The controlled Edge-to-owned switch described in `RELAY_HANDOFF_2026-10-26.md`
   has not happened.

## 4. Source verification (local, Windows)

Flutter 3.47.0-0.1.pre (Dart 3.13.0-282.1.beta), Node 24.18.0, on `main`.

| Check | Result |
| --- | --- |
| `flutter pub get` | resolved (two transitive plugins resolve lower than the 3.47.0-stable lockfile) |
| `dart format --set-exit-if-changed lib test` | 115 files, 0 changed |
| `flutter analyze --no-pub` | no issues |
| `flutter test --no-pub` | **113 passed, 3 skipped** |
| `flutter test --dart-define=CHEKMI_IPHONE_UI=true test/iphone_layout_test.dart` | **8 passed** |
| `flutter test test/public_release_variant_test.dart` (production defines) | **2 passed** |
| `flutter build web --release --dart-define-from-file=config/production.json` | built |
| `npm test` (backend-server) | **76 passed** |
| `npx tsc --noEmit` | clean |
| `npm audit --omit=dev --audit-level=moderate` | **0 vulnerabilities** |
| `node scripts/build-edge.cjs` then `git diff` | bundles match source |

Browser smoke tests against the production-configured web build at 390×844
(`scripts/smoke_iphone_preview.mjs`, `scripts/smoke_iphone_flow.mjs`): gateway
light/dark, Amharic toggle, staff-login surface, onboarding category step, and
the demo/trial taps all completed with **no console errors or exceptions**.

## 5. Schema and migration gate

A new workflow, `.github/workflows/migrations-smoke.yml`, provisions a **fresh**
local Supabase stack from `base_schema.sql` + all 26 dated migrations +
`seed.sql`, then asserts the required tables, private `receipt-evidence` bucket,
policies, catalog reconciliation checks, and the existence of every RPC the
Flutter client calls.

Run `47642711113` passed end to end. This is the first reproducible proof that
the migration chain applies from scratch and that all 33 client RPCs
(including `logout_staff`, `request_owner_workspace`,
`owner_historical_receipts`) are defined by migrations.

The checked-in consolidated setup files were also stale — generated from
migrations up to `202610200001` — and were regenerated in the same change.

## 6. Changes merged on 6 December 2026

| PR | Change | Why |
| --- | --- | --- |
| #3 | Pro pricing defined (ETB 3,000/mo, ETB 8,100/qtr), backend advisories patched, Edge bundles regenerated | `main` CI was red: `npm audit` failed and the bundle-match check failed |
| #4 | Consolidated setup SQL regenerated; full migration-chain smoke workflow added | A database provisioned from the setup file would silently lack four migrations |

`main` is green at `87356f8` (CI: Flutter + backend; migration smoke: green).

## 7. Open blockers

### Must fix before any store submission

1. **Rebuild the Android artifact.** The published APK is a September development
   build with a LAN API URL. It needs a release build with
   `CHEKMI_ENV=production`, the production Supabase coordinates, the
   `chekmi-verify` URL and production signing. No workflow currently produces a
   sideload APK; `android-release.yml` builds an AAB only.
2. **Rebuild the iPhone IPA.** The published IPA predates the Pro pricing change
   and is unsigned. App Store submission needs a macOS archive with Xcode 26+,
   distribution signing and TestFlight validation.
3. **Configure the live demo.** `chekmi-demo` returns 503 because its readiness
   gate needs `CHEKMI_BACKEND_URL` (must end in `/api`), `CHEKMI_INTERNAL_LOOKUP_KEY`,
   `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` as Edge secrets. Also reconcile
   the deployed `2026-10-29.1` function with repository source.
4. **Enable the owner console** (`operatorConfigured: false`). The protected
   owner control center is dark in production until `OPERATOR_*` values are set
   on the Node host.
5. **Physical-device and provider acceptance.** No real bank receipt has been
   verified through either engine in this cycle; wrong-destination, duplicate,
   concurrent, timeout, tip and refund behaviour still need an authorized test
   receipt per provider.

### Should fix soon

6. `backend-server/node_modules` (3,901 files) and `backend-server/dist`
   (140 files) are committed. This makes the repository 4,436 tracked files and
   produces constant dirty working trees.
7. The local Flutter SDK is `3.47.0-0.1.pre`, so `pub get` downgrades
   `file_selector_macos` and `image_picker_ios` relative to the committed lockfile.
   CI pins `3.47.0` stable; local work should use the same.
8. Decide the verifier engine of record: Edge Veritas or the owned Node relay.
   Today the public client and the pilot IPA use different engines.
9. Documentation still describes the 20 October state (demo 404, receipt
   evidence 404). This document supersedes those observations.

## 8. Recommended next step

Rebuild the Android artifact from `main` with production configuration, then run
one authorized Telebirr and one CBE receipt through the same engine the store
build uses, and record the immutable ticket, evidence row and ledger entry. That
converts the strongest remaining P0 from "locally tested" to "live-proven".
