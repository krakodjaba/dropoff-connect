[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
$missing = [System.Collections.Generic.List[string]]::new()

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

function Require-File([string]$RelativePath) {
    $path = Join-Path $root $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $missing.Add($RelativePath)
        return $null
    }
    return $path
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-LicenseInventoryFiles($Inventory, [string]$InventoryName) {
    $base = Join-Path $root 'licenses\SBOM'
    foreach ($entry in @($Inventory)) {
        $countProperty = $entry.PSObject.Properties['licenseFileCount']
        $filesProperty = $entry.PSObject.Properties['files']
        if (-not $countProperty -or $null -eq $countProperty.Value -or -not $filesProperty) {
            throw "$InventoryName inventory entry is missing license file count/list metadata."
        }
        $fileCount = [int]$countProperty.Value
        $files = @($filesProperty.Value)
        if ($fileCount -lt 0 -or $files.Count -ne $fileCount) {
            if ($entry.PSObject.Properties['package']) { $entryName = [string]$entry.package }
            elseif ($entry.PSObject.Properties['module']) { $entryName = [string]$entry.module }
            else { $entryName = [string]$entry.name }
            throw "$InventoryName entry has an incomplete license-file list: $entryName@$($entry.version)"
        }
        if ($fileCount -eq 0) { continue }

        $bundlePathProperty = $entry.PSObject.Properties['bundlePath']
        $relativeBundlePath = if ($bundlePathProperty) { [string]$bundlePathProperty.Value } else { '' }
        if ([string]::IsNullOrWhiteSpace($relativeBundlePath) -or
            [IO.Path]::IsPathRooted($relativeBundlePath) -or
            $relativeBundlePath -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "$InventoryName entry has an unsafe or missing bundlePath."
        }
        $entryRoot = Join-Path $base ($relativeBundlePath -replace '/', '\')
        foreach ($licenseFile in $files) {
            $pathProperty = $licenseFile.PSObject.Properties['path']
            $hashProperty = $licenseFile.PSObject.Properties['sha256']
            if (-not $pathProperty -or -not $hashProperty) {
                throw "$InventoryName contains a license file record without path/SHA-256."
            }
            $relativeFilePath = [string]$pathProperty.Value
            if ([string]::IsNullOrWhiteSpace($relativeFilePath) -or
                [IO.Path]::IsPathRooted($relativeFilePath) -or
                $relativeFilePath -match '(^|[\\/])\.\.([\\/]|$)') {
                throw "$InventoryName entry has an unsafe license file path."
            }
            $filePath = Join-Path $entryRoot ($relativeFilePath -replace '/', '\')
            if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
                throw "$InventoryName license text is missing from release bundle: $relativeBundlePath/$relativeFilePath"
            }
            if ((Get-FileSha256 $filePath) -ne [string]$hashProperty.Value) {
                throw "$InventoryName license text hash mismatch: $relativeBundlePath/$relativeFilePath"
            }
        }
    }
}
function Test-RootLicenseCopyMatchesInventory($Entry, [string]$ReleaseDirectory, [string]$InventoryName) {
    $relativeBundlePath = [string]$Entry.bundlePath
    if ([string]::IsNullOrWhiteSpace($relativeBundlePath)) {
        throw "$InventoryName main package has no inventory bundle path."
    }
    $sbomRoot = Join-Path (Join-Path $root 'licenses') 'SBOM'
    $inventoryRoot = Join-Path $sbomRoot ($relativeBundlePath -replace '/', '\')
    $files = @($Entry.files)
    if ($files.Count -lt 1) { throw "$InventoryName main package has no captured license files." }
    foreach ($licenseFile in $files) {
        $relativeFilePath = [string]$licenseFile.path
        $inventoryFilePath = Join-Path $inventoryRoot ($relativeFilePath -replace '/', '\')
        $releaseFilePath = Join-Path $ReleaseDirectory ($relativeFilePath -replace '/', '\')
        if (-not (Test-Path -LiteralPath $releaseFilePath -PathType Leaf)) {
            throw "$InventoryName root license copy is missing: $relativeFilePath"
        }
        if ((Get-FileSha256 $inventoryFilePath) -ne (Get-FileSha256 $releaseFilePath)) {
            throw "$InventoryName root license copy differs from its digest-bound inventory: $relativeFilePath"
        }
    }
}
$firstPartyLicense = Require-File 'LICENSE'
$firstPartyLicenseText = Get-Content -LiteralPath $firstPartyLicense -Raw
if ($firstPartyLicenseText -notmatch 'Apache License' -or $firstPartyLicenseText -notmatch 'Version 2\.0') {
    throw 'First-party LICENSE is not Apache-2.0.'
}
$gradleBom = Require-File 'licenses\SBOM\gradle-runtime.cdx.json'
$nativeBom = Require-File 'licenses\SBOM\native-transitive.cdx.json'
$licenseReview = Require-File 'licenses\SBOM\native-license-review.json'
$approval = Require-File 'licenses\RELEASE_APPROVED.md'
$artiLicense = Require-File 'licenses\arti-2.9.0\LICENSE-APACHE'
$artiMitLicense = Require-File 'licenses\arti-2.9.0\LICENSE-MIT'
$artiMetadataFile = Require-File 'licenses\SBOM\arti-cargo-metadata.json'
$artiLicenseInventoryFile = Require-File 'licenses\SBOM\arti-crate-license-inventory.json'
$lyrebirdLicense = Require-File 'licenses\lyrebird-0.10.1\LICENSE'
$lyrebirdLicenseInventoryFile = Require-File 'licenses\SBOM\lyrebird-module-license-inventory.json'
$gradleLicenseInventoryFile = Require-File 'licenses\SBOM\gradle-runtime-license-inventory.json'
$xrayCommitFile = Require-File 'licenses\xray-core-source.commit'
$libxrayLicense = Require-File 'licenses\libXray-MIT.txt'
$xrayLicense = Require-File 'licenses\Xray-core-MPL-2.0.txt'

if ($missing.Count -gt 0) {
    Write-Host 'Release license gate: BLOCKED. Missing required files:' -ForegroundColor Red
    $missing | ForEach-Object { Write-Host " - $_" }
    throw 'Binary redistribution license bundle is incomplete.'
}

$expectedXrayCommit = '676eaf66f8f05d4d558ee7a74b4736623d3feeb9'
$actualXrayCommit = (Get-Content -LiteralPath $xrayCommitFile -Raw).Trim()
if ($actualXrayCommit -ne $expectedXrayCommit) {
    throw "Xray-core source pin mismatch: expected $expectedXrayCommit, got $actualXrayCommit"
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
$gradle = Get-Content -LiteralPath $gradleBom -Raw | ConvertFrom-Json
if ($gradle.bomFormat -ne 'CycloneDX' -or @($gradle.components).Count -lt 1) {
    throw 'Gradle CycloneDX SBOM is missing, invalid, or empty.'
}
$gradleUnknown = @($gradle.components | Where-Object {
    $licenseProperty = $_.PSObject.Properties['licenses']
    $licenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $licenses.Count -eq 0 -or (Test-UnresolvedLicenseEntries $licenses)
})
if ($gradleUnknown.Count -gt 0) {
    $names = $gradleUnknown | ForEach-Object { $_.name }
    throw "Gradle SBOM contains components without license metadata: $($names -join ', ')"
}

$native = Get-Content -LiteralPath $nativeBom -Raw | ConvertFrom-Json
if ($native.bomFormat -ne 'CycloneDX' -or
    @($native.components).Count -lt 5 -or
    -not $native.metadata -or
    -not $native.metadata.component) {
    throw 'Native transitive CycloneDX SBOM is missing, invalid, or implausibly incomplete.'
}
$nativeRootLicenses = @($native.metadata.component.licenses)
if (-not ($nativeRootLicenses | Where-Object { $_.license.id -eq 'Apache-2.0' })) {
    throw 'Native SBOM root component must declare the first-party Apache-2.0 license.'
}
if ((Get-Content -LiteralPath $firstPartyLicense -Raw) -notmatch 'Apache License' -or
    (Get-Content -LiteralPath $firstPartyLicense -Raw) -notmatch 'Version 2\.0') {
    throw 'First-party Apache-2.0 LICENSE text is missing or invalid.'
}

$artiMetadataDigest = Get-CanonicalTextSha256 $artiMetadataFile
$artiInventory = Get-Content -LiteralPath $artiLicenseInventoryFile -Raw | ConvertFrom-Json
$lyrebirdInventory = Get-Content -LiteralPath $lyrebirdLicenseInventoryFile -Raw | ConvertFrom-Json
$gradleLicenseInventory = Get-Content -LiteralPath $gradleLicenseInventoryFile -Raw | ConvertFrom-Json
Test-LicenseInventoryFiles $artiInventory 'Arti'
Test-LicenseInventoryFiles $lyrebirdInventory 'Lyrebird'
Test-LicenseInventoryFiles $gradleLicenseInventory 'Gradle runtime'
$artiRootInventory = @($artiInventory | Where-Object { [string]$_.package -eq 'arti' -and [string]$_.version -eq '2.9.0' })
if ($artiRootInventory.Count -ne 1) { throw 'Arti root crate license evidence is missing or duplicated.' }
Test-RootLicenseCopyMatchesInventory $artiRootInventory[0] (Join-Path (Join-Path $root 'licenses') 'arti-2.9.0') 'Arti'
$lyrebirdMainModule = @($lyrebirdInventory | Where-Object { $_.isMainModule -eq $true })
if ($lyrebirdMainModule.Count -ne 1) { throw 'Lyrebird main-module license evidence is missing or duplicated.' }
Test-RootLicenseCopyMatchesInventory $lyrebirdMainModule[0] (Join-Path (Join-Path $root 'licenses') 'lyrebird-0.10.1') 'Lyrebird'
if (@($gradleLicenseInventory).Count -lt 1) {
    throw 'Gradle runtime license inventory is empty.'
}
$gradleInventoryHash = Get-CanonicalTextSha256 $gradleLicenseInventoryFile
$gradleArtifactsWithoutEmbeddedLicenseFiles = @($gradleLicenseInventory | Where-Object { [int]$_.licenseFileCount -eq 0 }).Count
$gradleBomPurls = @($gradle.components | ForEach-Object {
    $purlProperty = $_.PSObject.Properties['purl']
    if ($purlProperty -and $purlProperty.Value) { ([string]$purlProperty.Value -split '\?')[0] }
})
foreach ($artifact in $gradleLicenseInventory) {
    if ([string]$artifact.artifactSha256 -notmatch '^[0-9a-f]{64}$') {
        throw "Gradle runtime inventory has an invalid artifact SHA-256: $($artifact.name)"
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$artifact.purl)) {
        $normalizedPurl = ([string]$artifact.purl -split '\?')[0]
        if ($gradleBomPurls -notcontains $normalizedPurl) {
            throw "Gradle runtime artifact is absent from the resolved CycloneDX BOM: $normalizedPurl"
        }
    }
}
if (@($artiInventory).Count -lt 1 -or @($lyrebirdInventory).Count -lt 1) {
    throw 'Arti or Lyrebird transitive license inventory is empty.'
}
$artiMissingLicenseFiles = @($artiInventory | Where-Object { [int]$_.licenseFileCount -lt 1 })
$lyrebirdMissingLicenseFiles = @($lyrebirdInventory | Where-Object { [int]$_.licenseFileCount -lt 1 })
if ($artiMissingLicenseFiles.Count -gt 0) {
    $names = $artiMissingLicenseFiles | ForEach-Object { "$($_.package)@$($_.version)" }
    throw "Arti crates are missing captured upstream license files: $($names -join ', ')"
}
if ($lyrebirdMissingLicenseFiles.Count -gt 0) {
    $names = $lyrebirdMissingLicenseFiles | ForEach-Object { "$($_.module)@$($_.version)" }
    throw "Lyrebird Go modules are missing captured upstream license files: $($names -join ', ')"
}
$nativeProperties = @($native.metadata.properties)
foreach ($toolPropertyName in @('dropoff:rustc-version', 'dropoff:cargo-version')) {
    $toolProperty = @($nativeProperties | Where-Object {
        $_.name -eq $toolPropertyName -and -not [string]::IsNullOrWhiteSpace([string]$_.value)
    })
    if ($toolProperty.Count -ne 1) {
        throw "Native SBOM is missing toolchain provenance property: $toolPropertyName"
    }
}
$expectedGoToolchainSha256 = 'f26081f438319757f8a1b46d7d0b2c5ec7583d4038e485e0aa725cfde7885fff'
$goVersionProperty = @($nativeProperties | Where-Object {
    $_.name -eq 'dropoff:go-version' -and [string]$_.value -match 'go1\.27\.3'
})
$goToolchainHashProperty = @($nativeProperties | Where-Object {
    $_.name -eq 'dropoff:go-toolchain-sha256' -and [string]$_.value -eq $expectedGoToolchainSha256
})
if ($goVersionProperty.Count -ne 1 -or $goToolchainHashProperty.Count -ne 1) {
    throw 'Native SBOM does not prove the pinned Go 1.27.3 toolchain archive.'
}
$expectedLyrebirdCommit = '0332f937b7406783ce894a9e2d300333a82b4790'
$lyrebirdExpectedCommitProperties = @($nativeProperties | Where-Object {
    $_.name -eq 'dropoff:lyrebird-expected-commit' -and [string]$_.value -eq $expectedLyrebirdCommit
})
$lyrebirdRuntimeComponent = @($native.components | Where-Object {
    [string]$_.purl -eq 'pkg:generic/lyrebird-android@0.10.1'
})
$lyrebirdCommitProperties = @()
if ($lyrebirdRuntimeComponent.Count -eq 1) {
    $lyrebirdCommitProperties = @($lyrebirdRuntimeComponent[0].properties | Where-Object {
        $_.name -eq 'dropoff:upstream-commit' -and [string]$_.value -eq $expectedLyrebirdCommit
    })
}
if ($lyrebirdExpectedCommitProperties.Count -ne 1 -or
    $lyrebirdRuntimeComponent.Count -ne 1 -or
    $lyrebirdCommitProperties.Count -ne 1) {
    throw 'Native SBOM does not prove the pinned Lyrebird 0.10.1 source commit.'
}

$expectedArtiSourceCommit = '1feb307b60d84e6e87d5477728d2465b785e2f42'
$artiSourceCommitProperties = @($nativeProperties | Where-Object {
    $_.name -eq 'dropoff:arti-source-commit' -and [string]$_.value -eq $expectedArtiSourceCommit
})
$artiSourceArchiveHashProperties = @($nativeProperties | Where-Object {
    $_.name -eq 'dropoff:arti-source-archive-sha256' -and [string]$_.value -match '^[0-9a-f]{64}$expectedInventoryDigests = @(
    @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiMetadataDigest },
    @{ name = 'dropoff:arti-license-inventory-sha256'; value = (Get-CanonicalTextSha256 $artiLicenseInventoryFile) },
    @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = (Get-CanonicalTextSha256 $lyrebirdLicenseInventoryFile) }
)
foreach ($expectedDigest in $expectedInventoryDigests) {
    $matchingProperty = @($nativeProperties | Where-Object {
        $_.name -eq $expectedDigest.name -and [string]$_.value -eq $expectedDigest.value
    })
    if ($matchingProperty.Count -ne 1) {
        throw "Native SBOM is not bound to license evidence file: $($expectedDigest.name)"
    }
}
$nativeUnknown = @($native.components | Where-Object {
    if ([string]$_.type -eq 'file') { return $false }
    $licenseProperty = $_.PSObject.Properties['licenses']
    $evidenceProperty = $_.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = @()
    if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { $evidenceLicenses = @($evidenceLicenseProperty.Value) }
    }
    ($declaredLicenses.Count -eq 0 -and $evidenceLicenses.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses)))
})

# Independently validate the aggregate dependency graph at release time.
$nativeRefs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$allNativeComponents = @($native.components) + @($native.metadata.component)
foreach ($component in $allNativeComponents) {
    $ref = [string]$component.'bom-ref'
    if ([string]::IsNullOrWhiteSpace($ref) -or -not $nativeRefs.Add($ref)) {
        throw "Native SBOM has a missing or duplicate component bom-ref: $ref"
    }
}
foreach ($edge in @($native.dependencies)) {
    if (-not $nativeRefs.Contains([string]$edge.ref)) {
        throw "Native SBOM dependency references an unknown component: $($edge.ref)"
    }
    foreach ($childRef in @($edge.dependsOn)) {
        if (-not $nativeRefs.Contains([string]$childRef)) {
            throw "Native SBOM dependency edge points to an unknown component: $($edge.ref) -> $childRef"
        }
    }
}

if ($nativeUnknown.Count -gt 0) {
    $names = $nativeUnknown | ForEach-Object { $_.name }
    throw "Native SBOM contains components without license metadata: $($names -join ', ')"
}

$review = Get-Content -LiteralPath $licenseReview -Raw | ConvertFrom-Json
$nativeBomHash = Get-CanonicalTextSha256 $nativeBom
if ($review.nativeSbomSha256 -ne $nativeBomHash) {
    throw 'Native license review is bound to a different SBOM hash.'
}
if ([int]$review.componentCount -ne @($native.components).Count -or
    @($review.reviewItems).Count -ne @($native.components).Count) {
    throw 'Native license review component count does not match the SBOM.'
}

# Count equality is insufficient: require an exact one-to-one mapping between
# every SBOM bom-ref and exactly one review item. This prevents a same-sized
# queue from omitting a risky component and duplicating a benign one.
$componentRefs = @($native.components | ForEach-Object { [string]$_.'bom-ref' })
$reviewRefs = @($review.reviewItems | ForEach-Object { [string]$_.bomRef })
if ($componentRefs | Where-Object { [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1) {
    throw 'Native SBOM contains a component without bom-ref.'
}
if ($reviewRefs | Where-Object { [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1) {
    throw 'Native license review contains an item without bomRef.'
}
if (@($componentRefs | Sort-Object -Unique).Count -ne $componentRefs.Count -or
    @($reviewRefs | Sort-Object -Unique).Count -ne $reviewRefs.Count) {
    throw 'Native SBOM or license review contains duplicate component references.'
}
$componentRefSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$reviewRefSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($ref in $componentRefs) { [void]$componentRefSet.Add($ref) }
foreach ($ref in $reviewRefs) { [void]$reviewRefSet.Add($ref) }
foreach ($ref in $componentRefSet) {
    if (-not $reviewRefSet.Contains($ref)) { throw "License review is missing SBOM component: $ref" }
}
foreach ($ref in $reviewRefSet) {
    if (-not $componentRefSet.Contains($ref)) { throw "License review contains unknown component: $ref" }
}

$unknownCountProperty = $review.PSObject.Properties['unknownLicenseCount']
$unapprovedCountProperty = $review.PSObject.Properties['unapprovedLicenseCount']
if (-not $unknownCountProperty -or $null -eq $unknownCountProperty.Value) {
    throw 'Native license review must explicitly record unknownLicenseCount.'
}
if (-not $unapprovedCountProperty -or $null -eq $unapprovedCountProperty.Value) {
    throw 'Native license review must explicitly record unapprovedLicenseCount: 0.'
}
if ($review.status -ne 'approved' -or
    [int]$unknownCountProperty.Value -ne $nativeUnknown.Count -or
    [int]$unknownCountProperty.Value -ne 0 -or
    [int]$unapprovedCountProperty.Value -ne 0) {
    throw 'Native dependency license review is not approved or still contains unknown/unapproved licenses.'
}
$componentByRef = @{}
foreach ($component in $native.components) { $componentByRef[[string]$component.'bom-ref'] = $component }
foreach ($item in $review.reviewItems) {
    $component = $componentByRef[[string]$item.bomRef]
    if ([string]$item.name -ne [string]$component.name -or
        [string]$item.version -ne [string]$component.version) {
        throw "License review identity does not match SBOM component: $($item.bomRef)"
    }
    if ([string]$component.type -eq 'file') {
        if ($item.reviewStatus -ne 'not-applicable') {
            throw "Binary artifact must use not-applicable status with source obligations reviewed separately: $($item.name)"
        }
        $scopeProperty = @($component.properties | Where-Object { $_.name -eq 'dropoff:license-scope' })
        if ($scopeProperty.Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$scopeProperty[0].value)) {
            throw "Binary artifact has no explicit license-scope explanation: $($item.name)"
        }
    } elseif ($item.reviewStatus -ne 'approved') {
        throw "Non-file component has not been explicitly approved: $($item.name)"
    }
}
$pendingReviews = @($review.reviewItems | Where-Object { $_.reviewStatus -notin @('approved', 'not-applicable') })
if ($pendingReviews.Count -gt 0) {
    $pendingNames = $pendingReviews | ForEach-Object { $_.name }
    throw "Native components still have pending license review: $($pendingNames -join ', ')"
}

$gradleBomHash = Get-CanonicalTextSha256 $gradleBom
$approvalText = Get-Content -LiteralPath $approval -Raw
$approvedNativeHash = [regex]::Match($approvalText, '(?m)^Native SBOM SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedNativeReviewHash = [regex]::Match($approvalText, '(?m)^Native license review SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleHash = [regex]::Match($approvalText, '(?m)^Gradle SBOM SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedArtiInventoryHash = [regex]::Match($approvalText, '(?m)^Arti license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedLyrebirdInventoryHash = [regex]::Match($approvalText, '(?m)^Lyrebird license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleInventoryHash = [regex]::Match($approvalText, '(?m)^Gradle runtime license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleUnbundledCount = [regex]::Match($approvalText, '(?m)^Gradle artifacts without embedded license files:\s*(\d+)\s*$')
if ($approvalText -notmatch '(?m)^Decision:\s*APPROVED\s*$' -or
    $approvalText -notmatch '(?m)^Reviewer:\s*\S+' -or
    $approvalText -notmatch '(?m)^Unknown license count:\s*0\s*$' -or
    $approvalText -notmatch '(?m)^Unapproved license count:\s*0\s*$' -or
    $approvalText -notmatch '(?m)^Xray-core exact MPL source attached to release:\s*yes\s*$' -or
    -not $approvedNativeHash.Success -or $approvedNativeHash.Groups[1].Value -ne $nativeBomHash -or
    -not $approvedNativeReviewHash.Success -or $approvedNativeReviewHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $licenseReview) -or
    -not $approvedGradleHash.Success -or $approvedGradleHash.Groups[1].Value -ne $gradleBomHash -or
    -not $approvedArtiInventoryHash.Success -or $approvedArtiInventoryHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $artiLicenseInventoryFile) -or
    -not $approvedLyrebirdInventoryHash.Success -or $approvedLyrebirdInventoryHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $lyrebirdLicenseInventoryFile) -or
    -not $approvedGradleInventoryHash.Success -or $approvedGradleInventoryHash.Groups[1].Value -ne $gradleInventoryHash -or
    -not $approvedGradleUnbundledCount.Success -or [int]$approvedGradleUnbundledCount.Groups[1].Value -ne $gradleArtifactsWithoutEmbeddedLicenseFiles) {
    throw 'Human binary redistribution approval is incomplete or is not bound to the exact Gradle/native SBOM digests.'
}

$artiText = Get-Content -LiteralPath $artiLicense -Raw
if ($artiText -notmatch 'Apache License' -or $artiText -notmatch 'Version 2\.0') {
    throw 'Arti Apache-2.0 license text is invalid or does not match the selected license.'
}
$artiMitText = Get-Content -LiteralPath $artiMitLicense -Raw
if ($artiMitText -notmatch 'Permission is hereby granted') {
    throw 'Arti MIT license text is invalid.'
}
$lyrebirdText = Get-Content -LiteralPath $lyrebirdLicense -Raw
if ($lyrebirdText -notmatch 'Copyright \(c\) 2023, The Tor Project' -or
    $lyrebirdText -notmatch 'Copyright \(c\) 2012 The Go Authors' -or
    $lyrebirdText -notmatch 'Redistribution and use in source and binary forms' -or
    $lyrebirdText -notmatch 'Redistributions in binary form' -or
    $lyrebirdText -notmatch 'Neither the name') {
    throw 'Lyrebird BSD-2/BSD-3 license notices are invalid or incomplete.'
}
if ((Get-Content -LiteralPath $xrayLicense -Raw) -notmatch 'Mozilla Public License' -or
    (Get-Content -LiteralPath $xrayLicense -Raw) -notmatch 'Version 2\.0') {
    throw 'Xray-core MPL-2.0 license text is invalid.'
}
if ((Get-Content -LiteralPath $libxrayLicense -Raw) -notmatch 'Permission is hereby granted') {
    throw 'libXray MIT license text is invalid.'
}

Write-Host "Release license gate passed. Gradle components: $(@($gradle.components).Count); native components: $(@($native.components).Count)." -ForegroundColor Green

})
if ($artiSourceCommitProperties.Count -ne 1 -or $artiSourceArchiveHashProperties.Count -ne 1) {
    throw 'Native SBOM does not prove the pinned Arti 2.9.0 source archive and license provenance.'
}
$expectedInventoryDigests = @(
    @{ name = 'dropoff:arti-cargo-metadata-sha256'; value = $artiMetadataDigest },
    @{ name = 'dropoff:arti-license-inventory-sha256'; value = (Get-CanonicalTextSha256 $artiLicenseInventoryFile) },
    @{ name = 'dropoff:lyrebird-license-inventory-sha256'; value = (Get-CanonicalTextSha256 $lyrebirdLicenseInventoryFile) }
)
foreach ($expectedDigest in $expectedInventoryDigests) {
    $matchingProperty = @($nativeProperties | Where-Object {
        $_.name -eq $expectedDigest.name -and [string]$_.value -eq $expectedDigest.value
    })
    if ($matchingProperty.Count -ne 1) {
        throw "Native SBOM is not bound to license evidence file: $($expectedDigest.name)"
    }
}
$nativeUnknown = @($native.components | Where-Object {
    if ([string]$_.type -eq 'file') { return $false }
    $licenseProperty = $_.PSObject.Properties['licenses']
    $evidenceProperty = $_.PSObject.Properties['evidence']
    $declaredLicenses = if ($licenseProperty) { @($licenseProperty.Value) } else { @() }
    $evidenceLicenses = @()
    if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenseProperty = $evidenceProperty.Value.PSObject.Properties['licenses']
        if ($evidenceLicenseProperty) { $evidenceLicenses = @($evidenceLicenseProperty.Value) }
    }
    ($declaredLicenses.Count -eq 0 -and $evidenceLicenses.Count -eq 0) -or
        (Test-UnresolvedLicenseEntries (@($declaredLicenses) + @($evidenceLicenses)))
})

# Independently validate the aggregate dependency graph at release time.
$nativeRefs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$allNativeComponents = @($native.components) + @($native.metadata.component)
foreach ($component in $allNativeComponents) {
    $ref = [string]$component.'bom-ref'
    if ([string]::IsNullOrWhiteSpace($ref) -or -not $nativeRefs.Add($ref)) {
        throw "Native SBOM has a missing or duplicate component bom-ref: $ref"
    }
}
foreach ($edge in @($native.dependencies)) {
    if (-not $nativeRefs.Contains([string]$edge.ref)) {
        throw "Native SBOM dependency references an unknown component: $($edge.ref)"
    }
    foreach ($childRef in @($edge.dependsOn)) {
        if (-not $nativeRefs.Contains([string]$childRef)) {
            throw "Native SBOM dependency edge points to an unknown component: $($edge.ref) -> $childRef"
        }
    }
}

if ($nativeUnknown.Count -gt 0) {
    $names = $nativeUnknown | ForEach-Object { $_.name }
    throw "Native SBOM contains components without license metadata: $($names -join ', ')"
}

$review = Get-Content -LiteralPath $licenseReview -Raw | ConvertFrom-Json
$nativeBomHash = Get-CanonicalTextSha256 $nativeBom
if ($review.nativeSbomSha256 -ne $nativeBomHash) {
    throw 'Native license review is bound to a different SBOM hash.'
}
if ([int]$review.componentCount -ne @($native.components).Count -or
    @($review.reviewItems).Count -ne @($native.components).Count) {
    throw 'Native license review component count does not match the SBOM.'
}

# Count equality is insufficient: require an exact one-to-one mapping between
# every SBOM bom-ref and exactly one review item. This prevents a same-sized
# queue from omitting a risky component and duplicating a benign one.
$componentRefs = @($native.components | ForEach-Object { [string]$_.'bom-ref' })
$reviewRefs = @($review.reviewItems | ForEach-Object { [string]$_.bomRef })
if ($componentRefs | Where-Object { [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1) {
    throw 'Native SBOM contains a component without bom-ref.'
}
if ($reviewRefs | Where-Object { [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1) {
    throw 'Native license review contains an item without bomRef.'
}
if (@($componentRefs | Sort-Object -Unique).Count -ne $componentRefs.Count -or
    @($reviewRefs | Sort-Object -Unique).Count -ne $reviewRefs.Count) {
    throw 'Native SBOM or license review contains duplicate component references.'
}
$componentRefSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$reviewRefSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($ref in $componentRefs) { [void]$componentRefSet.Add($ref) }
foreach ($ref in $reviewRefs) { [void]$reviewRefSet.Add($ref) }
foreach ($ref in $componentRefSet) {
    if (-not $reviewRefSet.Contains($ref)) { throw "License review is missing SBOM component: $ref" }
}
foreach ($ref in $reviewRefSet) {
    if (-not $componentRefSet.Contains($ref)) { throw "License review contains unknown component: $ref" }
}

$unknownCountProperty = $review.PSObject.Properties['unknownLicenseCount']
$unapprovedCountProperty = $review.PSObject.Properties['unapprovedLicenseCount']
if (-not $unknownCountProperty -or $null -eq $unknownCountProperty.Value) {
    throw 'Native license review must explicitly record unknownLicenseCount.'
}
if (-not $unapprovedCountProperty -or $null -eq $unapprovedCountProperty.Value) {
    throw 'Native license review must explicitly record unapprovedLicenseCount: 0.'
}
if ($review.status -ne 'approved' -or
    [int]$unknownCountProperty.Value -ne $nativeUnknown.Count -or
    [int]$unknownCountProperty.Value -ne 0 -or
    [int]$unapprovedCountProperty.Value -ne 0) {
    throw 'Native dependency license review is not approved or still contains unknown/unapproved licenses.'
}
$componentByRef = @{}
foreach ($component in $native.components) { $componentByRef[[string]$component.'bom-ref'] = $component }
foreach ($item in $review.reviewItems) {
    $component = $componentByRef[[string]$item.bomRef]
    if ([string]$item.name -ne [string]$component.name -or
        [string]$item.version -ne [string]$component.version) {
        throw "License review identity does not match SBOM component: $($item.bomRef)"
    }
    if ([string]$component.type -eq 'file') {
        if ($item.reviewStatus -ne 'not-applicable') {
            throw "Binary artifact must use not-applicable status with source obligations reviewed separately: $($item.name)"
        }
        $scopeProperty = @($component.properties | Where-Object { $_.name -eq 'dropoff:license-scope' })
        if ($scopeProperty.Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$scopeProperty[0].value)) {
            throw "Binary artifact has no explicit license-scope explanation: $($item.name)"
        }
    } elseif ($item.reviewStatus -ne 'approved') {
        throw "Non-file component has not been explicitly approved: $($item.name)"
    }
}
$pendingReviews = @($review.reviewItems | Where-Object { $_.reviewStatus -notin @('approved', 'not-applicable') })
if ($pendingReviews.Count -gt 0) {
    $pendingNames = $pendingReviews | ForEach-Object { $_.name }
    throw "Native components still have pending license review: $($pendingNames -join ', ')"
}

$gradleBomHash = Get-CanonicalTextSha256 $gradleBom
$approvalText = Get-Content -LiteralPath $approval -Raw
$approvedNativeHash = [regex]::Match($approvalText, '(?m)^Native SBOM SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedNativeReviewHash = [regex]::Match($approvalText, '(?m)^Native license review SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleHash = [regex]::Match($approvalText, '(?m)^Gradle SBOM SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedArtiInventoryHash = [regex]::Match($approvalText, '(?m)^Arti license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedLyrebirdInventoryHash = [regex]::Match($approvalText, '(?m)^Lyrebird license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleInventoryHash = [regex]::Match($approvalText, '(?m)^Gradle runtime license inventory SHA-256:\s*([0-9a-f]{64})\s*$')
$approvedGradleUnbundledCount = [regex]::Match($approvalText, '(?m)^Gradle artifacts without embedded license files:\s*(\d+)\s*$')
if ($approvalText -notmatch '(?m)^Decision:\s*APPROVED\s*$' -or
    $approvalText -notmatch '(?m)^Reviewer:\s*\S+' -or
    $approvalText -notmatch '(?m)^Unknown license count:\s*0\s*$' -or
    $approvalText -notmatch '(?m)^Unapproved license count:\s*0\s*$' -or
    $approvalText -notmatch '(?m)^Xray-core exact MPL source attached to release:\s*yes\s*$' -or
    -not $approvedNativeHash.Success -or $approvedNativeHash.Groups[1].Value -ne $nativeBomHash -or
    -not $approvedNativeReviewHash.Success -or $approvedNativeReviewHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $licenseReview) -or
    -not $approvedGradleHash.Success -or $approvedGradleHash.Groups[1].Value -ne $gradleBomHash -or
    -not $approvedArtiInventoryHash.Success -or $approvedArtiInventoryHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $artiLicenseInventoryFile) -or
    -not $approvedLyrebirdInventoryHash.Success -or $approvedLyrebirdInventoryHash.Groups[1].Value -ne (Get-CanonicalTextSha256 $lyrebirdLicenseInventoryFile) -or
    -not $approvedGradleInventoryHash.Success -or $approvedGradleInventoryHash.Groups[1].Value -ne $gradleInventoryHash -or
    -not $approvedGradleUnbundledCount.Success -or [int]$approvedGradleUnbundledCount.Groups[1].Value -ne $gradleArtifactsWithoutEmbeddedLicenseFiles) {
    throw 'Human binary redistribution approval is incomplete or is not bound to the exact Gradle/native SBOM digests.'
}

$artiText = Get-Content -LiteralPath $artiLicense -Raw
if ($artiText -notmatch 'Apache License' -or $artiText -notmatch 'Version 2\.0') {
    throw 'Arti Apache-2.0 license text is invalid or does not match the selected license.'
}
$artiMitText = Get-Content -LiteralPath $artiMitLicense -Raw
if ($artiMitText -notmatch 'Permission is hereby granted') {
    throw 'Arti MIT license text is invalid.'
}
$lyrebirdText = Get-Content -LiteralPath $lyrebirdLicense -Raw
if ($lyrebirdText -notmatch 'Copyright \(c\) 2023, The Tor Project' -or
    $lyrebirdText -notmatch 'Copyright \(c\) 2012 The Go Authors' -or
    $lyrebirdText -notmatch 'Redistribution and use in source and binary forms' -or
    $lyrebirdText -notmatch 'Redistributions in binary form' -or
    $lyrebirdText -notmatch 'Neither the name') {
    throw 'Lyrebird BSD-2/BSD-3 license notices are invalid or incomplete.'
}
if ((Get-Content -LiteralPath $xrayLicense -Raw) -notmatch 'Mozilla Public License' -or
    (Get-Content -LiteralPath $xrayLicense -Raw) -notmatch 'Version 2\.0') {
    throw 'Xray-core MPL-2.0 license text is invalid.'
}
if ((Get-Content -LiteralPath $libxrayLicense -Raw) -notmatch 'Permission is hereby granted') {
    throw 'libXray MIT license text is invalid.'
}

Write-Host "Release license gate passed. Gradle components: $(@($gradle.components).Count); native components: $(@($native.components).Count)." -ForegroundColor Green
