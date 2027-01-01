$ErrorActionPreference = 'Stop'

$script = Join-Path $PSScriptRoot 'RDP.ps1'

if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {
    throw 'RDP.ps1 not found.'
}

$powerShell = Join-Path $PSHOME 'powershell.exe'

Start-Process -FilePath $powerShell -ArgumentList @(
    '-NoProfile'
    '-STA'
    '-File'
    "`"$script`""
) -WindowStyle Hidden
