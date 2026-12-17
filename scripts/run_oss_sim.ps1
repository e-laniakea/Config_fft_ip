param(
    [switch]$Quick,
    [switch]$WriteSummary
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$PyArgs = @((Join-Path $RepoRoot "scripts\run_oss_sim.py"))
if ($Quick)        { $PyArgs += "--quick" }
if ($WriteSummary) { $PyArgs += "--write-summary" }

& python @PyArgs
if ($LASTEXITCODE -ne 0) {
    throw "Open-source Icarus Verilog regression failed with exit code $LASTEXITCODE"
}
