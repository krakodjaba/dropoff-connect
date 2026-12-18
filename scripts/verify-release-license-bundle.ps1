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

$gradleBom = Require-File 'app\build\reports\cyclonedx\bom.json'
$nativeBom = Require-File 'licenses\SBOM\native-transitive.cdx.json'
$licenseReview = Require-File 'licenses\SBOM\native-license-review.json'
$approval = Require-File 'licenses\RELEASE_APPROVED.md'
$artiLicense = Require-File 'licenses\arti-2.9.0\LICENSE-APACHE'
$artiMitLicense = Require-File 'licenses\arti-2.9.0\LICENSE-MIT'
$lyrebirdLicense = Require-File 'licenses\lyrebird-0.10.1\LICENSE'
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

$gradle = Get-Content -LiteralPath $gradleBom -Raw | ConvertFrom-Json
if ($gradle.bomFormat -ne 'CycloneDX' -or @($gradle.components).Count -lt 1) {
    throw 'Gradle CycloneDX SBOM is missing, invalid, or empty.'
}
$gradleUnknown = @($gradle.components | Where-Object { -not $_.licenses -or @($_.licenses).Count -eq 0 })
if ($gradleUnknown.Count -gt 0) {
    $names = $gradleUnknown | ForEach-Object { $_.name }
    throw "Gradle SBOM contains components without license metadata: $($names -join ', ')"
}

$native = Get-Content -LiteralPath $nativeBom -Raw | ConvertFrom-Json
if ($native.bomFormat -ne 'CycloneDX' -or @($native.components).Count -lt 5) {
    throw 'Native transitive CycloneDX SBOM is missing, invalid, or implausibly incomplete.'
}
$nativeUnknown = @($native.components | Where-Object {
    if ([string]$_.type -eq 'file') { return $false }
    $licenseProperty = $_.PSObject.Properties['licenses']
    $evidenceProperty = $_.PSObject.Properties['evidence']
    $declared = $licenseProperty -and @($licenseProperty.Value).Count -gt 0
    $evidence = $false
    if ($evidenceProperty -and $evidenceProperty.Value) {
        $evidenceLicenses = $evidenceProperty.Value.PSObject.Properties['licenses']
        $evidence = $evidenceLicenses -and @($evidenceLicenses.Value).Count -gt 0
    }
    -not $declared -and -not $evidence
})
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

$unapprovedCountProperty = $review.PSObject.Properties['unapprovedLicenseCount']
if (-not $unapprovedCountProperty -or $null -eq $unapprovedCountProperty.Value) {
    throw 'Native license review must explicitly record unapprovedLicenseCount: 0.'
}
if ($review.status -ne 'approved' -or
    [int]$review.unknownLicenseCount -ne $nativeUnknown.Count -or
    [int]$review.unknownLicenseCount -ne 0 -or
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
$approvedNativeHash = [regex]::Match($approvalText, '(?m)^Native SBOM SHA-256:\s*([0-9a-f]{64})\s*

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
)
$approvedGradleHash = [regex]::Match($approvalText, '(?m)^Gradle SBOM SHA-256:\s*([0-9a-f]{64})\s*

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
)
if ($approvalText -notmatch '(?m)^Decision:\s*APPROVED\s*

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
 -or
    $approvalText -notmatch '(?m)^Reviewer:\s*\S+' -or
    $approvalText -notmatch '(?m)^Unknown license count:\s*0\s*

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
 -or
    $approvalText -notmatch '(?m)^Unapproved license count:\s*0\s*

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
 -or
    $approvalText -notmatch '(?m)^Xray-core exact MPL source attached to release:\s*yes\s*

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
 -or
    -not $approvedNativeHash.Success -or $approvedNativeHash.Groups[1].Value -ne $nativeBomHash -or
    -not $approvedGradleHash.Success -or $approvedGradleHash.Groups[1].Value -ne $gradleBomHash) {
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
