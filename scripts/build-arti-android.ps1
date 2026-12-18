[CmdletBinding()]
param(
    [string]$NdkPath = ""
)

$ErrorActionPreference = 'Stop'
$ArtiVersion = '2.9.0'
$Target = 'aarch64-linux-android'
$NativeDir = Join-Path $PSScriptRoot '..\app\src\main\jniLibs\arm64-v8a'
$TempRoot = Join-Path $PSScriptRoot '..\.build\arti-android'

function Require-Command([string]$Name) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required tool '$Name' was not found in PATH."
    }
}

Require-Command 'rustup'
Require-Command 'cargo'

if (-not $NdkPath) {
    $NdkPath = $env:ANDROID_NDK_HOME
}
if (-not $NdkPath) {
    $NdkPath = $env:ANDROID_NDK_ROOT
}
if (-not $NdkPath -and $env:ANDROID_HOME) {
    $ndkRoot = Join-Path $env:ANDROID_HOME 'ndk'
    if (Test-Path $ndkRoot) {
        $candidate = Get-ChildItem $ndkRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
        if ($candidate) { $NdkPath = $candidate.FullName }
    }
}
if (-not $NdkPath -or -not (Test-Path $NdkPath)) {
    throw 'Android NDK not found. Install NDK 28+ in Android Studio > SDK Manager > SDK Tools, then set ANDROID_NDK_HOME.'
}

$prebuiltRoot = Join-Path $NdkPath 'toolchains\llvm\prebuilt'
$prebuilt = Get-ChildItem $prebuiltRoot -Directory | Where-Object { $_.Name -match 'windows-x86_64' } | Select-Object -First 1
if (-not $prebuilt) { throw "Windows NDK toolchain was not found under $prebuiltRoot" }
$bin = Join-Path $prebuilt.FullName 'bin'
$linker = Join-Path $bin 'clang.exe'
if (-not (Test-Path $linker)) { throw "Android NDK clang.exe was not found: $linker" }
$targetFlag = '--target=aarch64-linux-android28'
$llvmAr = Join-Path $bin 'llvm-ar.exe'
$readelf = Join-Path $bin 'llvm-readelf.exe'
if (-not (Test-Path $llvmAr) -or -not (Test-Path $readelf)) { throw 'NDK llvm-ar / llvm-readelf tools are missing.' }

Write-Host "Building Arti $ArtiVersion for $Target" -ForegroundColor Cyan
Write-Host "NDK: $NdkPath"
Write-Host "Linker: $linker"

rustup target add $Target
if ($LASTEXITCODE -ne 0) { throw 'rustup target installation failed' }

$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = $linker
$env:CC_aarch64_linux_android = $linker
$env:CXX_aarch64_linux_android = $linker
$env:CFLAGS_aarch64_linux_android = $targetFlag
$env:CXXFLAGS_aarch64_linux_android = $targetFlag
$env:AR_aarch64_linux_android = $llvmAr
# Invoke clang.exe directly: NDK .cmd wrappers route large linker commands
# through cmd.exe and can hit its 8191-character command-line limit.
$maxPageFlags = "-C link-arg=$targetFlag -C link-arg=-Wl,-z,max-page-size=16384"
$env:RUSTFLAGS = if ($env:RUSTFLAGS) { "$($env:RUSTFLAGS) $maxPageFlags" } else { $maxPageFlags }

New-Item -ItemType Directory -Force -Path $TempRoot | Out-Null
$installRoot = Join-Path $TempRoot 'install'
New-Item -ItemType Directory -Force -Path $installRoot | Out-Null

# CLI process is intentionally used as a child process: Arti does not currently
# publish a stable Android FFI. This is a pinned crates.io release, not user code.
$cargoArgs = @(
    'install', 'arti',
    '--version', $ArtiVersion,
    '--locked',
    '--target', $Target,
    '--root', $installRoot,
    '--force',
    '--no-default-features',
    '--features', 'tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite'
)
& cargo @cargoArgs
if ($LASTEXITCODE -ne 0) { throw "Cargo failed to build Arti $ArtiVersion for Android (exit $LASTEXITCODE)." }

# Export the exact feature-resolved Cargo graph used for the Android target.
# This is required for native license/SBOM review, including optional LGPL crates.
$cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }
$registrySource = Join-Path $cargoHome 'registry\src'
$artiSource = if (Test-Path $registrySource) {
    Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$ArtiVersion" -ErrorAction SilentlyContinue | Select-Object -First 1
} else { $null }
$cargoMetadataPath = Join-Path $TempRoot 'arti-cargo-metadata.json'
$cargoMetadataStatus = 'missing'
if ($artiSource -and (Test-Path (Join-Path $artiSource.FullName 'Cargo.toml'))) {
    $metadataArgs = @(
        'metadata', '--format-version', '1', '--locked',
        '--manifest-path', (Join-Path $artiSource.FullName 'Cargo.toml'),
        '--no-default-features',
        '--features', 'tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite',
        '--filter-platform', $Target
    )
    try {
        & cargo @metadataArgs 2>$null | Set-Content -Path $cargoMetadataPath -Encoding UTF8
        if ($LASTEXITCODE -eq 0 -and (Test-Path $cargoMetadataPath)) {
            $metadataCheck = Get-Content -LiteralPath $cargoMetadataPath -Raw | ConvertFrom-Json
            $cargoMetadataStatus = 'captured'
            $packageCount = @($metadataCheck.packages).Count
            $missingLicenseCount = @($metadataCheck.packages | Where-Object { [string]::IsNullOrWhiteSpace($_.license) -and [string]::IsNullOrWhiteSpace($_.license_file) }).Count
            Write-Host "Arti Cargo graph captured: $packageCount packages; $missingLicenseCount without SPDX license metadata."
        } else {
            $cargoMetadataStatus = 'failed'
            Write-Warning 'Cargo metadata export failed; binary build continues, but license release gate remains blocked.'
        }
    } catch {
        $cargoMetadataStatus = 'failed'
        Write-Warning "Cargo metadata export failed: $($_.Exception.Message). License release gate remains blocked."
    }
} else {
    Write-Warning 'Arti source package was not found in Cargo registry cache; dependency metadata was not exported.'
}

$artiBinary = Join-Path $installRoot 'bin\arti'
if (-not (Test-Path $artiBinary)) { throw "Cargo output was not found: $artiBinary" }
$header = (& $readelf -h $artiBinary 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $header -notmatch 'Class:\s+ELF64' -or $header -notmatch 'Machine:\s+AArch64') {
    throw 'Arti output is not an ELF64 AArch64 executable.'
}
$programHeaders = (& $readelf -l $artiBinary 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $programHeaders -notmatch '/system/bin/linker64') {
    throw 'Arti executable does not target the Android 64-bit dynamic linker.'
}

New-Item -ItemType Directory -Force -Path $NativeDir | Out-Null
$destination = Join-Path $NativeDir 'libarti.so'
$sourceHash = (Get-FileHash $artiBinary -Algorithm SHA256).Hash.ToLowerInvariant()
Copy-Item -Force $artiBinary $destination
if ((Get-Item $destination).Length -lt 1MB) { throw 'Arti binary is unexpectedly small.' }
$hash = (Get-FileHash $destination -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -ne $sourceHash) {
    throw "Arti copy integrity mismatch: build output SHA-256 $sourceHash, jniLibs SHA-256 $hash"
}
$buildInfoDir = Join-Path $PSScriptRoot '..\.build\native'
New-Item -ItemType Directory -Force -Path $buildInfoDir | Out-Null
@(
    "arti=$ArtiVersion"
    'target=aarch64-linux-android'
    'features=tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite'
    'compiler=ndk-clang.exe-target-api28'
    "cargo_metadata=$cargoMetadataStatus"
    "sha256=$hash"
) | Set-Content -Path (Join-Path $buildInfoDir 'arti-buildinfo.txt') -Encoding ASCII
if ($cargoMetadataStatus -eq 'captured') {
    Copy-Item -LiteralPath $cargoMetadataPath -Destination (Join-Path $buildInfoDir 'arti-cargo-metadata.json') -Force
}
Write-Host "Arti executable packaged: $destination" -ForegroundColor Green
Write-Host "SHA-256: $hash"
Write-Host 'Next: run .\gradlew.bat :app:testDebugUnitTest :app:assembleDebug'
