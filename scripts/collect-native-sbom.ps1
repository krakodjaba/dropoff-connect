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

Require-Command 'cargo'
Require-Command 'git'
Require-Command 'rustc'
New-Item -ItemType Directory -Force -Path $OutputDirectory, $toolRoot, $sourceRoot, $downloadRoot, $goBin | Out-Null
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)

# Install a pinned CycloneDX Cargo generator. It resolves the exact feature/target
# graph through Cargo metadata and omits dev-dependencies from the binary SBOM.
$cargoCycloneDx = Join-Path $cargoHome 'bin\cargo-cyclonedx.exe'
if (-not (Test-Path $cargoCycloneDx)) {
    Invoke-Checked 'cargo' @('install', 'cargo-cyclonedx', '--version', $cargoCycloneDxVersion, '--locked') 'Unable to install pinned cargo-cyclonedx'
}
if (-not (Test-Path $cargoCycloneDx)) { throw "cargo-cyclonedx $cargoCycloneDxVersion was not installed." }

# Resolve the exact Arti crates.io source package without rebuilding or replacing
# the pinned runtime executable in app/src/main/jniLibs.
$artiSource = $null
$registrySource = Join-Path $cargoHome 'registry\src'
if (Test-Path $registrySource) {
    $artiSource = Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$artiVersion" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'Cargo.toml') } | Select-Object -First 1
}
if (-not $artiSource) {
    $probe = Join-Path $sourceRoot 'arti-probe'
    New-Item -ItemType Directory -Force -Path $probe | Out-Null
    @"
[package]
name = "dropoff-arti-sbom-probe"
version = "0.0.0"
edition = "2021"

[dependencies]
arti = { version = "$artiVersion", default-features = false, features = ["tokio", "rustls-ring", "harden", "bridge-client", "pt-client", "static-sqlite"] }
"@ | Set-Content -LiteralPath (Join-Path $probe 'Cargo.toml') -Encoding UTF8
    'fn main() {}' | Set-Content -LiteralPath (Join-Path $probe 'src.rs') -Encoding ASCII
    New-Item -ItemType Directory -Force -Path (Join-Path $probe 'src') | Out-Null
    'fn main() {}' | Set-Content -LiteralPath (Join-Path $probe 'src\main.rs') -Encoding ASCII
    Invoke-Checked 'cargo' @('metadata', '--format-version', '1', '--manifest-path', (Join-Path $probe 'Cargo.toml')) 'Cargo could not resolve the pinned Arti package'
    $artiSource = Get-ChildItem -LiteralPath $registrySource -Directory -Recurse -Filter "arti-$artiVersion" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'Cargo.toml') } | Select-Object -First 1
}
if (-not $artiSource) { throw "Arti $artiVersion source was not found in the Cargo registry cache." }
$artiManifest = Join-Path $artiSource.FullName 'Cargo.toml'
$artiLock = Join-Path $artiSource.FullName 'Cargo.lock'
if (-not (Test-Path $artiLock)) {
    throw "Arti $artiVersion registry source has no Cargo.lock; refusing to generate a potentially non-reproducible SBOM."
}
$artiLockSha256 = Get-Sha256 $artiLock
$artiBom = Join-Path $OutputDirectory 'arti-native.cdx.json'
Push-Location $artiSource.FullName
try {
    Invoke-Checked $cargoCycloneDx @(
        'cyclonedx', '--manifest-path', $artiManifest, '--format', 'json',
        '--describe', 'binaries', '--target', $artiTarget,
        '--no-default-features', '--features', $artiFeatures,
        '--spec-version', '1.6', '--override-filename', 'arti-native'
    ) 'cargo-cyclonedx failed for the pinned Arti feature set'
} finally { Pop-Location }
$generatedArtiBom = Join-Path $artiSource.FullName 'arti-native.json'
if (-not (Test-Path $generatedArtiBom)) {
    $generatedArtiBom = Join-Path $artiSource.FullName 'bom.json'
}
if (-not (Test-Path $generatedArtiBom)) {
    $generatedArtiBom = Get-ChildItem -LiteralPath $artiSource.FullName -Filter '*.json' -File |
        Where-Object { $_.Name -match 'arti|bom' } | Select-Object -First 1 | ForEach-Object FullName
}
if (-not $generatedArtiBom -or -not (Test-Path $generatedArtiBom)) {
    throw 'cargo-cyclonedx completed but its JSON output could not be located.'
}
Copy-Item -LiteralPath $generatedArtiBom -Destination $artiBom -Force
$artiLicenseDir = Join-Path $OutputDirectory 'upstream-licenses\arti-2.9.0'
New-Item -ItemType Directory -Force -Path $artiLicenseDir | Out-Null
Get-ChildItem -LiteralPath $artiSource.FullName -File |
    Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE)' } |
    Copy-Item -Destination $artiLicenseDir -Force
if (-not (Test-Path (Join-Path $artiLicenseDir 'LICENSE-APACHE'))) {
    throw 'Arti upstream LICENSE-APACHE is missing from the exact 2.9.0 source package.'
}
if (-not (Test-Path (Join-Path $artiLicenseDir 'LICENSE-MIT'))) {
    throw 'Arti upstream LICENSE-MIT is missing from the exact 2.9.0 source package.'
}

# Download and verify the same pinned Go toolchain used by the Lyrebird build.
if (-not (Test-Path $goExe)) {
    $goZip = Join-Path $downloadRoot "go$goVersion.windows-amd64.zip"
    if (-not (Test-Path $goZip)) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri "https://go.dev/dl/go$goVersion.windows-amd64.zip" -OutFile $goZip
    }
    $actualGoZipHash = Get-Sha256 $goZip
    if ($actualGoZipHash -ne $goZipSha256) {
        Remove-Item -LiteralPath $goZip -Force
        throw "Go toolchain SHA-256 mismatch: expected $goZipSha256, got $actualGoZipHash"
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

$oldGoBin = $env:GOBIN
$oldGoPath = $env:GOPATH
$oldGoToolchain = $env:GOTOOLCHAIN
$oldGoOs = $env:GOOS
$oldGoArch = $env:GOARCH
$oldCgo = $env:CGO_ENABLED
try {
    $env:GOBIN = $goBin
    $env:GOPATH = Join-Path $root '.build\gopath'
    $env:GOTOOLCHAIN = 'local'
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    New-Item -ItemType Directory -Force -Path $env:GOPATH | Out-Null
    Invoke-Checked $goExe @('install', "github.com/CycloneDX/cyclonedx-gomod/cmd/cyclonedx-gomod@$cyclonedxGoModVersion") 'Unable to install pinned cyclonedx-gomod'
} finally {
    $env:GOBIN = $oldGoBin
    $env:GOPATH = $oldGoPath
    $env:GOTOOLCHAIN = $oldGoToolchain
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
}
$cyclonedxGoMod = Join-Path $goBin 'cyclonedx-gomod.exe'
if (-not (Test-Path $cyclonedxGoMod)) { throw "cyclonedx-gomod $cyclonedxGoModVersion was not installed." }

# Fetch the official Tor Project Lyrebird tag, resolve its immutable commit, and
# produce an application SBOM under the same Android/arm64/cgo build constraints.
$lyrebirdRoot = Join-Path $sourceRoot "lyrebird-$lyrebirdVersion"
if (Test-Path $lyrebirdRoot) { Remove-Item -LiteralPath $lyrebirdRoot -Recurse -Force }
Invoke-Checked 'git' @('-c', 'http.version=HTTP/1.1', 'clone', '--depth', '1', '--single-branch', '--branch', $lyrebirdVersion, 'https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird.git', $lyrebirdRoot) 'Unable to fetch official Lyrebird source'
$lyrebirdTag = (& git -C $lyrebirdRoot describe --tags --exact-match 2>$null | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $lyrebirdTag -ne $lyrebirdVersion) {
    throw "Lyrebird source tag mismatch: expected $lyrebirdVersion, got '$lyrebirdTag'."
}
$lyrebirdCommit = (& git -C $lyrebirdRoot rev-parse HEAD).Trim()
$lyrebirdGoSum = Join-Path $lyrebirdRoot 'go.sum'
if (-not (Test-Path $lyrebirdGoSum)) { throw 'Lyrebird go.sum is missing; dependency checksums cannot be recorded.' }
$lyrebirdGoSumSha256 = Get-Sha256 $lyrebirdGoSum
$lyrebirdLicenseDir = Join-Path $OutputDirectory "upstream-licenses\lyrebird-$lyrebirdVersion"
New-Item -ItemType Directory -Force -Path $lyrebirdLicenseDir | Out-Null
Get-ChildItem -LiteralPath $lyrebirdRoot -File -Recurse |
    Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE)(\..*)?$' } |
    ForEach-Object {
        $relative = $_.FullName.Substring($lyrebirdRoot.Length).TrimStart('\')
        $destination = Join-Path $lyrebirdLicenseDir $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
    }
if (-not (Get-ChildItem -LiteralPath $lyrebirdLicenseDir -File -Recurse | Where-Object { $_.Name -match '^LICENSE' })) {
    throw 'Lyrebird upstream LICENSE files were not found in the exact source tag.'
}
$lyrebirdBom = Join-Path $OutputDirectory 'lyrebird-native.cdx.json'
$oldGoOs = $env:GOOS; $oldGoArch = $env:GOARCH; $oldCgo = $env:CGO_ENABLED
$oldGoModCache = $env:GOMODCACHE; $oldGoCache = $env:GOCACHE; $oldGoPath = $env:GOPATH; $oldGoBin = $env:GOBIN; $oldGoToolchain = $env:GOTOOLCHAIN
try {
    $env:GOOS = 'android'; $env:GOARCH = 'arm64'; $env:CGO_ENABLED = '1'
    $env:GOMODCACHE = Join-Path $root '.build\go-mod-cache'
    $env:GOCACHE = Join-Path $root '.build\go-cache'
    $env:GOPATH = Join-Path $root '.build\gopath'
    $env:GOBIN = $goBin
    $env:GOTOOLCHAIN = 'local'
    New-Item -ItemType Directory -Force -Path $env:GOMODCACHE, $env:GOCACHE, $env:GOPATH | Out-Null
    Push-Location $lyrebirdRoot
    try {
        Invoke-Checked $goExe @('mod', 'download', 'all') 'Unable to resolve Lyrebird Go module graph'
        $moduleDirs = @(& $goExe list -m -f '{{.Dir}}' all)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate resolved Lyrebird module source directories.' }
        $dependencyLicenseRoot = Join-Path $OutputDirectory 'upstream-licenses\lyrebird-dependencies'
        New-Item -ItemType Directory -Force -Path $dependencyLicenseRoot | Out-Null
        $moduleIndex = 0
        foreach ($moduleDir in $moduleDirs) {
            if ([string]::IsNullOrWhiteSpace($moduleDir) -or -not (Test-Path $moduleDir -PathType Container)) { continue }
            $licenseFiles = @(Get-ChildItem -LiteralPath $moduleDir -File |
                Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE)(\..*)?$' })
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot ('module-{0:D3}-{1}' -f $moduleIndex, (Split-Path -Leaf $moduleDir))
                New-Item -ItemType Directory -Force -Path $moduleLicenseDir | Out-Null
                $licenseFiles | Copy-Item -Destination $moduleLicenseDir -Force
            }
        }
        Invoke-Checked $cyclonedxGoMod @('app', '-licenses', '-json', '-output', $lyrebirdBom, '-main', './cmd/lyrebird', $lyrebirdRoot) 'cyclonedx-gomod failed for Lyrebird Android/arm64 application'
    } finally { Pop-Location }
} finally {
    $env:GOOS = $oldGoOs; $env:GOARCH = $oldGoArch; $env:CGO_ENABLED = $oldCgo
    $env:GOMODCACHE = $oldGoModCache; $env:GOCACHE = $oldGoCache; $env:GOPATH = $oldGoPath; $env:GOBIN = $oldGoBin; $env:GOTOOLCHAIN = $oldGoToolchain
}

# Inspect the exact pinned AAR, not just its Maven coordinates. Every embedded
# native binary is inventoried; Go build metadata is used when present. Unknown
# native payloads are retained as components and intentionally remain review items.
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
$aarLicenseDir = Join-Path $OutputDirectory 'upstream-licenses\libxray-aar'
New-Item -ItemType Directory -Force -Path $aarLicenseDir | Out-Null
Get-ChildItem -LiteralPath $aarExtract -File -Recurse |
    Where-Object { $_.Name -match '^(LICENSE|COPYING|NOTICE)(\..*)?
if ($aarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects; expected Android runtime payload.' }
$aarBomComponents = @()
$aarBomDependencies = @()
$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    if ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+') {
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        $versionArg = $libXrayVersion
        Invoke-Checked $cyclonedxGoMod @('bin', '-licenses', '-json', '-output', $binaryBom, '-version', $versionArg, $nativeFile.FullName) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $aarBom = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        $aarBomComponents += @($aarBom.components)
        $aarBomDependencies += @($aarBom.dependencies)
    }
    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $hasGoBuildInfo = ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+')
    $nativeComponentType = if ($hasGoBuildInfo) { 'file' } else { 'library' }
    $nativeLicenseScope = if ($hasGoBuildInfo) {
        'go-buildinfo-components-included-in-sbom'
    } else {
        'opaque-native-payload-requires-manual-provenance-and-license-review'
    }
    $aarBomComponents += [pscustomobject]@{
        type = $nativeComponentType
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        properties = @(
            @{ name = 'dropoff:archive-path'; value = $relative },
            @{ name = 'dropoff:license-scope'; value = $nativeLicenseScope }
        )
    }
}
$aarComponent = [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; embedded Xray-core is inventoried separately' })
}
$aarBomComponents += $aarComponent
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

# Merge the language-specific BOMs without discarding dependency edges or license
# evidence. The result is a single CycloneDX 1.6 document for the native payload.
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
        properties = @(@{ name = 'dropoff:license-scope'; value = 'artifact-hash-only; underlying crate licenses are represented by the Arti dependency components' })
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
            @{ name = 'dropoff:license-scope'; value = 'artifact-hash-only; underlying Go module licenses are represented by the Lyrebird dependency components' }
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
    if (-not $uniqueComponents.ContainsKey($ref)) { $uniqueComponents[$ref] = $component }
}
$dependencies += $aarBomDependencies
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) { if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) } }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
}
$dependencyList += [pscustomobject]@{
    ref = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
    dependsOn = @(
        "pkg:generic/arti-android@$artiVersion",
        "pkg:generic/lyrebird-android@$lyrebirdVersion",
        "pkg:generic/libxray-aar@$libXrayVersion"
    )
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
            version = $libXrayVersion
            'bom-ref' = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
            purl = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:arti-cargo-lock-sha256'; value = $artiLockSha256 },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-go-sum-sha256'; value = $lyrebirdGoSumSha256 },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a machine-readable review queue. License detections from Go are
# evidence, not legal conclusions; no automated approval is emitted here.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $licenseProperty = $component.PSObject.Properties['licenses']
    $evidenceProperty = $component.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { @($evidenceLicenseProperty.Value) } else { @() }
    } else { @() }
    $hasDeclared = $declaredLicenses.Count -gt 0
    $hasEvidence = $evidenceLicenses.Count -gt 0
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
        } elseif (-not $hasDeclared -and -not $hasEvidence) {
            'No declared SPDX license or detected license evidence; manual source review required.'
        } elseif ($hasEvidence -and -not $hasDeclared) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-Sha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = @($reviewItems | Where-Object { $_.reviewStatus -ne 'not-applicable' -and $_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0 }).Count
    unapprovedLicenseCount = $null
    note = 'This report is an inventory and review queue, not legal approval. License evidence must be verified against exact upstream source and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage exact upstream license texts at the paths enforced by the release verifier.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
New-Item -ItemType Directory -Force -Path $repoArtiLicenseDir, $repoLyrebirdLicenseDir | Out-Null
Get-ChildItem -LiteralPath $artiLicenseDir -File | Copy-Item -Destination $repoArtiLicenseDir -Force
Get-ChildItem -LiteralPath $lyrebirdLicenseDir -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($lyrebirdLicenseDir.Length).TrimStart('\')
    $destination = Join-Path $repoLyrebirdLicenseDir $relative
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
}

@(
    "Arti version: $artiVersion"
    "Arti features: $artiFeatures"
    "Arti target: $artiTarget"
    "Arti Cargo.lock SHA-256: $artiLockSha256"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "Lyrebird go.sum SHA-256: $lyrebirdGoSumSha256"
    "libXray version: $libXrayVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $($reviewItems.Count)"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); review items: $($reviewItems.Count)"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
 })
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot ('module-{0:D3}-{1}' -f $moduleIndex, (Split-Path -Leaf $moduleDir))
                New-Item -ItemType Directory -Force -Path $moduleLicenseDir | Out-Null
                $licenseFiles | Copy-Item -Destination $moduleLicenseDir -Force
            }
        }
        Invoke-Checked $cyclonedxGoMod @('app', '-licenses', '-json', '-output', $lyrebirdBom, '-main', './cmd/lyrebird', '-packages', $lyrebirdRoot) 'cyclonedx-gomod failed for Lyrebird Android/arm64 application'
    } finally { Pop-Location }
} finally {
    $env:GOOS = $oldGoOs; $env:GOARCH = $oldGoArch; $env:CGO_ENABLED = $oldCgo
    $env:GOMODCACHE = $oldGoModCache; $env:GOCACHE = $oldGoCache; $env:GOPATH = $oldGoPath; $env:GOBIN = $oldGoBin; $env:GOTOOLCHAIN = $oldGoToolchain
}

# Inspect the exact pinned AAR, not just its Maven coordinates. Every embedded
# native binary is inventoried; Go build metadata is used when present. Unknown
# native payloads are retained as components and intentionally remain review items.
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
$aarNativeFiles = @(Get-ChildItem -LiteralPath $aarExtract -File -Recurse -Filter '*.so')
if ($aarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects; expected Android runtime payload.' }
$aarBomComponents = @()
$aarBomDependencies = @()
$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    if ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+') {
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        $versionArg = $libXrayVersion
        Invoke-Checked $cyclonedxGoMod @('bin', '-licenses', '-json', '-output', $binaryBom, '-version', $versionArg, $nativeFile.FullName) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $aarBom = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        $aarBomComponents += @($aarBom.components)
        $aarBomDependencies += @($aarBom.dependencies)
    }
    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $aarBomComponents += [pscustomobject]@{
        type = 'file'
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        properties = @(@{ name = 'dropoff:archive-path'; value = $relative })
    }
}
$aarComponent = [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; embedded Xray-core is inventoried separately' })
}
$aarBomComponents += $aarComponent

# Merge the language-specific BOMs without discarding dependency edges or license
# evidence. The result is a single CycloneDX 1.6 document for the native payload.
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
        type = 'application'
        name = 'Arti Android runtime executable'
        version = $artiVersion
        'bom-ref' = "pkg:generic/arti-android@$artiVersion"
        purl = "pkg:generic/arti-android@$artiVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\libarti.so')) })
        licenses = @(@{ expression = 'Apache-2.0 OR MIT' })
    },
    [pscustomobject]@{
        type = 'application'
        name = 'Lyrebird Android runtime executable'
        version = $lyrebirdVersion
        'bom-ref' = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        purl = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so')) })
        properties = @(@{ name = 'dropoff:upstream-commit'; value = $lyrebirdCommit })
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
    if (-not $uniqueComponents.ContainsKey($ref)) { $uniqueComponents[$ref] = $component }
}
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) { if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) } }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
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
            version = $libXrayVersion
            'bom-ref' = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
            purl = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$dependencyList += [pscustomobject]@{
    ref = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
    dependsOn = @(
        "pkg:generic/arti-android@$artiVersion",
        "pkg:generic/lyrebird-android@$lyrebirdVersion",
        "pkg:generic/libxray-aar@$libXrayVersion"
    )
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a machine-readable review queue. License detections from Go are
# evidence, not legal conclusions; no automated approval is emitted here.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $hasDeclared = ($component.licenses -and @($component.licenses).Count -gt 0)
    $hasEvidence = ($component.evidence -and $component.evidence.licenses -and @($component.evidence.licenses).Count -gt 0)
    if (-not $hasDeclared -and -not $hasEvidence) {
        $reviewItems += [pscustomobject]@{
            bomRef = [string]$component.'bom-ref'
            name = [string]$component.name
            version = [string]$component.version
            reason = 'No declared SPDX license or detected license evidence; manual source review required.'
        }
    }
}
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-Sha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = $reviewItems.Count
    unapprovedLicenseCount = $null
    note = 'This report is an inventory and review queue, not legal approval. License evidence must be verified against exact upstream source and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage exact upstream license texts at the paths enforced by the release verifier.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
New-Item -ItemType Directory -Force -Path $repoArtiLicenseDir, $repoLyrebirdLicenseDir | Out-Null
Get-ChildItem -LiteralPath $artiLicenseDir -File | Copy-Item -Destination $repoArtiLicenseDir -Force
Get-ChildItem -LiteralPath $lyrebirdLicenseDir -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($lyrebirdLicenseDir.Length).TrimStart('\')
    $destination = Join-Path $repoLyrebirdLicenseDir $relative
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
}

@(
    "Arti version: $artiVersion"
    "Arti features: $artiFeatures"
    "Arti target: $artiTarget"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "libXray version: $libXrayVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $($reviewItems.Count)"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); review items: $($reviewItems.Count)"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
 } |
    ForEach-Object {
        $relative = $_.FullName.Substring($aarExtract.Length).TrimStart('\')
        $destination = Join-Path $aarLicenseDir $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
    }
$aarNativeFiles = @(Get-ChildItem -LiteralPath $aarExtract -File -Recurse -Filter '*.so')
if ($aarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects; expected Android runtime payload.' }
$aarBomComponents = @()
$aarBomDependencies = @()
$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    if ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+') {
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        $versionArg = $libXrayVersion
        Invoke-Checked $cyclonedxGoMod @('bin', '-licenses', '-json', '-output', $binaryBom, '-version', $versionArg, $nativeFile.FullName) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $aarBom = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        $aarBomComponents += @($aarBom.components)
        $aarBomDependencies += @($aarBom.dependencies)
    }
    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $aarBomComponents += [pscustomobject]@{
        type = 'file'
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        properties = @(@{ name = 'dropoff:archive-path'; value = $relative })
    }
}
$aarComponent = [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; embedded Xray-core is inventoried separately' })
}
$aarBomComponents += $aarComponent

# Merge the language-specific BOMs without discarding dependency edges or license
# evidence. The result is a single CycloneDX 1.6 document for the native payload.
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
        type = 'application'
        name = 'Arti Android runtime executable'
        version = $artiVersion
        'bom-ref' = "pkg:generic/arti-android@$artiVersion"
        purl = "pkg:generic/arti-android@$artiVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\libarti.so')) })
        licenses = @(@{ expression = 'Apache-2.0 OR MIT' })
    },
    [pscustomobject]@{
        type = 'application'
        name = 'Lyrebird Android runtime executable'
        version = $lyrebirdVersion
        'bom-ref' = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        purl = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so')) })
        properties = @(@{ name = 'dropoff:upstream-commit'; value = $lyrebirdCommit })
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
    if (-not $uniqueComponents.ContainsKey($ref)) { $uniqueComponents[$ref] = $component }
}
$dependencies += $aarBomDependencies
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) { if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) } }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
}
$dependencyList += [pscustomobject]@{
    ref = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
    dependsOn = @(
        "pkg:generic/arti-android@$artiVersion",
        "pkg:generic/lyrebird-android@$lyrebirdVersion",
        "pkg:generic/libxray-aar@$libXrayVersion"
    )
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
            version = $libXrayVersion
            'bom-ref' = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
            purl = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a machine-readable review queue. License detections from Go are
# evidence, not legal conclusions; no automated approval is emitted here.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $licenseProperty = $component.PSObject.Properties['licenses']
    $evidenceProperty = $component.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { @($evidenceLicenseProperty.Value) } else { @() }
    } else { @() }
    $hasDeclared = $declaredLicenses.Count -gt 0
    $hasEvidence = $evidenceLicenses.Count -gt 0
    $reviewItems += [pscustomobject]@{
        bomRef = [string]$component.'bom-ref'
        name = [string]$component.name
        version = [string]$component.version
        declaredLicenses = $declaredLicenses
        detectedLicenseEvidence = $evidenceLicenses
        reviewStatus = 'pending'
        reason = if (-not $hasDeclared -and -not $hasEvidence) {
            'No declared SPDX license or detected license evidence; manual source review required.'
        } elseif ($hasEvidence -and -not $hasDeclared) {
            'Detected license evidence must be verified against exact upstream source before assertion.'
        } else {
            'Declared license must be checked against exact upstream source and applicable notices.'
        }
    }
}
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-Sha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = @($reviewItems | Where-Object { $_.declaredLicenses.Count -eq 0 -and $_.detectedLicenseEvidence.Count -eq 0 }).Count
    unapprovedLicenseCount = $null
    note = 'This report is an inventory and review queue, not legal approval. License evidence must be verified against exact upstream source and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage exact upstream license texts at the paths enforced by the release verifier.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
New-Item -ItemType Directory -Force -Path $repoArtiLicenseDir, $repoLyrebirdLicenseDir | Out-Null
Get-ChildItem -LiteralPath $artiLicenseDir -File | Copy-Item -Destination $repoArtiLicenseDir -Force
Get-ChildItem -LiteralPath $lyrebirdLicenseDir -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($lyrebirdLicenseDir.Length).TrimStart('\')
    $destination = Join-Path $repoLyrebirdLicenseDir $relative
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
}

@(
    "Arti version: $artiVersion"
    "Arti features: $artiFeatures"
    "Arti target: $artiTarget"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "libXray version: $libXrayVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $($reviewItems.Count)"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); review items: $($reviewItems.Count)"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
 })
            if ($licenseFiles.Count -gt 0) {
                $moduleIndex++
                $moduleLicenseDir = Join-Path $dependencyLicenseRoot ('module-{0:D3}-{1}' -f $moduleIndex, (Split-Path -Leaf $moduleDir))
                New-Item -ItemType Directory -Force -Path $moduleLicenseDir | Out-Null
                $licenseFiles | Copy-Item -Destination $moduleLicenseDir -Force
            }
        }
        Invoke-Checked $cyclonedxGoMod @('app', '-licenses', '-json', '-output', $lyrebirdBom, '-main', './cmd/lyrebird', '-packages', $lyrebirdRoot) 'cyclonedx-gomod failed for Lyrebird Android/arm64 application'
    } finally { Pop-Location }
} finally {
    $env:GOOS = $oldGoOs; $env:GOARCH = $oldGoArch; $env:CGO_ENABLED = $oldCgo
    $env:GOMODCACHE = $oldGoModCache; $env:GOCACHE = $oldGoCache; $env:GOPATH = $oldGoPath; $env:GOBIN = $oldGoBin; $env:GOTOOLCHAIN = $oldGoToolchain
}

# Inspect the exact pinned AAR, not just its Maven coordinates. Every embedded
# native binary is inventoried; Go build metadata is used when present. Unknown
# native payloads are retained as components and intentionally remain review items.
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
$aarNativeFiles = @(Get-ChildItem -LiteralPath $aarExtract -File -Recurse -Filter '*.so')
if ($aarNativeFiles.Count -eq 0) { throw 'libXray AAR contains no native shared objects; expected Android runtime payload.' }
$aarBomComponents = @()
$aarBomDependencies = @()
$aarBomPath = Join-Path $OutputDirectory 'libxray-aar-native.cdx.json'
foreach ($nativeFile in $aarNativeFiles) {
    $goInfo = (& $goExe version -m $nativeFile.FullName 2>&1 | Out-String)
    $goInfoExit = $LASTEXITCODE
    if ($goInfoExit -eq 0 -and $goInfo -match '(?m)^\s*path\s+') {
        $binaryBom = Join-Path $OutputDirectory ("libxray-" + $nativeFile.BaseName + '.cdx.json')
        $versionArg = $libXrayVersion
        Invoke-Checked $cyclonedxGoMod @('bin', '-licenses', '-json', '-output', $binaryBom, '-version', $versionArg, $nativeFile.FullName) "cyclonedx-gomod could not inspect $($nativeFile.Name)"
        $aarBom = Get-Content -LiteralPath $binaryBom -Raw | ConvertFrom-Json
        $aarBomComponents += @($aarBom.components)
        $aarBomDependencies += @($aarBom.dependencies)
    }
    $relative = $nativeFile.FullName.Substring($aarExtract.Length).TrimStart('\').Replace('\','/')
    $aarBomComponents += [pscustomobject]@{
        type = 'file'
        name = $nativeFile.Name
        version = $libXrayVersion
        'bom-ref' = "urn:dropoff:libxray:$($nativeFile.Name):$($nativeFile.BaseName)"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 $nativeFile.FullName) })
        purl = "pkg:generic/libxray/$($nativeFile.BaseName)@$libXrayVersion"
        properties = @(@{ name = 'dropoff:archive-path'; value = $relative })
    }
}
$aarComponent = [pscustomobject]@{
    type = 'library'
    name = 'libXray Android AAR'
    version = $libXrayVersion
    'bom-ref' = "pkg:generic/libxray-aar@$libXrayVersion"
    purl = "pkg:generic/libxray-aar@$libXrayVersion"
    hashes = @(@{ alg = 'SHA-256'; content = $aarHash })
    licenses = @(@{ license = @{ id = 'MIT' } })
    properties = @(@{ name = 'dropoff:license-scope'; value = 'libXray wrapper only; embedded Xray-core is inventoried separately' })
}
$aarBomComponents += $aarComponent

# Merge the language-specific BOMs without discarding dependency edges or license
# evidence. The result is a single CycloneDX 1.6 document for the native payload.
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
        type = 'application'
        name = 'Arti Android runtime executable'
        version = $artiVersion
        'bom-ref' = "pkg:generic/arti-android@$artiVersion"
        purl = "pkg:generic/arti-android@$artiVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\libarti.so')) })
        licenses = @(@{ expression = 'Apache-2.0 OR MIT' })
    },
    [pscustomobject]@{
        type = 'application'
        name = 'Lyrebird Android runtime executable'
        version = $lyrebirdVersion
        'bom-ref' = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        purl = "pkg:generic/lyrebird-android@$lyrebirdVersion"
        hashes = @(@{ alg = 'SHA-256'; content = (Get-Sha256 (Join-Path $root 'app\src\main\jniLibs\arm64-v8a\liblyrebird.so')) })
        properties = @(@{ name = 'dropoff:upstream-commit'; value = $lyrebirdCommit })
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
    if (-not $uniqueComponents.ContainsKey($ref)) { $uniqueComponents[$ref] = $component }
}
$uniqueDependencies = @{}
foreach ($dependency in $dependencies) {
    if (-not $dependency -or [string]::IsNullOrWhiteSpace([string]$dependency.ref)) { continue }
    $ref = [string]$dependency.ref
    if (-not $uniqueDependencies.ContainsKey($ref)) {
        $uniqueDependencies[$ref] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }
    foreach ($child in @($dependency.dependsOn)) { if ($child) { [void]$uniqueDependencies[$ref].Add([string]$child) } }
}
$dependencyList = @()
foreach ($ref in $uniqueDependencies.Keys) {
    $dependencyList += [pscustomobject]@{ ref = $ref; dependsOn = @($uniqueDependencies[$ref] | Sort-Object) }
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
            version = $libXrayVersion
            'bom-ref' = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
            purl = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
        }
        properties = @(
            @{ name = 'dropoff:arti-version'; value = $artiVersion },
            @{ name = 'dropoff:arti-target'; value = $artiTarget },
            @{ name = 'dropoff:arti-features'; value = $artiFeatures },
            @{ name = 'dropoff:lyrebird-version'; value = $lyrebirdVersion },
            @{ name = 'dropoff:lyrebird-commit'; value = $lyrebirdCommit },
            @{ name = 'dropoff:libxray-version'; value = $libXrayVersion },
            @{ name = 'dropoff:libxray-aar-sha256'; value = $aarHash }
        )
    }
    components = @($uniqueComponents.Values | Sort-Object { $_.'bom-ref' })
    dependencies = $dependencyList
}
$dependencyList += [pscustomobject]@{
    ref = 'pkg:generic/digital.dropoff.mobile-native-runtime@0.4.0'
    dependsOn = @(
        "pkg:generic/arti-android@$artiVersion",
        "pkg:generic/lyrebird-android@$lyrebirdVersion",
        "pkg:generic/libxray-aar@$libXrayVersion"
    )
}
$nativeBomPath = Join-Path $OutputDirectory 'native-transitive.cdx.json'
$nativeBom | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $nativeBomPath -Encoding UTF8

# Generate a machine-readable review queue. License detections from Go are
# evidence, not legal conclusions; no automated approval is emitted here.
$reviewItems = @()
foreach ($component in $nativeBom.components) {
    $hasDeclared = ($component.licenses -and @($component.licenses).Count -gt 0)
    $hasEvidence = ($component.evidence -and $component.evidence.licenses -and @($component.evidence.licenses).Count -gt 0)
    if (-not $hasDeclared -and -not $hasEvidence) {
        $reviewItems += [pscustomobject]@{
            bomRef = [string]$component.'bom-ref'
            name = [string]$component.name
            version = [string]$component.version
            reason = 'No declared SPDX license or detected license evidence; manual source review required.'
        }
    }
}
$licenseReview = [ordered]@{
    schemaVersion = 1
    generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'pending-human-review'
    nativeSbomSha256 = Get-Sha256 $nativeBomPath
    componentCount = @($nativeBom.components).Count
    unknownLicenseCount = $reviewItems.Count
    unapprovedLicenseCount = $null
    note = 'This report is an inventory and review queue, not legal approval. License evidence must be verified against exact upstream source and binary provenance.'
    reviewItems = $reviewItems
}
$reviewPath = Join-Path $OutputDirectory 'native-license-review.json'
$licenseReview | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $reviewPath -Encoding UTF8

# Stage exact upstream license texts at the paths enforced by the release verifier.
$repoArtiLicenseDir = Join-Path $root 'licenses\arti-2.9.0'
$repoLyrebirdLicenseDir = Join-Path $root "licenses\lyrebird-$lyrebirdVersion"
New-Item -ItemType Directory -Force -Path $repoArtiLicenseDir, $repoLyrebirdLicenseDir | Out-Null
Get-ChildItem -LiteralPath $artiLicenseDir -File | Copy-Item -Destination $repoArtiLicenseDir -Force
Get-ChildItem -LiteralPath $lyrebirdLicenseDir -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($lyrebirdLicenseDir.Length).TrimStart('\')
    $destination = Join-Path $repoLyrebirdLicenseDir $relative
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
}

@(
    "Arti version: $artiVersion"
    "Arti features: $artiFeatures"
    "Arti target: $artiTarget"
    "Lyrebird version: $lyrebirdVersion"
    "Lyrebird source commit: $lyrebirdCommit"
    "libXray version: $libXrayVersion"
    "libXray AAR SHA-256: $aarHash"
    "cargo-cyclonedx: $cargoCycloneDxVersion"
    "cyclonedx-gomod: $cyclonedxGoModVersion"
    "Native component count: $(@($nativeBom.components).Count)"
    "Unknown license count: $($reviewItems.Count)"
    'License review status: pending-human-review'
) | Set-Content -LiteralPath (Join-Path $OutputDirectory 'NATIVE-SBOM-MANIFEST.txt') -Encoding UTF8

Write-Host "Native SBOM generated: $nativeBomPath" -ForegroundColor Green
Write-Host "Native components: $(@($nativeBom.components).Count); review items: $($reviewItems.Count)"
Write-Host 'No license approval has been generated. Human review remains mandatory.'
