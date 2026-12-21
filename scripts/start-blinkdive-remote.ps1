param(
    [Parameter(Mandatory = $true)]
    [string]$BoxName,
    [int]$LocalPort = 8000,
    [int]$RemotePort = 8000,
    [string]$ExePath = "",
    [string]$VisionModel = "",
    [string]$AsrModel = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ExePath)) {
    $ExePath = Join-Path $RepoRoot "dist\windows-0.2.1\release\BlinkDive\BlinkDive.exe"
}
if (-not (Test-Path $ExePath)) {
    throw "BlinkDive.exe not found at $ExePath. Run ./scripts/publish-windows.ps1 first or pass -ExePath."
}

$InstaboxCmd = (Get-Command instabox.cmd -ErrorAction SilentlyContinue)?.Source
if (-not $InstaboxCmd) {
    $candidate = Join-Path $env:APPDATA "npm\instabox.cmd"
    if (Test-Path $candidate) { $InstaboxCmd = $candidate }
    else { throw "instabox.cmd not found. Install InstaBox CLI first." }
}

Write-Host "==> Opening private encrypted tunnel 127.0.0.1:$LocalPort -> $BoxName`:$RemotePort"
$PfProc = Start-Process -FilePath $InstaboxCmd `
    -ArgumentList "port-forward", $BoxName, "${LocalPort}:${RemotePort}" `
    -PassThru -WindowStyle Hidden

$SavedEnv = @{
    BLINKDIVE_VISION_URL = $env:BLINKDIVE_VISION_URL
    BLINKDIVE_VISION_MODEL = $env:BLINKDIVE_VISION_MODEL
    BLINKDIVE_ASR_URL = $env:BLINKDIVE_ASR_URL
    BLINKDIVE_ASR_MODEL = $env:BLINKDIVE_ASR_MODEL
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        if ($PfProc.HasExited) { throw "instabox port-forward exited early ($($PfProc.ExitCode))." }
        try {
            $Health = Invoke-RestMethod -Uri "http://127.0.0.1:$LocalPort/health" -TimeoutSec 2
            if ($Health.ok) {
                $Ready = $true
                Write-Host "==> Connected to $($Health.gpu) | VLM: $($Health.vlm_model) | ASR: $($Health.asr_model)"
                break
            }
        }
        catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $Ready) { throw "Timed out waiting for remote server on 127.0.0.1:$LocalPort." }

    $env:BLINKDIVE_VISION_URL = "http://127.0.0.1:$LocalPort/v1/chat/completions"
    if (-not [string]::IsNullOrWhiteSpace($VisionModel)) {
        $env:BLINKDIVE_VISION_MODEL = $VisionModel
    }
    elseif ($Health.vlm_model) {
        $env:BLINKDIVE_VISION_MODEL = $Health.vlm_model
    }
    $env:BLINKDIVE_ASR_URL = "http://127.0.0.1:$LocalPort/v1/audio/transcriptions"
    if (-not [string]::IsNullOrWhiteSpace($AsrModel)) {
        $env:BLINKDIVE_ASR_MODEL = $AsrModel
    }
    elseif ($Health.asr_model) {
        $env:BLINKDIVE_ASR_MODEL = $Health.asr_model
    }

    if (Get-Process -Name "BlinkDive" -ErrorAction SilentlyContinue) {
        Write-Warning "Another BlinkDive instance is already running. Quit it first so the new process inherits the remote tunnel environment variables."
    }
    Write-Host "==> Launching BlinkDive (Ctrl+Alt+Space to open, Ctrl+D for voice)"
    $AppProc = Start-Process -FilePath $ExePath -WorkingDirectory (Split-Path -Parent $ExePath) -PassThru
    $AppProc.WaitForExit()
}
finally {
    foreach ($kv in $SavedEnv.GetEnumerator()) {
        if ($null -eq $kv.Value) { Remove-Item "Env:$($kv.Key)" -ErrorAction SilentlyContinue }
        else { Set-Item "Env:$($kv.Key)" $kv.Value }
    }
    if ($PfProc -and -not $PfProc.HasExited) {
        Write-Host "==> Closing tunnel"
        taskkill /T /F /PID $PfProc.Id 2>$null | Out-Null
    }
}
