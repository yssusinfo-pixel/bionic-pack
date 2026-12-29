<#
  Fix-And-Test.ps1  (started by START-HERE.bat)
  Applies the setup, loads the main Qwen model, measures its real speed, and
  writes report.txt. It sends nothing anywhere.

  -BenchOnly <identifier>  only speed-test a model that is already loaded
#>
param([string]$BenchOnly)

$ErrorActionPreference = 'Continue'
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Definition
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
$report = New-Object System.Collections.Generic.List[string]
function Say($m, $c = 'White') { Write-Host $m -ForegroundColor $c }
function Note($m) { $report.Add("$m") }
function Stop-Here($m) { Say ''; Say "STOPPED: $m" 'Red'; Note "STOPPED: $m"; Save-Report; exit 1 }
function Save-Report {
  $text = $report -join "`r`n"
  [IO.File]::WriteAllText((Join-Path $Dir 'report.txt'), $text)
  $copied = $false
  try { Set-Clipboard -Value $text -ErrorAction Stop; $copied = $true } catch {}
  Say ''; Say '---------------- REPORT ----------------' 'Cyan'; Say $text; Say '----------------------------------------' 'Cyan'
  if ($copied) { Say 'The report is COPIED. Just paste it (Ctrl+V) to the person who sent you this.' 'Green' }
  else { Say 'Send report.txt (in this folder) to the person who sent you this.' 'Green' }
}
function Run-Lms { (& $lms @args 2>&1 | ForEach-Object { "$_" }) -join "`n" }

$lms = Join-Path $env:USERPROFILE '.lmstudio\bin\lms.exe'
if (-not (Test-Path $lms)) {
  $cmd = Get-Command lms -ErrorAction SilentlyContinue
  if ($cmd) { $lms = $cmd.Source } else { Stop-Here 'LM Studio Bionic was not found. Install it from https://lmstudio.ai, open it once, then run this again.' }
}
$manifest = Get-Content (Join-Path $Dir 'models.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$main = $manifest.models | Where-Object { $_.role -eq 'main-coder' } | Select-Object -First 1
$target = $main.id

if ($BenchOnly) { $target = $BenchOnly }
else {
  Say ''; Say 'STEP 1 of 4: checking the Qwen model is downloaded' 'Cyan'
  if ((Run-Lms ls) -notmatch [regex]::Escape($main.id)) {
    Say 'Not downloaded yet. Getting the models now (about 40 GB, this can take a while)...' 'Yellow'
    & (Join-Path $Dir 'Install-BionicSetup.ps1')
    if ((Run-Lms ls) -notmatch [regex]::Escape($main.id)) { Stop-Here 'The Qwen model did not download. Run this again to retry.' }
  } else { Say 'Yes, it is.' 'Green' }

  Say ''; Say 'STEP 2 of 4: applying the settings' 'Cyan'
  if (Get-Process -Name 'Bionic','LM Studio Bionic' -ErrorAction SilentlyContinue) {
    Say 'Please close Bionic now: right-click its icon near the clock and choose Quit.' 'Yellow'
    Say 'Waiting for it to close...' 'Yellow'
    while (Get-Process -Name 'Bionic','LM Studio Bionic' -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 1 }
  }
  & (Join-Path $Dir 'Install-BionicSetup.ps1') -SettingsOnly

  Say ''; Say 'STEP 3 of 4: loading Qwen (can take a few minutes)' 'Cyan'
  if ((Run-Lms ps --json) -match '"identifier"') { [void](Run-Lms unload --all) }
  & (Join-Path $Dir 'load-models.ps1')
  if ((Run-Lms ps) -notmatch [regex]::Escape($target)) {
    [void](Read-Host 'Qwen did not load. Open Bionic, wait until it has started, then press Enter here')
    & (Join-Path $Dir 'load-models.ps1')
    if ((Run-Lms ps) -notmatch [regex]::Escape($target)) { Note (Run-Lms runtime ls); Stop-Here 'Qwen could not be loaded.' }
  }
}

Say ''; Say 'STEP 4 of 4: measuring speed (up to a few minutes if it is slow)' 'Cyan'
$startedServer = $false
$st = $null; try { $st = (Run-Lms server status --json) | ConvertFrom-Json } catch {}
if (-not ($st -and $st.running)) { [void](Run-Lms server start); $startedServer = $true; Start-Sleep -Seconds 2
  try { $st = (Run-Lms server status --json) | ConvertFrom-Json } catch {} }
$port = 1235; if ($st -and $st.port) { $port = $st.port }
$url = "http://127.0.0.1:$port/api/v0/chat/completions"
function Ask($max) {
  $body = @{ model = $target; max_tokens = $max; stream = $false; temperature = 0.7
             messages = @(@{ role = 'user'; content = 'Write a long, detailed story about a lighthouse keeper.' }) } | ConvertTo-Json -Depth 5
  Invoke-RestMethod -Uri $url -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 600 -ErrorAction Stop
}
$speed = 0; $err = ''; $gpuUse = ''
try {
  [void](Ask 8)   # warm-up
  $job = $null
  if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    $job = Start-Job { Start-Sleep 2; nvidia-smi --query-gpu=name,driver_version,memory.used,memory.total,utilization.gpu --format=csv,noheader }
  }
  $sw = [Diagnostics.Stopwatch]::StartNew(); $r = Ask 250; $sw.Stop()
  if ($r.stats -and $r.stats.tokens_per_second) { $speed = [double]$r.stats.tokens_per_second }
  elseif ($r.usage.completion_tokens) { $speed = $r.usage.completion_tokens / $sw.Elapsed.TotalSeconds }
  if ($job) { [void](Wait-Job $job -Timeout 20); $gpuUse = (Receive-Job $job) -join '; '; Remove-Job $job -Force }
} catch { $err = $_.Exception.Message }
$ps = Run-Lms ps; $rt = Run-Lms runtime ls
if ($startedServer) { [void](Run-Lms server stop) }

if ($speed -gt 0) { Note ("SPEED: {0:N1} tokens per second" -f $speed) } else { Note "SPEED: test failed - $err" }
Note "Model: $target"
if ($gpuUse) { Note "GPU (name, driver, memory used, total, load): $gpuUse" }
else { Note ('GPU: ' + ((Get-CimInstance Win32_VideoController | ForEach-Object { $_.Name }) -join '; ')) }
Note ''; Note 'Engines:'; Note $rt.Trim(); Note ''; Note 'Loaded:'; Note $ps.Trim()
Save-Report
if ($speed -gt 0 -and -not $BenchOnly) { Say ''; Say 'Qwen is loaded. Open Bionic, start a NEW chat, and pick the Qwen4 35B Coder model.' 'Green' }
