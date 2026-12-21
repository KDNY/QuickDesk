# Lets GitHub sign and notarize the Mac app with your Apple Developer account. See docs/macos-signing.md.
# Run it twice on the same PC:
#   1st run: makes the certificate request to upload at Apple.
#   2nd run: takes the two files Apple gave you and stores them as GitHub secrets.
param(
    [string]$Repo = 'KDNY/QuickDesk',
    [string]$Folder = (Join-Path $HOME '.apple\dialpos-support'),
    [string]$Downloads = (Join-Path $HOME 'Downloads')
)
$ErrorActionPreference = 'Stop'

$openssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $openssl) { throw 'Git for Windows is needed (it brings openssl).' }
function Invoke-OpenSsl {
    # openssl talks on stderr even when all is well, so only its exit code counts.
    $ErrorActionPreference = 'Continue'
    $before = $env:OPENSSL_CONF
    $env:OPENSSL_CONF = $config
    try { & $openssl @args 2>$null } finally { $env:OPENSSL_CONF = $before }
    if ($LASTEXITCODE -ne 0) { throw "openssl $($args[0]) failed" }
}

New-Item -ItemType Directory -Force $Folder | Out-Null
# Our own settings: another program may point OPENSSL_CONF at a file that is not there.
$config = Join-Path $Folder 'openssl.cnf'
"[req]`ndistinguished_name = dn`n[dn]" | Set-Content -Encoding ascii $config
$key = Join-Path $Folder 'private.key'
$request = Join-Path $Folder 'DialPOS-Support.certSigningRequest'
$certificate = Join-Path $Downloads 'developerID_application.cer'

if (-not (Test-Path $key)) {
    Invoke-OpenSsl req -new -newkey rsa:2048 -nodes -keyout $key -out $request -subj '/CN=DialPOS Support/C=US'
    Write-Host "Made the certificate request: $request"
}
if (-not (Test-Path $certificate)) {
    Write-Host ''
    Write-Host 'Next, sign in at Apple as the Account Holder:'
    Write-Host '  1. https://developer.apple.com/account/resources/certificates/add'
    Write-Host '     Choose "Developer ID Application", then "G2 Sub-CA", and upload the request file above.'
    Write-Host "     Download the certificate. It must be at $certificate"
    Write-Host '  2. https://appstoreconnect.apple.com/access/integrations/api'
    Write-Host '     Make a team key with the role "Developer". Download the AuthKey_....p8 file (Apple shows it once).'
    Write-Host '     Keep that page open: the next run asks for the "Issuer ID" on it.'
    Write-Host 'Then run this script again.'
    return
}

$notaryKeys = @(Get-ChildItem (Join-Path $Downloads 'AuthKey_*.p8'))
if ($notaryKeys.Count -ne 1) { throw "Expected exactly one AuthKey_*.p8 in $Downloads, found $($notaryKeys.Count)." }
$keyId = $notaryKeys[0].BaseName.Substring('AuthKey_'.Length)

$pem = Join-Path $Folder 'certificate.pem'
$chainCer = Join-Path $Folder 'DeveloperIDG2CA.cer'
$chainPem = Join-Path $Folder 'DeveloperIDG2CA.pem'
$p12 = Join-Path $Folder 'certificate.p12'
Invoke-OpenSsl x509 -inform DER -in $certificate -out $pem
$fromCertificate = Invoke-OpenSsl x509 -in $pem -noout -pubkey
$fromKey = Invoke-OpenSsl pkey -in $key -pubout
if (($fromCertificate -join '') -ne ($fromKey -join '')) {
    throw 'This certificate was not made from the request of this PC. Upload the request file again.'
}
Invoke-WebRequest -UseBasicParsing 'https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer' -OutFile $chainCer
Invoke-OpenSsl x509 -inform DER -in $chainCer -out $chainPem

$random = New-Object byte[] 24
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($random)
$env:QD_P12_PASSWORD = [BitConverter]::ToString($random).Replace('-', '')
try {
    # The older ciphers are the ones the Mac's "security import" reads.
    Invoke-OpenSsl pkcs12 -export -inkey $key -in $pem -certfile $chainPem -out $p12 -passout env:QD_P12_PASSWORD `
        -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1

    $issuer = (Read-Host 'Issuer ID (from the App Store Connect page)').Trim()
    if ($issuer -notmatch '^[0-9a-fA-F-]{36}$') { throw 'That does not look like an Issuer ID.' }

    function Save-Secret([string]$Name, [string]$Value) {
        $Value | gh secret set $Name --repo $Repo
        if ($LASTEXITCODE -ne 0) { throw "Could not store $Name" }
    }
    Save-Secret 'MAC_CERTIFICATE_P12' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($p12)))
    Save-Secret 'MAC_CERTIFICATE_PASSWORD' $env:QD_P12_PASSWORD
    Save-Secret 'MAC_NOTARY_KEY' ([IO.File]::ReadAllText($notaryKeys[0].FullName))
    Save-Secret 'MAC_NOTARY_KEY_ID' $keyId
    Save-Secret 'MAC_NOTARY_ISSUER' $issuer
} finally {
    Remove-Item Env:\QD_P12_PASSWORD
    if (Test-Path $p12) { Remove-Item $p12 }
}
Write-Host ''
Write-Host "Done. Keep a copy of $Folder and of $($notaryKeys[0].Name) somewhere safe, then delete the .p8 from Downloads."
