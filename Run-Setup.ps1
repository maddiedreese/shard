param(
    [Parameter(Mandatory)] [string] $LogPath,
    [string] $WorkerNumber,
    [string] $MacIp = '10.42.8.10',
    [ValidateRange(1, 32)] [int] $PrefixLength = 24
)

$ErrorActionPreference = 'Stop'
$logging = $false
$exitCode = 1

try {
    Start-Transcript -LiteralPath $LogPath -Append | Out-Null
    $logging = $true
    $setup = Join-Path $PSScriptRoot 'Setup-Worker.ps1'
    $setupArgs = @{ MacIp = $MacIp; PrefixLength = $PrefixLength }
    if ($PSBoundParameters.ContainsKey('WorkerNumber')) {
        $setupArgs.WorkerNumber = $WorkerNumber
    }
    & $setup @setupArgs
    $exitCode = 0
} catch {
    Write-Host "Setup failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
} finally {
    if ($logging) { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null }
}

exit $exitCode
