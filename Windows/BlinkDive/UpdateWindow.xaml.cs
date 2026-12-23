using System.Text;
using System.Windows.Input;

namespace BlinkDive;

public partial class UpdateWindow : Window
{
    private readonly ReleaseInfo release;
    private readonly SemVer currentVersion;
    private readonly int lang;
    private readonly Action<string> onSkipVersion;
    private readonly Action onQuitForInstall;
    private CancellationTokenSource? downloadCts;
    private bool installing;

    internal UpdateWindow(
        ReleaseInfo release,
        SemVer currentVersion,
        int lang,
        Action<string> onSkipVersion,
        Action onQuitForInstall)
    {
        this.release = release;
        this.currentVersion = currentVersion;
        this.lang = lang;
        this.onSkipVersion = onSkipVersion;
        this.onQuitForInstall = onQuitForInstall;

        InitializeComponent();
        ApplyLocalizationAndData();
    }

    private void ApplyLocalizationAndData()
    {
        Title = AppUiLocale.T(lang, "BlinkDive Update", "BlinkDive 更新", "BlinkDive 更新");
        BadgeText.Text = AppUiLocale.T(lang, "SOFTWARE UPDATE", "軟體更新", "软件更新");
        TitleText.Text = AppUiLocale.T(lang, "A new version is available", "發現新版本", "发现新版本");
        VersionLine.Text = $"v{currentVersion}  →  {release.TagName}";
        NotesText.Text = string.IsNullOrWhiteSpace(release.Notes)
            ? AppUiLocale.T(lang, "Stability fixes and experience improvements.", "穩定性修正與體驗改進。", "稳定性修复与体验改进。")
            : release.Notes;

        AssetMeta.Text = release.PlatformAsset != null
            ? $"{release.PlatformAsset.Name}  ·  {UpdateChecker.FormatBytes(release.PlatformAsset.SizeBytes)}"
            : AppUiLocale.T(lang, "Manual download on GitHub", "需前往 GitHub 手動下載", "需前往 GitHub 手动下载");

        VerifyMeta.Text = release.ChecksumAsset != null
            ? AppUiLocale.T(lang, "SHA-256 verified", "SHA-256 校驗", "SHA-256 校验")
            : AppUiLocale.T(lang, "HTTPS GitHub Release", "HTTPS GitHub 發布", "HTTPS GitHub 发布");

        SkipBtn.Content = AppUiLocale.T(lang, "Skip this version", "略過此版本", "跳过此版本");
        LaterBtn.Content = AppUiLocale.T(lang, "Later", "稍後再說", "稍后再说");
        OpenBrowserBtn.Content = AppUiLocale.T(lang, "Open release page", "開啟發布頁面", "打开发布页面");
        InstallBtn.Content = release.PlatformAsset != null
            ? AppUiLocale.T(lang, "Update & restart", "立即更新並重啟", "立即更新并重启")
            : AppUiLocale.T(lang, "Open GitHub", "前往 GitHub", "前往 GitHub");
    }

    private void HeaderDrag(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left)
        {
            try { DragMove(); }
            catch (InvalidOperationException) { }
        }
    }

    private void SkipClicked(object sender, RoutedEventArgs e)
    {
        if (installing) return;
        onSkipVersion(release.TagName);
        Close();
    }

    private void LaterClicked(object sender, RoutedEventArgs e)
    {
        downloadCts?.Cancel();
        Close();
    }

    private void OpenReleaseClicked(object sender, RoutedEventArgs e)
    {
        if (UpdateChecker.IsAllowedDownloadUrl(release.HtmlUrl))
        {
            try { Process.Start(new ProcessStartInfo(release.HtmlUrl) { UseShellExecute = true }); }
            catch (Exception) { }
        }
    }

    private async void InstallClicked(object sender, RoutedEventArgs e)
    {
        if (installing)
        {
            downloadCts?.Cancel();
            return;
        }
        if (release.PlatformAsset == null)
        {
            OpenReleaseClicked(sender, e);
            Close();
            return;
        }

        installing = true;
        var cts = new CancellationTokenSource();
        downloadCts = cts;
        SkipBtn.Visibility = Visibility.Collapsed;
        LaterBtn.Visibility = Visibility.Collapsed;
        OpenBrowserBtn.Visibility = Visibility.Collapsed;
        ErrorText.Visibility = Visibility.Collapsed;
        ProgressPanel.Visibility = Visibility.Visible;
        InstallBtn.Content = AppUiLocale.T(lang, "Cancel", "取消", "取消");

        string workDir = Path.Combine(Path.GetTempPath(), $"BlinkDiveUpdate-{Guid.NewGuid():N}");
        string safeAssetName = Path.GetFileName(release.PlatformAsset.Name);
        if (string.IsNullOrWhiteSpace(safeAssetName))
            safeAssetName = "BlinkDive-update.zip";
        string zipPath = Path.Combine(workDir, safeAssetName);
        string extractDir = Path.Combine(workDir, "extracted");

        try
        {
            Directory.CreateDirectory(workDir);
            double barWidth = Math.Max(120, ActualWidth - 80);

            // 1. Download archive
            ProgressStatus.Text = AppUiLocale.T(lang, "Downloading update…", "正在下載更新…", "正在下载更新…");
            var progress = new Progress<(long BytesRead, long TotalBytes)>(p =>
            {
                if (p.TotalBytes > 0)
                {
                    double ratio = Math.Clamp((double)p.BytesRead / p.TotalBytes, 0, 1);
                    ProgressFill.Width = barWidth * ratio;
                    ProgressPercent.Text = $"{(int)(ratio * 100)}%  ({UpdateChecker.FormatBytes(p.BytesRead)} / {UpdateChecker.FormatBytes(p.TotalBytes)})";
                }
                else
                {
                    ProgressPercent.Text = UpdateChecker.FormatBytes(p.BytesRead);
                }
            });
            await UpdateChecker.DownloadFileAsync(release.PlatformAsset.DownloadUrl, zipPath, progress, cts.Token);

            // 2. Verify SHA-256 against the required SHA256SUMS asset
            if (release.ChecksumAsset == null)
                throw new InvalidDataException(AppUiLocale.T(
                    lang,
                    "This release has no SHA256SUMS file. Update cancelled for your safety.",
                    "此版本缺少 SHA256SUMS 校驗檔，已取消安裝以確保安全。",
                    "此版本缺少 SHA256SUMS 校验文件，已取消安装以确保安全。"));
            ProgressStatus.Text = AppUiLocale.T(lang, "Verifying integrity (SHA-256)…", "正在驗證完整性（SHA-256）…", "正在验证完整性（SHA-256）…");
            string sumsPath = Path.Combine(workDir, "SHA256SUMS");
            await UpdateChecker.DownloadFileAsync(release.ChecksumAsset.DownloadUrl, sumsPath, null, cts.Token);
            var sums = UpdateChecker.ParseSha256Sums(await File.ReadAllTextAsync(sumsPath, cts.Token));
            string assetName = Path.GetFileName(release.PlatformAsset.Name);
            if (!sums.TryGetValue(assetName, out string? expected))
                throw new InvalidDataException(AppUiLocale.T(
                    lang,
                    "SHA256SUMS does not list the update file. Update cancelled for your safety.",
                    "SHA256SUMS 中沒有此更新檔的記錄，已取消安裝以確保安全。",
                    "SHA256SUMS 中没有此更新文件的记录，已取消安装以确保安全。"));
            string actual = UpdateChecker.ComputeSha256Hex(zipPath);
            if (!string.Equals(expected, actual, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException(AppUiLocale.T(
                    lang,
                    "Checksum mismatch. Download cancelled for your safety.",
                    "SHA-256 校驗不符，已取消安裝以確保安全。",
                    "SHA-256 校验不符，已取消安装以确保安全。"));

            // 3. Extract safely with zip-slip protection
            ProgressStatus.Text = AppUiLocale.T(lang, "Extracting package…", "正在解壓縮更新…", "正在解压更新…");
            ProgressFill.Width = barWidth;
            UpdateChecker.ExtractZipSafely(zipPath, extractDir);

            string? newExe = Directory.EnumerateFiles(extractDir, "BlinkDive.exe", SearchOption.AllDirectories).FirstOrDefault();
            if (newExe == null)
                throw new InvalidDataException(AppUiLocale.T(
                    lang,
                    "Update package did not contain BlinkDive.exe.",
                    "更新壓縮檔中找不到 BlinkDive.exe。",
                    "更新压缩包中找不到 BlinkDive.exe。"));

            string sourceDir = Path.GetDirectoryName(newExe)!;
            string? currentExe = Environment.ProcessPath;
            if (string.IsNullOrWhiteSpace(currentExe) || !File.Exists(currentExe))
                throw new InvalidOperationException("Cannot determine current executable path.");
            string installDir = Path.GetDirectoryName(currentExe)!;

            // 4. Write detached PowerShell swap helper and relaunch after this process exits
            ProgressStatus.Text = AppUiLocale.T(lang, "Installing & restarting…", "正在安裝並重新啟動…", "正在安装并重启…");
            string scriptPath = Path.Combine(workDir, "apply-update.ps1");
            string psScript = BuildApplyScript(Environment.ProcessId, sourceDir, installDir, currentExe, workDir);
            await File.WriteAllTextAsync(scriptPath, psScript, new UTF8Encoding(false), cts.Token);

            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{scriptPath}\"",
                UseShellExecute = false,
                CreateNoWindow = true
            };
            // If install dir requires elevation (e.g. Program Files), trigger UAC cleanly.
            if (!CanWriteDirectory(installDir))
            {
                psi.UseShellExecute = true;
                psi.Verb = "runas";
                psi.WindowStyle = ProcessWindowStyle.Hidden;
            }
            Process.Start(psi);

            onQuitForInstall();
        }
        catch (OperationCanceledException)
        {
            CleanupDir(workDir);
            ResetAfterFailure(AppUiLocale.T(lang, "Update cancelled.", "已取消更新。", "已取消更新。"));
        }
        catch (Exception err)
        {
            CleanupDir(workDir);
            ResetAfterFailure(err.Message);
        }
    }

    private void ResetAfterFailure(string message)
    {
        installing = false;
        downloadCts?.Dispose();
        downloadCts = null;
        ProgressPanel.Visibility = Visibility.Collapsed;
        ErrorText.Text = message;
        ErrorText.Visibility = Visibility.Visible;
        SkipBtn.Visibility = Visibility.Visible;
        LaterBtn.Visibility = Visibility.Visible;
        OpenBrowserBtn.Visibility = Visibility.Visible;
        InstallBtn.Content = AppUiLocale.T(lang, "Retry", "重試", "重试");
    }

    private static bool CanWriteDirectory(string dir)
    {
        try
        {
            string probe = Path.Combine(dir, $".blinkdive-write-{Guid.NewGuid():N}.tmp");
            using (File.Create(probe, 1, FileOptions.DeleteOnClose)) { }
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private static void CleanupDir(string dir)
    {
        try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
        catch (Exception) { }
    }

    private static string PsEscape(string s) => s.Replace("'", "''");

    private static string BuildApplyScript(int pid, string sourceDir, string installDir, string exePath, string workDir) =>
        $$"""
        $ErrorActionPreference = 'Stop'
        $targetPid = {{pid}}
        $src = '{{PsEscape(sourceDir)}}'
        $dst = '{{PsEscape(installDir)}}'
        $exe = '{{PsEscape(exePath)}}'
        $tmp = '{{PsEscape(workDir)}}'
        for ($i = 0; $i -lt 120; $i++) {
            if (-not (Get-Process -Id $targetPid -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 250
        }
        Start-Sleep -Milliseconds 350
        Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force
        Start-Process -FilePath $exe
        Start-Sleep -Seconds 2
        Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
        """;
}
