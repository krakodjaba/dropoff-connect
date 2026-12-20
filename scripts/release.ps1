[CmdletBinding()]
param(
    [switch]$MultiAbi
)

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

    $abis = if ($MultiAbi) { @('arm64-v8a', 'armeabi-v7a', 'x86', 'x86_64') } else { @('arm64-v8a') }
    foreach ($abi in $abis) {
        foreach ($name in @('libarti.so', 'liblyrebird.so')) {
            $native = Join-Path (Join-Path $Root 'app\src\main\jniLibs') (Join-Path $abi $name)
            if (-not (Test-Path -LiteralPath $native)) { throw "Native runtime missing: $abi/$name" }
        }
        if ($MultiAbi -and -not (Test-Path (Join-Path (Join-Path $Root '.build\native') (Join-Path $abi 'SHA256SUMS.txt')))) {
            throw "Native runtime checksum manifest missing for ABI $abi."
        }
    }

    $gradlew = Join-Path $Root 'gradlew.bat'
    $testGradleArgs = @(':app:testDebugUnitTest', '--rerun-tasks', '--console=plain')
    if ($MultiAbi) { $testGradleArgs += '-Pdropoff.multiAbi=true' }
    & $gradlew @testGradleArgs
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

    $gradleArgs = @(':app:verifyReleaseApkNativeIntegrity', '--console=plain')
    if ($MultiAbi) { $gradleArgs += '-Pdropoff.multiAbi=true' }
    & $gradlew @gradleArgs
    if ($LASTEXITCODE -ne 0) { throw 'Release APK build/native integrity verification failed.' }

    $apkDir = Join-Path $Root 'app\build\outputs\apk\release'
    $apks = @(Get-ChildItem -LiteralPath $apkDir -Filter '*.apk' -File | Sort-Object Name)
    $expectedApkCount = if ($MultiAbi) { 5 } else { 1 }
    if ($apks.Count -ne $expectedApkCount) { throw "Expected $expectedApkCount Release APK(s), found $($apks.Count)." }

    $sdk = $env:ANDROID_HOME
    if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
    if (-not $sdk) { $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $buildToolsRoot = Join-Path $sdk 'build-tools'
    $buildTools = Get-ChildItem $buildToolsRoot -Directory | Sort-Object { [version]($_.Name -replace '-.*$', '') } -Descending | Select-Object -First 1
    if (-not $buildTools) { throw 'Android SDK Build Tools not found.' }
    $apksigner = Join-Path $buildTools.FullName 'apksigner.bat'
    if (-not (Test-Path $apksigner)) { throw "apksigner not found: $apksigner" }
    foreach ($apk in $apks) {
        & $apksigner verify --verbose --print-certs $apk.FullName
        if ($LASTEXITCODE -ne 0) { throw "APK signature verification failed: $($apk.Name)" }
        $hash = (Get-FileHash $apk.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-Content -NoNewline -Encoding ascii -Path "$($apk.FullName).sha256" -Value "$hash  $($apk.Name)"
        Write-Host "Release APK: $($apk.FullName)" -ForegroundColor Green
        Write-Host "SHA-256: $hash"
    }
} finally {
    Pop-Location
}
