[CmdletBinding()]
param(
    [string]$ClientFolder = (Join-Path $env:LOCALAPPDATA 'OW1-preservation-build\clients\1.74.0.0.104319-original\Overwatch'),
    [string]$BuildRoot = (Join-Path $env:LOCALAPPDATA 'OW1-preservation-build'),
    [string]$LogRoot,
    # Container-loopback port -> host-loopback port where the private service listens.
    [string[]]$Forward = @('1119:21119'),
    # Optional bounded datagram diagnostic; also requires the TCP lobby forward.
    [string]$UdpForward,
    [string[]]$ClientArgs = @('--BNetServer=127.0.0.1:1119'),
    [string]$LogName = 'retail-private',
    [ValidateRange(0,3600)][int]$RunForSeconds = 0,
    [string]$TrustCaCertificate,
    [switch]$ObserveTls,
    [switch]$TrustSocketCa,
    [string]$TrustLobbyKey,
    # No time limit: the session (and its CA/TLS hooks) runs until you exit the client.
    [switch]$Unlimited,
    # IPv4 address of a remote private server. The bridge forwards the client's loopback ports there.
    [ValidatePattern('^\d{1,3}(\.\d{1,3}){3}$')][string]$Server
)
$ErrorActionPreference = 'Stop'
$launcher = Join-Path $BuildRoot 'relay\tools\offline-launch\Release\ow1-offline-launch.exe'
$clientExe = Join-Path $ClientFolder '_retail_\Overwatch.exe'
if (!$LogRoot) { $LogRoot = Join-Path (Split-Path $PSScriptRoot -Parent) '.local\runs' }
$LogRoot = [IO.Path]::GetFullPath($LogRoot)
New-Item -ItemType Directory -Force -Path $LogRoot | Out-Null
if (!(Test-Path -LiteralPath $launcher -PathType Leaf)) { throw 'Build the offline launcher with scripts/Build.ps1 first.' }
if (!(Test-Path -LiteralPath $clientExe -PathType Leaf)) { throw 'Supply the extracted final retail installation; see FINAL_RETAIL.md.' }
# The client keeps its AppContainer with no network capability. Only the
# listed container-loopback ports are bridged, each to one host-loopback port.
$arguments = @(('"{0}"' -f $clientExe), '--retail-private')
foreach ($f in $Forward) { $arguments += @('--forward', $f) }
if ($UdpForward) { $arguments += @('--udp-forward', $UdpForward) }
if ($Server) { $arguments += @('--server', $Server) }
if ($Unlimited) { $arguments += @('--run-for', 0) }
elseif ($RunForSeconds) { $arguments += @('--run-for', $RunForSeconds) }
if ($TrustCaCertificate) { $arguments += @('--trust-ca', ('"{0}"' -f [IO.Path]::GetFullPath($TrustCaCertificate))) }
if ($ObserveTls) { $arguments += '--observe-tls' }
if ($TrustSocketCa) { $arguments += '--trust-socket-ca' }
if ($TrustLobbyKey) { $arguments += @('--trust-lobby-key', ('"{0}"' -f [IO.Path]::GetFullPath($TrustLobbyKey))) }
$arguments += '--'
$arguments += $ClientArgs
$process = Start-Process -FilePath $launcher -ArgumentList $arguments -WorkingDirectory $ClientFolder -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $LogRoot "$LogName.log") `
    -RedirectStandardError (Join-Path $LogRoot "$LogName-errors.log")
Write-Host "Private retail launcher PID $($process.Id). Logs: $LogRoot\$LogName.log"
if ($RunForSeconds) { Write-Host "Diagnostic ends automatically after $RunForSeconds seconds and restores folder permissions." }
else { Write-Host 'Close the game window normally so the launcher restores folder permissions.' }
