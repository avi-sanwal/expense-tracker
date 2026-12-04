# Optional verified merchant bundle

The signed Android release does not export or package merchant data by default.
To opt in, set the protected `release` environment variable
`MERCHANT_VERIFIED_BUNDLE` to `true`. An unset value or `false` disables it;
other values fail the release. The tagged commit must include the reviewed
public registry at `assets/merchant/public_registry.json` and the built-in
category catalog. No registry is supplied by this workflow.

Configure the release environment secrets `CLOUDFLARE_ACCOUNT_ID`,
`CLOUDFLARE_D1_DATABASE_ID`, and `CLOUDFLARE_D1_READ_TOKEN`. Use a token
with [D1 Read permission](https://developers.cloudflare.com/d1/platform/release-notes/)
scoped to the intended account. The exporter runs before
signing and the workflow stops if its inputs or export are unavailable. The
registry and exported mappings are added to the build copy and selected by
local asset defines. This does not enable live lookup or contribution.
An authoritative empty `[]` is a valid export. Missing or malformed inputs
cause the export to fail.

Review the registry and exported data before enabling a release. This workflow
does not deploy the Worker or change its activation gates.
