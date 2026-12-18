[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'release-assets')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
$commitPath = Join-Path (Join-Path $root 'licenses') 'xray-core-source.commit'
$expectedCommit = '676eaf66f8f05d4d558ee7a74b4736623d3feeb9'
$commit = (Get-Content -LiteralPath $commitPath -Raw).Trim()
if ($commit -ne $expectedCommit) { throw "Unexpected Xray-core source commit: $commit" }

$tempBase = $env:RUNNER_TEMP
if ([string]::IsNullOrWhiteSpace($tempBase)) { $tempBase = $env:TEMP }
if ([string]::IsNullOrWhiteSpace($tempBase)) { throw 'Neither RUNNER_TEMP nor TEMP is defined.' }
$tempRoot = Join-Path $tempBase 'dropoff-xray-source'
if (Test-Path $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $tempRoot, $OutputDirectory | Out-Null

$archive = Join-Path $tempRoot "xray-core-$commit.zip"
$uri = "https://github.com/XTLS/Xray-core/archive/$commit.zip"
Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $archive
if (-not (Test-Path $archive) -or (Get-Item $archive).Length -lt 100KB) {
    throw 'Xray-core source archive download is missing or unexpectedly small.'
}

$extract = Join-Path $tempRoot 'source'
New-Item -ItemType Directory -Force -Path $extract | Out-Null
Expand-Archive -LiteralPath $archive -DestinationPath $extract -Force
$licenseFile = Get-ChildItem -LiteralPath $extract -Filter 'LICENSE' -File -Recurse | Select-Object -First 1
if (-not $licenseFile) { throw 'Pinned Xray-core source archive does not contain LICENSE.' }
$licenseText = Get-Content -LiteralPath $licenseFile.FullName -Raw
if ($licenseText -notmatch 'Mozilla Public License' -or $licenseText -notmatch 'Version 2\.0') {
    throw 'Pinned Xray-core source LICENSE is not MPL-2.0.'
}
$checkedInXrayLicense = Get-Content -LiteralPath (Join-Path (Join-Path $root 'licenses') 'Xray-core-MPL-2.0.txt') -Raw
$canonicalUpstreamLicense = $licenseText.TrimStart([char]0xFEFF).Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd([char]0x0A)
$canonicalCheckedInLicense = $checkedInXrayLicense.TrimStart([char]0xFEFF).Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd([char]0x0A)
if ($canonicalUpstreamLicense -cne $canonicalCheckedInLicense) {
    throw 'Checked-in Xray-core MPL-2.0 text does not exactly match the pinned upstream source archive.'
}

$destination = Join-Path $OutputDirectory "xray-core-$commit-source.zip"
Copy-Item -LiteralPath $archive -Destination $destination -Force
$sourceHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$destination.sha256" -Encoding ascii -NoNewline -Value "$sourceHash  $(Split-Path -Leaf $destination)"

$bundleRoot = Join-Path $tempRoot 'notices'
New-Item -ItemType Directory -Force -Path $bundleRoot | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $bundleRoot 'DROP-OFF-LICENSE-Apache-2.0.txt')
Copy-Item -LiteralPath (Join-Path (Join-Path $root 'licenses') 'THIRD_PARTY_NOTICES.md') -Destination (Join-Path $bundleRoot 'THIRD_PARTY_NOTICES.md')
Copy-Item -LiteralPath (Join-Path $root 'licenses') -Destination (Join-Path $bundleRoot 'licenses') -Recurse
foreach ($internalReadme in @(
    (Join-Path (Join-Path $bundleRoot 'licenses') 'README.md'),
    (Join-Path (Join-Path (Join-Path $bundleRoot 'licenses') 'SBOM') 'README.md'),
    (Join-Path (Join-Path (Join-Path $bundleRoot 'licenses') 'SBOM') 'native-direct-components.cdx.json'),
    (Join-Path (Join-Path $bundleRoot 'licenses') 'THIRD_PARTY_NOTICES.md')
)) {
    if (Test-Path -LiteralPath $internalReadme -PathType Leaf) {
        Remove-Item -LiteralPath $internalReadme -Force
    }
}
Copy-Item -LiteralPath (Join-Path (Join-Path (Join-Path $root 'licenses') 'SBOM') 'gradle-runtime.cdx.json') -Destination (Join-Path $bundleRoot 'gradle-runtime.cdx.json')
Copy-Item -LiteralPath (Join-Path (Join-Path (Join-Path $root 'licenses') 'SBOM') 'native-transitive.cdx.json') -Destination (Join-Path $bundleRoot 'native-transitive.cdx.json')
$noticesZip = Join-Path $OutputDirectory 'dropoff-open-source-notices-and-sbom.zip'
if (Test-Path $noticesZip) { Remove-Item -LiteralPath $noticesZip -Force }
Compress-Archive -Path (Join-Path $bundleRoot '*') -DestinationPath $noticesZip -CompressionLevel Optimal

Write-Host "Pinned Xray-core source attached: $destination" -ForegroundColor Green
Write-Host "Source SHA-256: $sourceHash"
Write-Host "Notices/SBOM bundle: $noticesZip"
