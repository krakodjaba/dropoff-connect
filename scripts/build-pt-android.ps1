[CmdletBinding()]
param(
    [string]$NdkPath = ""
)

$ErrorActionPreference = 'Stop'
$LyrebirdVersion = '0.10.1'
$LyrebirdExpectedCommit = '0332f937b7406783ce894a9e2d300333a82b4790'
$GoVersion = '1.27.3'
$GoZipSha256 = 'f26081f438319757f8a1b46d7d0b2c5ec7583d4038e485e0aa725cfde7885fff'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$BuildRoot = Join-Path $ProjectRoot '.build\lyrebird-android'
$DownloadRoot = Join-Path $ProjectRoot '.build\downloads'
$GoRoot = Join-Path $ProjectRoot ".build\go$GoVersion"
$GoExe = Join-Path $GoRoot 'go\bin\go.exe'
$SourceRoot = Join-Path $BuildRoot "lyrebird-$LyrebirdVersion"
$NativeDir = Join-Path $ProjectRoot 'app\src\main\jniLibs\arm64-v8a'
$BuildInfoDir = Join-Path $ProjectRoot '.build\native'

function Require-Command([string]$Name) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required tool '$Name' was not found in PATH."
    }
}

Require-Command 'git'

if (-not $NdkPath) { $NdkPath = $env:ANDROID_NDK_HOME }
if (-not $NdkPath) { $NdkPath = $env:ANDROID_NDK_ROOT }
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
$readelf = Join-Path $bin 'llvm-readelf.exe'
if (-not (Test-Path $readelf)) { throw "NDK llvm-readelf was not found: $readelf" }

New-Item -ItemType Directory -Force -Path $BuildRoot, $DownloadRoot, $NativeDir, $BuildInfoDir | Out-Null

# Use an exact Go toolchain archive and verify it before extraction.
if (-not (Test-Path $GoExe)) {
    $goZip = Join-Path $DownloadRoot "go$GoVersion.windows-amd64.zip"
    if (-not (Test-Path $goZip)) {
        Write-Host "Downloading Go $GoVersion Windows/amd64 toolchain..." -ForegroundColor Cyan
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri "https://go.dev/dl/go$GoVersion.windows-amd64.zip" -OutFile $goZip
    }
    $downloadHash = (Get-FileHash $goZip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($downloadHash -ne $GoZipSha256) {
        Remove-Item -Force $goZip
        throw "Go $GoVersion archive SHA-256 mismatch: expected $GoZipSha256, got $downloadHash"
    }
    if (Test-Path $GoRoot) { Remove-Item -Recurse -Force $GoRoot }
    New-Item -ItemType Directory -Force -Path $GoRoot | Out-Null
    Expand-Archive -LiteralPath $goZip -DestinationPath $GoRoot -Force
}
if (-not (Test-Path $GoExe)) { throw "Pinned Go compiler was not found after extraction: $GoExe" }
$goVersionOutput = (& $GoExe version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $goVersionOutput -notmatch "go$([regex]::Escape($GoVersion))\b") {
    throw "Unexpected Go compiler version: $goVersionOutput"
}

# Obtain the exact official Tor Project release. GitLab's smart-HTTP clone can
# be reset by some network paths; retry it over HTTP/1.1, then fall back to the
# tag archive from the same official GitLab project. Never substitute a fork.
$LyrebirdRepo = 'https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird.git'
$LyrebirdArchiveUrl = "https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird/-/archive/$LyrebirdExpectedCommit/lyrebird-$LyrebirdExpectedCommit.zip"
$SourceMarker = Join-Path $SourceRoot '.dropoff-source-origin'
$sourceReady = $false

if (Test-Path $SourceRoot) {
    $markerText = if (Test-Path $SourceMarker) { (Get-Content $SourceMarker -Raw).Trim() } else { '' }
    $hasProjectFiles = (Test-Path (Join-Path $SourceRoot 'go.mod')) -and (Test-Path (Join-Path $SourceRoot 'cmd\lyrebird'))
    $hasGit = Test-Path (Join-Path $SourceRoot '.git')
    if ($hasProjectFiles -and $markerText -eq "tor-project-commit=$LyrebirdExpectedCommit") {
        if ($hasGit) {
            $cachedCommit = (& git -C $SourceRoot rev-parse HEAD 2>$null | Out-String).Trim()
            $sourceReady = ($LASTEXITCODE -eq 0 -and $cachedCommit -eq $LyrebirdExpectedCommit)
        } else {
            # Official archive URLs are pinned to the immutable commit SHA.
            $sourceReady = $true
        }
    } elseif ($hasGit -and $hasProjectFiles) {
        $existingTag = (& git -C $SourceRoot describe --tags --exact-match 2>$null | Out-String).Trim()
        $existingCommit = (& git -C $SourceRoot rev-parse HEAD 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $existingTag -eq $LyrebirdVersion -and $existingCommit -eq $LyrebirdExpectedCommit) {
            "tor-project-commit=$LyrebirdExpectedCommit" | Set-Content -Path $SourceMarker -Encoding ASCII
            $sourceReady = $true
        } else {
            Remove-Item -Recurse -Force $SourceRoot
        }
    } else {
        Remove-Item -Recurse -Force $SourceRoot
    }
}

if (-not $sourceReady) {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $cloneTemp = "$SourceRoot.clone-tmp"
        if (Test-Path $cloneTemp) { Remove-Item -Recurse -Force $cloneTemp }
        Write-Host "Fetching official Lyrebird tag $LyrebirdVersion with Git (attempt $attempt/3)..." -ForegroundColor Cyan
        & git -c http.version=HTTP/1.1 -c http.maxRequests=2 clone --depth 1 --single-branch --branch $LyrebirdVersion $LyrebirdRepo $cloneTemp
        if ($LASTEXITCODE -eq 0) {
            $candidateTag = (& git -C $cloneTemp describe --tags --exact-match 2>$null | Out-String).Trim()
            $candidateCommit = (& git -C $cloneTemp rev-parse HEAD 2>$null | Out-String).Trim()
            $candidateFiles = (Test-Path (Join-Path $cloneTemp 'go.mod')) -and (Test-Path (Join-Path $cloneTemp 'cmd\lyrebird'))
            if ($candidateTag -eq $LyrebirdVersion -and
                $candidateCommit -eq $LyrebirdExpectedCommit -and
                $candidateFiles) {
                Move-Item -LiteralPath $cloneTemp -Destination $SourceRoot
                "tor-project-commit=$LyrebirdExpectedCommit" | Set-Content -Path $SourceMarker -Encoding ASCII
                $sourceReady = $true
                break
            }
            if (Test-Path $cloneTemp) { Remove-Item -Recurse -Force $cloneTemp }
            throw "Git clone returned success but Lyrebird tag/source validation failed (tag='$candidateTag', commit='$candidateCommit', expected='$LyrebirdExpectedCommit')."
        }
        if (Test-Path $cloneTemp) { Remove-Item -Recurse -Force $cloneTemp }
        if ($attempt -lt 3) { Start-Sleep -Seconds (3 * $attempt) }
    }

    if (-not $sourceReady) {
        $archivePath = Join-Path $DownloadRoot "lyrebird-$LyrebirdVersion.zip"
        $archiveReady = $false
        $operatorSuppliedArchive = $false
        if ($env:LYREBIRD_SOURCE_ARCHIVE -and (Test-Path $env:LYREBIRD_SOURCE_ARCHIVE)) {
            Copy-Item -LiteralPath $env:LYREBIRD_SOURCE_ARCHIVE -Destination $archivePath -Force
            $archiveReady = $true
            $operatorSuppliedArchive = $true
            Write-Host 'Using user-supplied Lyrebird source archive; validating project layout.' -ForegroundColor Yellow
        } else {
            $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
            for ($attempt = 1; $attempt -le 3 -and -not $archiveReady; $attempt++) {
                if (Test-Path $archivePath) { Remove-Item -Force $archivePath }
                Write-Host "Downloading official Lyrebird tag archive (attempt $attempt/3)..." -ForegroundColor Cyan
                if ($curl) {
                    $curlPath = $curl.Source
                    & $curlPath '--fail' '--location' '--show-error' '--retry' '4' '--retry-delay' '3' '--connect-timeout' '30' '--max-time' '900' '--output' $archivePath $LyrebirdArchiveUrl
                    $downloadExit = $LASTEXITCODE
                } else {
                    try {
                        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                        Invoke-WebRequest -UseBasicParsing -Uri $LyrebirdArchiveUrl -OutFile $archivePath -TimeoutSec 900
                        $downloadExit = 0
                    } catch {
                        Write-Warning "Archive download attempt failed: $($_.Exception.Message)"
                        $downloadExit = 1
                    }
                }
                if ($downloadExit -eq 0 -and (Test-Path $archivePath) -and (Get-Item $archivePath).Length -gt 100KB) {
                    $archiveReady = $true
                } else {
                    if (Test-Path $archivePath) { Remove-Item -Force $archivePath }
                    if ($attempt -lt 3) { Start-Sleep -Seconds (3 * $attempt) }
                }
            }
        }

        if (-not $archiveReady) {
            throw "Unable to fetch official Lyrebird ${LyrebirdVersion}: Git clone failed after 3 attempts and the official tag archive could not be downloaded. Check access to gitlab.torproject.org, or set LYREBIRD_SOURCE_ARCHIVE to a ZIP of the exact official $LyrebirdVersion tag."
        }

        $extractRoot = Join-Path $BuildRoot 'source-archive-extract'
        if (Test-Path $extractRoot) { Remove-Item -Recurse -Force $extractRoot }
        New-Item -ItemType Directory -Force -Path $extractRoot | Out-Null
        try {
            Expand-Archive -LiteralPath $archivePath -DestinationPath $extractRoot -Force
            $goMod = Get-ChildItem -LiteralPath $extractRoot -Filter 'go.mod' -File -Recurse | Where-Object {
                Test-Path (Join-Path $_.DirectoryName 'cmd\lyrebird')
            } | Select-Object -First 1
            if (-not $goMod) { throw 'Downloaded archive does not contain the expected Lyrebird go.mod and cmd/lyrebird source layout.' }
            $candidateRoot = $goMod.DirectoryName
            Move-Item -LiteralPath $candidateRoot -Destination $SourceRoot
            $markerValue = if ($operatorSuppliedArchive) { "operator-supplied-archive-tag=$LyrebirdVersion" } else { "tor-project-tag=$LyrebirdVersion" }
            $markerValue | Set-Content -Path $SourceMarker -Encoding ASCII
            $sourceReady = $true
        } finally {
            if (Test-Path $extractRoot) { Remove-Item -Recurse -Force $extractRoot }
        }
    }
}

if (-not $sourceReady -or -not (Test-Path (Join-Path $SourceRoot 'go.mod')) -or -not (Test-Path (Join-Path $SourceRoot 'cmd\lyrebird'))) {
    throw "Lyrebird $LyrebirdVersion source validation failed; refusing to build an unverified source tree."
}
$sourceMarkerText = (Get-Content $SourceMarker -Raw).Trim()
if ($sourceMarkerText -notin @("tor-project-tag=$LyrebirdVersion", "operator-supplied-archive-tag=$LyrebirdVersion")) {
    throw "Lyrebird source marker mismatch: $sourceMarkerText"
}

$oldGoOs = $env:GOOS
$oldGoArch = $env:GOARCH
$oldCgo = $env:CGO_ENABLED
$oldGoFlags = $env:GOFLAGS
$oldGoPath = $env:GOPATH
$oldGoCache = $env:GOCACHE
$oldGoModCache = $env:GOMODCACHE
$oldGoToolchain = $env:GOTOOLCHAIN
$oldCc = $env:CC
$oldCxx = $env:CXX
$oldCgoCflags = $env:CGO_CFLAGS
$oldCgoCxxflags = $env:CGO_CXXFLAGS
$oldCgoLdFlags = $env:CGO_LDFLAGS
try {
    $env:GOOS = 'android'
    $env:GOARCH = 'arm64'
    $env:CGO_ENABLED = '1'
    # Use clang.exe directly instead of the NDK .cmd wrapper. Large Go cgo
    # link commands can exceed cmd.exe's 8191-character limit on Windows.
    $env:CC = $linker
    $env:CXX = $linker
    $env:CGO_CFLAGS = $targetFlag
    $env:CGO_CXXFLAGS = $targetFlag
    $env:CGO_LDFLAGS = "$targetFlag -Wl,-z,max-page-size=16384"
    $env:GOFLAGS = ''
    $env:GOTOOLCHAIN = 'local'
    $env:GOPATH = Join-Path $ProjectRoot '.build\gopath'
    $env:GOCACHE = Join-Path $ProjectRoot '.build\go-cache'
    $env:GOMODCACHE = Join-Path $ProjectRoot '.build\go-mod-cache'
    New-Item -ItemType Directory -Force -Path $env:GOPATH, $env:GOCACHE, $env:GOMODCACHE | Out-Null

    # Capture the exact Go module graph used by this source tree for license/SBOM review.
    $moduleInventory = Join-Path $BuildInfoDir 'lyrebird-go-modules.jsonstream'
    $moduleGraph = Join-Path $BuildInfoDir 'lyrebird-go-module-graph.txt'
    $moduleInventoryStatus = 'missing'
    Push-Location $SourceRoot
    try {
        & $GoExe list -m -json all 2>$null | Set-Content -Path $moduleInventory -Encoding UTF8
        if ($LASTEXITCODE -eq 0 -and (Test-Path $moduleInventory)) {
            $moduleInventoryStatus = 'captured'
            $moduleCount = (Get-Content -LiteralPath $moduleInventory | Select-String '"Path"\s*:').Count
            Write-Host "Lyrebird Go module graph captured: $moduleCount module records."
        } else {
            $moduleInventoryStatus = 'failed'
            Write-Warning 'Go module inventory export failed; binary build continues, but license release gate remains blocked.'
        }
        & $GoExe mod graph 2>$null | Set-Content -Path $moduleGraph -Encoding UTF8
        if ($LASTEXITCODE -ne 0) {
            Remove-Item -LiteralPath $moduleGraph -Force -ErrorAction SilentlyContinue
            Write-Warning 'Go module graph export failed; binary build continues, but license release gate remains blocked.'
            $moduleInventoryStatus = 'failed'
        }
    } catch {
        $moduleInventoryStatus = 'failed'
        Write-Warning "Go dependency inventory export failed: $($_.Exception.Message). License release gate remains blocked."
    } finally { Pop-Location }

    $sourceMarkerText = (Get-Content $SourceMarker -Raw).Trim()
    $moduleMode = if (Test-Path (Join-Path $SourceRoot 'vendor')) { '-mod=vendor' } else { '-mod=readonly' }
    $output = Join-Path $BuildRoot 'liblyrebird.so'
    $ldflags = '-s -w -checklinkname=0'
    $goArgs = @('build', $moduleMode, '-trimpath', '-buildvcs=false', '-buildmode=pie', '-ldflags', $ldflags, '-o', $output, './cmd/lyrebird')

    Write-Host "Building Tor Project Lyrebird $LyrebirdVersion for Android/arm64" -ForegroundColor Cyan
    Write-Host "Go: $goVersionOutput"
    Write-Host "NDK readelf: $readelf"
    Push-Location $SourceRoot
    try {
        & $GoExe @goArgs
        if ($LASTEXITCODE -ne 0) { throw "Go build failed with exit code $LASTEXITCODE" }
    } finally { Pop-Location }

    if (-not (Test-Path $output)) { throw "Lyrebird output missing: $output" }
    $header = (& $readelf -h $output 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $header -notmatch 'Class:\s+ELF64' -or $header -notmatch 'Machine:\s+AArch64' -or $header -notmatch 'Type:\s+DYN') {
        throw 'Lyrebird output is not an ELF64 AArch64 PIE executable.'
    }
    $programHeaders = (& $readelf -lW $output 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $programHeaders -notmatch '/system/bin/linker64') {
        throw 'Lyrebird executable does not target Android linker64.'
    }
    $loadLines = @($programHeaders -split "`r?`n" | Where-Object { $_ -match '^\s*LOAD\s+' })
    if ($loadLines.Count -lt 3) { throw 'Unable to inspect Lyrebird ELF LOAD segments.' }
    foreach ($line in $loadLines) {
        $lastToken = ($line.Trim() -split '\s+')[-1]
        if ($lastToken -notmatch '^0x[0-9a-fA-F]+$' -or [Convert]::ToInt64($lastToken.Substring(2), 16) -lt 16384) {
            throw "Lyrebird ELF LOAD segment is not 16 KiB page compatible: $line"
        }
    }
    if ((Get-Item $output).Length -lt 256KB) { throw 'Lyrebird executable is unexpectedly small.' }

    $destination = Join-Path $NativeDir 'liblyrebird.so'
    $sourceHash = (Get-FileHash $output -Algorithm SHA256).Hash.ToLowerInvariant()
    Copy-Item -Force $output $destination
    $hash = (Get-FileHash $destination -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $sourceHash) {
        throw "Lyrebird copy integrity mismatch: build output SHA-256 $sourceHash, jniLibs SHA-256 $hash"
    }
    @(
        "lyrebird=$LyrebirdVersion"
        "go=$GoVersion"
        "source_marker=$sourceMarkerText"
        "module_inventory=$moduleInventoryStatus"
        'target=android/arm64'
        'cgo=enabled'
        'compiler=ndk-clang.exe-target-api28'
        "sha256=$hash"
    ) | Set-Content -Path (Join-Path $BuildInfoDir 'lyrebird-buildinfo.txt') -Encoding ASCII

    Write-Host "Lyrebird helper packaged: $destination" -ForegroundColor Green
    Write-Host "SHA-256: $hash"
} finally {
    $env:GOOS = $oldGoOs
    $env:GOARCH = $oldGoArch
    $env:CGO_ENABLED = $oldCgo
    $env:GOFLAGS = $oldGoFlags
    $env:GOPATH = $oldGoPath
    $env:GOCACHE = $oldGoCache
    $env:GOMODCACHE = $oldGoModCache
    $env:GOTOOLCHAIN = $oldGoToolchain
    $env:CC = $oldCc
    $env:CXX = $oldCxx
    $env:CGO_CFLAGS = $oldCgoCflags
    $env:CGO_CXXFLAGS = $oldCgoCxxflags
    $env:CGO_LDFLAGS = $oldCgoLdFlags
}
