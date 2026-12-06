Set-Location (Split-Path $PSScriptRoot)
iverilog -g2012 -s hdl_tb -o build/hdl.vvp verification/hdl_tb.sv (Get-ChildItem build/hdlcoder/fftbench/*.v).FullName
if($LASTEXITCODE){throw 'HDL Coder RTL compile failed'}
vvp build/hdl.vvp
if($LASTEXITCODE){throw 'HDL simulation failed'}
