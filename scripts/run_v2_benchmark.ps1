$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build/uvm_logs')) { New-Item -ItemType Directory -Path 'build/uvm_logs' | Out-Null }
if (!(Test-Path 'build/synth_reports')) { New-Item -ItemType Directory -Path 'build/synth_reports' | Out-Null }

# 1. Run 5-frame UVM benchmark vectors on build/input.txt
$benchCases = @(
    @{ Tag='v2_unscaled_tw18'; Tw=18; Scl=0 },
    @{ Tag='v2_unscaled_tw25'; Tw=25; Scl=0 },
    @{ Tag='v2_scaled_tw18';   Tw=18; Scl=1 }
)
$idx = 0
foreach ($b in $benchCases) {
    $skip = ($idx -gt 0)
    $idx++
    $tag = $b.Tag
    & .\scripts\run_uvm.ps1 -TestName fft_benchmark_test -NLog2 7 -PLog2 0 -WIn 14 -TwW $b.Tw `
        -ScalingMode $b.Scl -OutReorder 1 `
        -ExtraPlusArgs "+IN_FILE=build/input.txt +OUT_FILE=build/$tag.txt +LAT_FILE=build/${tag}_lat.txt +N_FRAMES=5" `
        -LogFile "build/uvm_logs/bench_$tag.log" -SkipCompile:$skip
    if ($LASTEXITCODE) { throw "Benchmark failed on $tag" }
}

# 2. Vivado 2022.2 OOC Synthesis + Full Place & Route
$vivado = 'C:\Xilinx\Vivado\2022.2\bin\vivado.bat'
if (!(Test-Path $vivado)) { $vivado = (Get-Command vivado.bat -ErrorAction Stop).Source }

& $vivado -mode batch -nojournal -log build/synth_reports/vivado_v2_synth.log -source bench/vivado/synth_v2_compare.tcl
if ($LASTEXITCODE) { throw 'Vivado OOC synthesis failed' }

& $vivado -mode batch -nojournal -log build/synth_reports/vivado_v2_pr.log -source bench/vivado/impl_v2_pr.tcl
if ($LASTEXITCODE) { throw 'Vivado P&R failed' }

# 3. 4-Way Comparison CSV + Plots
& C:\Python310\python.exe bench/compare_v2.py
if ($LASTEXITCODE) { throw 'compare_v2.py failed' }

Write-Host "ALL V2 BENCHMARKS AND COMPARISONS COMPLETE!"
