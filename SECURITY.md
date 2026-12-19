# Security Policy

## Reporting a vulnerability

Do not disclose suspected vulnerabilities in public Issues, Discussions or pull-request comments.

The preferred channel is GitHub Private Vulnerability Reporting / Security Advisories for this repository:

https://github.com/krakodjaba/dropoff-connect/security/advisories/new

Private Vulnerability Reporting must be enabled in the repository's **Settings → Security → Code security and analysis**. If the private reporting form is unavailable, open a neutral public Issue without exploit details and request a private contact channel from the maintainer.

## What to include

- affected version and commit;
- device model and Android version;
- minimal reproduction steps;
- expected and actual behavior;
- impact assessment and possible mitigations;
- a minimal proof of concept, if needed to validate the issue.

Before sending diagnostics, remove subscription URLs, UUIDs, passwords, bridge lines, private keys, user IP addresses and other secrets. Do not attach an unreviewed diagnostic archive.

## Scope of interest

In particular:

- VPN/TUN bypass or direct fallback when a required proxy/Tor hop fails;
- DNS, IPv4 or IPv6 leaks;
- Xray, Arti and Lyrebird lifecycle failures;
- exposure of local SOCKS credentials or subscription bearer URLs;
- bypass of per-app routing or Advanced Routing;
- corruption or loss of local profiles during import;
- secret exposure through logs, exports or crash reports;
- native binary substitution or integrity-verification failures.

## Response and disclosure

The maintainer will acknowledge receipt, assess reproducibility, and coordinate remediation and disclosure timing. Do not publicly disclose details before a fix or coordinated public advisory.

DROP//OFF Connect is under active development and has not undergone an independent security audit. The absence of known vulnerabilities is not evidence that the application is vulnerability-free.
