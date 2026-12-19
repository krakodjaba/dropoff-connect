# P3.4.1 — Lyrebird source-fetch hotfix

## Trigger

The first Windows P3.4 attempt completed the Arti 2.9.0 ARM64 build with `pt-client`. The next step, `git clone` of the official Tor Project Lyrebird `0.10.1` tag, failed with `Recv failure: Connection was reset`. The build therefore stopped before Go compilation.

## Change

- Retry official Git clone up to three times.
- Force Git HTTP/1.1 and cap concurrent HTTP requests for this clone.
- If smart-HTTP still fails, download the official GitLab archive for the exact `0.10.1` tag.
- Allow `LYREBIRD_SOURCE_ARCHIVE` to point to a manually downloaded archive of that exact official tag.
- Extract and require both `go.mod` and `cmd/lyrebird` before invoking Go.
- Keep the existing pinned Go version, verified Go archive SHA-256, NDK clang target flags, PIE build, ELF/AArch64/linker64/16 KiB validation, and source version.
- Do not use GitHub forks, third-party mirrors, or prebuilt binaries.

## Build

```powershell
.\scripts\build-ui.ps1
```

For a manually downloaded official tag ZIP:

```powershell
$env:LYREBIRD_SOURCE_ARCHIVE = 'C:\path\to\lyrebird-0.10.1.zip'
.\scripts\build-ui.ps1
```

The manually supplied ZIP is operator-provided input. Verify that it was downloaded from the Tor Project's official tag archive before using it.

## Verification status

The source checks and static source validation run in the preparation environment. A Windows retry/archive download and full Lyrebird build remain to be confirmed on the user's machine.
