param(
    [ValidateSet('modelsim','iverilog')]
    [string]$Simulator = 'modelsim'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build')) { New-Item -ItemType Directory -Path 'build' | Out-Null }
if (!(Test-Path 'results')) { New-Item -ItemType Directory -Path 'results' | Out-Null }

$rtl = (Get-ChildItem 'rtl/*.v').FullName
$cases = @()

# Sweep all P, TW_ARCH, and OUT_REORDER at N=128 and N=2048
foreach ($nl in 7, 11) {
    foreach ($pl in 0, 1, 2, 3) {
        foreach ($arch in 0, 1, 2) {
            foreach ($reo in 0, 1) {
                $cases += ,@($nl, $pl, $arch, $reo)
            }
        }
    }
}
# Sweep intermediate lengths N=256, 512, 1024 across P=1,2,4,8 and DSP mid-configs
foreach ($nl in 8, 9, 10) {
    foreach ($pl in 0, 1, 2, 3) {
        $cases += ,@($nl, $pl, 0, 1)
    }
    $cases += ,@($nl, 2, 1, 1)
}

$lines = @()
if ($Simulator -eq 'modelsim') {
    if (!(Get-Command vlog -ErrorAction SilentlyContinue)) {
        if (Test-Path 'C:\modeltech64_10.5\win64\vlog.exe') {
            $env:Path = "C:\modeltech64_10.5\win64;$env:Path"
        } else {
            throw "ModelSim vlog not found"
        }
    }
    $lib = 'build/msim_sweep'
    if (!(Test-Path $lib)) { vlib $lib }
    vlog -work $lib '+incdir+rtl/include' $rtl | Out-Null
    if ($LASTEXITCODE) { throw 'RTL compile failed' }
    vlog -sv -work $lib '+incdir+rtl/include' tb/sweep/sweep_tb.sv tb/sweep/frame_error_tb.sv | Out-Null
    if ($LASTEXITCODE) { throw 'sweep_tb compile failed' }
    foreach ($pl in 0,1) {
        $diag = vsim -c -lib $lib frame_error_tb "-gPL=$pl" -do 'run -all; quit -f'
        if ($LASTEXITCODE -or !($diag -match 'PASS TLAST accepted-beat diagnostic')) { throw ($diag -join "`n") }
    }

    foreach ($c in $cases) {
        $nl, $pl, $arch, $reo = $c
        $res = vsim -c -lib $lib sweep_tb "-gNL=$nl" "-gPL=$pl" "-gARCH=$arch" "-gREO=$reo" -do 'run -all; quit -f'
        if ($LASTEXITCODE) { throw ($res -join "`n") }
        $passMatch = $res | Select-String -Pattern '^#\s*(PASS .*)' | Select-Object -First 1
        if (!$passMatch -or ($res -match 'misaligned|outside valid_out|Fatal:')) {
            throw ($res -join "`n")
        }
        $passLine = $passMatch.Matches[0].Groups[1].Value.Trim()
        Write-Host $passLine
        $lines += $passLine
    }
} else {
    if (!(Get-Command iverilog -ErrorAction SilentlyContinue)) {
        if (Test-Path 'C:\iverilog\bin\iverilog.exe') {
            $env:Path = "C:\iverilog\bin;$env:Path"
        } else {
            throw "iverilog not found"
        }
    }
    foreach ($pl in 0,1) {
        iverilog -g2012 -Irtl/include -s frame_error_tb "-Pframe_error_tb.PL=$pl" -o build/frame_error.vvp tb/sweep/frame_error_tb.sv $rtl
        if ($LASTEXITCODE) { throw 'frame_error_tb compile failed' }
        $diag = vvp build/frame_error.vvp
        if ($LASTEXITCODE -or !($diag -match 'PASS TLAST accepted-beat diagnostic')) { throw ($diag -join "`n") }
    }
    foreach ($c in $cases) {
        $nl, $pl, $arch, $reo = $c
        iverilog -g2012 -Irtl/include -s sweep_tb "-Psweep_tb.NL=$nl" "-Psweep_tb.PL=$pl" "-Psweep_tb.ARCH=$arch" "-Psweep_tb.REO=$reo" `
            -o build/sweep.vvp tb/sweep/sweep_tb.sv $rtl
        if ($LASTEXITCODE) { throw "compile failed NL=$nl PL=$pl ARCH=$arch REO=$reo" }
        $res = vvp build/sweep.vvp
        if ($LASTEXITCODE -or !($res -match '^PASS') -or ($res -match 'misaligned|outside valid_out|ERROR')) {
            throw ($res -join "`n")
        }
        $passLine = ($res | Select-String -Pattern '^PASS' | Select-Object -First 1).Line
        Write-Host $passLine
        $lines += $passLine
    }
}

$lines | Set-Content results/sweep_summary.txt -Encoding ascii
Write-Host "ALL $($lines.Count) SWEEP CONFIGURATIONS PASSED"
