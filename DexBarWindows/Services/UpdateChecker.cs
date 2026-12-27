using System;
using System.ComponentModel;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using Timer = System.Timers.Timer;
using System.Xml.Linq;
using System.Diagnostics;
using System.IO;
using System.Reflection;

namespace DexBarWindows.Services;

public class UpdateChecker : IDisposable
{
    private const string AppcastUrl =
        "https://raw.githubusercontent.com/SucculentGoose/dexbar/main/appcast-windows.xml";

    private static readonly HttpClient Http = new();
    private readonly Timer _timer;
    private bool _disposed;

    public event Action<string, string>? UpdateAvailable; // (newVersion, downloadUrl)

    public UpdateChecker()
    {
        // Check every 4 hours
        _timer = new Timer(TimeSpan.FromHours(4).TotalMilliseconds);
        _timer.Elapsed += async (_, _) => await CheckAsync();
        _timer.AutoReset = true;
    }

    public void Start()
    {
        // Initial check after 30 seconds (let the app settle)
        Task.Delay(TimeSpan.FromSeconds(30)).ContinueWith(_ => CheckAsync());
        _timer.Start();
    }

    public async Task CheckAsync()
    {
        try
        {
            var xml = await Http.GetStringAsync(AppcastUrl);
            var doc = XDocument.Parse(xml);
            var ns = XNamespace.Get("http://www.andymatuschak.org/xml-namespaces/sparkle");

            string? latestVersion = null;
            string? downloadUrl = null;

            foreach (var item in doc.Descendants("item"))
            {
                var version = item.Element(ns + "version")?.Value
                           ?? item.Element(ns + "shortVersionString")?.Value;
                var url = item.Element("enclosure")?.Attribute("url")?.Value;

                if (version is not null && (latestVersion is null || CompareVersions(version, latestVersion) > 0))
                {
                    latestVersion = version;
                    downloadUrl = url;
                }
            }

            if (latestVersion is null || downloadUrl is null) return;

            var currentVersion = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "0.0.0";
            if (CompareVersions(latestVersion, currentVersion) > 0)
            {
                UpdateAvailable?.Invoke(latestVersion, downloadUrl);
            }
        }
        catch (Exception ex)
        {
            // Update check is best-effort: log it and carry on.
            Trace.WriteLine($"Update check failed: {ex}");
        }
    }

    public static async Task DownloadAndLaunchInstallerAsync(string downloadUrl)
    {
        const string releasesPage = "https://github.com/SucculentGoose/dexbar/releases";
        if (!System.Text.RegularExpressions.Regex.IsMatch(downloadUrl,
                @"^https://github\.com/SucculentGoose/dexbar/releases/download/v\d+\.\d+\.\d+/[A-Za-z0-9._-]+\.exe$"))
        {
            TryStart(releasesPage);
            return;
        }

        var tempPath = Path.Combine(Path.GetTempPath(), "DexBarSetup.exe");
        try
        {
            // HttpClient's 100-second timeout would cover the whole installer if it were
            // buffered, so read the headers first and give the body longer.
            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(15));
            using var response = await Http.GetAsync(downloadUrl, HttpCompletionOption.ResponseHeadersRead, cts.Token);
            response.EnsureSuccessStatusCode();
            await using var fs = File.Create(tempPath);
            await response.Content.CopyToAsync(fs, cts.Token);
        }
        catch
        {
            // If download fails, say so and open the fixed releases page in the browser as fallback
            System.Windows.MessageBox.Show(
                "The update couldn't be downloaded. The releases page will open so you can download it there.",
                "DexBar Update");
            TryStart(releasesPage);
            return;
        }

        // Launch installer and exit so it can replace files
        if (!TryStart(tempPath)) return;
        System.Windows.Application.Current.Dispatcher.Invoke(() =>
            System.Windows.Application.Current.Shutdown());
    }

    /// <summary>
    /// Opens a file or URL with the shell. Returns false if it was cancelled (e.g. at the
    /// UAC prompt) or blocked.
    /// </summary>
    private static bool TryStart(string target)
    {
        try
        {
            Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });
            return true;
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
        {
            Trace.WriteLine($"Failed to start update: {ex}");
            return false;
        }
    }

    private static int CompareVersions(string a, string b)
    {
        var pa = ParseVersion(a);
        var pb = ParseVersion(b);
        for (int i = 0; i < Math.Max(pa.Length, pb.Length); i++)
        {
            int va = i < pa.Length ? pa[i] : 0;
            int vb = i < pb.Length ? pb[i] : 0;
            if (va != vb) return va.CompareTo(vb);
        }
        return 0;
    }

    private static int[] ParseVersion(string v)
    {
        return Array.ConvertAll(v.Split('.'), s => int.TryParse(s, out var n) ? n : 0);
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _timer.Stop();
        _timer.Dispose();
    }
}
