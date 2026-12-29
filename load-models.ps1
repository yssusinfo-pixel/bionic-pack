<#
  load-models.ps1
  ---------------
  Loads the main coder model (or another from models.json) via the lms CLI
  with context length + GPU offload chosen for THIS machine, mirroring the
  reference tuning. Run AFTER Install-BionicSetup.ps1 has fetched the models.

  Usage:
      .\load-models.ps1                 # load the main-coder model
      .\load-models.ps1 -Id ornith-1.5-9b-obliterated
      .\load-models.ps1 -GpuHeadroomGB 2.5   # push more layers onto the GPU

  Note: don't CLI-load a big model while you have an active Bionic chat using a
  different model - two ~30 GB models at once will thrash. Switch models inside
  Bionic's session picker instead.
#>

[CmdletBinding()]
param(
  [string]$Role = 'main-coder',
  [string]$Id,
  [double]$GpuHeadroomGB = 3.5,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition

function Find-Lms {
  $c = Join-Path $env:USERPROFILE '.lmstudio\bin\lms.exe'
  if (Test-Path $c) { return $c }
  $cmd = Get-Command lms -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}
$lms = Find-Lms
if (-not $lms) { Write-Host 'lms CLI not found. Run Install-BionicSetup.ps1 first.' -ForegroundColor Red; exit 1 }

$manifest = Get-Content (Join-Path $ScriptDir 'models.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if ($Id) { $model = $manifest.models | Where-Object { $_.id -eq $Id } | Select-Object -First 1 }
else     { $model = $manifest.models | Where-Object { $_.role -eq $Role } | Select-Object -First 1 }
if (-not $model) { Write-Host "No model matched (Role=$Role Id=$Id)." -ForegroundColor Red; exit 1 }

# Hardware (VRAM from registry to avoid the 4 GB AdapterRAM cap).
$root = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
$vramBytes = 0L
try {
  foreach ($k in (Get-ChildItem $root -ErrorAction SilentlyContinue)) {
    $p = Get-ItemProperty $k.PSPath -Name 'HardwareInformation.qwMemorySize' -ErrorAction SilentlyContinue
    if ($p) { $v = [int64]$p.'HardwareInformation.qwMemorySize'; if ($v -gt $vramBytes) { $vramBytes = $v } }
  }
} catch {}
$vramGB = [math]::Round($vramBytes / 1GB, 1)
if ($vramGB -le 0) { $vramGB = 8.0 }
$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)

if ($ramGB -ge 28) { $context = 131072 }
elseif ($ramGB -ge 20) { $context = 65536 }
elseif ($ramGB -ge 14) { $context = 32768 }
else { $context = 16384 }
if ($vramGB -ge 26) { $context = 131072 }

# Ask lms how much GPU memory full offload needs; fall back to the file size.
$fullGpuGB = [double]$model.sizeGB
# lms prints the estimate on stderr, which PS 5.1 treats as an error under 'Stop'.
$ErrorActionPreference = 'Continue'
$est = (& $lms load $model.id -c $context --parallel 1 --gpu max --estimate-only -y 2>&1 | ForEach-Object { "$_" }) -join "`n"
$ErrorActionPreference = 'Stop'
if ($est -match 'Estimated GPU Memory:\s+([\d.]+)\s+GiB') {
  $fullGpuGB = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
}
$ratio = ($vramGB - $GpuHeadroomGB) / $fullGpuGB
if ($ratio -ge 1) { $offload = 'max' }
else { $offload = [math]::Round([math]::Max(0.0, $ratio), 2).ToString([Globalization.CultureInfo]::InvariantCulture) }

Write-Host ("Loading {0} ({1})" -f $model.id, $model.role) -ForegroundColor Cyan
Write-Host ("  context={0}  gpu={1}  parallel=1  (VRAM {2} GB / RAM {3} GB)" -f $context, $offload, $vramGB, $ramGB)

if ($DryRun) { Write-Host '  (dry run: not loading)'; exit 0 }
& $lms load $model.id -c $context --parallel 1 --gpu $offload --identifier $model.id
exit $LASTEXITCODE
