param(
    [string]$Editor = $env:WAVEDROM_EDITOR
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$PyScript = Join-Path $RepoRoot "scripts\render_timing.py"

if ($Editor) {
    & python $PyScript $Editor
} else {
    & python $PyScript
}
if ($LASTEXITCODE -ne 0) {
    throw "WaveDrom timing render failed with exit code $LASTEXITCODE"
}
