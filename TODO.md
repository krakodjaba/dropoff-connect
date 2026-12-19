# DROP//OFF Connect — engineering roadmap

Updated: 19 December 2026. Statuses distinguish implemented source behavior from checks that still require a physical device or an actual production release.

## Current baseline

- Repository: \`krakodjaba/dropoff-connect\`.
- Main baseline: P4.3.0 Runtime Recovery candidate.
- Android application ID: \`digital.dropoff.mobile\`.
- versionName: \`0.4.0-p4.3.0-runtime-recovery\`.
- versionCode: \`20\`.
- Latest main CI: [run #50527304454 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454), commit \`e27c8abe32b3d3af756f85fbcaae92e1b1dd76b0\`.
- PR release-tooling validation: [run #50526266367 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367).
- Protected \`v*\` tag ruleset: active.
- Production-signed GitHub Release: not yet published.
- Physical-device acceptance and gateway packet capture: pending.

## P0 — runtime recovery and import integrity

Implemented in the current source candidate:

- [x] Separate local share-link profile.
- [x] Merge imported share links without deleting unrelated subscription groups.
- [x] Deduplicate exact nodes and resolve outbound tag collisions.
- [x] Keep selected profile stable when adding a new HTTPS subscription.
- [x] Update an existing subscription group only after successful fetch and parse.
- [x] Preserve existing nodes after failed subscription refresh.
- [x] Hysteria2 endpoint extraction from \`settings.servers\`.
- [x] Runtime stop coordination for Xray and Arti.
- [x] Bounded emergency recovery path for stuck runtime shutdown.
- [x] Unit tests, Debug APK build and native integrity checks pass in main CI.

Device acceptance still required:

- [ ] Tor startup failure → recovery → Observatory → reconnect without app restart.
- [ ] Hold-to-reset behavior in DISCONNECTED, STARTING, CONNECTED and ERROR states.
- [ ] Re-import VLESS and Hysteria2 links; confirm existing nodes remain.
- [ ] Add a new HTTPS subscription while another profile is active; confirm no implicit profile switch.
- [ ] Refresh subscription with HTTP and parse failures; confirm old nodes remain.
- [ ] Upgrade from the previous installed version without clearing app data.

## P1 — network acceptance and fail-closed behavior

- [ ] Packet capture at an external gateway for VLESS without Tor, Tor Direct, Proxy → Tor and Tor → Proxy.
- [ ] IPv4 and IPv6 behavior.
- [ ] UDP/TCP DNS, DoH and resolver fallback behavior.
- [ ] Wi-Fi ↔ cellular handover and underlay loss.
- [ ] Kill Arti and Lyrebird; inject Xray stop failure and TUN close failure.
- [ ] Confirm mandatory-hop failure never falls back to direct egress.
- [ ] Test Vanilla Bridge, obfs4, Snowflake and WebTunnel on physical devices and multiple networks.
- [ ] Record device model, Android version, APK SHA-256, topology, PCAP and redacted runtime logs.

## P2 — security and maintainability

- [ ] Expand ViewModel tests for profile import, refresh and startup rollback.
- [ ] Add integration coverage for Arti child lifecycle and Lyrebird helper cleanup.
- [ ] Test local Arti SOCKS listener exposure from another app on the same device.
- [ ] Remove reserve-then-release port allocation TOCTOU window or document residual risk.
- [ ] Review all log and diagnostic export paths using test profiles containing secrets.
- [ ] Validate Android 9–17 compatibility, OEM battery policies and VPN coexistence.
- [ ] Review privacy disclosures against observed network requests and actual local data retention.

## P3 — public release readiness

- [x] Public repository and contribution/security documentation.
- [x] Apache-2.0 for eligible first-party source files; third-party license boundaries documented.
- [x] Main-branch CI builds Debug APK and verifies native payload integrity.
- [x] PR validation runs on GitHub-hosted infrastructure, not the persistent maintainer runner.
- [x] Protected \`v*\` tag ruleset is active.
- [x] Tag-triggered production Release workflow builds, signs and verifies APK before publication.
- [x] SBOM generation and transitive license-inventory gates removed from default CI/release.
- [ ] Confirm production environment secrets and signing key backup availability before first release.
- [ ] Run first production-signed Release build and verify signer fingerprint.
- [ ] Install the signed APK and verify in-place update over an existing installation signed by the same key.
- [ ] Complete device acceptance and gateway packet capture.
- [ ] Publish a privacy notice based on tested behavior.
- [ ] Prepare user-facing changelog and release notes.

## Release policy

Do not create a \`v*\` tag until P1 network acceptance and publication checks are complete. A successful CI run proves that configured automated checks passed; it does not prove Tor transports work on a physical device, traffic cannot leak, or production signing secrets are usable.
