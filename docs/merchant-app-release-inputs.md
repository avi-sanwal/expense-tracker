# Merchant release inputs

A build that ships local merchant classifications supplies two reviewed JSON
artifacts to the app composition seam.

- The curated registry uses the same versioned input as the Worker registry
  validator. Its entries contain the public merchant ID, category mode, and
  public aliases with their provenance.
- The verified mapping artifact is the array returned by the operator export.
  Use the `mappings` property from the operator result as the asset contents.
  Each row has `merchantId`, `digest`, `scope`, `categoryId`, and `revision`.

The build must package both reviewed files and supply their asset paths as
`EXPENSE_MERCHANT_REGISTRY_ASSET` and
`EXPENSE_MERCHANT_VERIFIED_MAPPINGS_ASSET`. App startup reads no optional
merchant assets unless both paths are present. Local classification remains
available regardless of the remote feature flags.
There is no default bundled registry or network origin.

A build can opt into remote availability with `EXPENSE_MERCHANT_ORIGIN` and
the independent `EXPENSE_MERCHANT_LOOKUP` and `EXPENSE_MERCHANT_SHARING`
build flags. Both flags default to false. The origin must be a bare HTTPS
origin, and sharing also requires an injected attestation provider.
The Android startup adapter prepares that provider only when
`EXPENSE_MERCHANT_PLAY_PROJECT` contains the approved Play Integrity project
number. Live lookup also requires the validated offline MCC map.
Remote transaction actions require a separately reviewed, comma-separated
list of nonsensitive public merchant IDs in `EXPENSE_MERCHANT_NETWORK_IDS`.
Registry membership alone does not enable network use.
Availability is separate from each saved user choice and from the explicit
confirmation for each contribution. Assembly does not request a token or make
a network call.

If configured assets or requested remote features are unavailable, startup
records a fixed on-device warning without asset paths, origins, or errors.
The default build has no merchant configuration and emits no warning.
