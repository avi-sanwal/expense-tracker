# Expense tracking implementation plan

This is an ordered task breakdown for the target designs in [expense log](expense-log.md), [onboarding and review](onboarding-and-review.md), and [merchant services](merchant-services.md). The proposed category taxonomy is preserved as the documentation-only reference [expense-categories.source.json](expense-categories.source.json). Review it before adopting its values as runtime data.

**Approval boundary.** This file records planned work only. No implementation has begun. Do not run a destructive database reset command as part of planning or implementation. Validate the fresh schema with a new database or test fixture. Any deliberate development-data reset needs its own explicit decision.

## Delivery order

Complete and review each task before starting the next dependent task. The first small PR may contain only the local schema and initialization slice. Complete the rest of the local foundation before starting the onboarding wizard or any merchant network feature.

## Phase 1: Local foundation

### 1. Initialize the first-release schema

Use a fresh SQLite schema for the pre-release model. There are no existing users. V1 does not migrate the legacy development database or import pre-release development backups. Preserve versioned database and backup upgrades for data created by future released versions.

**Status.** Pending.

**Acceptance.** The design records fresh-install validation, no legacy database migration or pre-release backup import in v1, and the versioned upgrade path for future released schemas. Schema validation uses a fresh database or fixture. No reset or deletion is performed by this plan.

**Depends on.** None.

**Focused checks.** Fresh database initialization test verifies the schema version and required tables. Future upgrade tests are added with each released schema transition.

### 2. Validate taxonomy input and settle category UUID contracts

Prepare the v1 seed from the reviewed `docs/designs/expense-categories.source.json` with targeted fixes. Retain its breadth, 10 browse groups and UUIDs for retained categories; the final category count can change. The source JSON remains unchanged. Keep UUIDs stable when names or labels change. Synonyms support search and do not classify transactions. Keep local reporting-label overrides and private custom categories distinct from built-in catalog data.

The source review is complete. It has 100 categories with unique UUIDs and 10 browse groups. Shared synonyms are allowed for search and must show all matches. Treat ATM withdrawals as account movements and keep loan principal out of Expense. Only evidenced loan interest and fees are expenses. Narrow aliases for refundable deposits, family transfers, and investments before adopting them. Treat tax deducted at source (TDS) as a separate component only when evidenced. Runtime seed preparation remains pending.

**Status.** Pending.

**Acceptance.** The approved category contract defines stable UUIDs, built-in versus custom ownership, searchable aliases, and exactly one primary reporting label per built-in category. Invalid or ambiguous source entries are resolved explicitly and are not silently copied into runtime resources.

**Depends on.** Task 1.

**Focused checks.** Planned validator tests cover valid taxonomy, malformed JSON, duplicate or invalid UUIDs, unknown labels, and missing primary labels.

### 3. Define account and instrument identity, including known-suffix import

Define local account IDs, account types, currencies, optional private aliases, and instrument links. Cover bank accounts, debit and credit cards, wallets including Cash, loans, and investments. Persist at most the last four external digits. Never persist or hash a full number. Sanitize narration and retained free text before storage, logging, or backup. Treat suffix as a matching hint, not an identity.

Use existing source parsing where available to extract a source-supplied or source-identified account or card suffix. Arbitrary last four digits in narration, such as a reference number, are not account evidence. Institution and instrument kind may be display metadata. Task 5 wires suffix matching to persisted accounts and applies it to imported entries.

**Status.** Pending.

**Acceptance.** The account contract supports separate same-suffix instruments and optional aliases/types, suffix-only storage, and a Cash account without fabricated instrument data. Supported statement evidence can be parsed without retaining a full external number. Account persistence and matching are completed in task 5.

**Depends on.** Task 1.

**Focused checks.** Account model/repository tests cover account types, same-suffix collisions, Cash, and privacy. Parser tests cover supported, absent, ambiguous, and conflicting suffix evidence.

### 4. Create the fresh local ledger schema and repository

Create the first-release schema for accounts, instruments, observed ledger entries, category UUID references, provenance, source references, duplicate and transfer links, splits, local category/rule data, and reporting-label overrides. Store signed amounts as integer minor units with explicit currency and currency precision. Preserve source date and event time semantics. Keep original observation separate from user decisions about type, category, and account. Add database constraints for IDs, rule slots, and valid references. Use fresh initialization for unreleased development databases. Reserve versioned `onUpgrade` migrations for schemas from released versions.

This task can be the first small PR after task 1-3 decisions are ready. The initial PR may define schema and initialization without implementing later reconciliation, wizard, or network behavior.

**Status.** Pending.

**Acceptance.** A fresh database contains the complete local domain schema and initializes approved built-in categories exactly once. Amounts round-trip without floating-point drift. Invalid IDs, currency precision, and dangling references are rejected. Future released database versions have a clear versioned upgrade seam. There is no compatibility migration for unreleased version 4 data.

**Depends on.** Tasks 1, 2, and 3.

**Focused checks.** Schema initialization and constraint tests, repository round-trip tests for amounts/currency/time/provenance, repeated seed initialization test, and transaction rollback test.

### 5. Route existing local entry points through the new ledger

Adapt direct manual entry, existing CSV/Excel statement preview and import, and existing notification capture to the shared ledger repository. Preserve source and provenance. Statement preview remains non-mutating and commit remains atomic and revalidated. Assign an account when the detected suffix uniquely matches a local account or instrument. A missing suffix or collision asks the user to choose or leave it Unassigned. Institution and type do not disambiguate automatically in v1. Keep existing notification app selection opt-in. Do not introduce the future SMS-history scan in this task. Keep ambiguous expense-versus-transfer treatment in Review. A confirmed expense with an unknown account remains confirmed.

**Status.** Pending.

**Acceptance.** Manual, statement, and existing notification entries share one domain model and retain the source evidence needed for correction. A unique suffix match selects its account, and missing or colliding suffixes offer a choice or Unassigned. A confirmed expense with unknown account remains a confirmed expense and is represented with the appropriate unknown-account state. Supported statement rows with unknown category remain available as Uncategorized. Preview cancellation writes nothing. Notification capture remains distinct from SMS-history distribution and permissions.

**Depends on.** Task 4.

**Focused checks.** Manual repository tests, existing import integrity tests updated for minor units/account evidence, and notification parsing/persistence tests for provenance and uncertain treatment.

### 6. Implement transaction reconciliation as a local service

Implement real reconciliation logic for two separate problems. Same-entry deduplication identifies another observation of the same movement using reliable source references and account context. Transfer matching links two observed legs between accounts using supporting account, amount, currency, timing, and reference evidence. A suffix alone cannot deduplicate transactions or confirm transfers. A duplicate is not a transfer. Never merge two transfer legs or create a missing leg to balance an observation.

When evidence cannot resolve a possible duplicate, keep the candidate in Review and out of totals while the original remains counted according to its status. When one transfer leg is missing, retain the observed movement and show the unresolved link without inventing the other leg. Support user correction and unlinking. Support one-sided uncertainty and undo without losing provenance. Cash withdrawals and wallet loads move value between accounts. Later cash purchases are separate expenses.

**Status.** Pending.

**Acceptance.** Duplicate candidate and transfer-leg relationships have distinct persisted identities and lifecycle operations. The service only links records when evidence supports the match. Unresolved duplicate candidates are withheld while their originals remain counted. Missing transfer legs are not synthesized. Users can correct or unlink a match and undo a one-sided entry.

**Depends on.** Task 5.

**Focused checks.** Service and repository tests cover same-entry duplicate matching, two-leg transfer matching, insufficient/conflicting evidence, one-sided movements, user correction/unlink, and undo. Include examples for card purchases versus card bill transfers and cash withdrawal versus cash purchase.

### 7. Add supported splits, fees, interest, and refund relationships

Represent principal, interest, and fees as explicit components only when source evidence supports the split. Preserve an unresolved payment when reliable component evidence is absent. Link a refund or reversal to the related expense/component only when reliable evidence supports the relationship. Do not infer that cashback or an unlinked credit belongs to a purchase. A card purchase is an expense, a card bill payment is a transfer, and separately evidenced card interest is an expense once. Loan principal is a balance movement. Reliably evidenced loan interest and fees may be expenses.

**Status.** Pending.

**Acceptance.** Split arithmetic follows a documented minor-unit rounding rule. Unknown components remain unknown. Partial refunds retain the original observation and identify the supported reversed component. Unlinked credits remain visible without being attributed to a purchase. Bank fees are expenses only when supported by source evidence.

**Depends on.** Task 6.

**Focused checks.** Split arithmetic/rounding tests, principal-only loan payment, supported interest/fee split, unknown split, partial refund, linked refund, and unlinked cashback tests.

### 8. Integrate category UUIDs and local category controls

Move transaction category references to stable UUIDs while preserving the original observation and transaction-specific correction. Implement the approved built-in category catalog, category search over primary names and synonyms, private custom categories, and local reporting-label overrides. Multiple search matches remain a choice for the user. Synonyms help the user find a category and do not classify transactions. Keep exactly one primary reporting label for each built-in category. Prevent deletion of a category still referenced by entries unless those references are resolved.

**Status.** Pending.

**Acceptance.** Built-in UUIDs remain stable across name and reporting-label changes. Search presents category names when a synonym has multiple matches. Private custom categories and reporting overrides persist locally and remain separate from built-in categories. A referenced category cannot disappear from existing entries.

**Depends on.** Tasks 2 and 4.

**Focused checks.** Category repository tests cover UUID stability, multiple search matches, custom category persistence, reporting overrides, and delete constraints.

### 9. Add the dedicated local MCC mapping resource

Add `assets/rules/mcc_category_map.json` as a separate versioned resource mapping trustworthy source MCCs only to public built-in category UUIDs. Do not infer an MCC from free text. Do not map an MCC to a private category. Load and validate this resource before any live lookup.

**Status.** Pending.

**Acceptance.** Every bundled mapping references a known public built-in category UUID. Duplicate or malformed MCC entries fail validation. Known source MCCs resolve offline. MCC data remains separate from keyword aliases and custom categories.

**Depends on.** Tasks 2 and 4.

**Focused checks.** Resource validation, known and unknown MCC, invalid category UUID, duplicate MCC, and offline-resolution tests.

### 10. Apply deterministic classification precedence

Apply this precedence while keeping a category decision separate from transaction type and account decisions:

1. Transaction-specific user correction.
2. Approved rule for the matching scope, with scoped rules before global rules. User-written and user-verified rules share one approved slot for an exact normalized key and scope. Saving a different rule into an occupied slot requires an explicit one-time replacement decision. Do not create equal-tier runtime tie prompts.
3. Applicable built-in catalog and bundled alias evidence. Conflicting bundled alias matches remain ambiguous for Review.
4. Trustworthy source MCC mapping from task 9.
5. Opted-in live lookup from task 15, after local matching fails. An accepted eligible single-category live record may classify the transaction immediately. Verification is a separate later lifecycle step and is required before release export.
6. A saved unverified model suggestion remains a proposal for Review, not an approved rule.
7. If the item remains unresolved, a model may generate an unverified suggestion for Review. Do not persist that suggestion as an approved rule.

A confirmed expense with an unresolved category remains included under Uncategorized. A category conflict does not change confirmed expense treatment. Keep expense-versus-transfer ambiguity separate and resolve its reporting treatment in Build the one shared reporting aggregation.

**Status.** Pending.

**Acceptance.** Classification is independent of map iteration order. Transaction correction wins over all rules. Scoped approved rules precede global rules. A second approved rule for the same slot requires explicit replacement. Conflicting bundled alias evidence becomes reviewable ambiguity. An accepted eligible live record may classify automatically before verification. Unclear live responses and model suggestions remain proposals. Only verified records enter release exports. Unknown categories do not hide confirmed expenses.

**Depends on.** Tasks 2, 8, and 9.

**Focused checks.** Classifier tests cover each precedence level, scoped/global resolution, explicit rule replacement, alias conflict, stable ordering, unknown-category reporting, and transfer/savings/refund types.

### 11. Build the one shared reporting aggregation

Use one calculation for dashboard, reports, and advisor. Group results by currency and period. Do not sum different currencies without an explicit conversion policy. Exclude unresolved possible-duplicate candidates while retaining their originals according to status. A confirmed expense counts even when account is unknown or category is unresolved. Show unknown category as Uncategorized. Keep entries whose type is ambiguous between expense and transfer visible in Review until resolved. Transfers do not count as spending. Include refunds in the refund period only when reliably linked. Use supported splits to avoid counting card/loan interest or fees twice.

For the v1 Savings & Investments report, calculate net contributions per period and currency separately from spending. Sum confirmed principal moved from the user's other accounts into their own fixed deposit or investment accounts, less evidenced principal returned to their other accounts. Count each movement once when established by linked legs, one source, or user confirmation. Transfers within Savings & Investments net to zero. Exclude interest, gains, and fees. Send unresolved principal splits to Review without guessing. The result may be negative. Expose included movements and flag known exclusions awaiting review. For example, 10,000 in and 3,000 of evidenced principal out gives 7,000.

**Status.** Pending.

**Acceptance.** Every spending view uses the same inclusion and arithmetic logic and exposes the entries behind each total. Confirmed expenses with unknown account/category remain included under the corresponding unknown account state or Uncategorized. The possible-duplicate candidate and an entry with unresolved expense-versus-transfer treatment are withheld from the affected total. Transfers, unresolved links, refunds, and supported splits behave consistently across views. The Savings & Investments report shows net contributions per period and currency, including a negative result when applicable, exposes included movements, and flags known exclusions awaiting review.

**Depends on.** Tasks 6, 7, 8, 9, and 10.

**Focused checks.** Shared aggregation tests cover duplicate candidate plus original, unresolved treatment, unknown account/category confirmed expense, transfer legs, linked/unlinked refund, supported and unsupported split, and multiple currencies. Verify dashboard, report, and advisor use the shared calculation. Check net contributions for linked and one-sided confirmed movements, internal transfers, evidenced principal returns, unresolved splits, excluded interest/gains/fees, negative results, separate periods and currencies, and the 10,000 minus 3,000 example.

### 12. Extend local backup and restore

Reuse the manual unencrypted JSON export for v1 with new versioned content, the existing unencrypted-backup warning, and a user-chosen destination. Defer password protection. Include the local graph needed to reconstruct reports: accounts and instruments with suffix only, observed entries and provenance, links, splits, built-in/custom categories, local reporting overrides, and classification rules. Preview restore, validate IDs and references before applying it, and replace data atomically. Re-establish permissions and consent locally after restore rather than copying them.

**Status.** Pending.

**Acceptance.** A new backup round-trips all approved local identities and relationships without full account/card numbers. Invalid or dangling references reject restore without partially replacing current data. Pre-release development backups are not imported in v1. Future released backup versions have an explicit migration path.

**Depends on.** Tasks 4, 6, 7, 8, 10, and 11.

**Focused checks.** Backup round-trip test for account links, duplicates, transfers, splits, categories, overrides, and rules; invalid-reference test; atomic restore rollback test; sensitive-field sanitization test.

## Phase 2: Onboarding and optional local assistance

### 13. Implement the setup wizard over completed local capabilities

Build the optional Material 3 setup flow described in onboarding-and-review.md after the local foundation is complete. Keep setup usable offline without model download, notification access, SMS access, or cloud access. Preserve existing targets and Skip choices. Persist progress through process death and system settings. Make notification listener status clear and start live capture only when the path is available. Restore remains available early. Permission denial or revocation keeps completed work and offers a manual path.

**Status.** Pending.

**Acceptance.** Users can finish or skip setup offline and record a manual expense without granting access or downloading assistance. Process death, denied/revoked permissions, and interrupted download leave a recovery path without silently enabling capture or discarding confirmed work. A unique suffix match selects its account. Missing or colliding suffixes ask the user to choose or leave it Unassigned. The handoff to the existing notification subscriber reports actual capture availability.

**Depends on.** Tasks 5, 8, 11, and 12.

**Focused checks.** Widget tests cover skip/offline path, account choice, permission denial/revocation, process resume, restore early path, and capture status.

### 14. Add bounded optional SMS history backfill

Treat SMS history backfill as a separate future capability from existing notification capture. Before enabling it, verify `READ_SMS` requirements and distribution-channel policy. If available, show exact date range before scanning, scan the previous calendar month through today once, and reuse the authorized scan for account detection and transaction preview. Parse deterministically first. Apply v1 suffix matching for accounts. Use the already available optional local Qwen only to propose ambiguous transaction matches. Keep the batch on-device. Make retry idempotent and preserve a resumable failure state.

Do not introduce a new distribution gate for an already shipped Qwen feature. Any future change to model availability is a separate product or licensing decision. A cloud classifier is also separate and is not used for the SMS batch.

**Status.** Pending.

**Acceptance.** SMS distribution is not promised until platform and channel eligibility are confirmed. If enabled, users see exact scan dates, messages remain local, the scan is bounded and reused once, Qwen outputs require user confirmation, retries do not duplicate imported entries, and unavailable/denied/interrupted scans preserve a manual or statement path.

**Depends on.** Task 13 and platform/distribution verification for SMS history.

**Focused checks.** Date-range tests, scan-resume test, idempotent retry test, no-network batch test, ambiguous local proposal test, and unavailable-permission path test.

## Phase 3: Optional merchant services

### 15. Add opt-in individual merchant read lookup

Use Cloudflare Workers Free with D1 Free as the selected initial hosted live catalog API and database. This avoids billing setup initially and provides an ongoing $0 tier for expected low traffic. Do not configure an automatic paid upgrade. If a quota is reached, online service may stop until reset while local behavior remains available. Consider a paid tier later only after measuring traffic, CPU, latency, quota exhaustion, and cost and making an explicit decision. Keep the provider comparison in merchant-services.md current. GCP Cloud Run with Firestore has recurring free quotas but requires an active billing relationship, and native Cloud Armor protection needs a load balancer. AWS CloudFront Flat-Rate Free provides an ongoing $0 CloudFront allowance on an AWS Paid billing account, but Lambda and Aurora DSQL can exceed their separate free allowances and bill. The temporary AWS Free account plan is separate. No AWS account is currently in use, so do not create one solely for temporary credits. Lookups read the hosted live database directly so newly accepted records are available immediately. Do not use a static snapshot as the live lookup source. Keep any release bundle as a separate verified-only merchant-record export from task 19.

A feature-specific opt-in enables automatic lookup of one eligible recognized public merchant at a time after local alias and trustworthy MCC matching fail. Do not require a separate consent tap for every lookup. Never trigger lookup from an SMS scan, statement import, or history batch. Send only the public merchant digest ID. Do not send merchant name, VPA, amount, account, suffix, date, notification text, transaction ID, custom category name, or private category UUID. Public lookup returns accepted or currently verified mappings only. A miss or unavailable lookup leaves the local result in place and keeps local Review available.

**Status.** Pending.

**Acceptance.** The implementation uses Cloudflare Workers Free and D1 Free initially. Published limits at plan time are 100,000 Worker requests per day and 10 ms CPU per request, plus 5 million D1 rows read per day, 100,000 rows written per day, 500 MB per D1 database, and 5 GB total Free storage. Link to the [Workers limits](https://developers.cloudflare.com/workers/platform/limits/) and [D1 pricing and quotas](https://developers.cloudflare.com/d1/platform/pricing/) and refresh those values before implementation. The evaluation records expected traffic, operating budget, availability characteristics, database operation counts, positive and negative present-key paths, hot-merchant concurrency, and realistic latency from India using synthetic inputs. A Free quota exhaustion test proves lookup failures fall back locally and do not trigger an automatic paid-plan upgrade. This task does not configure Play Integrity credentials or create hosts, cloud projects, databases, or credentials. Hosting does not add a Google runtime or hosting billing plan. Clients cannot bypass the API to access the selected database. Edge, verification, and write limits are mandatory with local-only fallback. Public recognized identities without mappings return a miss. Unknown or private descriptors cause no request. Newly enrolled aliases are recognized by clients after an app update.

**Depends on.** Tasks 9, 10, 13, and the provider comparison and privacy contract decisions in merchant-services.md.

**Focused checks.** The selected Cloudflare Free prototype exercises hit and miss operation counts, positive and negative outcomes for present keys, hot-merchant concurrency, and end-to-end latency from India using synthetic data. A quota exhaustion test covers Worker request, D1 read/write, and storage-limit behavior and confirms there is no auto-upgrade. Security checks verify API-only D1 access, edge/verification/write limits, and local fallback. Fake transport and API contract tests cover opt-out, one-item request payload, data scrubbing, local-first order, live database reads, newly accepted records, known identities without a mapping, unknown/private identities without network requests, aliases added after an app update, timeout, malformed response, and offline fallback.

### 16. Add separately attested Android community writes

Keep reads and writes separate. Android v1 writes use Play Integrity Standard API per merchant-services.md. Bind the token request hash to action, schema version, request ID, and exact write body. Verify package/signing/version, configured app and device verdicts, `LICENSED` eligibility, freshness, and replay controls on the server. Apply request-size and edge-rate limits before Google verification. Use finite route/global budgets, quota alerts, bounded idempotency, and a kill switch. No sign-in, invite, user profile, stable device ID, or persistent Android install ID is added. Sideload builds retain local features even when Play eligibility rejects optional writes. The free Play entitlement is an eligibility signal, not a paid feature or user identity.

Keep the write flow anonymous. Do not require sign-in, invitations, installation identity, issuer identity, or proof of distinct people. Automatic real-time promotion counts cumulative valid attested reports, deduplicated by request/idempotency identity. Accept a mapping when at least 5 valid, deduplicated reports agree on the unique leading category and that category is at least 75% of all valid, deduplicated reports for the same merchant and scope. There is no age-based consensus window, transaction timestamp, or per-report arrival timestamp for consensus. Both thresholds are inclusive and server-configurable. Boundary examples are 5/6 accepted, 5/7 pending, 4/4 pending, and 6/8 accepted. Apply rate and abuse limits. Reports that have not met both rules remain bounded pending reports. A maintainer correction, suppression, or reset recalculates the configured outcome. A revoked or invalidated result stops serving under task 19. A category result is scoped to its merchant and context and never becomes a brand-level default.

Merchant corrections require a separate explicit action and preview and contain only a recognized public merchant digest and allowlisted built-in category UUID. Do not add a separate challenge endpoint. Once the configured valid same-category report count and agreement rule are met, mark the record accepted immediately so live lookups can use it. Accepted means available in the hosted live service, not verified for app release. Keep the later verification step and release export separate.

**Status.** Pending.

**Acceptance.** No identity or distinct-person proof is required. Valid attested reports are counted cumulatively by merchant/category and deduplicated by request/idempotency identity. Acceptance requires at least 5 reports for the unique leading category and a share of at least 75% among all cumulative valid, deduplicated reports for the same merchant and scope. There is no age-based consensus window, transaction timestamp, or per-report arrival timestamp required for consensus. Both server-configurable thresholds are inclusive. Confirm the boundary cases 5/6 accepted, 5/7 pending, 4/4 pending, and 6/8 accepted. Rate and abuse limits apply. Clearing bounded exact-retry receipts must not alter cumulative tallies, and individual report history must not be implied once a receipt is cleared. Reports outside either rule remain bounded and pending for review or independent operator verification. Maintainer correction, suppression, or reset is an explicit non-time-based action. One merchant/context has one committed visible result per revision, never a brand-level default. Revocation stops serving the result. Local app features continue when optional writes are unavailable. Verify the Worker can call Google's `decodeIntegrityToken` endpoint over HTTPS with OAuth scoped to `playintegrity` in the linked Play Integrity project. Google decrypts the token and returns the verdict for the Worker to validate before writes. Test the chosen server credential flow, including OAuth token refresh and cached-token paths, JWT signing CPU, end-to-end latency, API access, and any billing prerequisite. Prefer a supported keyless credential path if available. If a service-account signing key is chosen, keep it only as a Worker secret and rotate it.

**Depends on.** Task 15 and the service, signing, verdict, quota, and retention decisions in merchant-services.md.

**Focused checks.** Contract tests cover hash binding, missing/mismatched attestation, stale/replayed token, package and verdict rejection, read-consent isolation, bounded anonymous pending reports, independent operator verification, the inclusive 5-report and 75% cumulative thresholds including 5/6 accepted, 5/7 pending, 4/4 pending, and 6/8 accepted, request/idempotency deduplication without identity claims, receipt cleanup without tally changes or implied history reconstruction, maintainer correction/suppression/reset, rate and quota rejection, merchant/context scope with no brand-level default, one visible committed result per revision, revocation, and local fallback.

### 17. Keep generic category suggestions as private product feedback

Deferred beyond the v1 initial hosted merchant release. This task is not a launch dependency. If revisited later, a user can create a private category locally without network access. Any optional suggestion service must let the user edit a generic label, preview the exact feedback payload, and consent to submit it for private moderation. Never prefill the private label or send a private category UUID or derived hash. Apply size/character bounds, rate limits, expiry, and short documented retention. Generic category suggestions remain private product feedback. Do not accept them into the live merchant catalog, publish them, or include them in merchant-record release exports. Existing category-correction telemetry will be revisited separately and is not specified by this task.

**Status.** Deferred.

**Acceptance.** This task does not block the v1 initial hosted merchant release. Local categories remain usable without a network connection. If the task is resumed later, no label is sent automatically, every submission has separate consent and an exact payload preview, only user-entered generic text and an allowed public group are sent, and private labels, IDs, and transaction details remain local. Suggestions go only to private moderation and product feedback. Agreement between contributors does not accept or publish a suggestion. Suggestions never enter the live merchant lookup catalog or merchant-record release export.

**Depends on.** Tasks 2, 8, 12, and 16, plus label policy and retention decisions in merchant-services.md.

**Focused checks.** Request tests prove no default transmission, editing before send, private identifier exclusion, size validation, local-only behavior without service availability, and exclusion of suggestions from the live merchant catalog and verified merchant-record exports.

### 18. Defer iOS App Attest writes for a privacy decision

Do not enable iOS community writes until a separate decision approves storing a per-app-instance App Attest key ID and public key, assertion/counter verification, server challenge, retention, and reset behavior. The key is persistent app-instance state even though it is not an Apple ID or hardware device ID. Local use and optional read-only lookup may remain available.

**Status.** Pending decision.

**Acceptance.** No iOS write or App Attest key storage is implemented until the privacy and server-validation decision is recorded. Local use does not depend on the decision.

**Depends on.** Separate privacy and security decision after Android write contract review.

**Focused checks.** If later approved, add platform contract tests for key lifecycle, assertion/counter validation, challenge binding, and local-only fallback.

### 19. Verify accepted contributions and export verified records only

For v1, an authorized maintainer independently checks public evidence for an accepted merchant mapping and records approval against its exact immutable merchant, category, scope/context, and revision using a small admin command. Do not build a dashboard. Keep accepted-but-unverified merchant records available in real-time lookups while verification is pending, but exclude them from release bundles. The release build automatically exports verified merchant records only. As a mid-term goal, add automated checks against independent evidence for clear cases. Ambiguous cases remain with maintainer review. This automation is not a launch dependency. Revocation stops a record from live lookup immediately and excludes it from future exports. Do not rewrite historical records or signed releases. Generic category suggestions from task 17 remain private feedback and are outside this pipeline and export.

If automatic promotion is disabled, a maintainer may independently verify a pending mapping using public evidence and record it as independently verified, not as consensus.

**Status.** Pending.

**Acceptance.** V1 maintainer verification checks public evidence and records approval for the exact immutable merchant, category, scope/context, and mapping revision through a small admin command without a dashboard. Automated verified-only merchant export runs as part of the release build. Accepted mappings remain available to live lookup before verification, and no manual approval is required for live availability. Revocation immediately stops live lookup and excludes the record from future exports without rewriting history or signed releases. Generic category suggestions are excluded from the live merchant catalog and release export. Mid-term automated checks may verify clear cases against independent evidence. Ambiguous cases remain for maintainer review, and automation is not a launch dependency. This task defines the workflow and export contract only. It does not create or sign a release.

**Depends on.** Tasks 15 and 16 for merchant records.

**Focused checks.** Workflow checks cover public-evidence maintainer approval through the admin command, exact revision binding under concurrent updates, accepted live visibility before verification, verified-only release-build export, exclusion of accepted-but-unverified records and generic suggestions from exports, immediate revocation from live lookup and future export, and preservation of historical records and signed releases. Mid-term automated checks, if added, must verify clear cases against independent evidence and route ambiguous cases to maintainers.

## Release-readiness checklist

- Fresh install creates the approved schema and categories. Current unreleased data is not compatibility-migrated.
- Account matching uses a unique detected suffix and suffix-only storage. Missing or colliding suffixes offer a choice or Unassigned.
- Existing local entry paths share the ledger model and preserve source evidence.
- Same-entry duplicate review and two-leg transfer reconciliation remain distinct. No missing transfer leg is fabricated.
- Principal, fee, interest, and refund relationships require supporting evidence.
- Classification follows the documented precedence and does not hide confirmed expenses with unknown accounts or categories.
- Dashboard, reports, and advisor use one shared aggregation. Different currencies are not summed without an explicit policy.
- Backup/restore preserves local identities, links, splits, and category/reporting state atomically.
- The wizard and optional SMS backfill remain separate from existing notification capture.
- Merchant reads and Android writes have separate consent and permissions. iOS writes remain deferred pending privacy decision.
