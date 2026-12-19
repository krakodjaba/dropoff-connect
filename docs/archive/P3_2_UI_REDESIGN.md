# DROP//OFF Mobile P3.2 — UI redesign

## Scope

P3.2 is a presentation and information-architecture update on top of P3.1.1. It does not change VPN lifecycle, TUN, Xray, Arti, subscription parsing, secure storage, connectivity probing, or local security policy.

## Design principles

- Minimal, functional, dark-first interface with graphite surfaces, restrained cyan and acid-green accents.
- Four primary destinations: Home, Observatory, Connections, More.
- Home prioritizes connection state, current route, live traffic, and subscription/account metadata.
- Connections separates subscription profiles from their node configurations and keeps secondary profile actions behind a compact disclosure.
- More is a hub for infrequent features: per-app routing/DNS, Chain Studio, diagnostics, and Guard/privacy.
- One screen has one primary task; secondary actions are visually quieter.

## Observatory status

This build exposes the existing manual single-node `libXray pingBatch` probe in Observatory. It remains available only while VPN is stopped, as required by the existing ViewModel. It is not a continuous probe, batch node test, or automatic selector.

Smart Select is shown as an explicitly inactive product direction. No synthetic measurements, candidate rankings, Jitter, packet-loss, stability, or egress-history data are fabricated.

Future Observatory implementation must add its own measurement model and persistence before displaying those metrics. The intended selection policy is multi-signal (RTT, Jitter, successful probe ratio, availability history) with hysteresis and failover; no such engine is claimed as implemented by P3.2.

## Navigation mapping

| Primary destination | Existing screens / content |
|---|---|
| Home | VPN state, active route, live traffic, subscription metadata |
| Observatory | Existing selected-node manual probe; Smart Select inactive preview |
| Connections | Subscription groups, imported nodes, QR export, profile refresh/edit/share/delete |
| More | Per-app routing and DNS, Chain Studio, diagnostics/event journal, Guard and Panic Wipe |

## Version

- `versionCode`: 9
- `versionName`: `0.4.0-p3.2-ui`

## Validation boundaries

A source-level static audit is not an Android build. Gradle/JUnit and APK assembly must be run on the Windows Android SDK environment. Physical-device checks remain required for Compose navigation, dialogs, VPN state display, import flows, and existing security/connection workflows.
