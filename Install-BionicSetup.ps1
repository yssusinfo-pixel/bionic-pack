<#
  Install-BionicSetup.ps1
  ------------------------
  Reproduces the "Bionic local-agent" setup: downloads the same models from
  Hugging Face, applies the same Bionic agent/tool settings, and picks GPU
  offload + context length to fit THIS machine's hardware (scaled from the
  reference rig: RX 6700 XT 12 GB VRAM + 32 GB RAM, Vulkan runtime).

  Safe to re-run (idempotent). Backs up any settings it touches.

  Usage (from a normal PowerShell window, in this folder):
      .\Install-BionicSetup.ps1                 # core models + settings
      .\Install-BionicSetup.ps1 -IncludeOptional # also pull the optional extras
      .\Install-BionicSetup.ps1 -SkipDownload    # settings only, no downloads
      .\Install-BionicSetup.ps1 -SettingsOnly    # alias for -SkipDownload
      .\Install-BionicSetup.ps1 -DryRun          # show what it would do

  Prereqs: LM Studio Bionic installed at least once, and the 'lms' CLI
  present (bundled at %USERPROFILE%\.lmstudio\bin\lms.exe, or on PATH).
#>

[CmdletBinding()]
param(
  [switch]$IncludeOptional,
  [switch]$SkipDownload,
  [switch]$SettingsOnly,
  [switch]$DryRun,
  [double]$GpuHeadroomGB = 3.5
)

$ErrorActionPreference = 'Stop'
if ($SettingsOnly) { $SkipDownload = $true }

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$Home_     = $env:USERPROFILE
$LmHome    = Join-Path $Home_ '.lmstudio'
$BionicDir = Join-Path $LmHome 'apps\bionic'

function Say($msg, $color = 'Gray') { Write-Host $msg -ForegroundColor $color }
function Step($msg) { Write-Host ''; Write-Host "==> $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[warn] $msg" -ForegroundColor Yellow }
function Die($msg)  { Write-Host "[error] $msg" -ForegroundColor Red; exit 1 }

# --- Locate the lms CLI --------------------------------------------------
function Find-Lms {
  $candidate = Join-Path $env:USERPROFILE '.lmstudio\bin\lms.exe'
  if (Test-Path $candidate) { return $candidate }
  $cmd = Get-Command lms -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

# --- Hardware detection --------------------------------------------------
function Get-VramBytes {
  # Win32_VideoController.AdapterRAM caps at 4 GB for large cards, so read the
  # driver's reported qwMemorySize from the display-adapter class registry keys.
  $classGuid = '{4d36e968-e325-11ce-bfc1-08002be10318}'
  $root = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$classGuid"
  $max = 0L
  try {
    $subkeys = Get-ChildItem $root -ErrorAction SilentlyContinue
    foreach ($k in $subkeys) {
      $p = Get-ItemProperty $k.PSPath -Name 'HardwareInformation.qwMemorySize' -ErrorAction SilentlyContinue
      if ($p) {
        $v = [int64]$p.'HardwareInformation.qwMemorySize'
        if ($v -gt $max) { $max = $v }
      }
    }
  } catch {}
  return $max
}

function Get-GpuName {
  try {
    $all = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
         Where-Object { $_.Name -notmatch 'Microsoft Basic|Remote|Meta' })
    # A PC can have an AMD/Intel iGPU plus an NVIDIA card: prefer the NVIDIA one
    $g = $all | Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX' } | Select-Object -First 1
    if (-not $g) { $g = $all | Select-Object -First 1 }
    if ($g) { return $g.Name }
  } catch {}
  return 'unknown GPU'
}

# --- Settings JSON helpers (PS 5.1-safe deep-ish merge for our keys) -----
function Read-JsonFile($path) {
  if (-not (Test-Path $path)) { return $null }
  $raw = Get-Content $path -Raw -Encoding UTF8
  if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
  return $raw | ConvertFrom-Json
}

function Backup-Once($path) {
  if (Test-Path $path) {
    $bak = "$path.bak-bionicpack"
    if (-not (Test-Path $bak)) { Copy-Item $path $bak -Force }
  }
}

function Save-Json($obj, $path) {
  $json = $obj | ConvertTo-Json -Depth 40
  # ConvertTo-Json escapes non-ASCII; fine for these settings.
  [IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Ensure-Prop($obj, $name, $value) {
  if ($null -eq $obj) { return }
  if ($obj.PSObject.Properties.Name -contains $name) { $obj.$name = $value }
  else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
}

# =========================================================================
Write-Host ''
Write-Host '  Bionic local-agent setup installer' -ForegroundColor Green
Write-Host '  -----------------------------------' -ForegroundColor Green

$lms = Find-Lms
if (-not $lms) {
  Warn 'Could not find the ''lms'' CLI.'
  Say  'Install LM Studio Bionic from https://lmstudio.ai, open it once, then re-run this script.'
  Say  'If it is installed, run its CLI bootstrap:  & "$env:USERPROFILE\.lmstudio\bin\lms.exe" bootstrap'
  if (-not $DryRun) { Die 'lms not found.' }
} else {
  Say "lms CLI: $lms"
}

if (-not (Test-Path $BionicDir)) {
  Warn "Bionic app folder not found at $BionicDir"
  Say  'Open LM Studio Bionic at least once so it creates its config, then re-run.'
  if (-not $DryRun -and -not $SkipDownload) { } # downloads can still proceed
}

# --- Detect hardware -----------------------------------------------------
Step 'Detecting hardware'
$vramBytes = Get-VramBytes
$vramGB = [math]::Round($vramBytes / 1GB, 1)
$ramBytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
$ramGB = [math]::Round($ramBytes / 1GB, 1)
$gpuName = Get-GpuName
if ($vramGB -le 0) { Warn 'Could not read VRAM from the registry; assuming 8 GB. Override by editing $vramGB logic if wrong.'; $vramGB = 8.0 }

Say ("GPU : {0}" -f $gpuName)
Say ("VRAM: {0} GB" -f $vramGB)
Say ("RAM : {0} GB" -f $ramGB)
$combined = $vramGB + $ramGB
Say ("Combined memory ceiling: ~{0} GB" -f ([math]::Round($combined,1)))

# --- Choose context length by RAM (mirrors the reference 128K @ 32 GB) ---
function Choose-Context($ram) {
  if ($ram -ge 28) { return 131072 }
  if ($ram -ge 20) { return 65536 }
  if ($ram -ge 14) { return 32768 }
  return 16384
}
$context = Choose-Context $ramGB
# The whole model fits in VRAM on big cards, so system RAM is not the limit there
if ($vramGB -ge 26) { $context = 131072 }

# --- Choose GPU offload for the main model from VRAM ---------------------
$mainModelGB = 31.5
# GPU memory needed for full offload, from 'lms load --estimate-only':
# 19.8 GiB at 8K context up to 22.15 GiB at 128K. (Smaller than the file:
# part of this model stays in system RAM even at full offload.)
$fullGpuGB = 19.6 + 2.55 * ($context / 131072)
$ratio = ($vramGB - $GpuHeadroomGB) / $fullGpuGB
if ($ratio -ge 1) { $offload = 'max' }
else { $offload = [math]::Round([math]::Max(0.0, $ratio), 2).ToString([Globalization.CultureInfo]::InvariantCulture) }

Step 'Chosen load parameters (main coder model)'
Say ("  context length : {0} tokens" -f $context)
Say ("  gpu offload    : {0}  (0=CPU only, max=full GPU)" -f $offload)
Say ("  parallel       : 1")
if ($combined -lt ($mainModelGB + 5)) {
  Warn ("This machine's combined memory (~{0} GB) is tight for the 31.5 GB main model." -f ([math]::Round($combined,1)))
  Warn 'Expect it to be slow. The optional 9B model (-IncludeOptional) is a lighter choice.'
}

# --- Download models -----------------------------------------------------
$manifest = Read-JsonFile (Join-Path $ScriptDir 'models.json')
if (-not $manifest) { Die 'models.json not found next to this script.' }

$toGet = @()
foreach ($m in $manifest.models) {
  if ($m.tier -eq 'core' -or ($IncludeOptional -and $m.tier -eq 'optional')) { $toGet += $m }
}

if ($SkipDownload) {
  Step 'Skipping model downloads (-SkipDownload / -SettingsOnly)'
} else {
  Step ("Downloading {0} model(s) via lms get (one at a time)" -f $toGet.Count)
  Warn 'Large downloads (~40 GB for core, ~87 GB with optional). Concurrent pulls are avoided on purpose.'
  foreach ($m in $toGet) {
    $arg = "$($m.hfRepo)@$($m.variant)"
    Say ("  - {0}  [{1}, ~{2} GB]" -f $m.id, $m.role, $m.sizeGB) 'White'
    if ($DryRun) { Say ("      would run: lms get $arg -y") ; continue }
    & $lms get $arg -y
    if ($LASTEXITCODE -ne 0) { Warn "lms get failed for $arg (exit $LASTEXITCODE). Continuing." }
  }
}

# --- Apply Bionic settings ----------------------------------------------
$vision = $manifest.models | Where-Object { $_.role -eq 'vision-subagent' } | Select-Object -First 1

if (Test-Path $BionicDir) {
  Step 'Applying Bionic settings'

  # Refuse to patch while Bionic is running (it overwrites on exit).
  $bionicProc = Get-Process -Name 'LM Studio Bionic','Bionic' -ErrorAction SilentlyContinue
  if ($bionicProc -and -not $DryRun) {
    Warn 'LM Studio Bionic appears to be RUNNING.'
    Warn 'Close it fully, then re-run with -SettingsOnly to apply settings (it overwrites config on exit).'
  } else {
    $pub = Join-Path $BionicDir 'settings.json'
    $int = Join-Path $BionicDir '.internal\settings.json'
    $http = Join-Path $BionicDir '.internal\http-server-config.json'

    # Public settings.json: default context + relaxed-ish guardrails + bundled LLM
    $pubObj = Read-JsonFile $pub
    if ($pubObj) {
      if ($DryRun) {
        Say "  [dry-run] would set defaultContextLength=$context, autoLoadBundledLLM=true in settings.json"
      } else {
        Backup-Once $pub
        Ensure-Prop $pubObj 'defaultContextLength' ([pscustomobject]@{ type = 'custom'; value = $context })
        Ensure-Prop $pubObj 'autoLoadBundledLLM' $true
        if ($pubObj.PSObject.Properties.Name -contains 'modelLoadingGuardrails') {
          Ensure-Prop $pubObj.modelLoadingGuardrails 'mode' 'high'
        }
        Save-Json $pubObj $pub
        Say '  settings.json updated (context, guardrails, bundled LLM).'
      }
    } else { Warn "Could not read $pub (open Bionic once?)." }

    # Internal settings.json: autofit context, relaxed guardrails, agent/tool config, vision subagent
    $intObj = Read-JsonFile $int
    if ($intObj) {
      if ($DryRun) {
        Say "  [dry-run] would set autoFitMinContextLength=$context, guardrails=relaxed, vision subagent, agent tool flags"
      } else {
        Backup-Once $int
        if ($intObj.PSObject.Properties.Name -contains 'localModels') {
          Ensure-Prop $intObj.localModels 'autoFitMinContextLength' $context
          if ($intObj.localModels.PSObject.Properties.Name -contains 'modelLoadingGuardrails') {
            Ensure-Prop $intObj.localModels.modelLoadingGuardrails 'mode' 'relaxed'
          }
        }
        if ($intObj.PSObject.Properties.Name -contains 'agent') {
          Ensure-Prop $intObj.agent 'sessionAccess' 'operate'
          Ensure-Prop $intObj.agent 'webSearchEnabled' $true
          Ensure-Prop $intObj.agent 'explorationSubagentEnabled' $true
          Ensure-Prop $intObj.agent 'widgetsEnabled' $true
          Ensure-Prop $intObj.agent 'widgetFollowUpActionsEnabled' $true
          if ($vision) {
            $spec = [pscustomobject]@{ type = 'indexed'; indexedModelIdentifier = $vision.indexedId }
            Ensure-Prop $intObj.agent 'visionSubagentModelSpecifier' $spec
          }
        }
        # New chats start on the main Qwen model
        $main = $manifest.models | Where-Object { $_.role -eq 'main-coder' } | Select-Object -First 1
        if ($main -and ($intObj.PSObject.Properties.Name -contains 'sessions')) {
          Ensure-Prop $intObj.sessions 'lastSelectedModelSpecifier' ([pscustomobject]@{ type = 'indexed'; indexedModelIdentifier = $main.indexedId })
        }
        Save-Json $intObj $int
        Say '  .internal\settings.json updated (autofit, guardrails, agent tools, vision subagent, Qwen as starting model).'
      }
    } else { Warn "Could not read $int (open Bionic once?)." }

    # Optional: local server port 1235 to match the reference setup.
    $httpObj = Read-JsonFile $http
    if ($httpObj -and -not $DryRun) {
      Backup-Once $http
      Ensure-Prop $httpObj 'port' 1235
      Save-Json $httpObj $http
      Say '  http-server-config.json: local server port set to 1235.'
    }
  }
} else {
  Step 'Skipping Bionic settings (app folder not present yet)'
}

# (After the settings step: lms may start Bionic, which blocks settings edits.)
# --- NVIDIA: make sure a current CUDA engine is installed and selected ----
if ($gpuName -match 'NVIDIA|GeForce|RTX') {
  Step 'NVIDIA GPU: checking the CUDA engine'
  $cudaEngine = 'llama.cpp-win-x86_64-nvidia-cuda12-avx2'
  if ($DryRun) { Say "  [dry-run] would install and select $cudaEngine unless CUDA 12/13 is already selected" }
  else {
    $check = [string][char]0x2713
    try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
    function Test-CudaSelected {
      [bool](& $lms runtime ls | Where-Object { $_ -match 'llama\.cpp.*cuda1[23]' -and $_.Contains($check) })
    }
    if (Test-CudaSelected) { Say '  A CUDA 12/13 engine is already selected.' }
    else {
      if (-not (& $lms runtime ls | Select-String -SimpleMatch $cudaEngine)) { & $lms runtime get $cudaEngine -y }
      & $lms runtime select $cudaEngine --latest
      if (Test-CudaSelected) { Say '  CUDA 12 engine selected.' }
      else { Warn 'CUDA 12 is NOT selected, so models may run slowly. In Bionic, pick the CUDA 12 llama.cpp engine in the runtime settings.' }
    }
  }
}

# --- Done ----------------------------------------------------------------
Step 'Done'
Say  'Next steps:' 'White'
Say  '  1. (Re)open LM Studio Bionic.'
Say  '  2. In a chat, pick the main model and confirm context shows your chosen size.'
Say  ("  3. Or load it from the CLI with the tuned params:")
Say  ("       `"$lms`" load qwen4-35b-a3b-coder-uncensored-abliterated-i1 -c $context --parallel 1 --gpu $offload") 'White'
Say  '     (load-models.ps1 in this folder does this for you, re-detecting hardware.)'
Write-Host ''
