# Publication readiness checklist

This checklist separates repository/CI readiness from approval to distribute a production APK.

## Repository and engineering

- [x] Public repository \`krakodjaba/dropoff-connect\` uses \`main\` as default branch.
- [x] README, architecture, contribution and security documentation are present.
- [x] Apache-2.0 is present for eligible first-party files; third-party boundaries are documented.
- [x] CI on pushes to \`main\` runs on the dedicated Windows x64 runner.
- [x] PR validation runs on GitHub-hosted Ubuntu, not the persistent maintainer runner.
- [x] Main CI verifies unit tests, Debug APK assembly and native payload integrity.
- [x] Latest verified main CI is green: [#50527304454](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454).
- [x] PR release-tooling validation is green: [#50526266367](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367).
- [x] Active tag ruleset protects \`refs/tags/v*\` against deletion, updates and non-fast-forward changes.
- [x] Tag-triggered production release workflow is present.
- [ ] Configure/verify branch protection and required status checks for \`main\`; the connector cannot read the branch-protection endpoint.
- [ ] Confirm production environment restrictions and availability of all five signing secrets in repository Settings.

## Signing and release pipeline

- [x] Gradle Release packaging fails closed without production signing credentials.
- [x] Production PKCS12 signing bootstrap script exists.
- [x] Release workflow materializes keystore in runner temp and removes it after the job.
- [x] Release workflow verifies APK signature and pins signer certificate SHA-256.
- [x] Release workflow checks tag protection, exact main commit and versionName equality.
- [x] Release workflow prepares APK, checksums, manifest, source archive and notices/source-delivery material.
- [ ] Confirm two encrypted offline backups of the permanent keystore and its password.
- [ ] Execute the first production-signed Release build and verify resulting signer fingerprint.
- [ ] Install the production-signed APK and verify in-place update over the previous installation.
- [ ] Prepare and approve changelog/release notes for the first public APK.

Do not rerun the signing bootstrap against a new directory if the permanent signing identity already exists. A newly generated key is a different Android signing identity.

## Device and network acceptance

- [ ] Install on a physical Android device and verify fresh install.
- [ ] Verify upgrade without clearing app data.
- [ ] VLESS/Hysteria2 without Tor.
- [ ] Tor Direct.
- [ ] Proxy → Tor.
- [ ] Tor → Proxy.
- [ ] Vanilla Bridge, obfs4, Snowflake and WebTunnel.
- [ ] IPv4/IPv6 and DNS behavior.
- [ ] Wi-Fi/cellular handover and loss of underlay.
- [ ] Fail-closed behavior under Arti/Lyrebird/Xray/TUN failures.
- [ ] Gateway packet capture for each critical topology.
- [ ] Review exported logs and diagnostics for secret leakage.
- [ ] Publish a privacy notice based on observed behavior.

## License and source delivery

- [x] Root LICENSE and known third-party notices are retained.
- [x] Pinned Xray-core source archive preparation is part of the release workflow.
- [x] SBOM generation and transitive license-inventory gates are removed from default CI/release.
- [x] Documentation explicitly avoids claiming a complete SBOM or full license audit.
- [ ] Recheck applicable license notices and pinned Xray-core source commit when bundled runtime components change.

## Release decision

A green CI run is not sufficient to authorize a public APK release. Production publication remains blocked until device acceptance, gateway packet capture, signing verification, offline key backup and privacy review are complete.
