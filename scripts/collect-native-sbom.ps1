[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) '.build\native-sbom')
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$artiVersion = '2.9.0'
$artiSourceCommit = '1feb307b60d84e6e87d5477728d2465b785e2f42'
$artiTarget = 'aarch64-linux-android'
$artiFeatures = 'tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite'
$lyrebirdVersion = '0.10.1'
$lyrebirdExpectedCommit = '0332f937b7406783ce894a9e2d300333a82b4790'
$goVersion = '1.27.3'
$goZipSha256 = 'f26081f438319757f8a1b46d7d0b2c5ec7583d4038e485e0aa725cfde7885fff'
$libXrayVersion = 'v26.11.9'
$libXrayAarSha256 = '4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a'
$gradleBuildFile = Get-Content -LiteralPath (Join-Path $root 'app\build.gradle.kts') -Raw
$appVersionMatch = [regex]::Match($gradleBuildFile, 'versionName\s*=\s*"([^"]+)"')
if (-not $appVersionMatch.Success) { throw 'Unable to read Android versionName for native SBOM metadata.' }
$appVersion = $appVersionMatch.Groups[1].Value
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$tempBase = if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { $env:RUNNER_TEMP } else { $env:TEMP }
if ([string]::IsNullOrWhiteSpace($tempBase)) { throw 'RUNNER_TEMP or TEMP is required for isolated native SBOM tooling.' }
$tempRoot = Join-Path $tempBase 'dropoff-native-sbom'
if (Test-Path $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
$toolRoot = Join-Path $tempRoot 'tools'
$sourceRoot = Join-Path $tempRoot 'sources'
$downloadRoot = Join-Path $tempRoot 'downloads'
$goRoot = Join-Path $tempRoot "go$goVersion"
$goExe = Join-Path $goRoot 'go\bin\go.exe'
$goBin = Join-Path $toolRoot 'go-bin'
$cargoHome = Join-Path $tempRoot 'cargo-home'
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

function Test-UnresolvedLicenseEntries($Entries) {
    foreach ($entry in @($Entries)) {
        $licenseId = ''
        $licenseName = ''
        $licenseObjectProperty = $entry.PSObject.Properties['license']
        if ($licenseObjectProperty -and $licenseObjectProperty.Value) {
            $licenseObject = $licenseObjectProperty.Value
            $idProperty = $licenseObject.PSObject.Properties['id']
            $nameProperty = $licenseObject.PSObject.Properties['name']
            if ($idProperty) { $licenseId = [string]$idProperty.Value }
            if ($nameProperty) { $licenseName = [string]$nameProperty.Value }
        } else {
            $idProperty = $entry.PSObject.Properties['id']
            $nameProperty = $entry.PSObject.Properties['name']
            if ($idProperty) { $licenseId = [string]$idProperty.Value }
            if ($nameProperty) { $licenseName = [string]$nameProperty.Value }
        }
        $expressionProperty = $entry.PSObject.Properties['expression']
        $expression = if ($expressionProperty) { [string]$expressionProperty.Value } else { '' }
        if ([string]::IsNullOrWhiteSpace($licenseId) -and
            [string]::IsNullOrWhiteSpace($licenseName) -and
            [string]::IsNullOrWhiteSpace($expression)) {
            return $true
        }
        foreach ($candidate in @($licenseId, $licenseName, $expression)) {
            if ($candidate -match '(?i)(^|[\s()])(?:NOASSERTION|NONE|UNLICENSED|UNKNOWN|UNSPECIFIED)(?=$|[\s()])') {
                return $true
            }
        }
    }
    return $false
}
function Copy-LicenseFiles([string]$SourceDirectory, [string]$DestinationDirectory, [switch]$Recurse) {
    New-Item -ItemType Directory -Force -Path $DestinationDirectory | Out-Null
    $items = if ($Recurse) {
        Get-ChildItem -LiteralPath $SourceDirectory -File -Recurse
    } else {
        Get-ChildItem -LiteralPath $SourceDirectory -File
    }
    foreach ($item in $items) {
        if ($item.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$') {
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
$rustcVersionOutput = (& rustc --version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($rustcVersionOutput)) { throw 'Unable to identify the Rust compiler version.' }
$cargoVersionOutput = (& cargo --version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($cargoVersionOutput)) { throw 'Unable to identify the Cargo version.' }
New-Item -ItemType Directory -Force -Path $OutputDirectory, $toolRoot, $sourceRoot, $downloadRoot, $goBin, $cargoHome | Out-Null

# Remove stale generated outputs while preserving the human-maintained SBOM README.
$generatedNames = @(
    'arti-native.cdx.json', 'lyrebird-native.cdx.json', 'native-transitive.cdx.json',
    'native-license-review.json', 'arti-cargo-metadata.json',
    'arti-crate-license-inventory.json', 'lyrebird-module-license-inventory.json',
    'libxray-nonshipped-native-abis.txt', 'NATIVE-SBOM-MANIFEST.txt'
)
foreach ($name in $generatedNames) {
    $path = Join-Path $OutputDirectory $name
    if (Test-Path $path) { Remove-Item -LiteralPath $path -Force }
}
Get-ChildItem -LiteralPath $OutputDirectory -Filter 'libxray-*.cdx.json' -File -ErrorAction SilentlyContinue |
    Remove-Item -Force
$upstreamLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses'
foreach ($nativeLicenseSubdirectory in @('arti-dependencies', 'lyrebird-dependencies', 'libxray-aar')) {
    $nativeLicensePath = Join-Path $upstreamLicenseRoot $nativeLicenseSubdirectory
    if (Test-Path $nativeLicensePath) {
        Remove-Item -LiteralPath $nativeLicensePath -Recurse -Force
    }
}
foreach ($generatedLicenseDir in @(
    (Join-Path $root 'licenses\arti-2.9.0'),
    (Join-Path $root 'licenses\lyrebird-0.10.1')
)) {
    if (Test-Path $generatedLicenseDir) { Remove-Item -LiteralPath $generatedLicenseDir -Recurse -Force }
}

# Use a clean, per-run Cargo home so stale tools/cache entries on the persistent
# self-hosted runner cannot silently satisfy the pinned generator/source inputs.
$oldCargoHome = $env:CARGO_HOME
$oldRustupHome = $env:RUSTUP_HOME
if ([string]::IsNullOrWhiteSpace($env:RUSTUP_HOME)) {
    $env:RUSTUP_HOME = Join-Path $env:USERPROFILE '.rustup'
}
$env:CARGO_HOME = $cargoHome
try {
    $cargoCycloneDx = Join-Path $cargoHome 'bin\cargo-cyclonedx.exe'
    Invoke-Checked 'cargo' @('install', 'cargo-cyclonedx', '--version', $cargoCycloneDxVersion, '--locked', '--force') 'Unable to install pinned cargo-cyclonedx'
    if (-not (Test-Path $cargoCycloneDx)) { throw "cargo-cyclonedx $cargoCycloneDxVersion was not installed." }
    # cargo-cyclonedx 0.5.10 does not implement a --version CLI flag.
    # The exact generator version is enforced by the preceding cargo install
    # --version argument and --locked dependency resolution.
    $cargoInstallList = (Invoke-Checked 'cargo' @('install', '--list', '--root', $cargoHome) 'Unable to inspect installed Cargo tools') -join "`n"
    if ($cargoInstallList -notmatch ('(?m)^cargo-cyclonedx v' + [regex]::Escape($cargoCycloneDxVersion) + ':')) {
        throw "Installed cargo-cyclonedx does not match pinned version $cargoCycloneDxVersion. cargo install --list output: $cargoInstallList"
    }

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
    $probeManifestContent = @"
[package]
name = "dropoff-arti-sbom-probe"
version = "0.0.0"
edition = "2021"

[dependencies]
arti = { version = "$artiVersion", default-features = false, features = ["tokio", "rustls-ring", "harden", "bridge-client", "pt-client", "static-sqlite"] }
"@
    [IO.File]::WriteAllText(
        (Join-Path $probe 'Cargo.toml'),
        $probeManifestContent,
        [Text.UTF8Encoding]::new($false)
    )
    'fn main() {}' | Set-Content -LiteralPath (Join-Path $probe 'src\main.rs') -Encoding ASCII
    Invoke-Checked 'cargo' @('metadata', '--format-version', '1', '--manifest-path', (Join-Path $probe 'Cargo.toml')) 'Cargo could not resolve the pinned Arti package'
    $artiSource = Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$artiVersion" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'Cargo.toml') } | Select-Object -First 1
}
if (-not $artiSource) { throw "Arti $artiVersion source was not found in the Cargo registry cache." }

# The crates.io package omits the upstream root LICENSE files. Retrieve the exact
# Tor Project release commit separately and verify its workspace version before
# using its license texts as provenance for the root arti crate.
$artiSourceArchive = Join-Path $downloadRoot "arti-$artiSourceCommit.zip"
$artiUpstreamExtract = Join-Path $sourceRoot 'arti-upstream'
if (-not (Test-Path -LiteralPath $artiSourceArchive -PathType Leaf)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $artiArchiveUri = "https://gitlab.torproject.org/tpo/core/arti/-/archive/$artiSourceCommit/arti-$artiSourceCommit.zip"
    Invoke-WebRequest -UseBasicParsing -Uri $artiArchiveUri -OutFile $artiSourceArchive
}
if (-not (Test-Path -LiteralPath $artiSourceArchive -PathType Leaf) -or
    (Get-Item -LiteralPath $artiSourceArchive).Length -lt 100KB) {
    throw 'Pinned Arti upstream source archive is missing or unexpectedly small.'
}
if (Test-Path -LiteralPath $artiUpstreamExtract) {
    Remove-Item -LiteralPath $artiUpstreamExtract -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $artiUpstreamExtract | Out-Null
Expand-Archive -LiteralPath $artiSourceArchive -DestinationPath $artiUpstreamExtract -Force
$artiUpstreamSourceRoot = Get-ChildItem -LiteralPath $artiUpstreamExtract -Directory |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Cargo.toml') -PathType Leaf } |
    Select-Object -First 1
if (-not $artiUpstreamSourceRoot) {
    throw 'Pinned Arti upstream archive has no repository-root Cargo.toml.'
}
$artiWorkspaceManifest = Get-Content -LiteralPath (Join-Path $artiUpstreamSourceRoot.FullName 'Cargo.toml') -Raw
$artiWorkspacePackage = [regex]::Match($artiWorkspaceManifest, '(?ms)^\[workspace\.package\]\s*(.*?)(?=^\[|\z)')
$artiWorkspaceVersionMatches = $artiWorkspacePackage.Success -and
    $artiWorkspacePackage.Groups[1].Value -match '(?m)^\s*version\s*=\s*"2\.9\.0"\s*
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            if ($licenseFile.FullName.StartsWith($packageDir, [StringComparison]::OrdinalIgnoreCase)) {
                $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            } else {
                $relativeLicensePath = $licenseFile.Name
            }
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-source-commit'; value = $artiSourceCommit },
            @{ name = 'dropoff:arti-source-archive-sha256'; value = $artiSourceArchiveSha256 },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti upstream source commit: $artiSourceCommit"
    "Arti upstream source archive SHA-256: $artiSourceArchiveSha256"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

$artiCliManifestPath = Join-Path $artiUpstreamSourceRoot.FullName 'crates\arti\Cargo.toml'
if (-not (Test-Path -LiteralPath $artiCliManifestPath -PathType Leaf)) {
    throw 'Pinned Arti upstream archive is missing crates/arti/Cargo.toml.'
}
$artiCliManifest = Get-Content -LiteralPath $artiCliManifestPath -Raw
$artiDirectVersionMatches = $artiCliManifest -match '(?m)^\s*version\s*=\s*"2\.9\.0"\s*
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

$artiWorkspaceVersionReference = $artiCliManifest -match '(?m)^\s*version\.workspace\s*=\s*true\s*
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

if (-not $artiDirectVersionMatches -and -not ($artiWorkspaceVersionReference -and $artiWorkspaceVersionMatches)) {
    throw "Pinned Arti source commit does not attest arti $artiVersion."
}
$artiUpstreamLicenseFiles = @(Get-ChildItem -LiteralPath $artiUpstreamSourceRoot.FullName -File |
    Where-Object { $_.Name -in @('LICENSE-APACHE', 'LICENSE-MIT') })
foreach ($requiredLicenseName in @('LICENSE-APACHE', 'LICENSE-MIT')) {
    if (@($artiUpstreamLicenseFiles | Where-Object { $_.Name -eq $requiredLicenseName }).Count -ne 1) {
        throw "Pinned Arti upstream source is missing $requiredLicenseName."
    }
}
$artiSourceArchiveSha256 = Get-Sha256 $artiSourceArchive

$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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
    if ([string]$package.name -eq 'arti' -and [string]$package.version -eq $artiVersion) {
        $licenseFiles = @($licenseFiles + $artiUpstreamLicenseFiles | Sort-Object -Property FullName -Unique)
    }
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

$artiCliManifestPath = Join-Path $artiUpstreamSourceRoot.FullName 'crates\arti\Cargo.toml'
if (-not (Test-Path -LiteralPath $artiCliManifestPath -PathType Leaf)) {
    throw 'Pinned Arti upstream archive is missing crates/arti/Cargo.toml.'
}
$artiCliManifest = Get-Content -LiteralPath $artiCliManifestPath -Raw
$artiDirectVersionMatches = $artiCliManifest -match '(?m)^\s*version\s*=\s*"2\.9\.0"\s*
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

$artiWorkspaceVersionReference = $artiCliManifest -match '(?m)^\s*version\.workspace\s*=\s*true\s*
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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

if (-not $artiDirectVersionMatches -and -not ($artiWorkspaceVersionReference -and $artiWorkspaceVersionMatches)) {
    throw "Pinned Arti source commit does not attest arti $artiVersion."
}
$artiUpstreamLicenseFiles = @(Get-ChildItem -LiteralPath $artiUpstreamSourceRoot.FullName -File |
    Where-Object { $_.Name -in @('LICENSE-APACHE', 'LICENSE-MIT') })
foreach ($requiredLicenseName in @('LICENSE-APACHE', 'LICENSE-MIT')) {
    if (@($artiUpstreamLicenseFiles | Where-Object { $_.Name -eq $requiredLicenseName }).Count -ne 1) {
        throw "Pinned Arti upstream source is missing $requiredLicenseName."
    }
}
$artiSourceArchiveSha256 = Get-Sha256 $artiSourceArchive

$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion source has no Cargo.lock; refusing a non-reproducible dependency resolution."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    # The installed binary expects its Cargo subcommand token when invoked
    # directly: cargo-cyclonedx cyclonedx [OPTIONS].
    # Version 0.5.10 supports CycloneDX 1.6.
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally {
    Pop-Location
}
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $defaultArtiBom = Join-Path $artiSource.FullName 'bom.json'
    if (Test-Path $defaultArtiBom) {
        $generatedArtiBom = $defaultArtiBom
    } else {
        $candidates = @(Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
            Where-Object { $_.Name -match 'arti|bom' })
        if ($candidates.Count -ne 1) {
            throw "cargo-cyclonedx output is ambiguous: found $($candidates.Count) candidate BOM files."
        }
        $generatedArtiBom = $candidates[0].FullName
    }
}
if (-not (Test-Path $generatedArtiBom)) { throw 'cargo-cyclonedx completed but its JSON output could not be located.' }
if ((Get-Sha256 $artiLock) -ne $artiLockSha256) {
    throw 'cargo-cyclonedx modified the pinned Arti Cargo.lock; refusing a non-reproducible SBOM.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiDocument = Get-Content -LiteralPath $artiBom -Raw | ConvertFrom-Json
if ($artiDocument.bomFormat -ne 'CycloneDX' -or
    $artiDocument.specVersion -ne '1.6' -or
    @($artiDocument.components).Count -lt 1 -or
    -not $artiDocument.metadata -or
    -not $artiDocument.metadata.component -or
    [string]$artiDocument.metadata.component.name -ne 'arti' -or
    [string]$artiDocument.metadata.component.version -ne $artiVersion) {
    throw 'Arti CycloneDX output is invalid or does not identify the pinned arti 2.9.0 package.'
}

# Export the exact feature- and target-resolved Cargo package graph used by Arti.
# This is also the source of the transitive crate license-text inventory.
$artiMetadataPath = Join-Path $OutputDirectory 'arti-cargo-metadata.json'
$artiMetadataRawPath = Join-Path $sourceRoot 'arti-cargo-metadata.raw.json'
$artiMetadataArgs = @(
    'metadata', '--format-version', '1', '--locked',
    '--manifest-path', $artiManifest,
    '--no-default-features', '--features', $artiFeatures,
    '--filter-platform', $artiTarget
)
& cargo @artiMetadataArgs | Set-Content -LiteralPath $artiMetadataRawPath -Encoding UTF8
if ($LASTEXITCODE -ne 0) { throw 'Cargo metadata failed for the pinned Arti target/features.' }
# Cargo feature maps can contain case-distinct keys (for example Default/default).
# Windows PowerShell 5.1 does not support ConvertFrom-Json -AsHashtable. Parse
# with JavaScriptSerializer (case-sensitive Dictionary keys), then project only
# the Cargo metadata fields consumed below into ordinary PowerShell objects.
Add-Type -AssemblyName System.Web.Extensions
$cargoJsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$cargoJsonSerializer.MaxJsonLength = [int]::MaxValue
$cargoJsonSerializer.RecursionLimit = 1000
$cargoRawMetadata = $cargoJsonSerializer.DeserializeObject(
    (Get-Content -LiteralPath $artiMetadataRawPath -Raw)
)
if (-not ($cargoRawMetadata -is [System.Collections.IDictionary]) -or
    -not $cargoRawMetadata.ContainsKey('resolve') -or
    -not $cargoRawMetadata.ContainsKey('packages')) {
    throw 'Cargo metadata JSON has an unexpected top-level structure.'
}

$cargoPackages = @()
foreach ($rawPackage in $cargoRawMetadata['packages']) {
    $cargoDependencies = @()
    foreach ($rawDependency in $rawPackage['dependencies']) {
        $cargoDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            source = $rawDependency['source']
            req = $rawDependency['req']
            kind = $rawDependency['kind']
            target = $rawDependency['target']
            optional = $rawDependency['optional']
            uses_default_features = $rawDependency['uses_default_features']
            features = @($rawDependency['features'])
        }
    }
    $cargoTargets = @()
    foreach ($rawTarget in $rawPackage['targets']) {
        $cargoTargets += [pscustomobject]@{
            name = $rawTarget['name']
            kind = @($rawTarget['kind'])
            crate_types = @($rawTarget['crate_types'])
        }
    }
    $cargoPackages += [pscustomobject]@{
        id = $rawPackage['id']
        name = $rawPackage['name']
        version = $rawPackage['version']
        source = $rawPackage['source']
        license = $rawPackage['license']
        license_file = $rawPackage['license_file']
        manifest_path = $rawPackage['manifest_path']
        dependencies = $cargoDependencies
        targets = $cargoTargets
    }
}

$cargoResolvedNodes = @()
foreach ($rawNode in $cargoRawMetadata['resolve']['nodes']) {
    $cargoNodeDependencies = @()
    foreach ($rawDependency in $rawNode['deps']) {
        $cargoDependencyKinds = @()
        foreach ($rawKind in $rawDependency['dep_kinds']) {
            $cargoDependencyKinds += [pscustomobject]@{
                kind = $rawKind['kind']
                target = $rawKind['target']
            }
        }
        $cargoNodeDependencies += [pscustomobject]@{
            name = $rawDependency['name']
            pkg = $rawDependency['pkg']
            dep_kinds = $cargoDependencyKinds
        }
    }
    $cargoResolvedNodes += [pscustomobject]@{
        id = $rawNode['id']
        deps = $cargoNodeDependencies
    }
}

$artiMetadata = [pscustomobject]@{
    packages = $cargoPackages
    resolve = [pscustomobject]@{
        root = $cargoRawMetadata['resolve']['root']
        nodes = $cargoResolvedNodes
    }
}
if (-not $artiMetadata.resolve -or @($artiMetadata.resolve.nodes).Count -lt 1) {
    throw 'Arti Cargo metadata has no resolved dependency graph.'
}

# Publish a path-free metadata record. Raw Cargo metadata contains absolute
# manifest/source/cache paths that would disclose the runner's local profile.
$artiPackageIdMap = @{}
foreach ($package in $artiMetadata.packages) {
    $rawPackageId = [string]$package.id
    $canonicalPackageId = if ($rawPackageId -match '^path\+file:') {
        "pkg:cargo/$($package.name)@$($package.version)"
    } else {
        $rawPackageId
    }
    if ($artiPackageIdMap.Values -contains $canonicalPackageId) {
        throw "Arti Cargo metadata contains duplicate canonical package identity: $canonicalPackageId"
    }
    $artiPackageIdMap[$rawPackageId] = $canonicalPackageId
}
$sanitizedPackages = @()
foreach ($package in $artiMetadata.packages) {
    $sanitizedDependencies = @()
    foreach ($dependency in $package.dependencies) {
        $sanitizedDependencies += [ordered]@{
            name = [string]$dependency.name
            source = [string]$dependency.source
            requirement = [string]$dependency.req
            kind = [string]$dependency.kind
            target = [string]$dependency.target
            optional = [bool]$dependency.optional
            defaultFeatures = [bool]$dependency.uses_default_features
            features = @($dependency.features)
        }
    }
    $sanitizedTargets = @()
    foreach ($target in $package.targets) {
        $sanitizedTargets += [ordered]@{
            name = [string]$target.name
            kind = @($target.kind)
            crateTypes = @($target.crate_types)
        }
    }
    $sanitizedPackages += [ordered]@{
        id = $artiPackageIdMap[[string]$package.id]
        name = [string]$package.name
        version = [string]$package.version
        source = [string]$package.source
        license = [string]$package.license
        licenseFile = [string]$package.license_file
        dependencies = $sanitizedDependencies
        targets = $sanitizedTargets
    }
}
$sanitizedResolvedNodes = @()
foreach ($node in $artiMetadata.resolve.nodes) {
    $rawNodeId = [string]$node.id
    if (-not $artiPackageIdMap.ContainsKey($rawNodeId)) {
        throw "Arti resolved graph contains an unknown package node: $rawNodeId"
    }
    $sanitizedNodeDependencies = @()
    foreach ($dependency in $node.deps) {
        $rawDependencyId = [string]$dependency.pkg
        if (-not $artiPackageIdMap.ContainsKey($rawDependencyId)) {
            throw "Arti resolved graph contains an unknown dependency node: $rawDependencyId"
        }
        $sanitizedKinds = @()
        foreach ($kind in $dependency.dep_kinds) {
            $sanitizedKinds += [ordered]@{
                kind = [string]$kind.kind
                target = [string]$kind.target
            }
        }
        $sanitizedNodeDependencies += [ordered]@{
            name = [string]$dependency.name
            packageId = $artiPackageIdMap[$rawDependencyId]
            kinds = $sanitizedKinds
        }
    }
    $sanitizedResolvedNodes += [ordered]@{
        packageId = $artiPackageIdMap[$rawNodeId]
        dependencies = $sanitizedNodeDependencies
    }
}
if (-not $artiPackageIdMap.ContainsKey([string]$artiMetadata.resolve.root)) {
    throw 'Arti Cargo metadata root package is missing from the package index.'
}
$sanitizedMetadata = [ordered]@{
    schemaVersion = 1
    target = $artiTarget
    features = $artiFeatures
    cargoLockSha256 = $artiLockSha256
    rootPackageId = $artiPackageIdMap[[string]$artiMetadata.resolve.root]
    packages = $sanitizedPackages
    resolvedNodes = $sanitizedResolvedNodes
}
$sanitizedMetadata | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $artiMetadataPath -Encoding UTF8
$artiPackagesById = @{}
foreach ($package in $artiMetadata.packages) { $artiPackagesById[[string]$package.id] = $package }
$artiResolvedPackageIds = @($artiMetadata.resolve.nodes | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
$artiDependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\arti-dependencies'
New-Item -ItemType Directory -Force -Path $artiDependencyLicenseRoot | Out-Null
$artiLicenseInventory = @()
$artiPackageIndex = 0
foreach ($packageId in $artiResolvedPackageIds) {
    if (-not $artiPackagesById.ContainsKey($packageId)) {
        throw "Arti resolved graph references a missing package record: $packageId"
    }
    $package = $artiPackagesById[$packageId]
    $packageDir = Split-Path -Parent ([string]$package.manifest_path)
    if (-not (Test-Path $packageDir -PathType Container)) {
        throw "Arti crate source directory is unavailable: $($package.name)@$($package.version)"
    }
    $licenseFiles = @(Get-ChildItem -LiteralPath $packageDir -File -Recurse |
        Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
    $licenseFileRelative = [string]$package.license_file
    if (-not [string]::IsNullOrWhiteSpace($licenseFileRelative)) {
        if ([IO.Path]::IsPathRooted($licenseFileRelative) -or $licenseFileRelative -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "Arti package declares an unsafe license_file path: $($package.name)@$($package.version)"
        }
        $declaredLicenseFile = Join-Path $packageDir $licenseFileRelative
        if ((Test-Path $declaredLicenseFile -PathType Leaf) -and
            -not ($licenseFiles | Where-Object { $_.FullName -eq (Get-Item $declaredLicenseFile).FullName })) {
            $licenseFiles += Get-Item -LiteralPath $declaredLicenseFile
        }
    }
    $copiedLicenseFiles = @()
    if ($licenseFiles.Count -gt 0) {
        $artiPackageIndex++
        $safePackageName = ([string]$package.name -replace '[^A-Za-z0-9._-]', '_')
        $safePackageVersion = ([string]$package.version -replace '[^A-Za-z0-9._-]', '_')
        $packageLicenseRelativeDir = ('crate-{0:D4}-{1}-{2}' -f $artiPackageIndex, $safePackageName, $safePackageVersion)
        $packageLicenseDir = Join-Path $artiDependencyLicenseRoot $packageLicenseRelativeDir
        foreach ($licenseFile in $licenseFiles) {
            $relativeLicensePath = $licenseFile.FullName.Substring($packageDir.Length).TrimStart('\')
            $destination = Join-Path $packageLicenseDir $relativeLicensePath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
            Copy-Item -LiteralPath $licenseFile.FullName -Destination $destination -Force
            $copiedLicenseFiles += [pscustomobject]@{
                path = $relativeLicensePath.Replace('\','/')
                sha256 = Get-Sha256 $licenseFile.FullName
            }
        }
    }
    $artiLicenseInventory += [pscustomobject]@{
        package = [string]$package.name
        version = [string]$package.version
        packageId = $artiPackageIdMap[$packageId]
        declaredLicense = [string]$package.license
        declaredLicenseFile = $licenseFileRelative
        bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/arti-dependencies/$packageLicenseRelativeDir" } else { '' }
        licenseFileCount = $licenseFiles.Count
        status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
        files = $copiedLicenseFiles
    }
}
$artiLicenseInventoryPath = Join-Path $OutputDirectory 'arti-crate-license-inventory.json'
ConvertTo-Json -InputObject @($artiLicenseInventory) -Depth 50 | Set-Content -LiteralPath $artiLicenseInventoryPath -Encoding UTF8
$artiLicenseInventorySha256 = Get-CanonicalTextSha256 $artiLicenseInventoryPath
$artiCargoMetadataCanonical = Get-CanonicalTextSha256 $artiMetadataPath
} finally {
    $env:CARGO_HOME = $oldCargoHome
    $env:RUSTUP_HOME = $oldRustupHome
}


$artiLicenseOutput = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $artiLicenseOutput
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
$oldGoModCache = $env:GOMODCACHE
$oldGoCache = $env:GOCACHE
$oldGoFlags = $env:GOFLAGS
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
$oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOMODCACHE, $env:GOCACHE | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOMODCACHE = $oldGoModCache
    $env:GOCACHE = $oldGoCache
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
if ($LASTEXITCODE -ne 0 -or $lyrebirdCommit -ne $lyrebirdExpectedCommit) {
    throw "Lyrebird 0.10.1 tag resolved to unexpected commit '$lyrebirdCommit'; expected '$lyrebirdExpectedCommit'."
}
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
$oldGoSumDb = $env:GOSUMDB
$oldGoProxy = $env:GOPROXY
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Match build-pt-android.ps1 exactly: it clears GOFLAGS for the shipped binary.
    $env:GOFLAGS = ''
    $env:GOSUMDB = 'sum.golang.org'
    $env:GOPROXY = 'https://proxy.golang.org,direct'
    $env:GOMODCACHE = Join-Path $tempRoot 'go-mod-cache'
    $env:GOCACHE = Join-Path $tempRoot 'go-cache'
    $env:GOPATH = Join-Path $tempRoot 'gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleRecords = @(& $goExe list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}|{{.Main}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate Lyrebird module source directories.' }

        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        $moduleLicenseInventory = @()
        foreach ($moduleRecord in $moduleRecords) {
            if ([string]::IsNullOrWhiteSpace($moduleRecord)) { continue }
            $parts = $moduleRecord -split '\|', 4
            if ($parts.Count -ne 4) { throw "Unexpected Go module inventory record: $moduleRecord" }
            $modulePath = $parts[0]
            $moduleVersion = $parts[1]
            $moduleDir = $parts[2]
            $moduleIsMain = $parts[3] -eq 'true'
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) {
                throw "Go module source directory is unavailable: $modulePath@$moduleVersion"
            }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File -Recurse |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE|UNLICENSE|COPYRIGHT|THIRD[-_]PARTY[-_](NOTICES|LICENSES)|PATENTS)([-_.].*)?$' })
            $copiedFiles = @()
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseRelativeDir = ('module-{0:D3}' -f $moduleIndex)
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot $moduleLicenseRelativeDir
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
            if ($moduleIsMain -and $licenseFiles.Count -eq 0) {
                throw 'Lyrebird main module has no captured LICENSE/NOTICE resources.'
            }
            $moduleLicenseInventory += [pscustomobject]@{
                module = $modulePath
                version = $moduleVersion
                isMainModule = [bool]$moduleIsMain
                bundlePath = if ($licenseFiles.Count -gt 0) { "upstream-licenses/lyrebird-dependencies/$moduleLicenseRelativeDir" } else { '' }
                licenseFileCount = $licenseFiles.Count
                status = if ($licenseFiles.Count -gt 0) { 'license-files-captured' } else { 'no-license-file-found' }
                files = $copiedFiles
            }
        }
        $lyrebirdLicenseInventoryPath = Join-Path $OutputDirectory 'lyrebird-module-license-inventory.json'
ConvertTo-Json -InputObject @($moduleLicenseInventory) -Depth 50 | Set-Content -LiteralPath $lyrebirdLicenseInventoryPath -Encoding UTF8
if (@($moduleLicenseInventory | Where-Object { $_.isMainModule }).Count -ne 1) {
    throw 'Lyrebird Go module inventory must contain exactly one main module.'
}
$lyrebirdLicenseInventorySha256 = Get-CanonicalTextSha256 $lyrebirdLicenseInventoryPath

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
    $env:GOFLAGS = $oldGoFlags
    $env:GOSUMDB = $oldGoSumDb
    $env:GOPROXY = $oldGoProxy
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
        if ($goInfo -notmatch "(?m)^\s*mod\s+\S+\s+$([regex]::Escape($libXrayVersion))(\s|$)") {
            throw "libXray native object $($nativeFile.Name) does not attest main module version $libXrayVersion."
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
            -not $binaryDocument.metadata.component -or
            [string]$binaryDocument.metadata.component.version -ne $libXrayVersion) {
            throw "Go binary SBOM is invalid or has the wrong pinned libXray version for $($nativeFile.Name)."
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
            licenses = @(@{ license = @{ id = 'Apache-2.0' } })
        }
        properties = @(
            @{ name = 'dropoff:rustc-version'; value = $rustcVersionOutput },
            @{ name = 'dropoff:cargo-version'; value = $cargoVersionOutput },
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiCargoMetadataCanonical },
            @{ name = 'dropoff:arti-license-inventory-sha256'; value = $artiLicenseInventorySha256 },
            @{ name = 'dropoff:go-version'; value = $goVersionOutput },
            @{ name = 'dropoff:go-toolchain-sha256'; value = $goZipHash },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-expected-commit'; value = $lyrebirdExpectedCommit },
            @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = $lyrebirdLicenseInventorySha256 },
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
    $hasUnresolvedLicense = Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses))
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
        } elseif ($hasUnresolvedLicense) {
            'License metadata contains NOASSERTION/NONE/UNKNOWN/UNLICENSED or an equivalent unresolved marker.'
        } elseif ($evidenceLicenses.Count -gt 0 -and $declaredLicenses.Count -eq 0) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$unknownLicenseCount = @($reviewItems | Where-Object {
    $_.reviewStatus -ne 'not-applicable' -and (
        ($_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($_.declaredLicenses) + @($_.detectedLicenseEvidence)))
    )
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
Copy-LicenseFiles -SourceDirectory $artiUpstreamSourceRoot.FullName -DestinationDirectory $repoArtiLicenseDir
Copy-LicenseFiles -SourceDirectory $lyrebirdRoot -DestinationDirectory $repoLyrebirdLicenseDir -Recurse

@(
    "Rust compiler: $rustcVersionOutput"
    "Cargo: $cargoVersionOutput"
    "Arti version: $artiVersion"
    "Arti target: $artiTarget"
    "Arti features: $artiFeatures"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Arti Cargo metadata SHA-256: $artiCargoMetadataCanonical"
    "Arti license inventory SHA-256: $artiLicenseInventorySha256"
    "Arti resolved crate count: $($artiLicenseInventory.Count)"
    "Go toolchain: $goVersionOutput"
    "Go toolchain archive SHA-256: $goZipHash"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird license inventory SHA-256: $lyrebirdLicenseInventorySha256"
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
