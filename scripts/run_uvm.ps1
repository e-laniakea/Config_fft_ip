param(
    [string]$TestName = "fft_full_regression_test",
    [ValidateRange(7,11)][int]$NLog2 = 7,
    [ValidateRange(0,3)][int]$PLog2 = 0,
    [ValidateRange(8,24)][int]$WIn = 14,
    [ValidateRange(0,6)][int]$WFrac = 4,
    [ValidateRange(8,25)][int]$TwW = 18,
    [ValidateRange(0,1)][int]$OutReorder = 1,
    [ValidateRange(0,1)][int]$ScalingMode = 0,
    [string]$ExtraPlusArgs = "",
    [string]$LogFile = "build/v2_uvm.log",
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build')) { New-Item -ItemType Directory -Path 'build' | Out-Null }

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
$lib = 'build/v2_msim'

if (!$SkipCompile -or !(Test-Path $lib)) {
    if (Test-Path $lib) { Remove-Item -Recurse -Force $lib }
    vlib $lib
    if ($LASTEXITCODE) { throw 'ModelSim library creation failed' }

    vlog -work $lib '+incdir+rtl/include' (Get-ChildItem 'rtl/*.v').FullName
    if ($LASTEXITCODE) { throw 'RTL compile failed' }

    vlog -sv -work $lib +define+UVM_NO_DPI "+incdir+$simroot/verilog_src/uvm-1.2/src" "+incdir+rtl/include" "+incdir+tb" `
        "$simroot/verilog_src/uvm-1.2/src/uvm_pkg.sv" `
        tb/axis_if.sv tb/fft_uvm_pkg.sv tb/tb_top.sv
    if ($LASTEXITCODE) { throw 'UVM compile failed' }
}

$vsimArgs = @(
    '-c', '-lib', $lib, 'tb_top',
    "-gN_LOG2=$NLog2",
    "-gP_LOG2=$PLog2",
    "-gW_IN=$WIn",
    "-gW_FRAC=$WFrac",
    "-gTW_W=$TwW",
    "-gOUT_REORDER=$OutReorder",
    "-gSCALING_MODE=$ScalingMode",
    "+UVM_TESTNAME=$TestName",
    '-l', $LogFile
)
if ($ExtraPlusArgs) {
    $vsimArgs += ($ExtraPlusArgs -split '\s+')
}
$vsimArgs += @('-do', 'run -all; quit -f')

& vsim @vsimArgs
if ($LASTEXITCODE) { throw "vsim failed with exit code $LASTEXITCODE" }

if (Select-String -LiteralPath $LogFile -Pattern '\[AXIS_SVA\]|\[BITEXACT\]|\[FAULT\]|\*\* (Error|Fatal)|UVM_(FATAL|ERROR)\s*:\s*[1-9]') {
    throw "UVM reported errors/assertions in $LogFile"
}
foreach ($required in @('\[PASS\] UVM .* PASSED', 'Bit-exact mismatches=0', 'UVM_ERROR\s*:\s*0\s*$', 'UVM_FATAL\s*:\s*0\s*$')) {
    if (!(Select-String -LiteralPath $LogFile -Pattern $required)) {
        throw "Missing required PASS/clean marker '$required' in $LogFile"
    }
}
Write-Host ("UVM PASSED: test={0} N={1} P={2} W_IN={3} TW_W={4} SCL={5} REO={6}" -f `
    $TestName, (1 -shl $NLog2), (1 -shl $PLog2), $WIn, $TwW, $ScalingMode, $OutReorder)
