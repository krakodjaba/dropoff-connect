[CmdletBinding()]
param(
    [string]$BuildRoot = (Join-Path $env:USERPROFILE 'dropoff-mobile-builds'),
    [string]$Device
)

$ErrorActionPreference = 'Stop'
$PackageName = 'digital.dropoff.mobile'

if (-not (Test-Path -LiteralPath $BuildRoot -PathType Container)) {
    throw "Каталог сборок TWS не найден: $BuildRoot"
}

# The CI workflow creates <run-number>-<run-attempt> under this exact root.
$runEntries = @()
foreach ($dir in (Get-ChildItem -LiteralPath $BuildRoot -Directory)) {
    if ($dir.Name -match '^(?<run>\d+)-(?<attempt>\d+)$') {
        $runEntries += [pscustomobject]@{
            Directory = $dir.FullName
            Run       = [int64]$Matches['run']
            Attempt   = [int]$Matches['attempt']
        }
    }
}

$orderedEntries = $runEntries | Sort-Object -Property @{ Expression = 'Run'; Descending = $true }, @{ Expression = 'Attempt'; Descending = $true }

$selected = $null
foreach ($entry in $orderedEntries) {
    $candidateApk = Join-Path $entry.Directory 'app-debug.apk'
    $candidateManifest = Join-Path $entry.Directory 'BUILD-MANIFEST.txt'
    if ((Test-Path -LiteralPath $candidateApk -PathType Leaf) -and
        (Test-Path -LiteralPath $candidateManifest -PathType Leaf)) {
        $selected = $entry
        break
    }
}

if (-not $selected) {
    throw "Не найдена завершённая CI-сборка в $BuildRoot."
}

$apk = Join-Path $selected.Directory 'app-debug.apk'
$manifestPath = Join-Path $selected.Directory 'BUILD-MANIFEST.txt'

Write-Host ''
Write-Host '=== Последняя локальная сборка TWS ===' -ForegroundColor Cyan
Write-Host "CI run/attempt : $($selected.Run)-$($selected.Attempt)"
Write-Host "Каталог        : $($selected.Directory)"
Write-Host "APK            : $apk"
Get-Content -LiteralPath $manifestPath |
    Where-Object { $_ -match '^(Commit|Workflow run|Built at UTC|Runner):' } |
    ForEach-Object { Write-Host $_ }

$sumFile = Join-Path $selected.Directory 'SHA256SUMS.txt'
if (-not (Test-Path -LiteralPath $sumFile -PathType Leaf)) {
    throw "SHA256SUMS.txt отсутствует в выбранной CI-сборке: $sumFile"
}
$sumMatch = Select-String -LiteralPath $sumFile -Pattern '^\s*([0-9a-fA-F]{64})\s+\*?app-debug\.apk\s*$' |
    Select-Object -First 1
if (-not $sumMatch) {
    throw 'В SHA256SUMS.txt отсутствует корректная SHA-256 запись для app-debug.apk.'
}
$expectedHash = $sumMatch.Matches[0].Groups[1].Value.ToLowerInvariant()
$actualHash = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne $expectedHash) {
    throw "SHA-256 APK не совпадает с SHA256SUMS.txt. Ожидался $expectedHash, получен $actualHash."
}
Write-Host "SHA-256        : $actualHash (совпадает)" -ForegroundColor Green

$adbCandidates = @()
if ($env:ANDROID_HOME) {
    $adbCandidates += (Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe')
}
if ($env:ANDROID_SDK_ROOT) {
    $adbCandidates += (Join-Path $env:ANDROID_SDK_ROOT 'platform-tools\adb.exe')
}
if ($env:LOCALAPPDATA) {
    $adbCandidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')
}
$adbCommand = Get-Command adb.exe -ErrorAction SilentlyContinue
if ($adbCommand) {
    $adbCandidates += $adbCommand.Source
}

$adb = $null
foreach ($candidate in $adbCandidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $adb = $candidate
        break
    }
}
if (-not $adb) {
    throw 'adb.exe не найден. Установите Android SDK Platform Tools или задайте ANDROID_HOME.'
}

Write-Host ''
Write-Host "ADB: $adb"
& $adb version
if ($LASTEXITCODE -ne 0) {
    throw 'Не удалось запустить adb.exe.'
}

$deviceLines = @(& $adb devices)
if ($LASTEXITCODE -ne 0) {
    throw 'Команда adb devices завершилась с ошибкой.'
}

$connected = @()
foreach ($line in ($deviceLines | Select-Object -Skip 1)) {
    if ($line -match '^(\S+)\s+device(?:\s|$)') {
        $connected += $Matches[1]
    }
}

if ($Device) {
    if ($connected -notcontains $Device) {
        throw "Устройство '$Device' не найдено среди authorized ADB devices. Проверьте adb devices."
    }
    $serial = $Device
} elseif ($connected.Count -eq 1) {
    $serial = $connected[0]
} elseif ($connected.Count -gt 1) {
    Write-Host 'Подключено несколько устройств:'
    for ($i = 0; $i -lt $connected.Count; $i++) {
        Write-Host "[$($i + 1)] $($connected[$i])"
    }
    $choice = Read-Host 'Выберите номер устройства'
    $index = 0
    if (-not [int]::TryParse($choice, [ref]$index) -or $index -lt 1 -or $index -gt $connected.Count) {
        throw 'Некорректный выбор устройства.'
    }
    $serial = $connected[$index - 1]
} else {
    $deviceLines | ForEach-Object { Write-Host $_ }
    throw 'Нет подключённого и авторизованного ADB-устройства. Подключите телефон и подтвердите RSA fingerprint.'
}

Write-Host ''
Write-Host "Устройство: $serial"
Write-Host "Установка $PackageName..." -ForegroundColor Cyan
& $adb -s $serial install -r -t $apk
if ($LASTEXITCODE -ne 0) {
    throw "ADB install завершился с кодом $LASTEXITCODE. Данные приложения не удалялись."
}

Write-Host ''
Write-Host '=== Проверка установленного пакета ===' -ForegroundColor Cyan
$packageInfo = @(& $adb -s $serial shell dumpsys package $PackageName)
if ($LASTEXITCODE -eq 0) {
    $packageInfo |
        Select-String -Pattern 'versionCode=|versionName=|firstInstallTime|lastUpdateTime' |
        ForEach-Object { Write-Host $_.Line }
} else {
    Write-Warning 'APK установлен, но dumpsys package не вернул сведения о версии.'
}

Write-Host ''
Write-Host 'Установка завершена. Данные приложения сохранены (adb install -r).' -ForegroundColor Green
