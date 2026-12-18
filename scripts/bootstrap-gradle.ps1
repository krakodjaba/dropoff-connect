[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]] $GradleArgs
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$PropertiesFile = Join-Path $ProjectRoot 'gradle/wrapper/gradle-wrapper.properties'
if (-not (Test-Path -LiteralPath $PropertiesFile)) {
    throw "Gradle properties not found: $PropertiesFile"
}

# Read Java-properties style key/value pairs. Do not rely on the automatic
# PowerShell $Matches variable after this loop: later regex operations can
# overwrite or clear it.
$Properties = @{}
foreach ($Line in Get-Content -LiteralPath $PropertiesFile) {
    $PropertyMatch = [regex]::Match($Line, '^\s*([^#!\s][^=]*)=(.*)$')
    if ($PropertyMatch.Success) {
        $Properties[$PropertyMatch.Groups[1].Value.Trim()] = $PropertyMatch.Groups[2].Value.Trim()
    }
}

$DistributionUrl = ($Properties['distributionUrl'] -replace '\\:', ':')
$ExpectedSha256 = $Properties['distributionSha256Sum']

# Capture the version into a dedicated Match object. Using $Matches[1] here is
# unsafe because the properties parser and -notmatch operators modify $Matches.
$DistributionMatch = [regex]::Match(
    [string]$DistributionUrl,
    '^https://services\.gradle\.org/distributions/gradle-(?<version>[0-9][0-9A-Za-z.+-]*)-bin\.zip$'
)
if (-not $DistributionMatch.Success) {
    throw 'Only a pinned official Gradle -bin distribution URL is accepted.'
}
if (-not $ExpectedSha256 -or $ExpectedSha256 -notmatch '^[0-9a-fA-F]{64}$') {
    throw 'distributionSha256Sum is missing or malformed in gradle-wrapper.properties.'
}
$Version = $DistributionMatch.Groups['version'].Value
if ([string]::IsNullOrWhiteSpace($Version)) {
    throw 'Could not extract the Gradle version from distributionUrl.'
}

# Android Studio bundles a suitable JDK. Use it when JAVA_HOME/java is not configured.
if (-not $env:JAVA_HOME -and -not (Get-Command java.exe -ErrorAction SilentlyContinue)) {
    $JbrCandidates = @(
        (Join-Path $env:ProgramFiles 'Android/Android Studio/jbr'),
        (Join-Path $env:LOCALAPPDATA 'Programs/Android Studio/jbr')
    ) | Where-Object { $_ -and (Test-Path (Join-Path $_ 'bin/java.exe')) }
    if ($JbrCandidates.Count -gt 0) {
        $env:JAVA_HOME = $JbrCandidates[0]
        $env:Path = "$(Join-Path $env:JAVA_HOME 'bin');$env:Path"
    }
}

$GradleUserHome = if ($env:GRADLE_USER_HOME) { $env:GRADLE_USER_HOME } else { Join-Path $HOME '.gradle' }
$CacheRoot = Join-Path $GradleUserHome 'dropoff-wrapper/dists'
$InstallDir = Join-Path $CacheRoot "gradle-$Version"
# The ZIP contains gradle-<version>/bin/gradle.bat. We move that top-level
# directory directly to InstallDir, so the executable is InstallDir/bin/gradle.bat.
$GradleBat = Join-Path $InstallDir 'bin/gradle.bat'
$Archive = Join-Path $CacheRoot "gradle-$Version-bin.zip"

New-Item -ItemType Directory -Force -Path $CacheRoot | Out-Null

if (-not (Test-Path -LiteralPath $GradleBat)) {
    if (-not (Test-Path -LiteralPath $Archive)) {
        $Partial = "$Archive.part"
        Remove-Item -LiteralPath $Partial -Force -ErrorAction SilentlyContinue
        Write-Host "Downloading Gradle $Version from the official Gradle distribution service..."
        Invoke-WebRequest -Uri $DistributionUrl -OutFile $Partial -UseBasicParsing
        Move-Item -LiteralPath $Partial -Destination $Archive -Force
    }

    $ActualSha256 = (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($ActualSha256 -ne $ExpectedSha256.ToLowerInvariant()) {
        Remove-Item -LiteralPath $Archive -Force
        throw "Gradle distribution SHA-256 mismatch. Expected $ExpectedSha256, got $ActualSha256. The archive was deleted."
    }

    $StageDir = Join-Path $CacheRoot "staging-$Version-$PID"
    Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
    try {
        Expand-Archive -LiteralPath $Archive -DestinationPath $StageDir -Force
        $Extracted = Join-Path $StageDir "gradle-$Version"
        $ExtractedGradleBat = Join-Path $Extracted 'bin/gradle.bat'
        if (-not (Test-Path -LiteralPath $ExtractedGradleBat)) {
            $TopLevel = @(Get-ChildItem -LiteralPath $StageDir -Force | Select-Object -ExpandProperty Name)
            throw "The verified Gradle ZIP has an unexpected layout. Expected gradle-$Version/bin/gradle.bat; found: $($TopLevel -join ', ')"
        }

        Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
        # Move the extracted top-level folder into the final install path.
        Move-Item -LiteralPath $Extracted -Destination $InstallDir
    }
    finally {
        Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path -LiteralPath $GradleBat)) {
    throw "Gradle installation is incomplete: $GradleBat"
}

Write-Host "Using verified Gradle $Version"
& $GradleBat @GradleArgs
exit $LASTEXITCODE
