$ErrorActionPreference='Stop'
Set-Location (Split-Path $PSScriptRoot)
$simroot=Split-Path (Split-Path (Get-Command vlog).Source)
$lib='build/msim'
if(!(Test-Path $lib)){vlib $lib}
vlog -work $lib '+incdir+.' (Get-ChildItem *.v).FullName
if($LASTEXITCODE){throw 'RTL compile failed'}
vlog -sv -work $lib +define+UVM_NO_DPI "+incdir+$simroot/verilog_src/uvm-1.2/src" "$simroot/verilog_src/uvm-1.2/src/uvm_pkg.sv" verification/uvm_fft.sv
if($LASTEXITCODE){throw 'UVM compile failed'}
if($env:FFT_GCC_BIN){$env:Path="$env:FFT_GCC_BIN;$env:Path"}
vsim -c -lib $lib uvm_top_fft -l build/uvm.log -do 'run -all; quit -f'
if($LASTEXITCODE -or !(Select-String -Path build/uvm.log -SimpleMatch -Pattern 'checked 384 complex bins') -or (Select-String -Path build/uvm.log -Pattern 'misaligned|outside valid_out|UVM_(FATAL|ERROR)\s*:\s*[1-9]')){throw 'UVM simulation failed'}
