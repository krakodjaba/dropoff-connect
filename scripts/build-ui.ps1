[CmdletBinding()]
param(
    [switch]$RebuildNative
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

# Prefer the Java 21 installation used for the last successful user-side build.
if (-not $env:JAVA_HOME -or -not (Test-Path (Join-Path $env:JAVA_HOME "bin\java.exe"))) {
    $JdkCandidate = Join-Path $env:ProgramFiles "Java\jdk-21.0.10"
    if (Test-Path (Join-Path $JdkCandidate "bin\java.exe")) {
        $env:JAVA_HOME = $JdkCandidate
    }
    else {
        $JavaCommand = Get-Command java.exe -ErrorAction SilentlyContinue
        if (-not $JavaCommand) { $JavaCommand = Get-Command java -ErrorAction SilentlyContinue }
        if ($JavaCommand) {
            $DetectedJdk = Split-Path -Parent (Split-Path -Parent $JavaCommand.Source)
            if (Test-Path (Join-Path $DetectedJdk "bin\java.exe")) { $env:JAVA_HOME = $DetectedJdk }
        }
    }
}
if (-not $env:JAVA_HOME -or -not (Test-Path (Join-Path $env:JAVA_HOME "bin\java.exe"))) {
    throw "JDK 21 was not found. Set JAVA_HOME to your installed JDK 21 directory."
}

if (-not $env:ANDROID_HOME) { $env:ANDROID_HOME = Join-Path $env:LOCALAPPDATA "Android\Sdk" }
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
if (-not (Test-Path (Join-Path $env:ANDROID_HOME "platform-tools\adb.exe"))) {
    throw "Android SDK not found at $env:ANDROID_HOME"
}
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;$env:Path"

$Wrapper = Join-Path $ProjectRoot "gradlew.bat"
if (-not (Test-Path $Wrapper)) { throw "gradlew.bat not found in project root." }
$NativeDir = Join-Path $ProjectRoot "app\src\main\jniLibs\arm64-v8a"
$BuildInfoDir = Join-Path $ProjectRoot ".build\native"
$ArtiInfo = Join-Path $BuildInfoDir "arti-buildinfo.txt"
$PtInfo = Join-Path $BuildInfoDir "lyrebird-buildinfo.txt"
$ArtiBinary = Join-Path $NativeDir "libarti.so"
$PtBinary = Join-Path $NativeDir "liblyrebird.so"

# The checked-in ARM64 executables are pinned by Git blob SHA-256 in app/build.gradle.kts.
# A clean source ZIP intentionally has no .build metadata; do not rebuild trusted binaries
# merely because local native build metadata is absent.
$ArtiGitBlobSha256 = "c7dbb46f8c34bb1de99a0dfcae794fe82339aa4470a2bc79f65ef06b037c98c3"
$PtGitBlobSha256 = "42ec767c4c818a54456402bcb312e70a0621802e3f773436af42a5c6047f4e6c"

function Get-GitBlobSha256([string]$Path) {
    $fileInfo = Get-Item -LiteralPath $Path
    $headerText = "blob " + [string]$fileInfo.Length
    $headerBytes = [Text.Encoding]::UTF8.GetBytes($headerText)
    $header = New-Object byte[] ($headerBytes.Length + 1)
    [Array]::Copy($headerBytes, 0, $header, 0, $headerBytes.Length)
    $header[$headerBytes.Length] = 0
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try {
        $null = $sha.TransformBlock($header, 0, $header.Length, $header, 0)
        $buffer = New-Object byte[] (64 * 1024)
        while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $null = $sha.TransformBlock($buffer, 0, $count, $buffer, 0)
        }
        $empty = New-Object byte[] 0
        $null = $sha.TransformFinalBlock($empty, 0, 0)
        return ([BitConverter]::ToString($sha.Hash)).Replace("-", "").ToLowerInvariant()
    }
    finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

$ArtiTrusted = (Test-Path $ArtiBinary) -and ((Get-GitBlobSha256 $ArtiBinary) -eq $ArtiGitBlobSha256)
$PtTrusted = (Test-Path $PtBinary) -and ((Get-GitBlobSha256 $PtBinary) -eq $PtGitBlobSha256)
$ArtiNeedsBuild = $RebuildNative -or -not $ArtiTrusted

if ($ArtiNeedsBuild) {
    Write-Host "=== DROP//OFF: BUILD ARTI WITH PT-CLIENT ===" -ForegroundColor Cyan
    & (Join-Path $PSScriptRoot "build-arti-android.ps1")
    if ($LASTEXITCODE -ne 0) { throw "Arti native build failed with exit code $LASTEXITCODE" }
}
$PtNeedsBuild = $RebuildNative -or -not $PtTrusted
if ($PtNeedsBuild) {
    Write-Host "`n=== DROP//OFF: BUILD LYREBIRD ARM64 (obfs4 / Snowflake / WebTunnel) ===" -ForegroundColor Cyan
    & (Join-Path $PSScriptRoot "build-pt-android.ps1")
    if ($LASTEXITCODE -ne 0) { throw "Lyrebird native build failed with exit code $LASTEXITCODE" }
}
if (-not (Test-Path $ArtiBinary) -or -not (Test-Path $PtBinary)) {
    throw "Required native runtime binaries are missing. Debug APK build blocked."
}
$ArtiInfoText = if (Test-Path $ArtiInfo) { Get-Content $ArtiInfo -Raw } else { "" }
$PtInfoText = if (Test-Path $PtInfo) { Get-Content $PtInfo -Raw } else { "" }
if ((Get-GitBlobSha256 $ArtiBinary) -ne $ArtiGitBlobSha256) {
    throw "Arti binary differs from the pinned source artifact. Review and update its Git blob pin deliberately."
}
if ((Get-GitBlobSha256 $PtBinary) -ne $PtGitBlobSha256) {
    throw "Lyrebird binary differs from the pinned source artifact. Review and update its Git blob pin deliberately."
}
if ($ArtiNeedsBuild -and ($ArtiInfoText -notmatch "arti=2\.9\.0" -or $ArtiInfoText -notmatch "pt-client" -or $ArtiInfoText -notmatch "compiler=ndk-clang\.exe-target-api28")) {
    throw "Arti native build metadata does not confirm Arti 2.9.0 + pt-client after build."
}
if ($PtNeedsBuild -and ($PtInfoText -notmatch "lyrebird=0\.10\.1" -or $PtInfoText -notmatch "target=android/arm64" -or $PtInfoText -notmatch "cgo=enabled" -or $PtInfoText -notmatch "compiler=ndk-clang\.exe-target-api28")) {
    throw "Lyrebird native build metadata does not confirm the pinned Android ARM64 CGO build after build."
}

Write-Host "=== DROP//OFF P4.3.0 RUNTIME RECOVERY: UNIT TESTS ===" -ForegroundColor Cyan
& $Wrapper ":app:testDebugUnitTest" "--rerun-tasks" "--console=plain"
if ($LASTEXITCODE -ne 0) { throw "Unit tests failed with exit code $LASTEXITCODE" }

Write-Host "`n=== DROP//OFF P4.3.0 RUNTIME RECOVERY: DEBUG APK ===" -ForegroundColor Cyan
& $Wrapper ":app:assembleDebug" "--console=plain"
if ($LASTEXITCODE -ne 0) { throw "APK assembly failed with exit code $LASTEXITCODE" }

Write-Host "`n=== NATIVE SOURCE → APK INTEGRITY ===" -ForegroundColor Cyan
& $Wrapper ":app:verifyDebugApkNativeIntegrity" "--console=plain"
if ($LASTEXITCODE -ne 0) { throw "Native APK integrity verification failed with exit code $LASTEXITCODE" }

$Apk = Join-Path $ProjectRoot "app\build\outputs\apk\debug\app-debug.apk"
if (-not (Test-Path $Apk)) { throw "APK was not created: $Apk" }

Write-Host "`n=== APK FILE ===" -ForegroundColor Cyan
Get-Item $Apk | Select-Object Name, Length, LastWriteTime
Write-Host "`n=== SHA-256 ===" -ForegroundColor Cyan
Get-FileHash $Apk -Algorithm SHA256

$BuildTools = Get-ChildItem (Join-Path $env:ANDROID_HOME "build-tools") -Directory | Sort-Object Name -Descending | Select-Object -First 1
if ($BuildTools) {
    $ApkSigner = Join-Path $BuildTools.FullName "apksigner.bat"
    if (Test-Path $ApkSigner) {
        Write-Host "`n=== APK SIGNATURE ===" -ForegroundColor Cyan
        & $ApkSigner verify --verbose --print-certs $Apk
        if ($LASTEXITCODE -ne 0) { throw "APK signature verification failed." }
    }
}

if ($env:CI -eq "true") {
    Write-Host "`nBUILD COMPLETE: app-debug.apk" -ForegroundColor Green
} else {
    Write-Host "`nBUILD COMPLETE: $Apk" -ForegroundColor Green
}
