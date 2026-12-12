$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

$vivado = 'C:\Xilinx\Vivado\2022.2\bin\vivado.bat'
$matlab = 'F:\matlab2025a\bin\matlab.exe'
if (!(Test-Path $vivado)) { $vivado = (Get-Command vivado -ErrorAction Stop).Source }
if (!(Test-Path $matlab)) { $matlab = (Get-Command matlab -ErrorAction Stop).Source }

Write-Host "[1/6] Generating 5-frame stimulus vectors..."
python bench/vectors.py
if ($LASTEXITCODE) { throw "vectors.py failed" }

Write-Host "[2/6] Running UVM benchmark simulation for SSR-CORDIC & SSR-DSP..."
./scripts/run_uvm.ps1 -TestName fft_benchmark_test -NLog2 7 -PLog2 0 -TwArch 0 `
    -ExtraPlusArgs "+IN_FILE=build/input.txt +N_FRAMES=5 +OUT_FILE=build/ssr_cordic.txt +LAT_FILE=build/ssr_cordic_lat.txt" `
    -LogFile build/uvm_bench_cordic.log
./scripts/run_uvm.ps1 -TestName fft_benchmark_test -NLog2 7 -PLog2 0 -TwArch 1 `
    -ExtraPlusArgs "+IN_FILE=build/input.txt +N_FRAMES=5 +OUT_FILE=build/ssr_dsp.txt +LAT_FILE=build/ssr_dsp_lat.txt" `
    -LogFile build/uvm_bench_dsp.log

./scripts/run_uvm.ps1 -TestName fft_benchmark_test -NLog2 7 -PLog2 0 -TwArch 2 `
    -ExtraPlusArgs "+IN_FILE=build/input.txt +N_FRAMES=5 +OUT_FILE=build/ssr_dsp3.txt +LAT_FILE=build/ssr_dsp3_lat.txt" `
    -LogFile build/uvm_bench_dsp3.log

./scripts/run_uvm.ps1 -TestName fft_benchmark_test -NLog2 7 -PLog2 0 -TwArch 2 -FrameBufferEn 1 `
    -ExtraPlusArgs "+IN_FILE=build/input.txt +N_FRAMES=5 +OUT_FILE=build/ssr_buffered.txt +LAT_FILE=build/ssr_buffered_lat.txt" `
    -LogFile build/uvm_bench_buffered.log

Write-Host "[3/6] Running Vivado XFFT v9.1 behavioral simulation..."
& $vivado -mode batch -nojournal -nolog -source bench/vivado/xfft_sim.tcl
if ($LASTEXITCODE) { throw "Vivado xfft_sim.tcl failed" }

Write-Host "[4/6] Generating MATLAB R2025a HDL Coder FFT RTL & simulating with Icarus Verilog..."
& $matlab -batch "run('bench/matlab/generate_hdl.m')" -logfile build/matlab_gen.log
if ($LASTEXITCODE) { throw "MATLAB generate_hdl.m failed" }
./scripts/run_hdl_sim.ps1

Write-Host "[5/6] Running Vivado 2022.2 Artix-7 OOC synthesis comparison..."
& $vivado -mode batch -nojournal -nolog -source bench/vivado/synth_compare.tcl
if ($LASTEXITCODE) { throw "Vivado synth_compare.tcl failed" }

Write-Host "[6/6] Computing metrics and generating comparison charts..."
python bench/compare.py
if ($LASTEXITCODE) { throw "compare.py failed" }

Write-Host "BENCHMARK PIPELINE COMPLETE"
