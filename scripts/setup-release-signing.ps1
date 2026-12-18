[CmdletBinding()]
param(
    [string]$Repository = 'krakodjaba/dropoff-connect',
    [string]$KeyAlias = 'dropoff-release',
    [string]$SigningDirectory = (Join-Path $env:USERPROFILE 'DROP-OFF\signing-v2')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Convert-SecureStringToPlainText([Security.SecureString]$Value) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

$keytoolCommand = Get-Command 'keytool.exe' -ErrorAction SilentlyContinue
if (-not $keytoolCommand) { $keytoolCommand = Get-Command 'keytool' -ErrorAction SilentlyContinue }
if (-not $keytoolCommand) { throw 'JDK 21 keytool was not found. Install JDK 21 and add its bin directory to PATH.' }

$gh = Get-Command 'gh.exe' -ErrorAction SilentlyContinue
if (-not $gh) { $gh = Get-Command 'gh' -ErrorAction SilentlyContinue }
if (-not $gh) { throw 'GitHub CLI (gh) is required to upload repository Actions secrets.' }

& $gh.Source auth status --hostname github.com
if ($LASTEXITCODE -ne 0) { throw 'GitHub CLI is not authenticated. Run: gh auth login' }

New-Item -ItemType Directory -Force -Path $SigningDirectory | Out-Null
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$aclGrant = '{0}:(OI)(CI)F' -f $identity
& icacls.exe $SigningDirectory /inheritance:r /grant:r $aclGrant | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Unable to restrict signing directory ACL to the current Windows identity.' }
$keystore = Join-Path $SigningDirectory 'dropoff-production.p12'
$certificate = Join-Path $SigningDirectory 'dropoff-production-cert.der'
if (Test-Path -LiteralPath $keystore) {
    throw "Refusing to overwrite an existing signing key: $keystore. Back it up and choose a new path deliberately."
}

Write-Host 'Create the permanent DROP//OFF production signing key.' -ForegroundColor Cyan
Write-Host 'Use a unique password with at least 24 characters. The same password will protect the PKCS12 store and private key.'
$securePassword = Read-Host 'Keystore/private-key password' -AsSecureString
$plainPassword = Convert-SecureStringToPlainText $securePassword
if ($plainPassword.Length -lt 24) { $securePassword.Dispose(); $plainPassword = $null; throw 'Password is too short; use at least 24 characters.' }

$env:DROP_OFF_KEYSTORE_PASSWORD = $plainPassword
$env:DROP_OFF_KEY_PASSWORD = $plainPassword
$keystoreBase64 = $null
$certificateSha256 = $null
try {
    $dname = 'CN=DROP-OFF Mobile Release, OU=Release Engineering, O=DROP-OFF'
    & $keytoolCommand.Source -genkeypair -v -keystore $keystore -storetype PKCS12 -alias $KeyAlias -keyalg RSA -keysize 4096 -sigalg SHA256withRSA -validity 10000 -dname $dname -storepass:env DROP_OFF_KEYSTORE_PASSWORD -keypass:env DROP_OFF_KEY_PASSWORD
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $keystore)) {
        throw 'keytool failed to create the production keystore.'
    }

    & $keytoolCommand.Source -exportcert -keystore $keystore -alias $KeyAlias -file $certificate -storepass:env DROP_OFF_KEYSTORE_PASSWORD
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $certificate)) {
        throw 'Unable to export the public signing certificate.'
    }

    & $keytoolCommand.Source -list -v -keystore $keystore -alias $KeyAlias -storepass:env DROP_OFF_KEYSTORE_PASSWORD
    if ($LASTEXITCODE -ne 0) { throw 'Keystore validation failed.' }

    $certificateSha256 = (Get-FileHash -LiteralPath $certificate -Algorithm SHA256).Hash.ToLowerInvariant()
    $keystoreBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($keystore))

    function Set-RepositorySecret([string]$Name, [string]$Value) {
        $Value | & $gh.Source secret set $Name --env production --repo $Repository
        if ($LASTEXITCODE -ne 0) { throw "GitHub CLI failed to set repository secret: $Name" }
        Write-Host "GitHub Actions secret configured: $Name" -ForegroundColor Green
    }

    Set-RepositorySecret 'DROP_OFF_KEYSTORE_BASE64' $keystoreBase64
    Set-RepositorySecret 'DROP_OFF_KEYSTORE_PASSWORD' $plainPassword
    Set-RepositorySecret 'DROP_OFF_KEY_ALIAS' $KeyAlias
    Set-RepositorySecret 'DROP_OFF_KEY_PASSWORD' $plainPassword
    Set-RepositorySecret 'DROP_OFF_SIGNING_CERT_SHA256' $certificateSha256
} finally {
    Remove-Item Env:DROP_OFF_KEYSTORE_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:DROP_OFF_KEY_PASSWORD -ErrorAction SilentlyContinue
    $plainPassword = $null
    $keystoreBase64 = $null
    $securePassword.Dispose()
}

Write-Host ''
Write-Host 'Production signing key created and repository secrets uploaded.' -ForegroundColor Green
Write-Host "Private keystore: $keystore"
Write-Host "Public certificate: $certificate"
Write-Host "Certificate SHA-256: $certificateSha256"
Write-Warning 'Make at least two encrypted offline backups of the PKCS12 keystore and its password. Do not upload the keystore to GitHub, chat, cloud drives without client-side encryption, or CI artifacts.'
