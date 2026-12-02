#Requires -Version 5.1
#Requires -PSEdition Desktop

$ErrorActionPreference = 'Stop'
$credential = Get-Credential -Message 'Enter your own campus account and password, including any required operator suffix.'
if ($null -eq $credential) { exit 1 }

$path = Join-Path $PSScriptRoot 'credentials.xml'
$temporaryPath = Join-Path $PSScriptRoot ('.credentials-' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    $credential | Export-Clixml -LiteralPath $temporaryPath
    if (Test-Path -LiteralPath $path) {
        [IO.File]::Replace($temporaryPath, $path, [NullString]::Value)
    } else {
        [IO.File]::Move($temporaryPath, $path)
    }
} catch {
    Write-Host '[FAIL] Could not save the local credentials file.'
    exit 1
} finally {
    if (Test-Path -LiteralPath $temporaryPath) {
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
}
Write-Host '[OK] Saved credentials locally. Windows encrypted the password for this user and computer.'
