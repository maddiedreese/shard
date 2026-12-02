param(
    [Parameter(Mandatory)] [ValidateSet('deploy', 'start', 'stop')] [string] $Action,
    [Parameter(Mandatory)]
    [ValidatePattern('^(?:(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$')]
    [string] $WorkerIp,
    [Parameter(Mandatory)] [ValidatePattern('^b\d+-mix-[0-9a-f]+$')] [string] $Tag
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$install = Join-Path $PSScriptRoot $Tag
$server = Join-Path $install 'ggml-rpc-server.exe'
$ready = Join-Path $install '.deployed'

switch ($Action) {
    'deploy' {
        $archive = Join-Path $PSScriptRoot "app-$Tag-windows-x64-cpu.zip"
        $rpcLibrary = Join-Path $install 'ggml-rpc.dll'
        if (-not ((Test-Path -LiteralPath $server -PathType Leaf) -and
                  (Test-Path -LiteralPath $rpcLibrary -PathType Leaf) -and
                  (Test-Path -LiteralPath $ready -PathType Leaf))) {
            $suffix = [guid]::NewGuid().ToString('N')
            $stage = Join-Path $PSScriptRoot "$Tag.stage-$suffix"
            $backupName = "$Tag.backup-$suffix"
            New-Item -ItemType Directory -Path $stage | Out-Null
            try {
                & "$env:SystemRoot\System32\tar.exe" -xf $archive -C $stage
                if ($LASTEXITCODE -ne 0) { throw "Runtime extraction failed with exit code $LASTEXITCODE." }
                foreach ($name in 'ggml-rpc-server.exe', 'ggml-rpc.dll') {
                    if (-not (Test-Path -LiteralPath (Join-Path $stage $name) -PathType Leaf)) {
                        throw "The runtime bundle is missing $name."
                    }
                }
                Set-Content -LiteralPath (Join-Path $stage '.deployed') -Value $Tag

                $hadOld = Test-Path -LiteralPath $install
                if ($hadOld) {
                    $running = @(Get-Process -Name 'ggml-rpc-server' -ErrorAction SilentlyContinue |
                        Where-Object Path -eq $server)
                    if ($running.Count -gt 0) {
                        $running | Stop-Process -PassThru | Wait-Process -Timeout 10
                    }
                    Rename-Item -LiteralPath $install -NewName $backupName
                }
                try {
                    Rename-Item -LiteralPath $stage -NewName $Tag
                } catch {
                    if ($hadOld) {
                        Rename-Item -LiteralPath (Join-Path $PSScriptRoot $backupName) -NewName $Tag
                    }
                    throw
                }
            } finally {
                if (Test-Path -LiteralPath $stage) {
                    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        Remove-Item -LiteralPath $archive
        Write-Output "DEPLOYED $Tag on $WorkerIp"
    }
    'start' {
        if (-not ((Test-Path -LiteralPath $server) -and (Test-Path -LiteralPath $ready))) {
            throw 'Run deploy from the MacBook first.'
        }
        & $server -H $WorkerIp -p 50052 --device CPU
        exit $LASTEXITCODE
    }
    'stop' {
        Get-Process -Name 'ggml-rpc-server' -ErrorAction SilentlyContinue |
            Where-Object Path -eq $server | Stop-Process
    }
}
