[CmdletBinding()]
param(
    [string]$Device = ""
)

# Device diagnostics are best-effort; an offline ADB target must not fail a successful APK build.
$ErrorActionPreference = "Continue"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

$OutputDir = Join-Path $ProjectRoot ".build\device-diagnostics"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

# Keep the executable separate from its arguments. In PowerShell, assigning
# "adb connect HOST:PORT" to $adb would only create a string, not execute ADB.
$adb = "adb"
$adbCommand = Get-Command adb.exe -ErrorAction SilentlyContinue
if (-not $adbCommand) { $adbCommand = Get-Command adb -ErrorAction SilentlyContinue }
if ($adbCommand) {
    $adb = $adbCommand.Source
}
elseif ($env:ANDROID_HOME) {
    $candidate = Join-Path $env:ANDROID_HOME "platform-tools\adb.exe"
    if (Test-Path $candidate) { $adb = $candidate }
}
elseif ($env:LOCALAPPDATA) {
    $candidate = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"
    if (Test-Path $candidate) { $adb = $candidate }
}

$statusPath = Join-Path $OutputDir "COLLECTION-STATUS.txt"
if ($adb -eq "adb" -and -not (Get-Command adb -ErrorAction SilentlyContinue)) {
    "RESULT: ADB executable not found on the self-hosted runner." | Out-File -FilePath $statusPath -Encoding utf8
    exit 0
}
"DROP//OFF Android device diagnostics" | Out-File -FilePath $statusPath -Encoding utf8
"Started UTC: $([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'))" | Out-File -FilePath $statusPath -Append -Encoding utf8
"ADB executable: $adb" | Out-File -FilePath $statusPath -Append -Encoding utf8

# Prefer an explicitly configured target. Otherwise select the only already-connected
# device; never connect to a stale hard-coded Wi-Fi address.
if ([string]::IsNullOrWhiteSpace($Device)) {
    $deviceList = & $adb devices 2>&1
    $connected = @($deviceList | Select-Object -Skip 1 | ForEach-Object {
        $parts = (($_ | Out-String).Trim() -split "\s+")
        if ($parts.Count -ge 2 -and $parts[1] -eq "device") { $parts[0] }
    } | Where-Object { $_ })
    if ($connected.Count -eq 1) {
        $Device = $connected[0]
    }
    elseif ($connected.Count -gt 1) {
        "RESULT: multiple ADB devices are connected; set DROP_OFF_ADB_DEVICE to select one. No logs collected." | Out-File -FilePath $statusPath -Append -Encoding utf8
        exit 0
    }
    else {
        "RESULT: no ADB device is connected; device diagnostics skipped." | Out-File -FilePath $statusPath -Append -Encoding utf8
        exit 0
    }
}
"Target: $Device" | Out-File -FilePath $statusPath -Append -Encoding utf8

$knownDevices = & $adb devices 2>&1
$alreadyConnected = @($knownDevices | Where-Object { $_ -match ("^" + [regex]::Escape($Device) + "\s+device$") }).Count -gt 0
if (-not $alreadyConnected -and $Device -match ":\d+$") {
    Write-Host "Connecting explicitly selected ADB device $Device ..."
    $connectOutput = & $adb connect $Device 2>&1
    $connectExit = $LASTEXITCODE
    $connectOutput | Out-File -FilePath (Join-Path $OutputDir "adb-connect.txt") -Encoding utf8 -Force
    if ($connectExit -ne 0) {
        "RESULT: adb connect failed (exit $connectExit); no device logs collected." | Out-File -FilePath $statusPath -Append -Encoding utf8
        exit 0
    }
}

$deviceState = & $adb -s $Device get-state 2>&1
$stateExit = $LASTEXITCODE
$deviceState | Out-File -FilePath (Join-Path $OutputDir "adb-device-state.txt") -Encoding utf8 -Force
if ($stateExit -ne 0 -or (($deviceState | Out-String).Trim() -ne "device")) {
    "RESULT: device is not in 'device' state; no device logs collected." | Out-File -FilePath $statusPath -Append -Encoding utf8
    exit 0
}

function Save-AdbOutput {
    param(
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)][string[]]$AdbArguments
    )
    $target = Join-Path $OutputDir $FileName
    $output = & $adb @AdbArguments 2>&1
    $exitCode = $LASTEXITCODE
    $output | Out-File -FilePath $target -Encoding utf8 -Force
    if ($exitCode -ne 0) {
        "ADB command exit code: $exitCode" | Out-File -FilePath $target -Append -Encoding utf8
    }
}

Save-AdbOutput -FileName "device-build.txt" -AdbArguments @("-s", $Device, "shell", "getprop", "ro.build.version.release")
Save-AdbOutput -FileName "device-api.txt" -AdbArguments @("-s", $Device, "shell", "getprop", "ro.build.version.sdk")
Save-AdbOutput -FileName "package-dump.txt" -AdbArguments @("-s", $Device, "shell", "dumpsys", "package", "digital.dropoff.mobile")
Save-AdbOutput -FileName "vpn-connectivity-dump.txt" -AdbArguments @("-s", $Device, "shell", "dumpsys", "connectivity")
Save-AdbOutput -FileName "app-services-dump.txt" -AdbArguments @("-s", $Device, "shell", "dumpsys", "activity", "services", "digital.dropoff.mobile")
Save-AdbOutput -FileName "process-list.txt" -AdbArguments @("-s", $Device, "shell", "ps", "-A")

# Capture only the app process logcat plus Android's crash buffer.
# Do not clear the device log buffer; collection is read-only.
$pidOutput = & $adb -s $Device shell pidof digital.dropoff.mobile 2>&1
$pidExit = $LASTEXITCODE
$pidOutput | Out-File -FilePath (Join-Path $OutputDir "app-pids.txt") -Encoding utf8 -Force
$pids = @()
if ($pidExit -eq 0) {
    $pids = (($pidOutput | Out-String).Trim() -split "\s+") | Where-Object { $_ -match "^\d+$" }
}
if ($pids.Count -gt 0) {
    foreach ($processId in $pids) {
        Save-AdbOutput -FileName "app-logcat-pid-$processId.txt" -AdbArguments @("-s", $Device, "logcat", "-d", "-v", "threadtime", "--pid=$processId")
    }
    "App PID(s): $($pids -join ', ')" | Out-File -FilePath $statusPath -Append -Encoding utf8
}
else {
    "App process is not running; app PID logcat unavailable." | Out-File -FilePath $statusPath -Append -Encoding utf8
}
Save-AdbOutput -FileName "crash-buffer.txt" -AdbArguments @("-s", $Device, "logcat", "-b", "crash", "-d", "-v", "threadtime")

"RESULT: diagnostics collected successfully." | Out-File -FilePath $statusPath -Append -Encoding utf8
"Finished UTC: $([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'))" | Out-File -FilePath $statusPath -Append -Encoding utf8
Write-Host "Device diagnostics saved to $OutputDir" -ForegroundColor Green
