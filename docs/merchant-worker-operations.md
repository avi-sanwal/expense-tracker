# Optional merchant write entry

The default Wrangler entry is `src/index.ts` and serves lookup only. The
alternate entry `src/configured_worker.ts` requires an operator to select it
explicitly. In that entry, a missing write configuration or an object containing
only `"enabled": false` leaves the contribution route disabled.

The alternate entry reads these bindings.

| Binding | Expected value |
| --- | --- |
| `DB` | D1 database with the registry, contribution, budget, and suppression migrations applied |
| `MERCHANT_WRITE_CONFIGURATION` | JSON containing `enabled: true`, `builtInCategoryIds`, `policy`, `limits`, and `providerDailyCapacity` |
| `MERCHANT_OAUTH_ISSUER` | The approved Google service account email for the linked Play Integrity project |
| `MERCHANT_OAUTH_PKCS8` | A Worker secret containing the matching unencrypted RSA PKCS#8 PEM, at least 2048 bits |

Use the approved public built-in UUID list for `builtInCategoryIds`. The policy
requires `packageName`, `allowedSignersByVersion`, `maxAgeMillis`, and
`maxFutureSkewMillis`. The limits require explicit `global` and `merchant`
verification budgets. The factory validates the policy and budgets against the
operator-confirmed exclusive provider capacity after headroom.

Provision and rotate the signing key through Worker secrets. The alternate entry
imports it as a non-extractable key and uses it only to sign assertions for the
existing Google OAuth token source. A change to the D1 binding, policy, issuer,
or key replaces the cached entry. Invalid provisioning returns a fixed
unavailable response before quota or provider calls.

Before activation, confirm the selected Cloudflare D1 binding and migrations,
the Play Integrity project and credential flow, the provider reset window and
exclusive capacity, and the configured edge request size and rate limits.
Review Worker observability, Logpush, and WAF payload logging in the deployed
environment. Keep the write route disabled until these checks pass.
