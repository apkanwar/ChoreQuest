# QuestNest (ChoreQuest) — Health Check & Release Readiness Audit

**Review date:** 2026-12-03 · **Branch:** `claude/brave-einstein-eo3qas` · **Checklist:** "Catch All Mary's" v1
**Reviewer:** Claude Code (static code review + live, read-mostly endpoint smoke test)

> This is an engineering audit, not legal advice or a certification of compliance. Items marked
> `LEGAL REVIEW` need a qualified lawyer or privacy professional. "PASS" means verified with the
> evidence listed — not that the product is "compliant".

---

## 1. Product context

| | |
|---|---|
| Product | QuestNest (bundle `com.rezpointinc.chorequest`, formerly ChoreQuest). Families assign chores; kids earn stars and redeem them for rewards, including real e-gift cards bought from a family wallet. |
| Publisher | RezPoint Inc., Ontario, Canada |
| Business model | B2C. Parents fund a family wallet by card (Stripe); gift cards are fulfilled through Giftbit at face value + $0.30 + 10 %. No subscriptions, no ads. |
| Platforms | iOS / iPadOS 26+ (SwiftUI). App version 0.60. |
| Audience | Parents (adults) **and children**, who sign in with their own Apple/Google accounts. |
| Markets assessed | Canada (federal PIPEDA, Ontario consumer law, CASL). Wallet currency CAD; gift card catalog is Canadian. US (COPPA) flagged in case the app is offered there. |
| Data | Display names, emails (from Apple/Google), user IDs, family membership, chores/rewards/history, kids' chore proof photos, star balances, wallet ledger, Stripe customer/payment-intent IDs, gift card codes/PINs/claim URLs, APNs push tokens, free-text feedback. |
| Third parties | Firebase (Auth, Firestore, Storage, Cloud Functions — Google), Sign in with Apple, Google Sign-In, Stripe (PaymentSheet / CustomerSheet), Giftbit (server-side), Apple Push Notification service. **No analytics, ads or tracking SDKs are linked.** |
| Backend | Not in this repo (`/firebase` is gitignored). The app writes "request" documents (`accountRequests`, `walletRequests`, `submissionReviewRequests`) that server triggers complete, plus one callable `processOverdueChores` (us-east1). Firestore/Storage rules were not available to read. |

## 2. Does it still work? — Live endpoint results

All tests used **one throwaway email/password account** (`cq-audit-20261203@example.com`, uid `CVqaX7qY15d0g5aU89q3EdOBwd03`). No families, invites, payments, submissions or other users' data were created, read or changed. The account was deleted at the end.

| Check | Result |
|---|---|
| Privacy policy page (`rezpoint.xyz/projects/chorequest/privacy-policy`) | ✅ 200, dated Mar 20 2026 |
| Firebase Auth: sign-up, sign-in, token refresh | ✅ 200 / 200 / 200 |
| `appConfig/choreTemplates`, `bonusValues`, `giftCardProvider` | ✅ All present and decodable (4 templates; CAD catalog of 6 brands; amounts 5/10/25/40/50) |
| Write + read own `users/{uid}` | ✅ 200 |
| List `users`, list `families`, read an arbitrary family, collection-group `giftCardVault`, `submissions`, query `feedback` | ✅ All **403 denied** |
| Callable `processOverdueChores` | ✅ Deployed: 401 without auth; `NOT_FOUND "Family not found."` for a fake family |
| `deleteAccount` request trigger | ✅ Completed in ~6 s (`{ok:true, familyDeleted:false}`); user doc removed. Note: the server did **not** delete the Firebase Auth user — the app does that itself afterwards, which is why the ordering fix below matters. |
| Storage listing | No objects visible to the test user (NOT VERIFIED whether that reflects rules or an empty bucket) |
| **Self-assigned `role`/`familyId`/`stars`** | ❌ **Allowed** — see finding S-1 |

**Build / unit tests:** NOT VERIFIED — no macOS/Xcode available in this session and no Mac folder was shared. Code changes were reviewed by hand but not compiled. Run `xcodebuild test` before merging (see §6).

## 3. Findings summary

| Status | Count |
|---|---:|
| PASS | 12 |
| NEEDS ATTENTION | 16 |
| N/A | 8 |
| LEGAL REVIEW | 7 |
| NOT VERIFIED | 7 |

Fixed on this branch (now PASS pending a build): F-1 … F-12 in §5.

## 4. Detailed findings (not PASS)

Priority key: **Blocker** = must fix before any (re)release; **High** = before next release; **Medium**/**Low** = schedule.

### Security

**S-1 · Firestore rules trust self-written family membership — NEEDS ATTENTION · Blocker**
- *Evidence:* As the test user I PATCHed my own `users/{uid}` with `role:"parent"`, `familyId:"auditFakeFamily123"`, `stars:9999` → all **200**. Afterwards, listing `families/auditFakeFamily123/{chores,rewards,submissions,history,giftCardVault,walletLedger,invites}` returned **200**, while the same lists on a family not named in my profile returned **403**. Client code also writes these fields directly (`FirestoreService.saveUserProfile`, `AppSessionViewModel` after join).
- *Impact:* Anyone who learns a family ID (an ex-member, a removed kid, a leaked log) can read that family's gift card codes/PINs, chore photos' URLs and history, and likely write chores/submissions. Any kid can set their own star balance.
- *Action:* In the backend repo, make `familyId`, `role`, `stars`, `lifetimeStars` server-only fields (writable only by Cloud Functions), and authorize family access from `families/{fid}.members` (or custom claims) rather than the user's own document. Move family creation and kid removal to request-document triggers like join/leave already are. Then remove those fields from client writes. Add emulator rules tests.
- *Owner:* Backend. *Reference:* OWASP A01 Broken Access Control.

**S-2 · Removed kids keep `familyId` and family access — NEEDS ATTENTION · High**
- *Evidence:* `FirestoreService.saveKids` (~line 1305) removes the kid from `members` and zeroes stars but leaves `familyId`/`role` on the kid's user document; `fetchFamilyProfiles` queries by `familyId`, so the kid reappears and (per S-1) keeps access.
- *Action:* Add a server-side "removeMember" request that clears the kid's `familyId`/`role` and membership atomically. Not changed client-side because a client write to another user's `familyId` may be rejected by rules and would break kid removal.

**S-3 · Server trust of client-supplied values — NOT VERIFIED · High**
- Kids write their own submission `rewardStars`, `bonusStars`, `rewardCost`, `status`; `adjustFamilyWallet` sends positive amounts from the client. Verify the backend recomputes rewards from the chore/reward documents and rejects positive manual wallet adjustments.

**S-4 · Gift card secrets — NEEDS ATTENTION · Medium**
- Codes, PINs and claim URLs are stored in plaintext in `families/{fid}/giftCardVault` and copied to the general pasteboard (`KidGiftCardsView.copyToClipboard`). Restrict vault reads by rules to the owning kid + parents; use `UIPasteboard` with `.localOnly` and an expiration.

**S-5 · Chore photo URLs are bearer URLs — NEEDS ATTENTION · Medium**
- Download URLs (with token) are saved on submissions/history; anyone with the URL can view a child's photo indefinitely. Prefer storing the Storage path and fetching with rules-checked `getData`, or revoke tokens on deletion.

**S-6 · Firebase config mismatch — FIXED in repo · remaining: Medium**
- `GoogleService-Info.plist` now comes from an iOS app registered as `com.rezpointinc.chorequest` (was `BUNDLE_ID = iOS-App`), and the Google Sign-In URL scheme in `Info.plist` matches the new `REVERSED_CLIENT_ID`. Remaining: restrict the API key to the iOS bundle ID in Google Cloud Console and consider App Check. Keep the old Firebase iOS app registered until builds using it are retired.

**S-7 · Email/password provider enabled with no UI — NEEDS ATTENTION · Low**
- Anyone with the public API key can create email accounts (I did, for this test). Disable the provider when not testing, or enable email-enumeration protection.

**S-8 · Data races and cost — NEEDS ATTENTION · Medium**
- `saveChores`/`saveRewards` overwrite the whole collection 400 ms after any local edit and delete documents not in the local list (two parents editing → lost data; overwrites server-advanced due dates). Request polling (250 ms × 45 s) without idempotency keys can double-submit on retry. Unbounded history/ledger/submission queries. Move to per-document writes and snapshot listeners.

**Rules update (this branch, not yet deployed):** `firebase/firestore.rules` and `firebase/storage.rules` now contain hardened rules that address S-1, S-2 (access part), S-4 (vault writes), open invite listing, and fully open Storage. Membership comes only from `families/{fid}.members`; users can't promote themselves to parent or raise their own stars; invites are parent-only; Storage is limited to family members' chore photos (images under 10 MB). `firebase/rules-tests/rules.test.mjs` runs 24 emulator tests: all pass on the new rules; 12 attack tests fail on the previously deployed rules. **Before deploying:** confirm the `joinFamily` Cloud Function writes `role` and `familyId` to the joining user's document (the app's mock does), and test join, create-family and photo upload on a device against the deployed rules.

### Privacy

**P-1 · Privacy policy does not match the app — REWRITTEN (site branch `claude/questnest-legal-pages`, pending merge) · High until live**
- *Missing:* children's chore **photos**, kids' names, push tokens, feedback messages, gift card codes, retention periods, access/correction rights (PIPEDA Principles 4.9), where data is stored (Google/Stripe, likely US — cross-border notice), a named privacy contact/officer, how to withdraw consent.
- *Inaccurate:* lists "analytics/diagnostics" (none are linked); says deletion is by email (an in-app delete exists); "if sync is enabled" (always synced); "future advertising" text belongs in a future update, not now.
- *Action:* Rewrite against the data inventory in §1; then update the App Store privacy "nutrition label" to match `PrivacyInfo.xcprivacy`.

**P-2 · Children's privacy and consent — LEGAL REVIEW · Blocker**
- Kids create their own accounts via Apple/Google (`ProfileSetupView`, `CreateFamilySheet.JoinFamilySheet`); there is no age gate, no parental consent step, and a kid can tap "Start a Family" and become a parent with wallet access (`FamilySetupView`). Photos of children are collected.
- *Questions for counsel:* meaningful consent for minors under PIPEDA (OPC guidance treats under-13 as requiring parental consent); COPPA verifiable parental consent if offered in the US; whether to list in the App Store Kids category (stricter rules) and correct age rating.
- *Likely engineering direction:* parent-created kid profiles (invite approved by the parent), no kid email collection, block "Start a Family" for kid-role users.

**P-3 · Deletion propagation — NEEDS ATTENTION · Medium**
- When the last parent leaves, the family is *archived* (client fallback) — chores, submissions, history, ledger, vault, photos remain; behaviour of the server path is NOT VERIFIED. A parent deleting their account doesn't remove kids' photos. Feedback is never deleted. `users/{uid}/accountRequests/*` may outlive the user. Define retention per data type and delete/anonymize accordingly; document Stripe/financial record retention.

**P-4 · Breach response / privacy request process — NOT VERIFIED**
- No documented owner or process. PIPEDA requires breach records and reporting of real-risk-of-significant-harm breaches to the OPC and affected individuals.

**P-5 · Cross-border processing — LEGAL REVIEW · Medium**
- Confirm Firestore/Storage location and Stripe/Giftbit processing locations; disclose in the policy. Note Quebec Law 25 if Quebec users are served.

### Payments & consumer protection

**C-1 · No Terms of Use — WRITTEN (site branch `claude/questnest-legal-pages`, pending merge); app links to /projects/chorequest/terms-of-use · High until live**
- Needed for wallet funds (non-withdrawable, forfeited on family deletion), gift card fulfillment, eligibility (adults only for wallet), acceptable use, liability, governing law (Ontario). A `LegalLinks.termsOfUse` slot is ready and the UI shows the link once set.

**C-2 · Refund policy for wallet top-ups — DECIDED: no refunds (stated in Terms §5 and before payment in the app); LEGAL REVIEW recommended for Ontario CPA prepaid/gift card rules · Medium**
- None published. Forfeiting stored value on family deletion and non-refundability need review under Ontario consumer protection law (and gift card rules). The app now states the forfeiture/non-withdrawable facts before payment (F-5), but does not state a refund policy — add one once decided.

**C-3 · Apple / Roblox gift cards purchased via Stripe — RISK ACCEPTED by owner (kept in catalog) · Medium**
- Live `appConfig/giftCardProvider` serves **Apple** and **Roblox** cards. Selling Apple Gift Cards / in-game currency vouchers through a non-IAP payment flow is an App Review 3.1.1 risk. Recommend removing these brands from the server catalog or confirming with App Review.

**C-4 · Sales tax / GST-HST — DECIDED: small supplier (< $30k over four consecutive quarters), not registered; monitor the threshold · Low**
- The $0.30 + 10 % gift card fee is a taxable service in many cases; confirm tax registration and receipt obligations with an accountant.

**C-5 · Hard-coded "$" in fee text — NEEDS ATTENTION · Low**
- `GiftCardPricing` / reward sheets use "$" regardless of currency. Fine for CAD-only; fix before adding currencies.

### Platform (App Store)

**A-1 · Push entitlement — NOT VERIFIED · Low**
- `aps-environment = development` in the entitlements file. Xcode normally rewrites to production on archive; confirm in the archived build, and make sure the backend sends to the matching APNs environment.

**A-2 · Age rating / Kids category — LEGAL REVIEW** — see P-2.

**A-3 · Orientation hack — FIXED on branch (F-10) · Low**
- `ChoreQuestApp` forced portrait via `UIDevice.setValue(_:forKey:"orientation")` (private KVC) while iPad advertises landscape. iPadOS 26 resizable windows ignore it. Removed; iPhone is now declared portrait-only, iPad keeps all orientations. **iPad landscape layouts need testing.**

**A-4 · Notification permission timing — FIXED on branch (F-11) · Low**
- Was prompted with no context right after family setup and on every session load. Now an explanation screen comes first, and the iOS prompt shows only after "Turn On Notifications".

### Accessibility

**X-1 · Dynamic Type — NEEDS ATTENTION · Medium** — ~15 fixed `.font(.system(size:))` uses (e.g. `ParentWalletView.swift:114`, `WalletStepView.swift:49`) don't scale.
**X-2 · Screen reader / keyboard / contrast testing — NOT VERIFIED** — needs device testing with VoiceOver and a hardware keyboard on iPad (WCAG 2.2 AA as target).

### Intellectual property

**I-1 · Open-source notices — FIXED on branch (F-12) · Low** — Firebase/GoogleSignIn (Apache-2.0), Stripe (MIT), gRPC, abseil, LevelDB (BSD), nanopb (zlib), etc. now listed with full license texts on an Acknowledgements screen.
**I-2 · Merchant logos — LEGAL REVIEW · Low** — Brand images are hot-linked from Giftbit's CDN; confirm Giftbit's reseller terms permit display.

### Engineering hygiene

**E-1 · Build & unit tests — NOT VERIFIED.** 64 Swift Testing tests exist (all against mocks).
**E-2 · Test host hits production — NEEDS ATTENTION · Low.** The test host app runs `FirebaseApp.configure()` and starts a real session; add a launch-argument guard so tests never touch production.
**E-3 · Storage rules — NOT VERIFIED.** Could not confirm per-family read restrictions on `families/{fid}/submissions/**`.
**E-4 · Mock code ships in release — NOT VERIFIED/Low.** `MockFirestoreService` (with Giftbit testbed URLs and `pk_test_mock`) isn't wrapped in `#if DEBUG`; not reachable in production per `FirestoreServiceFactory`, but should be excluded.

### N/A (with reason)
Cookie banner / web tracking (native app, no web tracking) · ATT prompt (no tracking SDKs, `NSPrivacyTracking=false`) · Marketing email / SMS & CASL unsubscribe (app sends no email or SMS) · Subscriptions & trials (none) · AI features (none) · Public UGC moderation/reporting (photos and chores are visible only within a family) · Advertising (none today; policy must be updated before adding) · Data portability export (not legally required under PIPEDA as an export feature; access requests can be handled manually — revisit for Quebec/EU users).

### PASS (with evidence)
1. Backend endpoints reachable and functional (§2 table).
2. Cross-user reads denied for users/families/vault/submissions/feedback (§2).
3. `processOverdueChores` requires auth.
4. Privacy policy published, dated, reachable; linked on sign-in, About and now Settings.
5. In-app account deletion exists for parents and kids (`SettingsView` → `deleteAccount`), backend trigger verified live.
6. No card data stored by the app (Stripe PaymentSheet/CustomerSheet; key delivered by server).
7. Gift card fee disclosed before approval (`GiftCardApprovalSheet`, `AddRewardSheet`).
8. No analytics/ads/tracking SDKs linked (`project.pbxproj` package products: FirebaseAuth/Core/Firestore/Functions/Storage, GoogleSignIn, StripePaymentSheet).
9. Camera/photo usage strings present and accurate (`Info.plist`).
10. Sign in with Apple nonce handling correct.
11. HTTPS everywhere (Firebase SDKs, Stripe, links).
12. Production code path never selects mocks (`FirestoreServiceFactory`).

## 5. Changes made on this branch

| # | Change | Files |
|---|---|---|
| F-1 | Session load no longer **writes `familyId=nil, role=nil, stars=0` to the server** on a transient error; shows a "Couldn't Load Your Family — Try Again / Sign Out" screen. (Previously a network blip at launch could orphan a kid and zero their stars.) | `AppSessionViewModel.swift`, `AppRootView.swift` |
| F-2 | Account deletion **re-authenticates first** (Apple/Google), so "requires recent login" can no longer delete data but leave the login. Email/password users must have signed in within 4 min. Cancelling re-auth deletes nothing. | `AuthService.swift`, `AppSessionViewModel.swift` |
| F-3 | **Sign in with Apple token revocation** on deletion (`Auth.revokeToken(withAuthorizationCode:)`) — App Review 5.1.1(v). | `AuthService.swift` |
| F-4 | Privacy Policy, Contact Support (email from the published policy) and a Terms of Use slot in **Settings** and **About**; sign-in copy changed from "you agree to our Privacy Policy" to "Learn how we handle your data in our Privacy Policy". | `LegalLinks.swift`, `SettingsView.swift`, `AboutView.swift`, `AuthenticationView.swift` |
| F-5 | Wallet top-up disclosure: Stripe processing, funds non-withdrawable, usable only for gift card rewards, lost if family deleted. Stripe merchant name is now "QuestNest" instead of the family's name. | `ParentWalletView.swift`, `ParentOnboardingFlowView.swift` |
| F-6 | `PrivacyInfo.xcprivacy` (UserDefaults CA92.1; collected types: name, email, photos, user ID, purchase history, other user content, customer support, device ID/push token; no tracking). | `ChoreQuest/PrivacyInfo.xcprivacy` |
| F-7 | Removed duplicate camera usage string with typo ("imags") from build settings; `Info.plist` is the single source. | `project.pbxproj` |
| F-8 | Generic "Something went wrong" alert (was "Authentication Error" for everything); Firebase 12 `invalidCredential` / `requiresRecentLogin` mapping; accessibility label on gift card copy button; notification delegate set on main thread; removed a 30 s poll that fetched all submissions and discarded the result. | various |
| F-9 | Stopped tracking `.DS_Store`, `DerivedData/`, `xcuserdata/`. | `.gitignore` |
| F-10 | Removed the forced-portrait workaround (private `UIDevice` `orientation` KVC and the app-delegate orientation lock). iPhone is portrait-only in the build settings; iPad supports all orientations, as iPadOS 26 windows require. | `ChoreQuestApp.swift`, `project.pbxproj` |
| F-11 | Notification explanation before the iOS prompt ("Turn On Notifications" / "Not Now", worded for parent or kid). Shown once the user is in a family and parent onboarding is finished; "Not Now" offers it again after 14 days. Launches no longer call `requestAuthorization` unless permission was already granted. New **Settings → Notifications** row shows On/Off and opens iOS Settings. | `NotificationPrimerView.swift`, `AppSessionViewModel.swift`, `PushNotificationService.swift`, `AppRootView.swift`, `SettingsView.swift` |
| F-12 | **Acknowledgements** screen (Settings and About) listing all 18 Swift packages with their license texts, fetched at the pinned revisions. Regenerate with `python3 scripts/generate_acknowledgements.py` after changing packages. | `AcknowledgementsView.swift`, `AcknowledgementsData.swift`, `scripts/generate_acknowledgements.py` |

## 6. Before merging

1. Open the project in Xcode 26 and run `xcodebuild test -scheme ChoreQuest -destination 'platform=iOS Simulator,name=iPad (A16)'` (signed out on the simulator).
2. On a device: delete an Apple-sign-in test account and confirm the Apple ID → "Sign in with Apple" list no longer shows QuestNest; repeat with Google.
3. Airplane-mode launch with an existing family account → expect the retry screen, and confirm the user document in Firestore is unchanged.
4. Fill in `LegalLinks.termsOfUse` once Terms are published.
5. In the Firebase console, confirm uid `CVqaX7qY15d0g5aU89q3EdOBwd03` is gone (Auth + `users/` incl. `accountRequests`).

## 7. Scope & limitations
Backend functions and security rules were not available; rule behaviour was inferred from black-box probes with a single unprivileged account (no parent/kid-in-family testing, to avoid touching real families). Stripe, Giftbit and APNs flows were not exercised live. No build or device testing was possible. Legal items are flagged for professional review, not resolved.
