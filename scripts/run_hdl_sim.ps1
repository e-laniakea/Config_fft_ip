$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Get-Command iverilog -ErrorAction SilentlyContinue)) {
    if (Test-Path 'C:\iverilog\bin\iverilog.exe') {
        $env:Path = "C:\iverilog\bin;$env:Path"
    } else {
        throw "iverilog not found"
    }
}

iverilog -g2012 -s hdl_tb -o build/hdl.vvp bench/matlab/hdl_tb.sv (Get-ChildItem build/hdlcoder/fftbench/*.v).FullName
if ($LASTEXITCODE) { throw 'HDL Coder RTL compile failed' }
vvp build/hdl.vvp
if ($LASTEXITCODE) { throw 'HDL Coder simulation failed' }
Write-Host "HDL Coder 5-frame simulation PASSED"
