# QuestNest (ChoreQuest) — Health Check & Release Readiness Audit

**Review date:** 2026-12-03 · **Branch:** `claude/brave-einstein-eo3qas` · **Checklist:** "Catch All Mary's" v1
**Reviewer:** Claude Code (static code review + live, read-mostly endpoint smoke test)
**Last updated:** 2026-12-03, after the owner built and tested the branch on device. See §6 for what is still open.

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
| Platforms | iOS / iPadOS 26+ (SwiftUI). App version 1.0.0 (build 2026120301). |
| Audience | Parents (adults) **and children**, who sign in with their own Apple/Google accounts. |
| Markets assessed | Canada (federal PIPEDA, Ontario consumer law, CASL). Wallet currency CAD; gift card catalog is Canadian. US (COPPA) flagged in case the app is offered there. |
| Data | Display names, emails (from Apple/Google), user IDs, family membership, chores/rewards/history, kids' chore proof photos, star balances, wallet ledger, Stripe customer/payment-intent IDs, gift card codes/PINs/claim URLs, APNs push tokens, free-text feedback. |
| Third parties | Firebase (Auth, Firestore, Storage, Cloud Functions — Google), Sign in with Apple, Google Sign-In, Stripe (PaymentSheet / CustomerSheet), Giftbit (server-side), Apple Push Notification service. **No analytics, ads or tracking SDKs are linked.** |
| Backend | Not in this repo (`/firebase` is gitignored). The app writes "request" documents (`accountRequests`, `walletRequests`, `submissionReviewRequests`) that server triggers complete, plus one callable `processOverdueChores` (us-east1). Firestore and Storage rules are now versioned in `firebase/` (with emulator tests) and deployed. |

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

**Build / unit tests:** Built and tested by the owner in Xcode 26 on device (the owner also fixed the unit test target and 11 tests that predated the submission-window guard). This session had no Mac, so changes after that were reviewed by hand; rebuild before each upload.

## 3. Findings summary

| Status (findings in §4) | Count | Items |
|---|---:|---|
| FIXED | 12 | S-1, S-2, S-5, P-1, C-1, A-3, A-4, X-1, I-1, E-2, E-3, E-4 |
| PARTLY FIXED | 3 | S-4, S-6, S-8 (rest is server or console work) |
| NEEDS ATTENTION | 3 | S-7, P-3, C-5 |
| NOT VERIFIED | 4 | S-3, P-4, A-1, X-2 |
| LEGAL REVIEW | 5 | P-2, P-5, C-2, A-2, I-2 |
| DECIDED / RISK ACCEPTED | 2 | C-3, C-4 |
| PASS | 13 | §4 "PASS" list, plus E-1 |
| N/A | 8 | §4 "N/A" list |

Code changes on this branch: F-1 … F-17 in §5.

## 4. Detailed findings (not PASS)

Priority key: **Blocker** = must fix before any (re)release; **High** = before next release; **Medium**/**Low** = schedule.

### Security

**S-1 · Firestore rules trust self-written family membership — FIXED (rules deployed) · was Blocker**
- *Evidence:* As the test user I PATCHed my own `users/{uid}` with `role:"parent"`, `familyId:"auditFakeFamily123"`, `stars:9999` → all **200**. Afterwards, listing `families/auditFakeFamily123/{chores,rewards,submissions,history,giftCardVault,walletLedger,invites}` returned **200**, while the same lists on a family not named in my profile returned **403**. Client code also writes these fields directly (`FirestoreService.saveUserProfile`, `AppSessionViewModel` after join).
- *Impact:* Anyone who learns a family ID (an ex-member, a removed kid, a leaked log) can read that family's gift card codes/PINs, chore photos' URLs and history, and likely write chores/submissions. Any kid can set their own star balance.
- *Action:* In the backend repo, make `familyId`, `role`, `stars`, `lifetimeStars` server-only fields (writable only by Cloud Functions), and authorize family access from `families/{fid}.members` (or custom claims) rather than the user's own document. Move family creation and kid removal to request-document triggers like join/leave already are. Then remove those fields from client writes. Add emulator rules tests.
- *Owner:* Backend. *Reference:* OWASP A01 Broken Access Control.

**S-2 · Removed kids keep `familyId` and family access — FIXED · was High**
- *Evidence:* `FirestoreService.saveKids` (~line 1305) removes the kid from `members` and zeroes stars but leaves `familyId`/`role` on the kid's user document; `fetchFamilyProfiles` queries by `familyId`, so the kid reappears and (per S-1) keeps access.
- *Action:* Add a server-side "removeMember" request that clears the kid's `familyId`/`role` and membership atomically. Not changed client-side because a client write to another user's `familyId` may be rejected by rules and would break kid removal.
- *Resolution:* Access now comes only from `families/{fid}.members`, so a removed kid loses access immediately. The app also clears the removed kid's `familyId`/`role` in a second write that the new rules allow, and profiles are filtered to current members.

**S-3 · Server trust of client-supplied values — NOT VERIFIED (backend) · High**
- Kids write their own submission `rewardStars`, `bonusStars`, `rewardCost`, `status`; `adjustFamilyWallet` sends positive amounts from the client. Verify the backend recomputes rewards from the chore/reward documents and rejects positive manual wallet adjustments.

**S-4 · Gift card secrets — PARTLY FIXED · Medium**
- Codes, PINs and claim URLs are stored in plaintext in `families/{fid}/giftCardVault` and copied to the general pasteboard (`KidGiftCardsView.copyToClipboard`). Restrict vault reads by rules to the owning kid + parents; use `UIPasteboard` with `.localOnly` and an expiration.
- *Done:* client writes to the vault are blocked by rules; copying uses a local-only pasteboard item that expires after 2 minutes. *Open:* vault reads are still allowed for every family member, and codes are stored in plaintext (backend).

**S-5 · Chore photo URLs are bearer URLs — FIXED for new photos (F-15) · Medium**
- Download URLs (with token) are saved on submissions/history; anyone with the URL can view a child's photo indefinitely. Prefer storing the Storage path and fetching with rules-checked `getData`, or revoke tokens on deletion.
- *Resolution:* new submissions store only `storagePath`; photos are fetched through the Storage SDK, which applies the Storage rules (family members only). *Open:* photos uploaded before this change still have a saved link; revoke their tokens in the Firebase console once everyone is on 1.0.0 (older builds need the link).

**S-6 · Firebase config mismatch — PARTLY FIXED · remaining: Medium**
- `GoogleService-Info.plist` now comes from an iOS app registered as `com.rezpointinc.chorequest` (was `BUNDLE_ID = iOS-App`), and the Google Sign-In URL scheme in `Info.plist` matches the new `REVERSED_CLIENT_ID`. Remaining: restrict the API key to the iOS bundle ID in Google Cloud Console and consider App Check. Keep the old Firebase iOS app registered until builds using it are retired.

**S-7 · Email/password provider enabled with no UI — NEEDS ATTENTION (console) · Low**
- Anyone with the public API key can create email accounts (I did, for this test). Disable the provider when not testing, or enable email-enumeration protection.

**S-8 · Data races and cost — PARTLY FIXED · Medium**
- `saveChores`/`saveRewards` overwrite the whole collection 400 ms after any local edit and delete documents not in the local list (two parents editing → lost data; overwrites server-advanced due dates). Request polling (250 ms × 45 s) without idempotency keys can double-submit on retry. Unbounded history/ledger/submission queries. Move to per-document writes and snapshot listeners.
- *Done:* `saveChores`/`saveRewards` now write only changed items and delete only items removed locally, so another parent's edits are no longer wiped. *Open:* request polling without idempotency keys and unbounded queries.

**Rules update (this branch, deployed by the owner):** `firebase/firestore.rules` and `firebase/storage.rules` now contain hardened rules that address S-1, S-2 (access part), S-4 (vault writes), open invite listing, and fully open Storage. Membership comes only from `families/{fid}.members`; users can't promote themselves to parent or raise their own stars; invites are parent-only; Storage is limited to family members' chore photos (images under 10 MB). `firebase/rules-tests/rules.test.mjs` runs 26 emulator tests: all pass on the new rules; 12 attack tests fail on the previously deployed rules. **Before deploying:** confirm the `joinFamily` Cloud Function writes `role` and `familyId` to the joining user's document (the app's mock does), and test join, create-family and photo upload on a device against the deployed rules.

### Privacy

**P-1 · Privacy policy does not match the app — FIXED (rewritten policy live on rezpoint.xyz) · was High**
- *Missing:* children's chore **photos**, kids' names, push tokens, feedback messages, gift card codes, retention periods, access/correction rights (PIPEDA Principles 4.9), where data is stored (Google/Stripe, likely US — cross-border notice), a named privacy contact/officer, how to withdraw consent.
- *Inaccurate:* lists "analytics/diagnostics" (none are linked); says deletion is by email (an in-app delete exists); "if sync is enabled" (always synced); "future advertising" text belongs in a future update, not now.
- *Action:* Rewrite against the data inventory in §1; then update the App Store privacy "nutrition label" to match `PrivacyInfo.xcprivacy`.

**P-2 · Children's privacy and consent — LEGAL REVIEW (engineering steps done) · Blocker until reviewed**
- Kids create their own accounts via Apple/Google (`ProfileSetupView`, `CreateFamilySheet.JoinFamilySheet`); there is no age gate, no parental consent step, and a kid can tap "Start a Family" and become a parent with wallet access (`FamilySetupView`). Photos of children are collected.
- *Questions for counsel:* meaningful consent for minors under PIPEDA (OPC guidance treats under-13 as requiring parental consent); COPPA verifiable parental consent if offered in the US; whether to list in the App Store Kids category (stricter rules) and correct age rating.
- *Likely engineering direction:* parent-created kid profiles (invite approved by the parent), no kid email collection, block "Start a Family" for kid-role users.
- *Done:* creating a family requires confirming "I'm a parent or guardian and at least 18" (stored as `ownerAttestation` with the Terms version, enforced by rules); kid invites show a consent notice to the parent; kids are told to ask a parent for an invite code. Counsel review of the consent model and age rating is still needed.

**P-3 · Deletion propagation — NEEDS ATTENTION (backend) · Medium**
- When the last parent leaves, the family is *archived* (client fallback) — chores, submissions, history, ledger, vault, photos remain; behaviour of the server path is NOT VERIFIED. A parent deleting their account doesn't remove kids' photos. Feedback is never deleted. `users/{uid}/accountRequests/*` may outlive the user. Define retention per data type and delete/anonymize accordingly; document Stripe/financial record retention.

**P-4 · Breach response / privacy request process — NOT VERIFIED (process)**
- No documented owner or process. PIPEDA requires breach records and reporting of real-risk-of-significant-harm breaches to the OPC and affected individuals.

**P-5 · Cross-border processing — LEGAL REVIEW · Medium**
- Confirm Firestore/Storage location and Stripe/Giftbit processing locations; disclose in the policy. Note Quebec Law 25 if Quebec users are served.

### Payments & consumer protection

**C-1 · No Terms of Use — FIXED (Terms live; linked in the app and before payment) · was High**
- Needed for wallet funds (non-withdrawable, forfeited on family deletion), gift card fulfillment, eligibility (adults only for wallet), acceptable use, liability, governing law (Ontario). A `LegalLinks.termsOfUse` slot is ready and the UI shows the link once set.

**C-2 · Refund policy for wallet top-ups — DECIDED: no refunds (stated in Terms §5 and before payment in the app); LEGAL REVIEW recommended for Ontario CPA prepaid/gift card rules · Medium**
- None published. Forfeiting stored value on family deletion and non-refundability need review under Ontario consumer protection law (and gift card rules). The app now states the forfeiture/non-withdrawable facts before payment (F-5), but does not state a refund policy — add one once decided.

**C-3 · Apple / Roblox gift cards purchased via Stripe — RISK ACCEPTED by owner (kept in catalog) · Medium**
- Live `appConfig/giftCardProvider` serves **Apple** and **Roblox** cards. Selling Apple Gift Cards / in-game currency vouchers through a non-IAP payment flow is an App Review 3.1.1 risk. Recommend removing these brands from the server catalog or confirming with App Review.

**C-4 · Sales tax / GST-HST — DECIDED: small supplier (< $30k over four consecutive quarters), not registered; monitor the threshold · Low**
- The $0.30 + 10 % gift card fee is a taxable service in many cases; confirm tax registration and receipt obligations with an accountant.

**C-5 · Hard-coded "$" in fee text — NEEDS ATTENTION · Low (fine while CAD-only)**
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

**X-1 · Dynamic Type — FIXED (F-17) · was Medium** — Fixed-size text (wallet balances, kid stats) and decorative icons now use `@ScaledMetric`, unchanged at the default size. Icons inside fixed 44–46 pt buttons/circles stay fixed on purpose. Check the largest accessibility sizes on device (X-2).
**X-2 · Screen reader / keyboard / contrast testing — NOT VERIFIED** — needs device testing with VoiceOver and a hardware keyboard on iPad (WCAG 2.2 AA as target).

### Intellectual property

**I-1 · Open-source notices — FIXED on branch (F-12) · Low** — Firebase/GoogleSignIn (Apache-2.0), Stripe (MIT), gRPC, abseil, LevelDB (BSD), nanopb (zlib), etc. now listed with full license texts on an Acknowledgements screen.
**I-2 · Merchant logos — LEGAL REVIEW · Low** — Brand images are hot-linked from Giftbit's CDN; confirm Giftbit's reseller terms permit display.

### Engineering hygiene

**E-1 · Build & unit tests — PASS.** Built and tested by the owner in Xcode 26; the owner fixed the unit test target and 11 outdated tests.
**E-2 · Test host hits production — FIXED (F-14).** When unit tests run inside the app, it no longer starts the real UI or session, so tests never sign in or read production.
**E-3 · Storage rules — FIXED.** `firebase/storage.rules` (deployed) limits chore photos to family members, images only, under 10 MB; everything else is denied.
**E-4 · Mock code ships in release — FIXED (F-14).** `MockFirestoreService`, `MockAuthService` and `MockStorageService` (with test Stripe/Giftbit values) are now compiled only in Debug builds.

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
| F-12 | **Acknowledgements** screen (in About) listing all 18 Swift packages with their license texts, fetched at the pinned revisions. Regenerate with `python3 scripts/generate_acknowledgements.py` after changing packages. | `AcknowledgementsView.swift`, `AcknowledgementsData.swift`, `scripts/generate_acknowledgements.py` |
| F-13 | Faster chore photos: resized to at most 1600 px (about 0.2–0.4 MB instead of 3–8 MB) before upload, uploaded with a long cache lifetime, and cached in memory and on disk. Larger shared URL cache for gift card logos. | `ImageResizing.swift`, `SubmissionPhotoView.swift`, `StorageService.swift`, `ChoreQuestApp.swift` |
| F-14 | Mock services compiled only in Debug; unit tests no longer start the real app session. | `FirestoreService.swift`, `AuthService.swift`, `StorageService.swift`, `ChoreQuestApp.swift` |
| F-15 | **Private chore photos:** new submissions save only the storage path; photos load through the Storage SDK so the Storage rules apply. Older photos fall back to their saved link. | `SubmissionPhoto.swift`, `SubmissionPhotoView.swift`, `ParentHistoryView.swift`, `ParentSubmissionsReviewView.swift`, `AppSessionViewModel.swift` |
| F-16 | Version 1.0.0 (build 2026120301); Settings simplified (legal links, support and acknowledgements live in About; support email no longer shown); reward cards no longer wrap names and badges early; Swift concurrency warnings fixed. | `project.pbxproj`, `SettingsView.swift`, `AboutView.swift`, `RewardRow.swift`, `KidRewardsView.swift` |
| F-17 | Larger text support: wallet balances, kid stat numbers, empty-state icons, the notification bell and the About fallback icon scale with the user's text size (`@ScaledMetric`, same size as before at the default setting); balances shrink to fit on one line. | `ParentWalletView.swift`, `WalletStepView.swift`, `KidProfileSquareCard.swift`, `KidProfileWideCard.swift`, `ChoresCard.swift`, `RewardsCard.swift`, `KidsCard.swift`, `LeaderboardCard.swift`, `NotificationPrimerView.swift`, `AboutView.swift` |

## 6. What's left

**App Store Connect (owner)**
1. App Privacy label to match `PrivacyInfo.xcprivacy` (name, email, photos, user ID, purchase history, other user content, customer support, device ID; no tracking).
2. Age rating questionnaire and whether to use the Kids category (see P-2).
3. License Agreement: set a custom EULA pointing to the Terms of Use URL.
4. Review notes and a demo account: reviewers must reach a family (for example a parent account with a family, plus an invite code for a kid account). Keep email/password sign-in on until review is done, or give Apple/Google test credentials.
5. Confirm the archived build has `aps-environment = production` (A-1).

**Firebase and Google Cloud console (owner)**
6. Turn off the email/password provider after review, or enable email enumeration protection (S-7).
7. Restrict the iOS API key to bundle `com.rezpointinc.chorequest`; consider App Check (S-6).
8. Once everyone is on 1.0.0, revoke download tokens on existing chore photos (S-5).
9. Keep the old Firebase iOS app registered until builds that use it are retired.

**Backend (owner)**
10. Confirm the server recomputes stars and rejects client-set values (S-3), limits vault reads to the owning kid and parents (S-4), and deletes photos and family data per a retention policy (P-3).

**Device testing (owner)**
11. VoiceOver and the largest accessibility text sizes (X-2); iPad in landscape (A-3).
12. A kid submits a photo; a parent approves and rejects it; check the photo appears in Review and History.

**Legal review**
13. P-2 children's consent and age rating, C-2 no-refund policy under Ontario rules, P-5 cross-border processing disclosure, I-2 merchant logo use.

## 7. Scope & limitations
Backend functions were not available; their behaviour was inferred from black-box probes with a single unprivileged account (no parent/kid-in-family testing, to avoid touching real families). Security rules were tested in the emulator, not against production data. Stripe, Giftbit and APNs flows were not exercised by this review; the owner tested the app on device. Legal items are flagged for professional review, not resolved.
