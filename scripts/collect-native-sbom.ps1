[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) '.build\native-sbom')
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$artiVersion = '2.9.0'
$artiTarget = 'aarch64-linux-android'
$artiFeatures = 'tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite'
$lyrebirdVersion = '0.10.1'
$goVersion = '1.27.3'
$goZipSha256 = 'f26081f438319757f8a1b46d7d0b2c5ec7583d4038e485e0aa725cfde7885fff'
$libXrayVersion = 'v26.11.9'
$libXrayAarSha256 = '4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a'
$gradleBuildFile = Get-Content -LiteralPath (Join-Path $root 'app\build.gradle.kts') -Raw
$appVersionMatch = [regex]::Match($gradleBuildFile, 'versionName\s*=\s*"([^"]+)"')
if (-not $appVersionMatch.Success) { throw 'Unable to read Android versionName for native SBOM metadata.' }
$appVersion = $appVersionMatch.Groups[1].Value
$toolRoot = Join-Path $root '.build\native-sbom-tools'
$sourceRoot = Join-Path $root '.build\native-sbom-sources'
$downloadRoot = Join-Path $root '.build\downloads'
$goRoot = Join-Path $root ".build\go$goVersion"
$goExe = Join-Path $goRoot 'go\bin\go.exe'
$goBin = Join-Path $toolRoot 'go-bin'
$cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }
$cargoCycloneDxVersion = '0.5.10'
$cyclonedxGoModVersion = 'v1.12.0'

function Require-Command([string]$Name) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required tool '$Name' was not found in PATH."
    }
}

function Invoke-Checked([string]$Name, [string[]]$Arguments, [string]$Failure) {
    & $Name @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Failure (exit $LASTEXITCODE)." }
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-CanonicalTextSha256([string]$Path) {
    $content = Get-Content -LiteralPath $Path -Raw
    $content = $content.TrimStart([char]0xFEFF).Replace("`r`n", "`n").Replace("`r", "`n")
    $bytes = [Text.Encoding]::UTF8.GetBytes($content)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Copy-LicenseFiles([string]$SourceDirectory, [string]$DestinationDirectory, [switch]$Recurse) {
    New-Item -ItemType Directory -Force -Path $DestinationDirectory | Out-Null
    $items = if ($Recurse) {
        Get-ChildItem -LiteralPath $SourceDirectory -File -Recurse
    } else {
        Get-ChildItem -LiteralPath $SourceDirectory -File
    }
    foreach ($item in $items) {
        if ($item.Name -match '^(LICENSE|COPYING|NOTICE)([-_.].*)?$') {
            $relative = $item.FullName.Substring($SourceDirectory.Length).TrimStart('\')
            $destination = Join-Path $DestinationDirectory $relative
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $item.FullName -Destination $destination -Force
        }
    }
}

Require-Command 'cargo'
Require-Command 'git'
Require-Command 'rustc'
New-Item -ItemType Directory -Force -Path $OutputDirectory, $toolRoot, $sourceRoot, $downloadRoot, $goBin | Out-Null
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)

# Pinned Rust SBOM generator.
$cargoCycloneDx = Join-Path $cargoHome 'bin\cargo-cyclonedx.exe'
if (-not (Test-Path $cargoCycloneDx)) {
    Invoke-Checked 'cargo' @('install', 'cargo-cyclonedx', '--version', $cargoCycloneDxVersion, '--locked') 'Unable to install pinned cargo-cyclonedx'
}
if (-not (Test-Path $cargoCycloneDx)) { throw "cargo-cyclonedx $cargoCycloneDxVersion was not installed." }

# Locate the exact crates.io source package. If it is not cached, resolve it with
# a temporary probe manifest; no native runtime binary is rebuilt or replaced.
$registrySource = Join-Path $cargoHome 'registry\src'
$artiSource = $null
if (Test-Path $registrySource) {
    $artiSource = Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$artiVersion" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'Cargo.toml') } | Select-Object -First 1
}
if (-not $artiSource) {
    $probe = Join-Path $sourceRoot 'arti-probe'
    New-Item -ItemType Directory -Force -Path (Join-Path $probe 'src') | Out-Null
    @"
[package]
name = "dropoff-arti-sbom-probe"
version = "0.0.0"
edition = "2021"

[dependencies]
arti = { version = "$artiVersion", default-features = false, features = ["tokio", "rustls-ring", "harden", "bridge-client", "pt-client", "static-sqlite"] }
"@ | Set-Content -LiteralPath (Join-Path $probe 'Cargo.toml') -Encoding UTF8
    'fn main() {}' | Set-Content -LiteralPath (Join-Path $probe 'src\main.rs') -Encoding ASCII
    Invoke-Checked 'cargo' @('metadata', '--format-version', '1', '--manifest-path', (Join-Path $probe 'Cargo.toml')) 'Cargo could not resolve the pinned Arti package'
    $artiSource = Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$artiVersion" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'Cargo.toml') } | Select-Object -First 1
}
if (-not $artiSource) { throw "Arti $artiVersion source was not found in the Cargo registry cache." }

$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # cargo-cyclonedx is a Cargo external subcommand. When invoking its
    # installed executable directly, omit the "cyclonedx" subcommand token.
    # Version 0.5.10 supports CycloneDX only through spec 1.5.
    Invoke-Checked $cargoCycloneDx @(
        '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.5', '--override-filename', 'arti-native'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) { $generatedArtiBom = Join-Path $artiSource.FullName 'bom.json' }
if (-not (Test-Path $generatedArtiBom)) {
    $candidate = Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
        Where-Object { $_.Name -match 'arti|bom' } | Select-Object -First 1
    if ($candidate) { $generatedArtiBom = $candidate.FullName }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.5' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component) {
    throw 'Arti CycloneDX output is invalid or does not match cargo-cyclonedx 0.5.10 output contract.'
}

$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiSource.FullName -DestinationDirectory $artiLicenseOutput
if (-not (Test-Path (Join-Path $artiLicenseOutput 'LICENSE-APACHE'))) { throw 'Arti LICENSE-APACHE is missing.' }
if (-not (Test-Path (Join-Path $artiLicenseOutput 'LICENSE-MIT'))) { throw 'Arti LICENSE-MIT is missing.' }

# Download and verify the same pinned Go toolchain used by the Lyrebird build.
if (-not (Test-Path $goExe)) {
    $goZip = Join-Path $downloadRoot "go$goVersion.windows-amd64.zip"
    if (-not (Test-Path $goZip)) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri "https://go.dev/dl/go$goVersion.windows-amd64.zip" -OutFile $goZip
    }
    $goZipHash = Get-Sha256 $goZip
    if ($goZipHash -ne $goZipSha256) {
        Remove-Item -LiteralPath $goZip -Force
        throw "Go toolchain SHA-256 mismatch: expected $goZipSha256, got $goZipHash"
    }
    if (Test-Path $goRoot) { Remove-Item -LiteralPath $goRoot -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $goRoot | Out-Null
    Expand-Archive -LiteralPath $goZip -DestinationPath $goRoot -Force
}
if (-not (Test-Path $goExe)) { throw "Pinned Go $goVersion executable is missing." }
$goVersionOutput = (& $goExe version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $goVersionOutput -notmatch "go$([regex]::Escape($goVersion))\b") {
    throw "Unexpected Go toolchain: $goVersionOutput"
}

# Install the pinned Go SBOM generator for the host, not the Android target.
$oldGoOs = $env:GOOS
$oldGoArch = $env:GOARCH
$oldCgo = $env:CGO_ENABLED
$oldGoBin = $env:GOBIN
$oldGoPath = $env:GOPATH
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $root '.build\gopath'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOTOOLCHAIN = $oldGoToolchain
}
$cyclonedxGoMod = Join-Path $goBin 'cyclonedx-gomod.exe'
if (-not (Test-Path $cyclonedxGoMod)) { throw "cyclonedx-gomod $cyclonedxGoModVersion was not installed." }

# Fetch the official Lyrebird tag and record its immutable resolved commit.
$lyrebirdRoot = Join-Path $sourceRoot "lyrebird-$lyrebirdVersion"
if (Test-Path $lyrebirdRoot) { Remove-Item -LiteralPath $lyrebirdRoot -Recurse -Force }
Invoke-Checked 'git' @(
    '-c', 'http.version=HTTP/1.1', 'clone', '--depth', '1',
    '--single-branch', '--branch', $lyrebirdVersion,
    'https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird.git',
    $lyrebirdRoot
) 'Unable to fetch official Lyrebird source'
$lyrebirdTag = (& git -C $lyrebirdRoot describe --tags --exact-match 2>$null | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $lyrebirdTag -ne $lyrebirdVersion) {
    throw "Lyrebird source tag mismatch: expected $lyrebirdVersion, got '$lyrebirdTag'."
}
$lyrebirdCommit = (& git -C $lyrebirdRoot rev-parse HEAD).Trim()
$lyrebirdGoSum = Join-Path $lyrebirdRoot 'go.sum'
if (-not (Test-Path $lyrebirdGoSum)) { throw 'Lyrebird go.sum is missing.' }
$lyrebirdGoSumSha256 = Get-Sha256 $lyrebirdGoSum

$lyrebirdLicenseOutput = Join-Path $OutputDirectory "upstream-licenses\lyrebird-$lyrebirdVersion"
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $lyrebirdLicenseOutput -Recurse
if (-not (Get-ChildItem -LiteralPath $lyrebirdLicenseOutput -File -Recurse | Where-Object { $_.Name -match '^LICENSE' })) {
    throw 'Lyrebird upstream LICENSE files were not found in the exact source tag.'
}

$lyrebirdBom = Join-Path $OutputDirectory 'lyrebird-native.cdx.json'
$oldGoOs = $env:GOOS
$oldGoArch = $env:GOARCH
$oldCgo = $env:CGO_ENABLED
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoPath = $env:GOPATH
$oldGoBin = $env:GOBIN
$oldGoToolchain = $env:GOTOOLCHAIN
$oldGoFlags = $env:GOFLAGS
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOMODCACHE = Join-Path $root '.build\go-mod-cache'
    $env:GOCACHE = Join-Path $root '.build\go-cache'
    $env:GOPATH = Join-Path $root '.build\gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 3
            if ($parts.Count -ne 3) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot ('module-{0:D3}' -f $moduleIndex)
                foreach ($licenseFile in $licenseFiles) {
                    $relativeLicensePath = $licenseFile.FullName.Substring($moduleDir.Length).TrimStart('\')
                    $destination = Join-Path $moduleLicenseDir $relativeLicensePath
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
                    Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
                    $copiedFiles += [pscustomobject]@{
                        path = $relativeLicensePath.Replace('\','/')
                        sha256 = Get-Sha256 $licenseFile.FullName
                    }
                }
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $moduleLicenseInventory | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json') -Encoding UTF8

        Invoke-Checked $cyclonedxGoMod @(
            'app', '-licenses', '-json', '-output', $lyrebirdBom,
            '-output-version', '1.6', '-main', './cmd/lyrebird', $lyrebirdRoot
        ) 'cyclonedx-gomod failed for Lyrebird Android/arm64 application'

        # cyclonedx-gomod documents GOOS/GOARCH/CGO_ENABLED as properties of
        # the main component. Fail closed if the generated BOM does not attest
        # the same build constraints as build-pt-android.ps1.
        $lyrebirdDocument = Get-Content -LiteralPath $lyrebirdBom -Raw | ConvertFrom-Json
        if ($lyrebirdDocument.bomFormat -ne 'CycloneDX' -or
            $lyrebirdDocument.specVersion -ne '1.6' -or
            @($lyrebirdDocument.components).Count -lt 1 -or
            -not $lyrebirdDocument.metadata -or
            -not $lyrebirdDocument.metadata.component) {
            throw 'Lyrebird SBOM is invalid or has no main component.'
        }
        $lyrebirdProperties = @($lyrebirdDocument.metadata.component.properties)
        foreach ($expected in @(
            @{ name = 'GOOS'; value = 'android' },
            @{ name = 'GOARCH'; value = 'arm64' },
            @{ name = 'CGO_ENABLED'; value = '1' }
        )) {
            $actual = @($lyrebirdProperties | Where-Object {
                $_.name -eq $expected.name -and [string]$_.value -eq $expected.value
            })
            if ($actual.Count -ne 1) {
                throw "Lyrebird SBOM does not attest $($expected.name)=$($expected.value)."
            }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOFLAGS = $oldGoFlags
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOPATH = $oldGoPath
    $env:GOBIN = $oldGoBin
    $env:GOTOOLCHAIN = $oldGoToolchain
}

# Inspect the exact pinned AAR. Go build metadata is used when available; opaque
# native payloads remain unresolved library components and block approval.
$aar = Join-Path $root 'app\libs\libXray.aar'
if (-not (Test-Path $aar)) { throw "Pinned libXray AAR is missing: $aar" }
$aarHash = Get-Sha256 $aar
if ($aarHash -ne $libXrayAarSha256) {
    throw "libXray AAR SHA-256 mismatch: expected $libXrayAarSha256, got $aarHash"
}
$aarExtract = Join-Path $sourceRoot 'libxray-aar'
if (Test-Path $aarExtract) { Remove-Item -LiteralPath $aarExtract -Recurse -Force }
New-Item -ItemType Directory -Force -Path $aarExtract | Out-Null
# Expand-Archive validates the .zip extension; AAR is ZIP-formatted but has
# a different extension, so stage an identical .zip copy before extraction.
$aarZip = Join-Path $sourceRoot 'libxray-aar.zip'
Copy-Item -LiteralPath $aar -Destination $aarZip -Force
Expand-Archive -LiteralPath $aarZip -DestinationPath $aarExtract -Force

$aarLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\libxray-aar'
Copy-LicenseFiles -SourceDirectory $aarExtract -DestinationDirectory $aarLicenseOutput -Recurse
$allAarNativeFiles = @(Get-ChildItem -LiteralPath $aarExtract -File -Recurse -Filter '*.so')
if ($allAarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects.' }

# The Android app's ndk.abiFilters ships arm64-v8a only. Inventory exactly those
# native payloads in the runtime graph; other AAR ABIs are retained as explicit
# non-shipped metadata rather than falsely attributed to the APK.
$aarNativeFiles = @($allAarNativeFiles | Where-Object {
    $_.FullName.Substring($aarExtract.Length).Replace('\','/') -match '(^|/)arm64-v8a/'
})
if ($aarNativeFiles.Count -eq 0) {
    throw 'libXray AAR has no arm64-v8a native payload matching the app ABI filter.'
}
$nonTargetAarFiles = @($allAarNativeFiles | Where-Object {
    $_.FullName.Substring($aarExtract.Length).Replace('\','/') -notmatch '(^|/)arm64-v8a/'
})
$nonTargetAbiReport = Join-Path $OutputDirectory 'libxray-nonshipped-native-abis.txt'
if ($nonTargetAarFiles.Count -gt 0) {
    @($nonTargetAarFiles | ForEach-Object {
        $relative = $_.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
        "$relative sha256=$(Get-Sha256 $_.FullName)"
    }) | Set-Content -LiteralPath $nonTargetAbiReport -Encoding UTF8
} else {
    'No non-target ABI native objects found in the pinned AAR.' |
        Set-Content -LiteralPath $nonTargetAbiReport -Encoding UTF8
}

$aarBomComponents = @()
$aarBomDependencies = @()
$aarNativeRefs = @()
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    $hasGoBuildInfo = ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+')
    if ($hasGoBuildInfo) {
        foreach ($expectedSetting in @('GOOS=android', 'GOARCH=arm64', 'CGO_ENABLED=1')) {
            if ($goInfo -notmatch [regex]::Escape($expectedSetting)) {
                throw "libXray native object $($nativeFile.Name) has Go build metadata inconsistent with shipped target: missing $expectedSetting."
            }
        }
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        Invoke-Checked $cyclonedxGoMod @(
            'bin', '-licenses', '-json', '-output', $binaryBom,
            '-output-version', '1.6', '-version', $libXrayVersion, $nativeFile.FullName
        ) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $binaryDocument = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        if ($binaryDocument.bomFormat -ne 'CycloneDX' -or
            $binaryDocument.specVersion -ne '1.6' -or
            -not $binaryDocument.metadata -or
            -not $binaryDocument.metadata.component) {
            throw "Go binary SBOM is invalid for $($nativeFile.Name)."
        }
        $binaryRootRef = [string]$binaryDocument.metadata.component.'bom-ref'
        $nativeRootRef = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        if ([string]::IsNullOrWhiteSpace($binaryRootRef)) {
            throw "Go binary SBOM has no root bom-ref for $($nativeFile.Name)."
        }
        $aarBomComponents += @($binaryDocument.components)
        foreach ($edge in @($binaryDocument.dependencies)) {
            if ([string]$edge.ref -eq $binaryRootRef) {
                $edge.ref = $nativeRootRef
            }
            $aarBomDependencies += $edge
        }
    }

    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $nativeType = if ($hasGoBuildInfo) { 'file' } else { 'library' }
    $nativeRootRef = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
    $aarNativeRefs += $nativeRootRef
    $licenseScope = if ($hasGoBuildInfo) {
        'go-buildinfo-components-included-in-sbom'
    } else {
        'opaque-native-payload-requires-manual-provenance-and-license-review'
    }
    $aarBomComponents += [pscustomobject]@{
        type = $nativeType
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = $nativeRootRef
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        properties = @(
            @{ name = 'dropoff:archive-path'; value = $relative },
            @{ name = 'dropoff:license-scope'; value = $licenseScope }
        )
    }
}

$aarBomComponents += [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; Xray-core is inventoried separately' })
}
$aarBomDependencies += [pscustomobject]@{
    ref = "pkg:generic/libxray-aar@$libXrayVersion"
    dependsOn = @($aarNativeRefs | Sort-Object -Unique)
}

$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
$aarOnlyBom = [ordered]@{
    bomFormat = 'CycloneDX'
    specVersion = '1.6'
    version = 1
    metadata = @{
        component = @{
            type = 'library'
            name = 'libXray Android AAR native payload'
            version = $libXrayVersion
            'bom-ref' = "pkg:generic/libxray-aar-native@$libXrayVersion"
            purl = "pkg:generic/libxray-aar-native@$libXrayVersion"
        }
    }
    components = $aarBomComponents
    dependencies = $aarBomDependencies
}
$aarOnlyBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $aarBomPath -Encoding UTF8

# Merge language-specific BOMs and preserve dependency edges and license evidence.
$documents = @(
    (Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json),
    (Get-Content -LiteralPath $lyrebirdBom -Raw | ConvertFrom-Json)
)
$components = @()
$dependencies = @()
foreach ($document in $documents) {
    $components += @($document.components)
    if ($document.metadata -and $document.metadata.component) { $components += $document.metadata.component }
    $dependencies += @($document.dependencies)
}
$components += $aarBomComponents
$components += @(
    [pscustomobject]@{
        type = 'file'
        name = 'Arti Android runtime executable'
        version = $artiVersion
        'bom-ref' = "pkg:generic/arti-android@$artiVersion"
        purl = "pkg:generic/arti-android@$artiVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\libarti.so')) })
        properties = @(@{ name = 'dropoff:license-scope'; value = 'artifact hash only; crate licenses are represented by dependency components' })
    },
    [pscustomobject]@{
        type = 'file'
        name = 'Lyrebird Android runtime executable'
        version = $lyrebirdVersion
        'bom-ref' = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        purl = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so')) })
        properties = @(
            @{ name = 'dropoff:upstream-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:license-scope'; value = 'artifact hash only; Go module licenses are represented by dependency components' }
        )
    }
)
$uniqueComponents = @{}
foreach ($component in $components) {
    if (-not $component) { continue }
    $ref = [string]$component.'bom-ref'
    if ([string]::IsNullOrWhiteSpace($ref)) {
        $ref = if ($component.purl) { [string]$component.purl } else { "urn:dropoff:component:$($component.name)@$($component.version)" }
        $component | Add-Member -NotePropertyName 'bom-ref' -NotePropertyValue $ref -Force
    }
    if ($uniqueComponents.ContainsKey($ref)) {
        # The same Go module can be reported by more than one native binary.
        # Deduplicate identical identity/license data, but fail if two sources
        # disagree about the same bom-ref.
        $existing = $uniqueComponents[$ref]
        $existingIdentity = [ordered]@{
            type = [string]$existing.type
            name = [string]$existing.name
            version = [string]$existing.version
            purl = [string]$existing.purl
            licenses = ConvertTo-Json -InputObject @($existing.licenses) -Depth 30 -Compress
            evidence = ConvertTo-Json -InputObject $existing.evidence -Depth 30 -Compress
        } | ConvertTo-Json -Depth 30 -Compress
        $newIdentity = [ordered]@{
            type = [string]$component.type
            name = [string]$component.name
            version = [string]$component.version
            purl = [string]$component.purl
            licenses = ConvertTo-Json -InputObject @($component.licenses) -Depth 30 -Compress
            evidence = ConvertTo-Json -InputObject $component.evidence -Depth 30 -Compress
        } | ConvertTo-Json -Depth 30 -Compress
        if ($existingIdentity -ne $newIdentity) {
            throw "Conflicting duplicate bom-ref in native inventory: $ref"
        }
        continue
    }
    $uniqueComponents[$ref] = $component
}

$dependencies += $aarBomDependencies
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) {
        if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) }
    }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
}
# Connect the packaged runtime artifacts to the language-specific BOM roots.
# Without these edges, component inventory exists but does not describe which
# resolved graph is actually represented by each shipped executable.
$artiRootRef = [string]((Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json).metadata.component.'bom-ref')
$lyrebirdRootRef = [string]$lyrebirdDocument.metadata.component.'bom-ref'
if ([string]::IsNullOrWhiteSpace($artiRootRef) -or [string]::IsNullOrWhiteSpace($lyrebirdRootRef)) {
    throw 'Arti or Lyrebird SBOM is missing its metadata root bom-ref.'
}
$dependencyList += @(
    [pscustomobject]@{
        ref = "pkg:generic/arti-android@$artiVersion"
        dependsOn = @($artiRootRef)
    },
    [pscustomobject]@{
        ref = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        dependsOn = @($lyrebirdRootRef)
    },
    [pscustomobject]@{
        ref = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
        dependsOn = @(
            "pkg:generic/arti-android@$artiVersion",
            "pkg:generic/lyrebird-android@$lyrebirdVersion",
            "pkg:generic/libxray-aar@$libXrayVersion"
        )
    }
)

# Every dependency edge must resolve to a component in the aggregate BOM.
$knownRefs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($componentRef in $uniqueComponents.Keys) { [void]$knownRefs.Add([string]$componentRef) }
[void]$knownRefs.Add("pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion")
foreach ($edge in $dependencyList) {
    if (-not $knownRefs.Contains([string]$edge.ref)) {
        throw "SBOM dependency references an unknown component: $($edge.ref)"
    }
    foreach ($childRef in @($edge.dependsOn)) {
        if (-not $knownRefs.Contains([string]$childRef)) {
            throw "SBOM dependency edge points to an unknown component: $($edge.ref) -> $childRef"
        }
    }
}

$nativeBom = [ordered]@{
    bomFormat = 'CycloneDX'
    specVersion = '1.6'
    version = 1
    metadata = @{
        timestamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        component = @{
            type = 'application'
            name = 'DROP//OFF Connect native runtime'
            version = $appVersion
            'bom-ref' = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
            purl = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:lyrebird-go-sum-sha256'; value = $lyrebirdGoSumSha256 },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a review queue, not a legal approval.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $licenseProperty = $component.PSObject.Properties['licenses']
    $evidenceProperty = $component.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = @()
    if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { $evidenceLicenses = @($evidenceLicenseProperty.Value) }
    }
    $isArtifactFile = ([string]$component.type -eq 'file')
    $reviewItems += [pscustomobject]@{
        bomRef = [string]$component.'bom-ref'
        name = [string]$component.name
        version = [string]$component.version
        declaredLicenses = $declaredLicenses
        detectedLicenseEvidence = $evidenceLicenses
        reviewStatus = if ($isArtifactFile) { 'not-applicable' } else { 'pending' }
        reason = if ($isArtifactFile) {
            'Binary artifact hash only; licensing obligations are reviewed through its source/dependency components.'
        } elseif ($declaredLicenses.Count -eq 0 -and $evidenceLicenses.Count -eq 0) {
            'No declared SPDX license or detected license evidence; manual source review required.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and $_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0
}).Count
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-CanonicalTextSha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = $unknownLicenseCount
    unapprovedLicenseCount = $null
    note = 'Inventory only. Verify each component against exact upstream source, license text, copyright notices and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage upstream license files at the release-gate paths.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
Copy-LicenseFiles -SourceDirectory $artiSource.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "Lyrebird go.sum SHA-256: $lyrebirdGoSumSha256"
    "libXray version: $libXrayVersion"
    "Android versionName: $appVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $unknownLicenseCount"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); unknown licenses: $unknownLicenseCount"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
 })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot ('module-{0:D3}' -f $moduleIndex)
                foreach ($licenseFile in $licenseFiles) {
                    $relativeLicensePath = $licenseFile.FullName.Substring($moduleDir.Length).TrimStart('\')
                    $destination = Join-Path $moduleLicenseDir $relativeLicensePath
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
                    Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
                    $copiedFiles += [pscustomobject]@{
                        path = $relativeLicensePath.Replace('\','/')
                        sha256 = Get-Sha256 $licenseFile.FullName
                    }
                }
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $moduleLicenseInventory | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json') -Encoding UTF8
        Invoke-Checked $cyclonedxGoMod @(
            'app', '-licenses', '-json', '-output', $lyrebirdBom,
            '-output-version', '1.6', '-main', './cmd/lyrebird', $lyrebirdRoot
        ) 'cyclonedx-gomod failed for Lyrebird Android/arm64 application'

        # cyclonedx-gomod documents GOOS/GOARCH/CGO_ENABLED as properties of
        # the main component. Fail closed if the generated BOM does not attest
        # the same build constraints as build-pt-android.ps1.
        $lyrebirdDocument = Get-Content -LiteralPath $lyrebirdBom -Raw | ConvertFrom-Json
        if ($lyrebirdDocument.bomFormat -ne 'CycloneDX' -or
            $lyrebirdDocument.specVersion -ne '1.6' -or
            @($lyrebirdDocument.components).Count -lt 1 -or
            -not $lyrebirdDocument.metadata -or
            -not $lyrebirdDocument.metadata.component) {
            throw 'Lyrebird SBOM is invalid or has no main component.'
        }
        $lyrebirdProperties = @($lyrebirdDocument.metadata.component.properties)
        foreach ($expected in @(
            @{ name = 'GOOS'; value = 'android' },
            @{ name = 'GOARCH'; value = 'arm64' },
            @{ name = 'CGO_ENABLED'; value = '1' }
        )) {
            $actual = @($lyrebirdProperties | Where-Object {
                $_.name -eq $expected.name -and [string]$_.value -eq $expected.value
            })
            if ($actual.Count -ne 1) {
                throw "Lyrebird SBOM does not attest $($expected.name)=$($expected.value)."
            }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOFLAGS = $oldGoFlags
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOPATH = $oldGoPath
    $env:GOBIN = $oldGoBin
    $env:GOTOOLCHAIN = $oldGoToolchain
}

# Inspect the exact pinned AAR. Go build metadata is used when available; opaque
# native payloads remain unresolved library components and block approval.
$aar = Join-Path $root 'app\libs\libXray.aar'
if (-not (Test-Path $aar)) { throw "Pinned libXray AAR is missing: $aar" }
$aarHash = Get-Sha256 $aar
if ($aarHash -ne $libXrayAarSha256) {
    throw "libXray AAR SHA-256 mismatch: expected $libXrayAarSha256, got $aarHash"
}
$aarExtract = Join-Path $sourceRoot 'libxray-aar'
if (Test-Path $aarExtract) { Remove-Item -LiteralPath $aarExtract -Recurse -Force }
New-Item -ItemType Directory -Force -Path $aarExtract | Out-Null
Expand-Archive -LiteralPath $aar -DestinationPath $aarExtract -Force

$aarLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\libxray-aar'
Copy-LicenseFiles -SourceDirectory $aarExtract -DestinationDirectory $aarLicenseOutput -Recurse
$aarNativeFiles = @(Get-ChildItem -LiteralPath $aarExtract -File -Recurse -Filter '*.so')
if ($aarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects.' }

$aarBomComponents = @()
$aarBomDependencies = @()
$aarNativeRefs = @()
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    $hasGoBuildInfo = ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+')
    if ($hasGoBuildInfo) {
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        Invoke-Checked $cyclonedxGoMod @(
            'bin', '-licenses', '-json', '-output', $binaryBom,
            '-output-version', '1.6', '-version', $libXrayVersion, $nativeFile.FullName
        ) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $binaryDocument = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        if ($binaryDocument.bomFormat -ne 'CycloneDX' -or
            $binaryDocument.specVersion -ne '1.6' -or
            -not $binaryDocument.metadata -or
            -not $binaryDocument.metadata.component) {
            throw "Go binary SBOM is invalid for $($nativeFile.Name)."
        }
        $binaryRootRef = [string]$binaryDocument.metadata.component.'bom-ref'
        $nativeRootRef = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        if ([string]::IsNullOrWhiteSpace($binaryRootRef)) {
            throw "Go binary SBOM has no root bom-ref for $($nativeFile.Name)."
        }
        $aarBomComponents += @($binaryDocument.components)
        foreach ($edge in @($binaryDocument.dependencies)) {
            if ([string]$edge.ref -eq $binaryRootRef) {
                $edge.ref = $nativeRootRef
            }
            $aarBomDependencies += $edge
        }
    }

    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $nativeType = if ($hasGoBuildInfo) { 'file' } else { 'library' }
    $nativeRootRef = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
    $aarNativeRefs += $nativeRootRef
    $licenseScope = if ($hasGoBuildInfo) {
        'go-buildinfo-components-included-in-sbom'
    } else {
        'opaque-native-payload-requires-manual-provenance-and-license-review'
    }
    $aarBomComponents += [pscustomobject]@{
        type = $nativeType
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = $nativeRootRef
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        properties = @(
            @{ name = 'dropoff:archive-path'; value = $relative },
            @{ name = 'dropoff:license-scope'; value = $licenseScope }
        )
    }
}

$aarBomComponents += [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; Xray-core is inventoried separately' })
}
$aarBomDependencies += [pscustomobject]@{
    ref = "pkg:generic/libxray-aar@$libXrayVersion"
    dependsOn = @($aarNativeRefs | Sort-Object -Unique)
}

$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
$aarOnlyBom = [ordered]@{
    bomFormat = 'CycloneDX'
    specVersion = '1.6'
    version = 1
    metadata = @{
        component = @{
            type = 'library'
            name = 'libXray Android AAR native payload'
            version = $libXrayVersion
            'bom-ref' = "pkg:generic/libxray-aar-native@$libXrayVersion"
            purl = "pkg:generic/libxray-aar-native@$libXrayVersion"
        }
    }
    components = $aarBomComponents
    dependencies = $aarBomDependencies
}
$aarOnlyBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $aarBomPath -Encoding UTF8

# Merge language-specific BOMs and preserve dependency edges and license evidence.
$documents = @(
    (Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json),
    (Get-Content -LiteralPath $lyrebirdBom -Raw | ConvertFrom-Json)
)
$components = @()
$dependencies = @()
foreach ($document in $documents) {
    $components += @($document.components)
    if ($document.metadata -and $document.metadata.component) { $components += $document.metadata.component }
    $dependencies += @($document.dependencies)
}
$components += $aarBomComponents
$components += @(
    [pscustomobject]@{
        type = 'file'
        name = 'Arti Android runtime executable'
        version = $artiVersion
        'bom-ref' = "pkg:generic/arti-android@$artiVersion"
        purl = "pkg:generic/arti-android@$artiVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\libarti.so')) })
        properties = @(@{ name = 'dropoff:license-scope'; value = 'artifact hash only; crate licenses are represented by dependency components' })
    },
    [pscustomobject]@{
        type = 'file'
        name = 'Lyrebird Android runtime executable'
        version = $lyrebirdVersion
        'bom-ref' = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        purl = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so')) })
        properties = @(
            @{ name = 'dropoff:upstream-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:license-scope'; value = 'artifact hash only; Go module licenses are represented by dependency components' }
        )
    }
)
$uniqueComponents = @{}
foreach ($component in $components) {
    if (-not $component) { continue }
    $ref = [string]$component.'bom-ref'
    if ([string]::IsNullOrWhiteSpace($ref)) {
        $ref = if ($component.purl) { [string]$component.purl } else { "urn:dropoff:component:$($component.name)@$($component.version)" }
        $component | Add-Member -NotePropertyName 'bom-ref' -NotePropertyValue $ref -Force
    }
    if ($uniqueComponents.ContainsKey($ref)) {
        # The same Go module can be reported by more than one native binary.
        # Deduplicate identical identity/license data, but fail if two sources
        # disagree about the same bom-ref.
        $existing = $uniqueComponents[$ref]
        $existingIdentity = [ordered]@{
            name = [string]$existing.name
            version = [string]$existing.version
            purl = [string]$existing.purl
            licenses = ConvertTo-Json -InputObject @($existing.licenses) -Depth 30 -Compress
        } | ConvertTo-Json -Depth 30 -Compress
        $newIdentity = [ordered]@{
            name = [string]$component.name
            version = [string]$component.version
            purl = [string]$component.purl
            licenses = ConvertTo-Json -InputObject @($component.licenses) -Depth 30 -Compress
        } | ConvertTo-Json -Depth 30 -Compress
        if ($existingIdentity -ne $newIdentity) {
            throw "Conflicting duplicate bom-ref in native inventory: $ref"
        }
        continue
    }
    $uniqueComponents[$ref] = $component
}

$dependencies += $aarBomDependencies
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) {
        if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) }
    }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
}
# Connect the packaged runtime artifacts to the language-specific BOM roots.
# Without these edges, component inventory exists but does not describe which
# resolved graph is actually represented by each shipped executable.
$artiRootRef = [string]((Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json).metadata.component.'bom-ref')
$lyrebirdRootRef = [string]$lyrebirdDocument.metadata.component.'bom-ref'
if ([string]::IsNullOrWhiteSpace($artiRootRef) -or [string]::IsNullOrWhiteSpace($lyrebirdRootRef)) {
    throw 'Arti or Lyrebird SBOM is missing its metadata root bom-ref.'
}
$dependencyList += @(
    [pscustomobject]@{
        ref = "pkg:generic/arti-android@$artiVersion"
        dependsOn = @($artiRootRef)
    },
    [pscustomobject]@{
        ref = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        dependsOn = @($lyrebirdRootRef)
    },
    [pscustomobject]@{
        ref = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
        dependsOn = @(
            "pkg:generic/arti-android@$artiVersion",
            "pkg:generic/lyrebird-android@$lyrebirdVersion",
            "pkg:generic/libxray-aar@$libXrayVersion"
        )
    }
)

# Every dependency edge must resolve to a component in the aggregate BOM.
$knownRefs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($componentRef in $uniqueComponents.Keys) { [void]$knownRefs.Add([string]$componentRef) }
[void]$knownRefs.Add("pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion")
foreach ($edge in $dependencyList) {
    if (-not $knownRefs.Contains([string]$edge.ref)) {
        throw "SBOM dependency references an unknown component: $($edge.ref)"
    }
    foreach ($childRef in @($edge.dependsOn)) {
        if (-not $knownRefs.Contains([string]$childRef)) {
            throw "SBOM dependency edge points to an unknown component: $($edge.ref) -> $childRef"
        }
    }
}

$nativeBom = [ordered]@{
    bomFormat = 'CycloneDX'
    specVersion = '1.6'
    version = 1
    metadata = @{
        timestamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        component = @{
            type = 'application'
            name = 'DROP//OFF Connect native runtime'
            version = $appVersion
            'bom-ref' = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
            purl = "pkg:generic/digital.dropoff.mobile-native-runtime@$appVersion"
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:lyrebird-go-sum-sha256'; value = $lyrebirdGoSumSha256 },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a review queue, not a legal approval.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $licenseProperty = $component.PSObject.Properties['licenses']
    $evidenceProperty = $component.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = @()
    if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { $evidenceLicenses = @($evidenceLicenseProperty.Value) }
    }
    $isArtifactFile = ([string]$component.type -eq 'file')
    $reviewItems += [pscustomobject]@{
        bomRef = [string]$component.'bom-ref'
        name = [string]$component.name
        version = [string]$component.version
        declaredLicenses = $declaredLicenses
        detectedLicenseEvidence = $evidenceLicenses
        reviewStatus = if ($isArtifactFile) { 'not-applicable' } else { 'pending' }
        reason = if ($isArtifactFile) {
            'Binary artifact hash only; licensing obligations are reviewed through its source/dependency components.'
        } elseif ($declaredLicenses.Count -eq 0 -and $evidenceLicenses.Count -eq 0) {
            'No declared SPDX license or detected license evidence; manual source review required.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and $_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0
}).Count
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-CanonicalTextSha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = $unknownLicenseCount
    unapprovedLicenseCount = $null
    note = 'Inventory only. Verify each component against exact upstream source, license text, copyright notices and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage upstream license files at the release-gate paths.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
Copy-LicenseFiles -SourceDirectory $artiSource.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "Lyrebird go.sum SHA-256: $lyrebirdGoSumSha256"
    "libXray version: $libXrayVersion"
    "Android versionName: $appVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $unknownLicenseCount"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); unknown licenses: $unknownLicenseCount"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
