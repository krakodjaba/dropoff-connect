[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Push-Location $Root
try {
    $required = @('DROP_OFF_KEYSTORE', 'DROP_OFF_KEYSTORE_PASSWORD', 'DROP_OFF_KEY_ALIAS', 'DROP_OFF_KEY_PASSWORD')
    foreach ($name in $required) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
            throw "Missing release-signing environment variable: $name"
        }
    }
    if (-not (Test-Path $env:DROP_OFF_KEYSTORE)) { throw 'DROP_OFF_KEYSTORE file does not exist.' }

    $arti = Join-Path $Root 'app\src\main\jniLibs\arm64-v8a\libarti.so'
    $lyrebird = Join-Path $Root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so'
    if (-not (Test-Path $arti) -or -not (Test-Path $lyrebird)) {
        throw 'Arti / Lyrebird runtime is incomplete. The checked-in ARM64 binaries must be present.'
    }

    # The Gradle preBuild gate verifies the checked-in binaries against pinned
    # Git SHA-256 object IDs. The APK verification task checks the packaged
    # entries against the same IDs; ignored .build metadata is not required.

    $gradlew = Join-Path $Root 'gradlew.bat'
    & $gradlew ':app:testDebugUnitTest' '--rerun-tasks' '--console=plain'
    if ($LASTEXITCODE -ne 0) { throw 'JUnit unit tests failed; release build blocked.' }

    $testDir = Join-Path $Root 'app\build\test-results\testDebugUnitTest'
    $xmlFiles = @(Get-ChildItem $testDir -Filter '*.xml' -ErrorAction SilentlyContinue)
    if ($xmlFiles.Count -eq 0) { throw 'JUnit XML reports were not generated; release build blocked.' }
    $tests = 0; $failures = 0; $errors = 0
    foreach ($file in $xmlFiles) {
        [xml]$xml = Get-Content $file.FullName
        foreach ($suite in $xml.SelectNodes('//testsuite')) {
            $tests += [int]$suite.tests
            $failures += [int]$suite.failures
            $errors += [int]$suite.errors
        }
    }
    if ($tests -lt 1 -or $failures -ne 0 -or $errors -ne 0) {
        throw "JUnit gate failed: tests=$tests failures=$failures errors=$errors"
    }
    Write-Host "JUnit gate passed: $tests tests, 0 failures, 0 errors" -ForegroundColor Green

    & $gradlew ':app:verifyReleaseApkNativeIntegrity' '--console=plain'
    if ($LASTEXITCODE -ne 0) { throw 'Release APK build/native integrity verification failed.' }

    $apk = Join-Path $Root 'app\build\outputs\apk\release\app-release.apk'
    if (-not (Test-Path $apk)) { throw 'Release APK was not generated.' }

    $sdk = $env:ANDROID_HOME
    if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
    if (-not $sdk) { $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $buildToolsRoot = Join-Path $sdk 'build-tools'
    $buildTools = Get-ChildItem $buildToolsRoot -Directory | Sort-Object { [version]($_.Name -replace '-.*
    if (-not $buildTools) { throw 'Android SDK Build Tools not found.' }
    $apksigner = Join-Path $buildTools.FullName 'apksigner.bat'
    if (-not (Test-Path $apksigner)) { throw "apksigner not found: $apksigner" }
    & $apksigner verify --verbose --print-certs $apk
    if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed.' }

    $hash = (Get-FileHash $apk -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -NoNewline -Encoding ascii -Path "$apk.sha256" -Value "$hash  app-release.apk"
    Write-Host "Release APK: $apk" -ForegroundColor Green
    Write-Host "SHA-256: $hash"
} finally {
    Pop-Location
}
, '') } -Descending | Select-Object -First 1
    if (-not $buildTools) { throw 'Android SDK Build Tools not found.' }
    $apksigner = Join-Path $buildTools.FullName 'apksigner.bat'
    if (-not (Test-Path $apksigner)) { throw "apksigner not found: $apksigner" }
    & $apksigner verify --verbose --print-certs $apk
    if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed.' }

    $hash = (Get-FileHash $apk -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -NoNewline -Encoding ascii -Path "$apk.sha256" -Value "$hash  app-release.apk"
    Write-Host "Release APK: $apk" -ForegroundColor Green
    Write-Host "SHA-256: $hash"
} finally {
    Pop-Location
}
