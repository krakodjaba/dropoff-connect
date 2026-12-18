[CmdletBinding()]
param(
    [string]$Repository = 'krakodjaba/dropoff-connect',
    [string]$KeyAlias = 'dropoff-release',
    [string]$KeystorePath = (Join-Path $env:USERPROFILE 'DROP-OFF\signing-v2\dropoff-production.p12')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Convert-SecureStringToPlainText([Security.SecureString]$Value) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

if (-not (Test-Path -LiteralPath $KeystorePath -PathType Leaf)) {
    throw "Existing production keystore not found: $KeystorePath. This script never generates or replaces a key."
}
$keytool = Get-Command 'keytool.exe' -ErrorAction SilentlyContinue
if (-not $keytool) { $keytool = Get-Command 'keytool' -ErrorAction SilentlyContinue }
if (-not $keytool) { throw 'JDK 21 keytool was not found on PATH.' }
$gh = Get-Command 'gh.exe' -ErrorAction SilentlyContinue
if (-not $gh) { $gh = Get-Command 'gh' -ErrorAction SilentlyContinue }
if (-not $gh) { throw 'GitHub CLI (gh) is required. Install it and run gh auth login.' }
& $gh.Source auth status --hostname github.com
if ($LASTEXITCODE -ne 0) { throw 'GitHub CLI is not authenticated.' }

Write-Host "Using existing production keystore: $KeystorePath" -ForegroundColor Cyan
$storeSecure = Read-Host 'PKCS12 keystore password' -AsSecureString
$keySecure = Read-Host 'Private key password' -AsSecureString
$storePassword = Convert-SecureStringToPlainText $storeSecure
$keyPassword = Convert-SecureStringToPlainText $keySecure
$tempCsr = $null
$keystoreBase64 = $null
$tempCert = Join-Path ([IO.Path]::GetTempPath()) ("dropoff-release-cert-" + [guid]::NewGuid().ToString('N') + '.der')
try {
    $env:DROP_OFF_KEYSTORE_PASSWORD = $storePassword
    $env:DROP_OFF_KEY_PASSWORD = $keyPassword

    & $keytool.Source -list -v -keystore $KeystorePath -storetype PKCS12 -alias $KeyAlias -storepass:env DROP_OFF_KEYSTORE_PASSWORD
    if ($LASTEXITCODE -ne 0) { throw "Unable to validate alias '$KeyAlias' in the existing keystore." }

    $tempCsr = [IO.Path]::ChangeExtension($tempCert, '.csr')
    & $keytool.Source -certreq -keystore $KeystorePath -storetype PKCS12 -alias $KeyAlias -file $tempCsr -storepass:env DROP_OFF_KEYSTORE_PASSWORD -keypass:env DROP_OFF_KEY_PASSWORD
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempCsr)) { throw 'Private-key password validation failed; no secrets were uploaded.' }
    & $keytool.Source -exportcert -keystore $KeystorePath -storetype PKCS12 -alias $KeyAlias -file $tempCert -storepass:env DROP_OFF_KEYSTORE_PASSWORD
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempCert)) { throw 'Unable to export the public signing certificate.' }
    $fingerprint = (Get-FileHash -LiteralPath $tempCert -Algorithm SHA256).Hash.ToLowerInvariant()
    $keystoreBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($KeystorePath))

    function Set-RepositorySecret([string]$Name, [string]$Value) {
        $Value | & $gh.Source secret set $Name --env production --repo $Repository
        if ($LASTEXITCODE -ne 0) { throw "GitHub CLI failed to set repository secret: $Name" }
        Write-Host "Configured GitHub Actions secret: $Name" -ForegroundColor Green
    }

    Set-RepositorySecret 'DROP_OFF_KEYSTORE_BASE64' $keystoreBase64
    Set-RepositorySecret 'DROP_OFF_KEYSTORE_PASSWORD' $storePassword
    Set-RepositorySecret 'DROP_OFF_KEY_ALIAS' $KeyAlias
    Set-RepositorySecret 'DROP_OFF_KEY_PASSWORD' $keyPassword
    Set-RepositorySecret 'DROP_OFF_SIGNING_CERT_SHA256' $fingerprint
}
finally {
    Remove-Item Env:DROP_OFF_KEYSTORE_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:DROP_OFF_KEY_PASSWORD -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $tempCert) { Remove-Item -LiteralPath $tempCert -Force }
    if ($tempCsr -and (Test-Path -LiteralPath $tempCsr)) { Remove-Item -LiteralPath $tempCsr -Force }
    $storePassword = $null
    $keyPassword = $null
    $keystoreBase64 = $null
    $storeSecure.Dispose()
    $keySecure.Dispose()
}

Write-Host ''
Write-Host "Existing production signing key uploaded to $Repository." -ForegroundColor Green
Write-Host "Certificate SHA-256: $fingerprint"
Write-Warning 'Keep the original PKCS12 file and both passwords in at least two encrypted offline backups. The private key is not printed or uploaded as a repository file.'
