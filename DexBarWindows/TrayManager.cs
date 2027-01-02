using System.Drawing;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using DexBarWindows.Managers;
using DexBarWindows.Models;
using DexBarWindows.Services;
using DexBarWindows.Windows;

namespace DexBarWindows;

/// <summary>
/// Manages the system tray icon lifecycle and orchestrates the popup + settings windows.
/// Replaces the WinForms TrayApplicationContext using WPF dispatcher patterns.
/// </summary>
public class TrayManager : IDisposable
{
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    private static extern IntPtr LoadIcon(IntPtr hInstance, IntPtr lpIconName);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetModuleHandle(string? lpModuleName);

    private readonly GlucoseMonitor  _monitor;
    private readonly NotifyIcon      _notifyIcon;
    private readonly ToolStripMenuItem _refreshItem;
    private readonly UpdateChecker   _updateChecker;
    private readonly System.Windows.Forms.Timer _staleTimer;

    private PopupWindow?    _popup;
    private SettingsWindow? _settingsWindow;
    private Icon?           _currentIcon;
    private bool            _disposed;
    private string?         _pendingUpdateUrl;   // what a balloon click installs
    private string?         _availableUpdateUrl; // what the tray menu item installs
    private bool            _installingUpdate;
    private string?         _notifiedVersion;    // update already announced by a balloon
    private readonly ToolStripMenuItem _updateItem;

    public TrayManager()
    {
        _monitor = new GlucoseMonitor();
        _monitor.OnUpdate = HandleUpdate;
        _monitor.OnAlert  = HandleAlert;
        _monitor.OnRetryRequested = () => _retryWait?.Cancel();

        _refreshItem = new ToolStripMenuItem("Refresh Now");
        _refreshItem.Click += async (_, _) =>
        {
            try { await _monitor.RefreshNowAsync(); }
            catch { /* monitor surfaces errors via state */ }
        };

        var settingsItem = new ToolStripMenuItem("Settings…");
        settingsItem.Click += (_, _) => OpenSettings();

        var quitItem = new ToolStripMenuItem("Quit");
        quitItem.Click += (_, _) => System.Windows.Application.Current.Shutdown();

        _updateItem = new ToolStripMenuItem("Install update") { Visible = false };
        _updateItem.Click += async (_, _) =>
        {
            if (_availableUpdateUrl is not null)
                await InstallUpdateAsync(_availableUpdateUrl);
        };

        var contextMenu = new ContextMenuStrip();
        contextMenu.Items.Add(_updateItem);
        contextMenu.Items.Add(_refreshItem);
        contextMenu.Items.Add(new ToolStripSeparator());
        contextMenu.Items.Add(settingsItem);
        contextMenu.Items.Add(new ToolStripSeparator());
        contextMenu.Items.Add(quitItem);

        _currentIcon = LoadAppIcon();
        _notifyIcon = new NotifyIcon
        {
            Icon             = _currentIcon ?? SystemIcons.Application,
            Text             = "DexBar",
            ContextMenuStrip = contextMenu,
            Visible          = true
        };
        try
        {
            _notifyIcon.MouseClick += NotifyIcon_MouseClick;
            _notifyIcon.BalloonTipClicked += NotifyIcon_BalloonTipClicked;

            // Auto-update checker
            _updateChecker = new UpdateChecker();
            _updateChecker.UpdateAvailable += OnUpdateAvailable;
            _updateChecker.Start();

            AppSettings.SaveFailed = message => HandleAlert("Settings not saved", message);
            if (_monitor.Settings.WasReset)
            {
                HandleAlert("Settings were reset",
                    "The settings file couldn't be read. Check your username and alert thresholds.");
            }

            // Redraw once a minute so an old reading turns grey even when no poll happens.
            _staleTimer = new System.Windows.Forms.Timer { Interval = 60_000 };
            _staleTimer.Tick += (_, _) => HandleUpdate();
            _staleTimer.Start();

            AutoStart();
        }
        catch
        {
            // Dispose is never called on a half-built instance, so remove the icon here.
            _notifyIcon.Visible = false;
            _notifyIcon.Dispose();
            _monitor.Dispose();
            throw;
        }
    }

    // -------------------------------------------------------------------------
    // Startup
    // -------------------------------------------------------------------------

    private void AutoStart()
    {
        var settings = _monitor.Settings;
        if (!string.IsNullOrWhiteSpace(settings.DexcomUsername))
        {
            string? password = null;
            try { password = CredentialStorage.LoadPassword(); }
            catch (Exception ex)
            {
                // Not a first run: the credential may well be there, so try again.
                System.Diagnostics.Trace.WriteLine($"Failed to read the saved password: {ex}");
                _ = LoadPasswordWithRetryAsync(settings.DexcomUsername, settings.Region);
                return;
            }

            if (password is not null)
            {
                _ = AutoStartWithRetryAsync(settings.DexcomUsername, password, settings.Region);
                return;
            }
        }

        // First run — show settings so user can enter credentials
        OpenSettings();
    }

    private static readonly int[] AutoStartRetryDelaysMs = { 30_000, 60_000, 120_000, 300_000 };

    // Cancelled to end the current startup retry wait early. UI thread only.
    private CancellationTokenSource? _retryWait;

    private async Task WaitForRetryAsync(int delayMs)
    {
        using var wait = new CancellationTokenSource();
        _retryWait = wait;
        try { await Task.Delay(delayMs, wait.Token); }
        catch (OperationCanceledException) { /* retry now */ }
        finally { _retryWait = null; }
    }

    private async Task LoadPasswordWithRetryAsync(string username, DexcomRegion region)
    {
        try
        {
            // If this changes, the user has connected or signed out from Settings.
            var startsBefore = _monitor.SuccessfulStarts;
            for (var attempt = 0; ; attempt++)
            {
                var delay = AutoStartRetryDelaysMs[Math.Min(attempt, AutoStartRetryDelaysMs.Length - 1)];
                _monitor.ReportConnectFailure($"Couldn't read the saved password — retrying in {delay / 1000}s");
                await WaitForRetryAsync(delay);
                if (_monitor.SuccessfulStarts != startsBefore) return;

                string? password;
                try { password = CredentialStorage.LoadPassword(); }
                catch (Exception ex)
                {
                    System.Diagnostics.Trace.WriteLine($"Failed to read the saved password: {ex}");
                    continue;
                }

                if (password is null)
                {
                    _monitor.ReportConnectFailure("No saved password — reconnect in Settings.");
                    OpenSettings();
                }
                else
                    await AutoStartWithRetryAsync(username, password, region);
                return;
            }
        }
        catch (Exception ex)
        {
            // Never let this fire-and-forget loop surface as an unobserved task exception.
            System.Diagnostics.Trace.WriteLine($"Startup retry failed: {ex}");
        }
    }

    private async Task AutoStartWithRetryAsync(string username, string password, DexcomRegion region)
    {
        try
        {
            var attempt = 0;
            // If this changes, the user has connected from Settings and these
            // startup credentials must not replace theirs.
            var startsBefore = _monitor.SuccessfulStarts;
            while (_monitor.SuccessfulStarts == startsBefore)
            {
                try
                {
                    if (await _monitor.StartAsync(username, password, region, isStartup: true))
                        return;
                    // The user is connecting from Settings; try again only if that fails.
                    await WaitForRetryAsync(AutoStartRetryDelaysMs[0]);
                }
                catch (DexcomException ex) when (ex.ErrorType == DexcomErrorType.InvalidCredentials)
                {
                    _monitor.LogFailure("Startup login", ex);
                    if (_monitor.SuccessfulStarts == startsBefore)
                    {
                        _monitor.ReportConnectFailure("Dexcom rejected the saved password — reconnect in Settings.");
                        System.Windows.Application.Current.Dispatcher.Invoke(OpenSettings);
                    }
                    return;
                }
                catch (DexcomException ex) when (ex.ErrorType == DexcomErrorType.RateLimited)
                {
                    _monitor.LogFailure("Startup login", ex);
                    if (_monitor.SuccessfulStarts != startsBefore) return;

                    var delay = Math.Max(
                        AutoStartRetryDelaysMs[Math.Min(attempt, AutoStartRetryDelaysMs.Length - 1)],
                        (int)_monitor.Settings.RefreshInterval.TotalMilliseconds);
                    attempt++;
                    _monitor.ReportConnectFailure($"Dexcom is limiting requests — retrying in {delay / 1000}s");
                    // Not cut short by Refresh Now: asking sooner would prolong the limit.
                    await Task.Delay(delay);
                }
                catch (DexcomException ex) when (ex.ErrorType == DexcomErrorType.TooManyAttempts)
                {
                    // Retrying a lockout only prolongs it; wait for the user to reconnect.
                    _monitor.LogFailure("Startup login", ex);
                    if (_monitor.SuccessfulStarts == startsBefore)
                    {
                        _monitor.ReportConnectFailure(ex.Message, monitoringStopped: true);
                        System.Windows.Application.Current.Dispatcher.Invoke(OpenSettings);
                    }
                    return;
                }
                catch (Exception ex)
                {
                    _monitor.LogFailure("Startup login", ex);
                    if (_monitor.SuccessfulStarts != startsBefore) return;

                    var delay = AutoStartRetryDelaysMs[Math.Min(attempt, AutoStartRetryDelaysMs.Length - 1)];
                    attempt++;
                    _monitor.ReportConnectFailure($"Can't reach Dexcom — retrying in {delay / 1000}s");
                    await WaitForRetryAsync(delay);
                }
            }
        }
        catch (Exception ex)
        {
            // Never let this fire-and-forget loop surface as an unobserved task exception.
            System.Diagnostics.Trace.WriteLine($"Startup login failed: {ex}");
        }
    }

    // -------------------------------------------------------------------------
    // Monitor callbacks (always on UI thread via WPF DispatcherSynchronizationContext)
    // -------------------------------------------------------------------------

    private void HandleUpdate()
    {
        var reading  = _monitor.CurrentReading;
        var settings = _monitor.Settings;

        if (reading is not null)
        {
            var label = reading.DisplayValue(settings.Unit);
            var stale = _monitor.IsStale;
            var color = stale
                ? Color.Gray
                : settings.ColoredTrayIcon
                    ? ParseGdiColor(settings.GlucoseColor(reading.Value))
                    : Color.White;

            UpdateIcon(label, color);

            var tooltip = $"DexBar  {label} {reading.Trend.Arrow()}";
            if (stale)
            {
                var ageMinutes = (int)(DateTime.UtcNow - reading.Date).TotalMinutes;
                tooltip = $"DexBar OLD {label} ({ageMinutes}m ago)";
            }
            if (settings.ShowDelta && _monitor.GlucoseDelta is int delta)
            {
                var sign = delta >= 0 ? "+" : "";
                tooltip += settings.Unit == GlucoseUnit.MmolL
                    ? $"  ({sign}{delta / 18.0:F1})"
                    : $"  ({sign}{delta})";
            }
            SetTooltip(tooltip);
        }
        else
        {
            UpdateIcon("--", Color.Gray);
            SetTooltip($"DexBar – {_monitor.State.StatusText}");
        }

        // Popup refreshes itself via its own _monitor.OnUpdate subscription
    }

    // NotifyIcon.Text throws when the text is too long.
    private void SetTooltip(string text) =>
        _notifyIcon.Text = text.Length > 63 ? text[..63] : text;

    private void HandleAlert(string title, string message)
    {
        _pendingUpdateUrl = null;
        _notifyIcon.BalloonTipTitle = title;
        _notifyIcon.BalloonTipText  = message;
        _notifyIcon.BalloonTipIcon  = ToolTipIcon.Warning;
        _notifyIcon.ShowBalloonTip(5000);
    }

    private void OnUpdateAvailable(string newVersion, string downloadUrl)
    {
        // UpdateChecker raises this from a thread-pool thread; the tray icon and
        // _pendingUpdateUrl belong to the UI thread.
        var dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher is null) return;
        if (!dispatcher.CheckAccess())
        {
            dispatcher.BeginInvoke(() => OnUpdateAvailable(newVersion, downloadUrl));
            return;
        }
        if (_disposed) return;

        _availableUpdateUrl = downloadUrl;
        _updateItem.Text = $"Install update v{newVersion}";
        _updateItem.Visible = true;

        // Announce each version once: repeats could replace a glucose alert.
        if (newVersion == _notifiedVersion) return;
        _notifiedVersion = newVersion;
        _pendingUpdateUrl = downloadUrl;
        _notifyIcon.BalloonTipTitle = "DexBar Update Available";
        _notifyIcon.BalloonTipText  = $"Version {newVersion} is available. Click to install.";
        _notifyIcon.BalloonTipIcon  = ToolTipIcon.Info;
        _notifyIcon.ShowBalloonTip(10000);
    }

    private async void NotifyIcon_BalloonTipClicked(object? sender, EventArgs e)
    {
        if (_pendingUpdateUrl is not null)
        {
            var url = _pendingUpdateUrl;
            _pendingUpdateUrl = null;
            await InstallUpdateAsync(url);
        }
    }

    private async Task InstallUpdateAsync(string url)
    {
        // The balloon and the menu item must not download to the same file at once.
        if (_installingUpdate) return;
        _installingUpdate = true;
        // Called from async void handlers: an escaped exception would reach the fatal error handler.
        try { await UpdateChecker.DownloadAndLaunchInstallerAsync(url); }
        catch (Exception ex) { System.Diagnostics.Trace.WriteLine($"Update failed: {ex}"); }
        finally { _installingUpdate = false; }
    }

    // -------------------------------------------------------------------------
    // Tray icon click
    // -------------------------------------------------------------------------

    private void NotifyIcon_MouseClick(object? sender, MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Left)
            TogglePopup();
    }

    private void TogglePopup()
    {
        if (_popup is { IsVisible: true })
        {
            _popup.Hide();
            return;
        }

        if (_popup is null || !_popup.IsLoaded)
        {
            _popup = new PopupWindow(_monitor);
            _popup.OpenSettingsRequested += OpenSettings;
        }

        _popup.SuppressDeactivateOnce();
        _popup.Show();
        PositionPopup();
        _popup.Activate();
    }

    private void PositionPopup()
    {
        if (_popup is null) return;

        // WPF Window.Left/Top use device-independent pixels (DIPs).
        // WorkArea from WinForms Screen is in physical pixels; divide by DPI scale.
        var screen   = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position);
        var workArea = screen.WorkingArea;

        // True per-monitor DPI scale for the popup's actual monitor.
        double scale;
        try { scale = System.Windows.Media.VisualTreeHelper.GetDpi(_popup).DpiScaleX; }
        catch { scale = 1.0; }
        if (scale <= 0) scale = 1.0;

        double workLeft   = workArea.Left   / scale;
        double workRight  = workArea.Right  / scale;
        double workBottom = workArea.Bottom / scale;

        double cursorX = System.Windows.Forms.Cursor.Position.X / scale;

        double x = Math.Clamp(cursorX - _popup.Width / 2, workLeft, workRight - _popup.Width);
        double y = workBottom - _popup.Height - 4;

        _popup.Left = x;
        _popup.Top  = y;
    }

    // -------------------------------------------------------------------------
    // Settings window
    // -------------------------------------------------------------------------

    private void OpenSettings()
    {
        if (_settingsWindow is { IsVisible: true })
        {
            _settingsWindow.Activate();
            return;
        }

        _settingsWindow = new SettingsWindow(_monitor);
        _settingsWindow.Show();
    }

    // -------------------------------------------------------------------------
    // Icon rendering (GDI+ — same logic as original TrayApplicationContext)
    // -------------------------------------------------------------------------

    private void UpdateIcon(string text, Color color)
    {
        const int size = 128;
        using var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode     = System.Drawing.Drawing2D.SmoothingMode.HighQuality;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);

            // Rounded background
            const int radius = 16;
            var bgRect = new Rectangle(0, 0, size, size);
            using var bgBrush = new SolidBrush(Color.FromArgb(240, 24, 24, 26));
            using var path = new System.Drawing.Drawing2D.GraphicsPath();
            path.AddArc(bgRect.X, bgRect.Y, radius * 2, radius * 2, 180, 90);
            path.AddArc(bgRect.Right - radius * 2, bgRect.Y, radius * 2, radius * 2, 270, 90);
            path.AddArc(bgRect.Right - radius * 2, bgRect.Bottom - radius * 2, radius * 2, radius * 2, 0, 90);
            path.AddArc(bgRect.X, bgRect.Bottom - radius * 2, radius * 2, radius * 2, 90, 90);
            path.CloseFigure();
            g.FillPath(bgBrush, path);

            // Auto-fit: start large and shrink until text fits (or the minimum size is reached)
            float fontSize = 90f;
            var font = new Font("Segoe UI", fontSize, FontStyle.Bold, GraphicsUnit.Pixel);
            var measured = g.MeasureString(text, font);
            while ((measured.Width > size - 4 || measured.Height > size - 4) && fontSize > 16f)
            {
                font.Dispose();
                fontSize -= 4f;
                font = new Font("Segoe UI", fontSize, FontStyle.Bold, GraphicsUnit.Pixel);
                measured = g.MeasureString(text, font);
            }

            using (font)
            {
                // Center manually using measured size for pixel-perfect placement
                float x = (size - measured.Width) / 2f;
                float y = (size - measured.Height) / 2f;
                using var brush = new SolidBrush(color);
                g.DrawString(text, font, brush, x, y);
            }
        }

        var hIcon  = bmp.GetHicon();
        var newIcon = (Icon)Icon.FromHandle(hIcon).Clone();
        DestroyIcon(hIcon);

        var old = _currentIcon;
        _currentIcon         = newIcon;
        _notifyIcon.Icon     = newIcon;
        old?.Dispose();
    }

    private static Icon? LoadAppIcon()
    {
        var hIcon = LoadIcon(GetModuleHandle(null), (IntPtr)32512);
        if (hIcon == IntPtr.Zero) return null;
        var icon = (Icon)Icon.FromHandle(hIcon).Clone();
        DestroyIcon(hIcon);
        return icon;
    }

    private static Color ParseGdiColor(string hex)
    {
        try { return ColorTranslator.FromHtml(hex); }
        catch { return Color.White; }
    }

    // -------------------------------------------------------------------------
    // IDisposable
    // -------------------------------------------------------------------------

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;

        _staleTimer.Stop();
        _staleTimer.Dispose();
        _notifyIcon.Visible = false;
        _notifyIcon.Dispose();
        _updateChecker.Dispose();
        _monitor.Dispose();
        _currentIcon?.Dispose();

        GC.SuppressFinalize(this);
    }
}
