<#
.SYNOPSIS
  Chạy mô phỏng APB Interconnect 1-to-N bằng Vivado Simulator (offline, Windows).

.EXAMPLES
  .\run_vivado.ps1                                  # Chạy mode "one" (ALL tests)
  .\run_vivado.ps1 -Mode one -Test WARM             # Chỉ chạy test WARM
  .\run_vivado.ps1 -Mode one -Seed 42 -Nrand 1000   # Đổi SEED và số transfer random
  .\run_vivado.ps1 -Mode sweep                      # Quét 9 cấu hình parameter
  .\run_vivado.ps1 -Mode neg                        # Chạy 10 negative elaboration tests
  .\run_vivado.ps1 -Mode one -N_SLAVES 8 -ADDR_WIDTH 16 -DATA_WIDTH 16 -MAP_MODE 0
#>
param(
  [ValidateSet("one", "sweep", "neg")]
  [string]$Mode = "one",
  [string]$Test = "ALL",
  [int]$Seed = 1,
  [int]$Nrand = 4000,
  [string[]]$Rtl = @(
    "rtl/apb_warm_rst_ctrl.sv",
    "rtl/apb_addr_decoder.sv",
    "rtl/apb_req_fanout.sv",
    "rtl/apb_default_slave.sv",
    "rtl/apb_rsp_mux.sv",
    "rtl/apb_timeout_cnt.sv",
    "rtl/apb_csr_if.sv",
    "rtl/apb_interconnect_1toN.sv"
  ),
  [string]$VivadoBin = "",

  [switch]$DebugWave,

  # Tùy biến parameter cho mode "one" (nếu không truyền sẽ dùng cấu hình mặc định số 0)
  [Nullable[int]]$N_SLAVES = $null,
  [Nullable[int]]$ADDR_WIDTH = $null,
  [Nullable[int]]$DATA_WIDTH = $null,
  [Nullable[int]]$ERR_ON_UNMAPPED = $null,
  [Nullable[int]]$GATE_UNSELECTED = $null,
  [Nullable[int]]$TIMEOUT_CYCLES = $null,
  [Nullable[int]]$CSR_EN = $null,
  [Nullable[int]]$MAP_MODE = $null,
  [Nullable[int]]$REG_SLICE = $null
)

$ErrorActionPreference = "Stop"
$TbDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $TbDir
Set-Location $RootDir

function Find-VivadoBin {
  param([string]$Hint)
  if ($Hint -and (Test-Path (Join-Path $Hint "xvlog.bat"))) { return $Hint }
  $inPath = Get-Command "xvlog.bat" -ErrorAction SilentlyContinue
  if ($inPath) { return (Split-Path -Parent $inPath.Source) }
  $found = Get-ChildItem "C:\Xilinx\Vivado\*\bin\xvlog.bat" -ErrorAction SilentlyContinue |
           Sort-Object FullName -Descending | Select-Object -First 1
  if ($found) { return (Split-Path -Parent $found.FullName) }
  throw "Khong tim thay Vivado (xvlog.bat). Hay truyen -VivadoBin 'C:\Xilinx\Vivado\2024.2\bin'."
}

$VBin = Find-VivadoBin -Hint $VivadoBin
$Xvlog = Join-Path $VBin "xvlog.bat"
$Xelab = Join-Path $VBin "xelab.bat"
$Xsim  = Join-Path $VBin "xsim.bat"

$WorkDir = Join-Path $RootDir "sim_work"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

[string[]]$TbFiles = @(
  "apb_icn_tb_pkg.sv",
  "apb_master_model.sv",
  "apb_slave_model.sv",
  "apb_icn_checker.sv",
  "tb_apb_interconnect_1toN.sv"
) | ForEach-Object { Join-Path $TbDir $_ }

[string[]]$RtlFiles = @($Rtl | ForEach-Object {
  if ([System.IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $RootDir $_ }
})

# Danh sách cấu hình giống run_sim.sh: N AW DW ERR GATE TOCYC CSR MAPMODE REG_SLICE
$Configs = @(
  @{ N=4;  AW=32; DW=32; ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=1; REG=0 },
  @{ N=4;  AW=32; DW=32; ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=1; REG=1 },
  @{ N=4;  AW=32; DW=32; ERR=0; GATE=1; TOCYC=0; CSR=1; MAP=0; REG=0 },
  @{ N=4;  AW=32; DW=32; ERR=0; GATE=1; TOCYC=0; CSR=1; MAP=0; REG=1 },
  @{ N=1;  AW=12; DW=32; ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=0; REG=0 },
  @{ N=2;  AW=12; DW=16; ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=0; REG=1 },
  @{ N=16; AW=16; DW=32; ERR=1; GATE=1; TOCYC=0; CSR=1; MAP=0; REG=0 },
  @{ N=32; AW=16; DW=32; ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=0; REG=1 },
  @{ N=32; AW=16; DW=8;  ERR=1; GATE=0; TOCYC=0; CSR=1; MAP=0; REG=0 },
  @{ N=4;  AW=16; DW=32; ERR=1; GATE=0; TOCYC=5; CSR=0; MAP=0; REG=0 },
  @{ N=4;  AW=16; DW=32; ERR=1; GATE=0; TOCYC=5; CSR=0; MAP=0; REG=1 },
  @{ N=4;  AW=16; DW=32; ERR=1; GATE=0; TOCYC=0; CSR=0; MAP=0; REG=0 }
)

function Run-OneConfig {
  param([hashtable]$Cfg, [string]$Tag)

  $snap = "sim_$Tag"
  $log  = Join-Path $WorkDir "run_$Tag.log"
  Write-Host ("=== config N={0} AW={1} DW={2} ERR={3} GATE={4} TOCYC={5} CSR={6} MAP={7} REG={8} TEST={9} SEED={10} ===" -f `
    $Cfg.N, $Cfg.AW, $Cfg.DW, $Cfg.ERR, $Cfg.GATE, $Cfg.TOCYC, $Cfg.CSR, $Cfg.MAP, $Cfg.REG, $Test, $Seed) -ForegroundColor Cyan

  Push-Location $WorkDir
  try {
    & $Xvlog -sv @RtlFiles @TbFiles *> (Join-Path $WorkDir "xvlog_$Tag.log")
    if ($LASTEXITCODE -ne 0) {
      Get-Content (Join-Path $WorkDir "xvlog_$Tag.log")
      throw "xvlog compile failed ($LASTEXITCODE)"
    }

    $dbgOpt = if ($DebugWave) { "typical" } else { "off" }
    # Chu ý: xelab.bat tach dau '=' neu khong boc bang '"KEY=VAL"'
    & $Xelab tb_apb_interconnect_1toN -s $snap -timescale 1ns/1ps --debug $dbgOpt `
      -generic_top "`"N_SLAVES=$($Cfg.N)`"" `
      -generic_top "`"ADDR_WIDTH=$($Cfg.AW)`"" `
      -generic_top "`"DATA_WIDTH=$($Cfg.DW)`"" `
      -generic_top "`"ERR_ON_UNMAPPED=$($Cfg.ERR)`"" `
      -generic_top "`"GATE_UNSELECTED=$($Cfg.GATE)`"" `
      -generic_top "`"TIMEOUT_CYCLES=$($Cfg.TOCYC)`"" `
      -generic_top "`"CSR_EN=$($Cfg.CSR)`"" `
      -generic_top "`"MAP_MODE=$($Cfg.MAP)`"" `
      -generic_top "`"REG_SLICE=$($Cfg.REG)`"" *> (Join-Path $WorkDir "xelab_$Tag.log")
    if ($LASTEXITCODE -ne 0) {
      Get-Content (Join-Path $WorkDir "xelab_$Tag.log")
      throw "xelab elaborate failed ($LASTEXITCODE)"
    }

    $wdbArgs = @()
    if ($DebugWave) { $wdbArgs = @("-wdb", (Join-Path $WorkDir "$snap.wdb")) }
    & $Xsim $snap -R @wdbArgs `
      -testplusarg "`"TEST=$Test`"" `
      -testplusarg "`"SEED=$Seed`"" `
      -testplusarg "`"NRAND=$Nrand`"" `
      -log $log | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "xsim run failed ($LASTEXITCODE)" }
  }
  finally {
    Pop-Location
  }

  $sumLine = (Select-String -Path $log -Pattern "TB SUMMARY:" | Select-Object -First 1).Line
  if ($sumLine) { Write-Host $sumLine }
  $pass = Select-String -Path $log -Pattern "TB RESULT: PASS" -Quiet
  if ($pass) {
    Write-Host "RESULT [$Tag]: PASS (log: $log)" -ForegroundColor Green
  } else {
    Write-Host "RESULT [$Tag]: FAIL (log: $log)" -ForegroundColor Red
    Select-String -Path $log -Pattern "\*\* ERROR \*\*" | Select-Object -First 10 | ForEach-Object { Write-Host ("  " + $_.Line) -ForegroundColor Yellow }
  }
  return $pass
}

function Run-Neg {
  $cases = @("NONE","N33","DW64","AW1","AW33","SIZE_NP2","SIZE_SMALL","ALIGN","OOR","OVERLAP")
  $negTb = Join-Path $TbDir "tb_apb_icn_neg_cfg.sv"
  $allOk = $true

  Push-Location $WorkDir
  try {
    foreach ($c in $cases) {
      $log = Join-Path $WorkDir "neg_$c.log"
      & $Xvlog -sv -d "NEG_$c" @RtlFiles $negTb *> $log
      $rc = $LASTEXITCODE
      if ($rc -eq 0) {
        & $Xelab tb_apb_icn_neg_cfg -s "neg_$c" -timescale 1ns/1ps *>> $log
        $rc = $LASTEXITCODE
      }
      if ($c -eq "NONE") {
        if ($rc -eq 0) {
          Write-Host "NEG_NONE (positive control): elaborates OK" -ForegroundColor Green
        } else {
          Write-Host "NEG_NONE: FAILED to elaborate -> xem $log" -ForegroundColor Red
          $allOk = $false
        }
      } else {
        if ($rc -ne 0) {
          Write-Host "NEG_${c}: rejected at elaboration OK (xem $log)" -ForegroundColor Green
        } else {
          Write-Host "NEG_${c}: ACCEPTED -> FAIL (REQ-CFG-001/002)" -ForegroundColor Red
          $allOk = $false
        }
      }
    }
  }
  finally {
    Pop-Location
  }
  return $allOk
}

switch ($Mode) {
  "one" {
    $cfg = $Configs[0].Clone()
    if ($null -ne $N_SLAVES)        { $cfg.N     = $N_SLAVES }
    if ($null -ne $ADDR_WIDTH)      { $cfg.AW    = $ADDR_WIDTH }
    if ($null -ne $DATA_WIDTH)      { $cfg.DW    = $DATA_WIDTH }
    if ($null -ne $ERR_ON_UNMAPPED) { $cfg.ERR   = $ERR_ON_UNMAPPED }
    if ($null -ne $GATE_UNSELECTED) { $cfg.GATE  = $GATE_UNSELECTED }
    if ($null -ne $TIMEOUT_CYCLES)  { $cfg.TOCYC = $TIMEOUT_CYCLES }
    if ($null -ne $CSR_EN)          { $cfg.CSR   = $CSR_EN }
    if ($null -ne $MAP_MODE)        { $cfg.MAP   = $MAP_MODE }
    if ($null -ne $REG_SLICE)       { $cfg.REG   = $REG_SLICE }
    $ok = Run-OneConfig -Cfg $cfg -Tag "one"
    if (-not $ok) { exit 1 }
  }
  "sweep" {
    $allOk = $true
    for ($i = 0; $i -lt $Configs.Count; $i++) {
      $ok = Run-OneConfig -Cfg $Configs[$i] -Tag ("cfg_{0}" -f $i)
      if (-not $ok) { $allOk = $false }
    }
    if ($allOk) { Write-Host "SWEEP: ALL PASS" -ForegroundColor Green }
    else { Write-Host "SWEEP: FAILURES" -ForegroundColor Red; exit 1 }
  }
  "neg" {
    $ok = Run-Neg
    if (-not $ok) { exit 1 }
  }
}
