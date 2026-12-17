$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build/uvm_logs')) { New-Item -ItemType Directory -Path 'build/uvm_logs' | Out-Null }

$cases = @(
    # P = 1 (R2^2 SDF) matrix
    @{ Test='fft_full_regression_test';     NL=7;  PL=0; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_backpressure_stress_test'; NL=7;  PL=0; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_fault_recovery_test';      NL=7;  PL=0; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_full_regression_test';     NL=7;  PL=0; WI=14; TW=25; SCL=0; REO=1 },
    @{ Test='fft_full_regression_test';     NL=7;  PL=0; WI=14; TW=18; SCL=1; REO=1 },
    @{ Test='fft_full_regression_test';     NL=7;  PL=0; WI=8;  TW=18; SCL=0; REO=0 },
    @{ Test='fft_full_regression_test';     NL=8;  PL=0; WI=16; TW=18; SCL=0; REO=1 },
    @{ Test='fft_full_regression_test';     NL=10; PL=0; WI=12; TW=18; SCL=1; REO=1 },
    @{ Test='fft_smoke_test';               NL=11; PL=0; WI=16; TW=25; SCL=0; REO=1 },

    # P = 2, 4, 8 (Mixed-Radix SSR) matrix
    @{ Test='fft_full_regression_test';     NL=7;  PL=1; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_backpressure_stress_test'; NL=7;  PL=2; WI=16; TW=18; SCL=1; REO=1 },
    @{ Test='fft_fault_recovery_test';      NL=7;  PL=2; WI=16; TW=18; SCL=1; REO=1 },
    @{ Test='fft_full_regression_test';     NL=8;  PL=2; WI=14; TW=18; SCL=0; REO=0 },
    @{ Test='fft_full_regression_test';     NL=9;  PL=3; WI=12; TW=18; SCL=1; REO=1 },
    @{ Test='fft_full_regression_test';     NL=11; PL=3; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_backpressure_stress_test'; NL=11; PL=3; WI=14; TW=18; SCL=0; REO=1 },
    @{ Test='fft_full_regression_test';     NL=11; PL=3; WI=14; TW=18; SCL=1; REO=1 },
    @{ Test='fft_smoke_test';               NL=11; PL=3; WI=24; TW=25; SCL=0; REO=1 }
)

$summary = @("Config_fft_ip v2-clean UVM 1.2 Matrix Summary", "=============================================")
$idx = 0
foreach ($c in $cases) {
    $idx++
    $tag = "{0:d2}_{1}_N{2}_P{3}_W{4}_TW{5}_S{6}_R{7}" -f `
        $idx, $c.Test, (1 -shl $c.NL), (1 -shl $c.PL), $c.WI, $c.TW, $c.SCL, $c.REO
    $log = "build/uvm_logs/$tag.log"
    $skip = ($idx -gt 1)
    & .\scripts\run_uvm.ps1 -TestName $c.Test -NLog2 $c.NL -PLog2 $c.PL -WIn $c.WI -TwW $c.TW `
        -ScalingMode $c.SCL -OutReorder $c.REO `
        -LogFile $log -SkipCompile:$skip
    if ($LASTEXITCODE) { throw "Regression failed on $tag" }
    $sbMatch = Select-String -LiteralPath $log -Pattern '\[SB_SUMMARY\]' | Select-Object -First 1
    $covMatch = Select-String -LiteralPath $log -Pattern 'Functional coverage' | Select-Object -First 1
    $sbText = if ($sbMatch) { $sbMatch.Line -replace '^.*\[SB_SUMMARY\]\s*', '' } else { '' }
    $covText = if ($covMatch) { $covMatch.Line -replace '^.*\[COV\]\s*', '' } else { '' }
    $summary += ("PASS | {0} | {1} | {2}" -f $tag, $sbText, $covText)
}

if (!(Test-Path 'results')) { New-Item -ItemType Directory -Path 'results' | Out-Null }
$summary | Set-Content -Path 'results/v2_uvm_summary.txt' -Encoding UTF8
Write-Host "ALL $($cases.Count) UVM REGRESSION CONFIGURATIONS PASSED!"
