# P3.4.2 — RoutingScreen UriHandler scope fix

## Trigger

The user-side P3.4.1 build successfully compiled Arti 2.9.0 with `pt-client` for Android ARM64 and built Lyrebird 0.10.1 for Android/arm64. The Go helper was packaged as `liblyrebird.so` (SHA-256 `eec00c5d7884ea0657a5a3a83d5001b9fcf9e311d624eba9fecba41086ad506e`). Gradle then stopped at Kotlin compilation:

```text
DropOffApp.kt:1238:48 Unresolved reference: uriHandler
```

## Root cause and fix

`RoutingScreen()` contains the BridgeDB link button and calls `uriHandler.openUri(...)`, but `uriHandler` was only declared in other composables (`DropOffApp()` and `HomeScreen()`). Compose local variables are scoped to their composable function. P3.4.2 adds `val uriHandler = LocalUriHandler.current` inside `RoutingScreen()`; no UI behavior or network/runtime code is changed.

## Version

- `versionName`: `0.4.0-p3.4.2-uri-handler-fix`
- `versionCode`: `14`

## Validation status

- Source-level scope assertion added to `scripts/static_check.py`.
- Static checks and archive integrity are run during source packaging.
- Full Android Gradle/JUnit/APK build must be confirmed on the Windows Android SDK/NDK environment.
- Existing native artifacts in the user's working directory should be preserved when applying the P3.4.2 overlay ZIP.
