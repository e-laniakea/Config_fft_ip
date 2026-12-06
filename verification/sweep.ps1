Set-Location (Split-Path $PSScriptRoot)
$lines=foreach($nl in 7,11){foreach($pl in 0,1,2,3){foreach($arch in 0,1){foreach($inv in 0,1){
iverilog -g2012 -I. -s sweep_tb "-Psweep_tb.NL=$nl" "-Psweep_tb.PL=$pl" "-Psweep_tb.ARCH=$arch" "-Psweep_tb.INV=$inv" -o build/sweep.vvp verification/sweep_tb.sv (Get-ChildItem *.v).FullName
if($LASTEXITCODE){throw 'compile failed'}
$res=vvp build/sweep.vvp
if($LASTEXITCODE -or !($res -match '^PASS') -or ($res -match 'misaligned|outside valid_out')){throw ($res -join "`n")}
$res -match '^PASS'
}}}}
$lines | Set-Content results/sweep.txt -Encoding ascii
