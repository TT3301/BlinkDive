using System.Runtime.InteropServices;
using System.Text;

namespace BlinkDive;

internal static class StartupLog
{
    private const long MaxBytes = 1024 * 1024;
    private static readonly object Gate = new();

    internal static string LogPath
    {
        get
        {
            string? overrideDir = Environment.GetEnvironmentVariable("BLINKDIVE_LOG_DIR");
            string root = !string.IsNullOrWhiteSpace(overrideDir)
                ? overrideDir
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BlinkDive", "logs");
            return Path.Combine(root, "startup.log");
        }
    }

    internal static void Write(string context, Exception error) =>
        Write(context, Format(error));

    internal static void Write(string context, string message)
    {
        try
        {
            string path = LogPath;
            string? dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            lock (Gate)
            {
                if (File.Exists(path) && new FileInfo(path).Length > MaxBytes)
                {
                    string backup = path + ".old";
                    File.Move(path, backup, overwrite: true);
                }
                string entry = $"[{DateTimeOffset.UtcNow:O}] [{context}] {message}{Environment.NewLine}";
                File.AppendAllText(path, entry, Encoding.UTF8);
            }
        }
        catch (Exception)
        {
            // Logging must never mask the original crash.
        }
    }

    internal static void RecordEnvironment(string mode)
    {
        string? extractDir = Environment.GetEnvironmentVariable("DOTNET_BUNDLE_EXTRACT_BASE_DIR");
        string procPath = Environment.ProcessPath ?? AppContext.BaseDirectory;
        string buildMeta = "";
        try
        {
            if (File.Exists(procPath))
            {
                var fi = new FileInfo(procPath);
                buildMeta = $" | exeSize={fi.Length} | exeWriteUtc={fi.LastWriteTimeUtc:O}";
            }
        }
        catch (Exception) { }
        string info = string.Join(" | ",
            $"mode={mode}",
            $"version={typeof(StartupLog).Assembly.GetName().Version}",
            $"os={RuntimeInformation.OSDescription}",
            $"arch={RuntimeInformation.ProcessArchitecture}",
            $"framework={RuntimeInformation.FrameworkDescription}",
            $"process={procPath}",
            $"baseDir={AppContext.BaseDirectory}",
            $"extractDir={(string.IsNullOrEmpty(extractDir) ? "<default>" : extractDir)}") + buildMeta;
        Write("startup", info);
    }

    internal static void InstallHandlers(Application? app, bool interactive)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
        {
            if (args.ExceptionObject is Exception error)
                Write("AppDomain.UnhandledException", error);
            else
                Write("AppDomain.UnhandledException", args.ExceptionObject?.ToString() ?? "<null>");
        };
        TaskScheduler.UnobservedTaskException += (_, args) =>
        {
            Write("TaskScheduler.UnobservedTaskException", args.Exception);
            args.SetObserved();
        };
        if (app == null) return;
        app.DispatcherUnhandledException += (_, args) =>
        {
            Write("DispatcherUnhandledException", args.Exception);
            if (!interactive) return;
            ShowFatalDialog(args.Exception);
        };
    }

    internal static void ShowFatalDialog(Exception error)
    {
        try
        {
            string summary = error.GetBaseException().Message;
            MessageBox.Show(
                $"BlinkDive could not start or hit an unexpected error.{Environment.NewLine}{Environment.NewLine}" +
                $"{error.GetType().Name}: {summary}{Environment.NewLine}{Environment.NewLine}" +
                $"Details were written to:{Environment.NewLine}{LogPath}",
                "BlinkDive",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
        }
        catch (Exception)
        {
            // Ignore UI failures while reporting a fatal error.
        }
    }

    private static string Format(Exception error)
    {
        var builder = new StringBuilder();
        Exception? current = error;
        int depth = 0;
        while (current != null && depth < 8)
        {
            if (depth > 0) builder.AppendLine($"--- Inner exception ({depth}) ---");
            builder.AppendLine($"{current.GetType().FullName}: {current.Message}");
            if (current is DllNotFoundException dll) builder.AppendLine($"DllNotFound HResult=0x{dll.HResult:X8}");
            if (!string.IsNullOrEmpty(current.StackTrace)) builder.AppendLine(current.StackTrace);
            current = current.InnerException;
            depth++;
        }
        return builder.ToString().TrimEnd();
    }
}
