# Changelog

## 0.4.0-p4.3.0-runtime-recovery — candidate

Latest verification: [Android CI run #38 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50529354527). Unit tests, Debug APK build, native integrity and artifact upload passed. Debug artifact: `dropoff-mobile-debug-38`. Physical-device acceptance and gateway packet capture remain pending. This is not a production release.

- Fixed share-link import model: standalone local profile instead of clearing the subscription list.
- Added node merging, duplicate outbound deduplication and tag-conflict resolution.
- New HTTPS subscriptions should no longer switch the active profile unnecessarily.
- Legacy standalone nodes migrate to a local group when a subscription is added.
- Successful rollback after startup failure publishes DISCONNECTED to permit retry.
- Added emergency runtime reset by holding the main button for five seconds.
- Removed hard-coded ADB IP/port from CI diagnostics; target is discovered dynamically or via DROP_OFF_ADB_DEVICE.
- Disabled automatic Debug APK publication to GitHub Releases until production signing is configured.
- Fixed Hysteria2/Hysteria outbound endpoint extraction from settings.servers arrays; added unit tests for both forms.

## 0.4.0-p4.2.0-ui-polish

- Typography, action and popup-control polish.
- Light/Dark themes and accent presets.
- Per-node Fingerprint / Fragment / Mux and improved Observatory recovery visibility.
- Clearer settings and routing editor.

## 0.4.0-p4.1.0-smart-friendly

- Contextual connection parameters on node cards.
- Node search and progressive disclosure of settings.
- Clearer Observatory and Smart Select states.

## 0.4.0-p4.0.0-connection-recovery

- Adaptive TLS/REALITY parameter recovery.
- Improved connection cards and per-node diagnostics.
- Expanded Xray routing matchers and visual rule builder.
