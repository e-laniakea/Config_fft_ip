param(
    [string]$TestName = "fft_full_regression_test",
    [int]$NLog2 = 7,
    [int]$PLog2 = 0,
    [int]$TwArch = 0,
    [int]$OutReorder = 1,
    [string]$ExtraPlusArgs = "",
    [string]$LogFile = "build/uvm.log"
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build')) { New-Item -ItemType Directory -Path 'build' | Out-Null }

# Ensure ModelSim and 64-bit GCC are on PATH
if (!(Get-Command vlog -ErrorAction SilentlyContinue)) {
    if (Test-Path 'C:\modeltech64_10.5\win64\vlog.exe') {
        $env:Path = "C:\modeltech64_10.5\win64;$env:Path"
    } else {
        throw "ModelSim vlog not found on PATH or at C:\modeltech64_10.5\win64"
    }
}
if ($env:FFT_GCC_BIN -and (Test-Path $env:FFT_GCC_BIN)) {
    $env:Path = "$env:FFT_GCC_BIN;$env:Path"
} elseif (Test-Path 'C:\Qt\Tools\mingw730_64\bin\gcc.exe') {
    $env:Path = "C:\Qt\Tools\mingw730_64\bin;$env:Path"
}

$simroot = Split-Path (Split-Path (Get-Command vlog).Source)
$lib = 'build/msim'
if (!(Test-Path $lib)) { vlib $lib }

vlog -work $lib '+incdir+rtl/include' (Get-ChildItem 'rtl/*.v').FullName
if ($LASTEXITCODE) { throw 'RTL compile failed' }

vlog -sv -work $lib +define+UVM_NO_DPI "+incdir+$simroot/verilog_src/uvm-1.2/src" `
    "$simroot/verilog_src/uvm-1.2/src/uvm_pkg.sv" `
    tb/uvm/fft_axis_if.sv tb/uvm/fft_uvm_pkg.sv tb/uvm/uvm_tb_top.sv
if ($LASTEXITCODE) { throw 'UVM compile failed' }

$vsimArgs = @('-c', '-lib', $lib, 'uvm_tb_top',
    "-gN_LOG2=$NLog2", "-gP_LOG2=$PLog2", "-gTW_ARCH=$TwArch", "-gOUT_REORDER=$OutReorder",
    "+UVM_TESTNAME=$TestName", '-l', $LogFile)
if ($ExtraPlusArgs) {
    $vsimArgs += ($ExtraPlusArgs -split '\s+')
}
$vsimArgs += @('-do', 'run -all; quit -f')

& vsim @vsimArgs
if ($LASTEXITCODE) { throw "vsim failed with exit code $LASTEXITCODE" }

if (!(Select-String -Path $LogFile -Pattern '\[PASS\]')) {
    throw "UVM PASS message not found in $LogFile"
}
if (Select-String -Path $LogFile -Pattern 'misaligned|AXIS_ASSERT|UVM_(FATAL|ERROR)\s*:\s*[1-9]') {
    throw "UVM reported errors/assertions in $LogFile"
}
Write-Host "UVM PASSED: test=$TestName N_LOG2=$NLog2 P_LOG2=$PLog2 TW_ARCH=$TwArch log=$LogFile"
