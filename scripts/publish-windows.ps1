param(
    [string]$Version = "",
    [string]$OutDir = "",
    [switch]$SkipBaseline,
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

# Derive filenames from the application version, not a stale release constant.
$ProjectVersion = @(([xml](Get-Content -Raw Windows/BlinkDive/BlinkDive.csproj)).Project.PropertyGroup.Version | Where-Object { $_ })
if ($ProjectVersion.Count -ne 1 -or $ProjectVersion[0] -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $RepoRoot "dist\windows-$Version"
}
elseif (-not [System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $OutDir))
}
else {
    $OutDir = [System.IO.Path]::GetFullPath($OutDir)
}

$BaselineDir = Join-Path $OutDir "baseline"
$StageDir = Join-Path $OutDir "release\BlinkDive"
$ZipPath = Join-Path $OutDir "BlinkDive-$Version-Windows-x64.zip"
$VerifyDir = Join-Path $OutDir "verify-unzipped"
$ExtractDir = Join-Path $OutDir "extract-check"
$LogDir = Join-Path $OutDir "smoke-logs"

$RequiredNativeDlls = @(
    "wpfgfx_cor3.dll",
    "PresentationNative_cor3.dll",
    "D3DCompiler_47_cor3.dll",
    "PenImc_cor3.dll",
    "vcruntime140_cor3.dll",
    "aspnetcorev2_inprocess.dll"
)

function New-CleanEnvironment([string]$BundleExtractDir, [string]$SmokeLogDir) {
    $cleanPath = ($env:PATH -split ';' | Where-Object { $_ -and $_ -notmatch '\\dotnet(\\|$)' }) -join ';'
    return @{
        PATH = $cleanPath
        DOTNET_MULTILEVEL_LOOKUP = "0"
        DOTNET_BUNDLE_EXTRACT_BASE_DIR = $BundleExtractDir
        BLINKDIVE_LOG_DIR = $SmokeLogDir
    }
}

function Invoke-IsolatedExe([string]$ExePath, [string[]]$Arguments, [hashtable]$EnvVars, [int]$TimeoutMs = 30000) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $ExePath
    $info.WorkingDirectory = Split-Path -Parent $ExePath
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($name in @("DOTNET_ROOT", "DOTNET_ROOT_X64", "DOTNET_ROOT(x86)")) {
        $info.EnvironmentVariables.Remove($name) | Out-Null
    }
    foreach ($kv in $EnvVars.GetEnumerator()) {
        $info.EnvironmentVariables[$kv.Key] = $kv.Value
    }
    foreach ($arg in $Arguments) {
        [void]$info.ArgumentList.Add($arg)
    }
    $proc = [System.Diagnostics.Process]::Start($info)
    if ($null -eq $proc) { throw "Failed to start $ExePath" }
    $finished = $proc.WaitForExit($TimeoutMs)
    return @{
        Process = $proc
        Finished = $finished
        ExitCode = if ($finished) { $proc.ExitCode } else { $null }
        StdOut = if ($finished) { $proc.StandardOutput.ReadToEnd() } else { "" }
        StdErr = if ($finished) { $proc.StandardError.ReadToEnd() } else { "" }
    }
}

if (-not $SkipTests) {
    Write-Host "==> Running Windows LiveReplay.Tests"
    dotnet test Windows/LiveReplay.Tests -c Release
    if ($LASTEXITCODE -ne 0) { throw "LiveReplay.Tests failed ($LASTEXITCODE)" }

    Write-Host "==> Running Windows BlinkDive.Tests"
    dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
    if ($LASTEXITCODE -ne 0) { throw "BlinkDive.Tests failed ($LASTEXITCODE)" }
}

if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force $OutDir, $StageDir, $LogDir | Out-Null

if (-not $SkipBaseline) {
    Write-Host "==> Publishing non-single-file, non-trimmed self-contained win-x64 baseline"
    dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=false `
        -p:PublishTrimmed=false `
        -p:DebugType=embedded `
        -o $BaselineDir
    if ($LASTEXITCODE -ne 0) { throw "Baseline publish failed ($LASTEXITCODE)" }
    foreach ($dll in $RequiredNativeDlls) {
        if (-not (Test-Path (Join-Path $BaselineDir $dll))) {
            throw "Baseline missing required native DLL: $dll"
        }
    }
}

Write-Host "==> Publishing compressed single-file self-contained win-x64 release"
dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:EnableCompressionInSingleFile=true `
    -p:PublishTrimmed=false `
    -p:DebugType=embedded `
    -o $StageDir
if ($LASTEXITCODE -ne 0) { throw "Single-file publish failed ($LASTEXITCODE)" }

Remove-Item (Join-Path $StageDir "*.pdb") -ErrorAction SilentlyContinue
Copy-Item (Join-Path $RepoRoot "LICENSE") $StageDir
Copy-Item (Join-Path $RepoRoot "NOTICE") $StageDir
Copy-Item (Join-Path $RepoRoot "Windows\README.md") (Join-Path $StageDir "README.md")
if (Test-Path (Join-Path $RepoRoot "ThirdPartyLicenses")) {
    Copy-Item -Recurse (Join-Path $RepoRoot "ThirdPartyLicenses") (Join-Path $StageDir "ThirdPartyLicenses")
}

$Files = Get-ChildItem $StageDir -File | Select-Object -ExpandProperty Name
if (-not ($Files -contains "BlinkDive.exe")) {
    throw "Release stage missing BlinkDive.exe"
}
$StagedExe = Join-Path $StageDir "BlinkDive.exe"
Write-Host ("    BlinkDive.exe size: {0:N2} MB" -f ((Get-Item $StagedExe).Length / 1MB))

Write-Host "==> Creating release ZIP: $ZipPath"
Compress-Archive -Path (Join-Path $OutDir "release\BlinkDive") -DestinationPath $ZipPath -CompressionLevel Optimal
Write-Host ("    ZIP size: {0:N2} MB" -f ((Get-Item $ZipPath).Length / 1MB))

Write-Host "==> Unzipping release ZIP for clean verification"
Expand-Archive -Path $ZipPath -DestinationPath $VerifyDir -Force
$VerifiedExe = Join-Path $VerifyDir "BlinkDive\BlinkDive.exe"
if (-not (Test-Path $VerifiedExe)) { throw "Unzipped archive missing BlinkDive\BlinkDive.exe" }

New-Item -ItemType Directory -Force $ExtractDir | Out-Null
$SmokeReport = Join-Path $OutDir "smoke-report.json"
$EnvVars = New-CleanEnvironment -BundleExtractDir $ExtractDir -SmokeLogDir $LogDir

Write-Host "==> Running --smoke-test on unzipped BlinkDive.exe (clean env, no dotnet in PATH)"
$SmokeRun = Invoke-IsolatedExe -ExePath $VerifiedExe -Arguments @("--smoke-test=$SmokeReport") -EnvVars $EnvVars -TimeoutMs 60000
if (-not $SmokeRun.Finished) {
    $SmokeRun.Process.Kill()
    throw "Smoke test timed out"
}
if ($SmokeRun.ExitCode -ne 0) {
    throw "Smoke test failed with exit code $($SmokeRun.ExitCode). StdErr: $($SmokeRun.StdErr). Report: $(if (Test-Path $SmokeReport) { Get-Content $SmokeReport -Raw } else { '<missing>' })"
}

Write-Host "==> Verifying extracted native DLLs in $ExtractDir"
$ExtractedNames = Get-ChildItem $ExtractDir -Recurse -File | Select-Object -ExpandProperty Name
foreach ($dll in $RequiredNativeDlls) {
    if (-not ($ExtractedNames -contains $dll)) {
        throw "Single-file bundle did not extract required native DLL: $dll"
    }
}

Write-Host "==> Running black-box normal launch test (no flags, clean env)"
$MutexBusy = $false
try {
    $existing = [System.Threading.Mutex]::OpenExisting("Local\BlinkDive.Windows")
    $existing.Dispose()
    $MutexBusy = $true
}
catch [System.Threading.WaitHandleCannotBeOpenedException] {
    $MutexBusy = $false
}
if ($MutexBusy) {
    Write-Host "    Skipped staying-alive check: another BlinkDive instance already holds Local\BlinkDive.Windows."
    Write-Host "    (--smoke-test already verified WPF, native DLL loading from bundle, tray, settings, DPAPI, and MCP helpers.)"
}
else {
    $NormalExtract = Join-Path $OutDir "extract-normal"
    New-Item -ItemType Directory -Force $NormalExtract | Out-Null
    $NormalEnv = New-CleanEnvironment -BundleExtractDir $NormalExtract -SmokeLogDir $LogDir
    $NormalInfo = New-Object System.Diagnostics.ProcessStartInfo
    $NormalInfo.FileName = $VerifiedExe
    $NormalInfo.WorkingDirectory = Split-Path -Parent $VerifiedExe
    $NormalInfo.UseShellExecute = $false
    $NormalInfo.RedirectStandardOutput = $true
    $NormalInfo.RedirectStandardError = $true
    foreach ($name in @("DOTNET_ROOT", "DOTNET_ROOT_X64", "DOTNET_ROOT(x86)")) {
        $NormalInfo.EnvironmentVariables.Remove($name) | Out-Null
    }
    foreach ($kv in $NormalEnv.GetEnumerator()) {
        $NormalInfo.EnvironmentVariables[$kv.Key] = $kv.Value
    }
    $NormalProc = [System.Diagnostics.Process]::Start($NormalInfo)
    Start-Sleep -Seconds 4
    if ($NormalProc.HasExited) {
        $err = $NormalProc.StandardError.ReadToEnd()
        throw "Normal launch exited early with code $($NormalProc.ExitCode). StdErr: $err"
    }
    $NormalProc.Refresh()
    $LoadedPaths = $NormalProc.Modules | Where-Object {
        $_.ModuleName -in @("wpfgfx_cor3.dll", "PresentationNative_cor3.dll", "D3DCompiler_47_cor3.dll", "PenImc_cor3.dll")
    } | Select-Object -ExpandProperty FileName
    $NormalWsMB = [math]::Round($NormalProc.WorkingSet64 / 1MB, 1)
    $NormalProc.Kill()
    $NormalProc.WaitForExit()

    foreach ($modName in @("wpfgfx_cor3.dll", "PresentationNative_cor3.dll")) {
        $match = $LoadedPaths | Where-Object { (Split-Path -Leaf $_) -ieq $modName }
        if (-not $match) { throw "Normal launch did not load $modName" }
        if ($match -match '\\Program Files\\dotnet\\') {
            throw "Normal launch loaded $modName from system dotnet instead of bundle: $match"
        }
    }
    Write-Host "==> Normal launch verified: WorkingSet=${NormalWsMB}MB"
    Write-Host "==> Loaded WPF native modules from bundle:"
    $LoadedPaths | ForEach-Object { Write-Host "    $_" }
}

$ZipHash = (Get-FileHash $ZipPath -Algorithm SHA256).Hash
Write-Host "==> Smoke report:"
Get-Content $SmokeReport
Write-Host "==> Release ZIP ready: $ZipPath"
Write-Host "==> SHA-256: $ZipHash"
) {
    throw "Expected one valid BlinkDive project version"
}
if ([string]::IsNullOrWhiteSpace($Version)) { $Version = [string]$ProjectVersion[0] }
if ($Version -cne [string]$ProjectVersion[0]) { throw "Package version must match BlinkDive project version $($ProjectVersion[0])" }

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $RepoRoot "dist\windows-$Version"
}
elseif (-not [System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $OutDir))
}
else {
    $OutDir = [System.IO.Path]::GetFullPath($OutDir)
}

$BaselineDir = Join-Path $OutDir "baseline"
$StageDir = Join-Path $OutDir "release\BlinkDive"
$ZipPath = Join-Path $OutDir "BlinkDive-$Version-Windows-x64.zip"
$VerifyDir = Join-Path $OutDir "verify-unzipped"
$ExtractDir = Join-Path $OutDir "extract-check"
$LogDir = Join-Path $OutDir "smoke-logs"

$RequiredNativeDlls = @(
    "wpfgfx_cor3.dll",
    "PresentationNative_cor3.dll",
    "D3DCompiler_47_cor3.dll",
    "PenImc_cor3.dll",
    "vcruntime140_cor3.dll",
    "aspnetcorev2_inprocess.dll"
)

function New-CleanEnvironment([string]$BundleExtractDir, [string]$SmokeLogDir) {
    $cleanPath = ($env:PATH -split ';' | Where-Object { $_ -and $_ -notmatch '\\dotnet(\\|$)' }) -join ';'
    return @{
        PATH = $cleanPath
        DOTNET_MULTILEVEL_LOOKUP = "0"
        DOTNET_BUNDLE_EXTRACT_BASE_DIR = $BundleExtractDir
        BLINKDIVE_LOG_DIR = $SmokeLogDir
    }
}

function Invoke-IsolatedExe([string]$ExePath, [string[]]$Arguments, [hashtable]$EnvVars, [int]$TimeoutMs = 30000) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $ExePath
    $info.WorkingDirectory = Split-Path -Parent $ExePath
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($name in @("DOTNET_ROOT", "DOTNET_ROOT_X64", "DOTNET_ROOT(x86)")) {
        $info.EnvironmentVariables.Remove($name) | Out-Null
    }
    foreach ($kv in $EnvVars.GetEnumerator()) {
        $info.EnvironmentVariables[$kv.Key] = $kv.Value
    }
    foreach ($arg in $Arguments) {
        [void]$info.ArgumentList.Add($arg)
    }
    $proc = [System.Diagnostics.Process]::Start($info)
    if ($null -eq $proc) { throw "Failed to start $ExePath" }
    $finished = $proc.WaitForExit($TimeoutMs)
    return @{
        Process = $proc
        Finished = $finished
        ExitCode = if ($finished) { $proc.ExitCode } else { $null }
        StdOut = if ($finished) { $proc.StandardOutput.ReadToEnd() } else { "" }
        StdErr = if ($finished) { $proc.StandardError.ReadToEnd() } else { "" }
    }
}

if (-not $SkipTests) {
    Write-Host "==> Running Windows LiveReplay.Tests"
    dotnet test Windows/LiveReplay.Tests -c Release
    if ($LASTEXITCODE -ne 0) { throw "LiveReplay.Tests failed ($LASTEXITCODE)" }

    Write-Host "==> Running Windows BlinkDive.Tests"
    dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
    if ($LASTEXITCODE -ne 0) { throw "BlinkDive.Tests failed ($LASTEXITCODE)" }
}

if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force $OutDir, $StageDir, $LogDir | Out-Null

if (-not $SkipBaseline) {
    Write-Host "==> Publishing non-single-file, non-trimmed self-contained win-x64 baseline"
    dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=false `
        -p:PublishTrimmed=false `
        -p:DebugType=embedded `
        -o $BaselineDir
    if ($LASTEXITCODE -ne 0) { throw "Baseline publish failed ($LASTEXITCODE)" }
    foreach ($dll in $RequiredNativeDlls) {
        if (-not (Test-Path (Join-Path $BaselineDir $dll))) {
            throw "Baseline missing required native DLL: $dll"
        }
    }
}

Write-Host "==> Publishing compressed single-file self-contained win-x64 release"
dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:EnableCompressionInSingleFile=true `
    -p:PublishTrimmed=false `
    -p:DebugType=embedded `
    -o $StageDir
if ($LASTEXITCODE -ne 0) { throw "Single-file publish failed ($LASTEXITCODE)" }

Remove-Item (Join-Path $StageDir "*.pdb") -ErrorAction SilentlyContinue
Copy-Item (Join-Path $RepoRoot "LICENSE") $StageDir
Copy-Item (Join-Path $RepoRoot "NOTICE") $StageDir
Copy-Item (Join-Path $RepoRoot "Windows\README.md") (Join-Path $StageDir "README.md")
if (Test-Path (Join-Path $RepoRoot "ThirdPartyLicenses")) {
    Copy-Item -Recurse (Join-Path $RepoRoot "ThirdPartyLicenses") (Join-Path $StageDir "ThirdPartyLicenses")
}

$Files = Get-ChildItem $StageDir -File | Select-Object -ExpandProperty Name
if (-not ($Files -contains "BlinkDive.exe")) {
    throw "Release stage missing BlinkDive.exe"
}
$StagedExe = Join-Path $StageDir "BlinkDive.exe"
Write-Host ("    BlinkDive.exe size: {0:N2} MB" -f ((Get-Item $StagedExe).Length / 1MB))

Write-Host "==> Creating release ZIP: $ZipPath"
Compress-Archive -Path (Join-Path $OutDir "release\BlinkDive") -DestinationPath $ZipPath -CompressionLevel Optimal
Write-Host ("    ZIP size: {0:N2} MB" -f ((Get-Item $ZipPath).Length / 1MB))

Write-Host "==> Unzipping release ZIP for clean verification"
Expand-Archive -Path $ZipPath -DestinationPath $VerifyDir -Force
$VerifiedExe = Join-Path $VerifyDir "BlinkDive\BlinkDive.exe"
if (-not (Test-Path $VerifiedExe)) { throw "Unzipped archive missing BlinkDive\BlinkDive.exe" }

New-Item -ItemType Directory -Force $ExtractDir | Out-Null
$SmokeReport = Join-Path $OutDir "smoke-report.json"
$EnvVars = New-CleanEnvironment -BundleExtractDir $ExtractDir -SmokeLogDir $LogDir

Write-Host "==> Running --smoke-test on unzipped BlinkDive.exe (clean env, no dotnet in PATH)"
$SmokeRun = Invoke-IsolatedExe -ExePath $VerifiedExe -Arguments @("--smoke-test=$SmokeReport") -EnvVars $EnvVars -TimeoutMs 60000
if (-not $SmokeRun.Finished) {
    $SmokeRun.Process.Kill()
    throw "Smoke test timed out"
}
if ($SmokeRun.ExitCode -ne 0) {
    throw "Smoke test failed with exit code $($SmokeRun.ExitCode). StdErr: $($SmokeRun.StdErr). Report: $(if (Test-Path $SmokeReport) { Get-Content $SmokeReport -Raw } else { '<missing>' })"
}

Write-Host "==> Verifying extracted native DLLs in $ExtractDir"
$ExtractedNames = Get-ChildItem $ExtractDir -Recurse -File | Select-Object -ExpandProperty Name
foreach ($dll in $RequiredNativeDlls) {
    if (-not ($ExtractedNames -contains $dll)) {
        throw "Single-file bundle did not extract required native DLL: $dll"
    }
}

Write-Host "==> Running black-box normal launch test (no flags, clean env)"
$MutexBusy = $false
try {
    $existing = [System.Threading.Mutex]::OpenExisting("Local\BlinkDive.Windows")
    $existing.Dispose()
    $MutexBusy = $true
}
catch [System.Threading.WaitHandleCannotBeOpenedException] {
    $MutexBusy = $false
}
if ($MutexBusy) {
    Write-Host "    Skipped staying-alive check: another BlinkDive instance already holds Local\BlinkDive.Windows."
    Write-Host "    (--smoke-test already verified WPF, native DLL loading from bundle, tray, settings, DPAPI, and MCP helpers.)"
}
else {
    $NormalExtract = Join-Path $OutDir "extract-normal"
    New-Item -ItemType Directory -Force $NormalExtract | Out-Null
    $NormalEnv = New-CleanEnvironment -BundleExtractDir $NormalExtract -SmokeLogDir $LogDir
    $NormalInfo = New-Object System.Diagnostics.ProcessStartInfo
    $NormalInfo.FileName = $VerifiedExe
    $NormalInfo.WorkingDirectory = Split-Path -Parent $VerifiedExe
    $NormalInfo.UseShellExecute = $false
    $NormalInfo.RedirectStandardOutput = $true
    $NormalInfo.RedirectStandardError = $true
    foreach ($name in @("DOTNET_ROOT", "DOTNET_ROOT_X64", "DOTNET_ROOT(x86)")) {
        $NormalInfo.EnvironmentVariables.Remove($name) | Out-Null
    }
    foreach ($kv in $NormalEnv.GetEnumerator()) {
        $NormalInfo.EnvironmentVariables[$kv.Key] = $kv.Value
    }
    $NormalProc = [System.Diagnostics.Process]::Start($NormalInfo)
    Start-Sleep -Seconds 4
    if ($NormalProc.HasExited) {
        $err = $NormalProc.StandardError.ReadToEnd()
        throw "Normal launch exited early with code $($NormalProc.ExitCode). StdErr: $err"
    }
    $NormalProc.Refresh()
    $LoadedPaths = $NormalProc.Modules | Where-Object {
        $_.ModuleName -in @("wpfgfx_cor3.dll", "PresentationNative_cor3.dll", "D3DCompiler_47_cor3.dll", "PenImc_cor3.dll")
    } | Select-Object -ExpandProperty FileName
    $NormalWsMB = [math]::Round($NormalProc.WorkingSet64 / 1MB, 1)
    $NormalProc.Kill()
    $NormalProc.WaitForExit()

    foreach ($modName in @("wpfgfx_cor3.dll", "PresentationNative_cor3.dll")) {
        $match = $LoadedPaths | Where-Object { (Split-Path -Leaf $_) -ieq $modName }
        if (-not $match) { throw "Normal launch did not load $modName" }
        if ($match -match '\\Program Files\\dotnet\\') {
            throw "Normal launch loaded $modName from system dotnet instead of bundle: $match"
        }
    }
    Write-Host "==> Normal launch verified: WorkingSet=${NormalWsMB}MB"
    Write-Host "==> Loaded WPF native modules from bundle:"
    $LoadedPaths | ForEach-Object { Write-Host "    $_" }
}

$ZipHash = (Get-FileHash $ZipPath -Algorithm SHA256).Hash
Write-Host "==> Smoke report:"
Get-Content $SmokeReport
Write-Host "==> Release ZIP ready: $ZipPath"
Write-Host "==> SHA-256: $ZipHash"
