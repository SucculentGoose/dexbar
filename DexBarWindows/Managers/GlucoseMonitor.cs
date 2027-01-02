using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using DexBarWindows.Models;
using DexBarWindows.Services;
using Microsoft.Win32;

namespace DexBarWindows.Managers;

/// <summary>
/// Manages glucose polling, state, alerts, and persisted readings.
/// Thread-safe state changes are marshalled back to the UI thread via the
/// SynchronizationContext captured at construction time.
/// </summary>
public class GlucoseMonitor : IDisposable
{
    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------

    private const int MaxReadings = 25_920;
    private const int MaxFetchCount = 288;   // Share API limit (24 h of readings)
    private const int MaxAuthRetries = 3;
    private static readonly TimeSpan StaleThreshold = TimeSpan.FromMinutes(20);
    private static readonly TimeSpan ReadingInterval = TimeSpan.FromMinutes(5);
    // Time allowed for a reading to be uploaded before it counts as overdue.
    private static readonly TimeSpan UploadGrace = TimeSpan.FromSeconds(30);
    // Readings further apart than this are not compared for a delta
    // (allows one missed reading plus jitter).
    internal static readonly TimeSpan MaxDeltaGap = TimeSpan.FromMinutes(11);
    private static readonly TimeSpan AlertCooldown = TimeSpan.FromMinutes(15);

    private static readonly int[] RetryDelaysMs = { 3_000, 5_000, 10_000 };

    private static readonly string ReadingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "DexBar",
        "readings.json");

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = false,
        Converters = { new JsonStringEnumConverter() }
    };

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    private readonly SynchronizationContext _syncContext;
    private DexcomService? _service;
    private System.Threading.Timer? _timer;
    private string? _username;
    // The password that last logged in, in case saving it to Credential Manager failed.
    private string? _password;
    private volatile bool _disposed;

    // Serialization lock: ensures only one poll runs at a time and protects
    // _recentReadings mutations.
    private readonly SemaphoreSlim _pollLock = new(1, 1);

    private readonly Dictionary<string, DateTime> _alertCooldowns = new();

    private int _consecutiveStalePolls;

    // Order of StartAsync/StopAsync calls, so an older login can't replace a newer one.
    private int _startAttempts;
    private int _committedAttempt;
    // Logins typed into Settings that are still in flight; startup logins give way to them.
    private int _userLoginsInFlight;

    // Dexcom answered the last poll with HTTP 429.
    private bool _rateLimited;

    // Newest reading fetched. Set before the UI update is posted, so scheduling
    // on the polling thread doesn't work from the previous reading.
    private DateTime? _latestReadingDate;

    // -------------------------------------------------------------------------
    // Observable state (always accessed on UI thread via _syncContext)
    // -------------------------------------------------------------------------

    /// <summary>The most recent glucose reading, or null if none available.</summary>
    public GlucoseReading? CurrentReading { get; private set; }

    /// <summary>All readings, newest first, capped at 25,920 entries.</summary>
    public List<GlucoseReading> RecentReadings { get; private set; } = [];

    /// <summary>Current monitor state.</summary>
    public MonitorState State { get; private set; } = new MonitorState.Idle();

    /// <summary>When state was last updated.</summary>
    public DateTime? LastUpdated { get; private set; }

    /// <summary>When the next automatic refresh is scheduled.</summary>
    public DateTime? NextRefreshDate { get; private set; }

    /// <summary>Loaded app settings.</summary>
    public AppSettings Settings { get; private set; }

    /// <summary>How many times StartAsync has authenticated successfully.</summary>
    public int SuccessfulStarts { get; private set; }

    // -------------------------------------------------------------------------
    // Callbacks
    // -------------------------------------------------------------------------

    /// <summary>Fired on any state change (always on UI thread).</summary>
    public Action? OnUpdate { get; set; }

    /// <summary>Fired when an alert condition is triggered (title, message).</summary>
    public Action<string, string>? OnAlert { get; set; }

    /// <summary>Fired on Refresh Now or resume while there is no session (on UI thread).</summary>
    public Action? OnRetryRequested { get; set; }

    // -------------------------------------------------------------------------
    // Computed properties
    // -------------------------------------------------------------------------

    /// <summary>
    /// Delta between the two most recent readings (newest - second-newest), in mg/dL.
    /// Null if fewer than 2 readings or if they are too far apart to compare.
    /// </summary>
    public int? GlucoseDelta =>
        RecentReadings.Count >= 2 ? Delta(RecentReadings[1], RecentReadings[0]) : null;

    /// <summary>newer.Value - older.Value, or null when the readings are too far apart or either is LOW or HIGH.</summary>
    public static int? Delta(GlucoseReading older, GlucoseReading newer) =>
        !older.IsOutOfRange && !newer.IsOutOfRange && newer.Date - older.Date <= MaxDeltaGap
            ? newer.Value - older.Value
            : null;

    /// <summary>
    /// Formatted delta string such as "+3" or "-0.2", respecting the configured unit.
    /// Returns null if fewer than 2 readings.
    /// </summary>
    public string? FormattedDelta(GlucoseUnit unit)
    {
        var delta = GlucoseDelta;
        if (delta is null) return null;

        if (unit == GlucoseUnit.MmolL)
        {
            var mmol = delta.Value / 18.0;
            var sign = mmol >= 0 ? "+" : "";
            return $"{sign}{mmol:F1}";
        }
        else
        {
            var sign = delta.Value >= 0 ? "+" : "";
            return $"{sign}{delta.Value}";
        }
    }

    /// <summary>True if the current reading is older than 20 minutes (or there is none).</summary>
    public bool IsStale =>
        CurrentReading is null ||
        DateTime.UtcNow - CurrentReading.Date > StaleThreshold;

    /// <summary>
    /// Time-in-Range statistics computed over the configured StatsTimeRange window.
    /// </summary>
    public TiRStats TirStats
    {
        get
        {
            int low = 0, inRange = 0, high = 0;
            foreach (var r in StatsWindow())
            {
                if (r.Value < Settings.AlertLowThresholdMgdL)
                    low++;
                else if (r.Value > Settings.AlertHighThresholdMgdL)
                    high++;
                else
                    inRange++;
            }

            return new TiRStats
            {
                LowCount = low,
                InRangeCount = inRange,
                HighCount = high
            };
        }
    }

    /// <summary>
    /// Glucose Management Indicator (GMI) calculated from mean glucose in the stats window.
    /// Returns null if there are no readings in the window.
    /// </summary>
    public double? Gmi
    {
        get
        {
            var window = StatsWindow();
            if (window.Count == 0) return null;

            var mean = window.Average(r => r.Value);
            return 3.31 + 0.02392 * mean;
        }
    }

    /// <summary>
    /// Days' worth of readings in the selected stats time range; gaps don't count.
    /// </summary>
    public double StatsDataSpanDays => StatsWindow().Count / 288.0; // 288 readings = one day

    /// <summary>
    /// Readings filtered to the selected chart time range, newest first.
    /// </summary>
    public List<GlucoseReading> ChartReadings =>
        NewestWithin(Settings.SelectedTimeRange.Interval());

    private List<GlucoseReading> StatsWindow() =>
        NewestWithin(Settings.StatsTimeRange.Interval());

    /// <summary>
    /// Readings newer than <paramref name="interval"/> ago. RecentReadings is sorted
    /// newest-first, so this stops at the first older reading rather than scanning
    /// the whole history.
    /// </summary>
    private List<GlucoseReading> NewestWithin(TimeSpan interval)
    {
        var cutoff = DateTime.UtcNow - interval;
        return RecentReadings.TakeWhile(r => r.Date >= cutoff).ToList();
    }

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    public GlucoseMonitor()
    {
        _syncContext = SynchronizationContext.Current
            ?? throw new InvalidOperationException(
                "GlucoseMonitor must be constructed on the UI thread.");

        Settings = AppSettings.Load();
        LoadReadingsFromDisk();
        SystemEvents.PowerModeChanged += OnPowerModeChanged;
    }

    /// <summary>
    /// The poll timer doesn't count time asleep, so after a resume poll shortly
    /// (leaving a moment for the network) instead of waiting out what was left.
    /// </summary>
    private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode != PowerModes.Resume) return;

        PostToUi(() =>
        {
            if (_service is not null)
                ScheduleTimer(TimeSpan.FromSeconds(3));
            else
                OnRetryRequested?.Invoke();
        });
    }

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    /// <summary>
    /// Authenticates with Dexcom and begins polling.
    /// Must be called on the UI thread.
    /// </summary>
    /// <returns>False if the login succeeded but was dropped in favour of another.</returns>
    public async Task<bool> StartAsync(
        string username, string password, DexcomRegion region, bool isStartup = false)
    {
        var attempt = ++_startAttempts;

        // Log in on a separate service, so a failed attempt leaves a working session alone.
        var service = new DexcomService(region);
        if (!isStartup) _userLoginsInFlight++;
        try
        {
            await AuthenticateWithRetryAsync(service, username, password);
        }
        finally
        {
            if (!isStartup) _userLoginsInFlight--;
        }

        // A later Connect or a Stop finished while this login was in flight, or this is
        // the saved login and the user is connecting with another.
        if (attempt < _committedAttempt || (isStartup && _userLoginsInFlight > 0)) return false;
        _committedAttempt = attempt;

        await DisposeTimerAsync();
        var previous = _service;
        _service = service;
        // Cancelled after the swap, so the old poll sees that it's obsolete.
        previous?.Cancel();
        _username = username;
        _password = password;
        _consecutiveStalePolls = 0;

        // A different account must not inherit the previous account's readings.
        if (!string.IsNullOrEmpty(Settings.DexcomUsername) &&
            (!string.Equals(Settings.DexcomUsername, username, StringComparison.OrdinalIgnoreCase) ||
             Settings.Region != region))
        {
            RecentReadings = [];
            CurrentReading = null;
            _latestReadingDate = null;
            SaveReadingsToDisk(RecentReadings);
            _alertCooldowns.Clear();
        }

        Settings.Region = region;
        Settings.DexcomUsername = username;
        SuccessfulStarts++;

        // Fire an initial poll immediately (288 readings), then switch to incremental.
        _ = Task.Run(async () =>
        {
            await PollAsync(isInitial: true);
            ScheduleTimerFromLastReading();
        });
        return true;
    }

    /// <summary>
    /// Stops polling, clears session, and sets the monitor to Idle.
    /// </summary>
    public async Task StopAsync()
    {
        _committedAttempt = ++_startAttempts;
        await DisposeTimerAsync();

        var previous = _service;
        previous?.ClearSession();
        _service = null;
        // Ends a hung request, so it doesn't keep holding the poll lock.
        previous?.Cancel();
        _username = null;
        _password = null;
        _consecutiveStalePolls = 0;

        PostToUi(() =>
        {
            State = new MonitorState.Idle();
            NextRefreshDate = null;
            NotifyUpdate();
        });
    }

    /// <summary>
    /// Stops monitoring and removes the saved login and reading history.
    /// Must be called on the UI thread.
    /// </summary>
    public async Task SignOutAsync()
    {
        // Also ends the startup retries, which still hold the old password.
        SuccessfulStarts++;
        await StopAsync();

        var passwordRemoved = CredentialStorage.DeletePassword();
        var historyRemoved = false;
        Settings.DexcomUsername = null;
        Settings.Save();

        // A poll still in flight could otherwise save the history again.
        await _pollLock.WaitAsync();
        try
        {
            RecentReadings = [];
            CurrentReading = null;
            _latestReadingDate = null;
            LastUpdated = null;
            _alertCooldowns.Clear();
            historyRemoved = SaveReadingsToDisk(RecentReadings);
            try { File.Delete(ReadingsPath + ".bak"); }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.WriteLine($"Failed to delete readings backup: {ex}");
                historyRemoved = false;
            }
        }
        finally
        {
            _pollLock.Release();
        }
        NotifyUpdate();

        var failures = new List<string>();
        if (!passwordRemoved) failures.Add("Password couldn't be removed.");
        if (!historyRemoved) failures.Add("Reading history couldn't be removed.");
        if (failures.Count > 0)
            throw new InvalidOperationException(string.Join(" ", failures));
    }

    /// <summary>
    /// Triggers an immediate refresh outside of the regular schedule.
    /// </summary>
    public async Task RefreshNowAsync()
    {
        // Still connecting at startup: try the next login now.
        if (_service is null)
            OnRetryRequested?.Invoke();

        var scheduled = NextRefreshDate;
        await DisposeTimerAsync();
        var gotNewReading = await PollAsync(isInitial: false, isManual: true);
        // A manual refresh with no new reading keeps the existing schedule.
        if (!gotNewReading && !_rateLimited && _service is not null &&
            scheduled is DateTime next && next > DateTime.UtcNow)
            ScheduleTimer(next - DateTime.UtcNow);
        else
            ScheduleTimerFromLastReading();
    }

    /// <summary>
    /// Updates the polling interval and reschedules the timer immediately.
    /// </summary>
    public void UpdateRefreshInterval(TimeSpan interval)
    {
        Settings.RefreshInterval = interval;
        ScheduleTimerFromLastReading();
    }

    /// <summary>
    /// Redraws after a settings change that affects what is shown. Must be called on the UI thread.
    /// </summary>
    public void SettingsChanged() => NotifyUpdate();

    /// <summary>
    /// Shows a failed connection attempt as an error and raises the stale-data
    /// alert if the last known reading is too old. When no retry will follow, says
    /// that monitoring stopped instead, as a second balloon would replace the first.
    /// </summary>
    public void ReportConnectFailure(string message, bool monitoringStopped = false) =>
        PostToUi(() =>
        {
            State = new MonitorState.Error(message);
            NotifyUpdate();
            if (monitoringStopped)
                OnAlert?.Invoke("DexBar stopped monitoring", $"{message} Reconnect in Settings.");
            else
                EvaluateStaleAlert();
        });

    // Last failure written to the log, so a long outage doesn't repeat it on every poll.
    private string? _loggedFailure;

    /// <summary>Writes a failed login or poll to the log, once until it changes.</summary>
    public void LogFailure(string context, Exception ex)
    {
        var failure = $"{context}: {ex.Message} {ex.InnerException?.Message}";
        if (failure == _loggedFailure) return;
        _loggedFailure = failure;
        System.Diagnostics.Trace.WriteLine($"{DateTime.Now:s} {context} failed: {ex}");
    }

    private void LogRecovery()
    {
        if (_loggedFailure is null) return;
        _loggedFailure = null;
        System.Diagnostics.Trace.WriteLine($"{DateTime.Now:s} Readings are arriving again.");
    }

    // -------------------------------------------------------------------------
    // Timer scheduling
    // -------------------------------------------------------------------------

    private void ScheduleTimer(TimeSpan dueTime)
    {
        if (_disposed) return;

        NextRefreshDate = DateTime.UtcNow + dueTime;
        _timer?.Dispose();
        _timer = new System.Threading.Timer(
            callback: async _ => await TimerTickAsync(),
            state: null,
            dueTime: dueTime,
            period: Timeout.InfiniteTimeSpan);
    }

    private void ScheduleTimerFromLastReading()
    {
        // No service means we're stopped (or the password was rejected) — don't poll.
        if (_service is null)
        {
            NextRefreshDate = null;
            return;
        }

        if (_latestReadingDate is not DateTime lastReading)
        {
            ScheduleTimer(Settings.RefreshInterval);
            return;
        }

        // Align next poll to reading timestamp + refresh interval
        var nextExpected = lastReading + Settings.RefreshInterval;
        var dueTime = nextExpected - DateTime.UtcNow;

        var floor = TimeSpan.FromSeconds(Math.Clamp(30 * Math.Pow(2, _consecutiveStalePolls), 60, 300));
        if (dueTime < floor)
            dueTime = floor;

        // Intervals up to 5 min never skip past the time the next reading is due.
        var untilDue = lastReading + ReadingInterval + UploadGrace - DateTime.UtcNow;
        if (Settings.RefreshInterval <= ReadingInterval && untilDue > TimeSpan.Zero)
        {
            var latestPoll = TimeSpan.FromSeconds(Math.Max(untilDue.TotalSeconds, 30));
            if (dueTime > latestPoll)
                dueTime = latestPoll;
        }

        // A PC clock that is behind makes the reading look like it's from the future;
        // never wait longer than the interval or the backoff.
        var longest = (Settings.RefreshInterval > floor ? Settings.RefreshInterval : floor) + UploadGrace;
        if (dueTime > longest)
            dueTime = longest;

        // Asked to slow down: wait at least a full interval.
        if (_rateLimited && dueTime < Settings.RefreshInterval)
            dueTime = Settings.RefreshInterval;

        ScheduleTimer(dueTime);
    }

    private async Task TimerTickAsync()
    {
        // Runs as an async void timer callback: an escaped exception would end the process.
        try
        {
            await PollAsync(isInitial: false);
        }
        catch (Exception ex)
        {
            LogFailure("Poll timer", ex);
            PostToUi(() =>
            {
                State = new MonitorState.Error(ex.Message);
                NotifyUpdate();
            });
        }
        ScheduleTimerFromLastReading();
    }

    private Task DisposeTimerAsync()
    {
        var t = Interlocked.Exchange(ref _timer, null);
        t?.Dispose();
        return Task.CompletedTask;
    }

    // -------------------------------------------------------------------------
    // Polling
    // -------------------------------------------------------------------------

    /// <returns>True if the poll produced a reading newer than the current one.</returns>
    private async Task<bool> PollAsync(bool isInitial, bool isManual = false)
    {
        if (_disposed || _service is null) return false;

        // Prevent concurrent polls. The first load after a connect waits its turn, since
        // a poll still running for the previous session drops its results.
        if (!await _pollLock.WaitAsync(isInitial ? Timeout.Infinite : 0)) return false;

        // Use this one service throughout: StopAsync and StartAsync can replace the field.
        var service = _service;
        if (service is null)
        {
            _pollLock.Release();
            return false;
        }

        _rateLimited = false;
        var succeeded = false;
        try
        {
            PostToUi(() =>
            {
                if (_service != service) return;
                State = new MonitorState.Loading();
                NotifyUpdate();
            });

            // After a sleep or outage, request enough readings to fill the gap.
            var count = isInitial ? MaxFetchCount : FetchCountSinceLastReading();
            List<GlucoseReading> fetched;

            try
            {
                fetched = await service.GetLatestReadingsAsync(count);
            }
            catch (DexcomException ex) when (
                ex.ErrorType is DexcomErrorType.InvalidCredentials or DexcomErrorType.SessionExpired)
            {
                // Session expired — try to re-authenticate
                var username = _username;
                if (username is null)
                {
                    CountFailedPoll(service, isManual);
                    PostToUi(() =>
                    {
                        if (_service != service) return;
                        State = new MonitorState.Error("Session expired and no username to re-authenticate.");
                        NotifyUpdate();
                    });
                    return false;
                }

                var password = _password;
                if (password is null)
                {
                    CountFailedPoll(service, isManual);
                    PostToUi(() =>
                    {
                        if (_service != service) return;
                        State = new MonitorState.Error("Session expired. Please re-enter credentials.");
                        NotifyUpdate();
                    });
                    return false;
                }

                // Stopped or reconnected: don't log in for the old session.
                if (_service != service) return false;

                try
                {
                    await AuthenticateWithRetryAsync(service, username, password);
                    fetched = await service.GetLatestReadingsAsync(count);
                }
                catch (DexcomException authEx) when (
                    authEx.ErrorType is DexcomErrorType.InvalidCredentials or DexcomErrorType.TooManyAttempts)
                {
                    var rejectMessage = authEx.ErrorType == DexcomErrorType.TooManyAttempts
                        ? "Too many login attempts, try again later."
                        : "Dexcom rejected the saved password — reconnect in Settings.";
                    if (_service != service) return false;
                    LogFailure("Login", authEx);

                    // Retrying a rejected password only risks locking the Dexcom account.
                    // Stop polling until the user reconnects in Settings.
                    _service = null;
                    await DisposeTimerAsync();
                    PostToUi(() =>
                    {
                        if (_service is not null) return;
                        State = new MonitorState.Error(rejectMessage);
                        NextRefreshDate = null;
                        NotifyUpdate();
                        // Polling has stopped, so no later check would warn that alerts are off.
                        OnAlert?.Invoke("DexBar stopped monitoring", rejectMessage);
                    });
                    return false;
                }
                catch (Exception retryEx)
                {
                    LogFailure("Poll after re-login", retryEx);
                    _rateLimited = retryEx is DexcomException { ErrorType: DexcomErrorType.RateLimited };
                    CountFailedPoll(service, isManual);
                    PostToUi(() =>
                    {
                        if (_service != service) return;
                        State = new MonitorState.Error(retryEx.Message);
                        NotifyUpdate();
                    });
                    return false;
                }
            }
            catch (Exception ex)
            {
                LogFailure("Poll", ex);
                _rateLimited = ex is DexcomException { ErrorType: DexcomErrorType.RateLimited };
                CountFailedPoll(service, isManual);
                PostToUi(() =>
                {
                    if (_service != service) return;
                    State = new MonitorState.Error(ex.Message);
                    NotifyUpdate();
                });
                return false;
            }

            // Stopped or reconnected while fetching: these results are obsolete.
            if (_service != service) return false;

            // Nothing came back (sensor warm-up, signal loss): not a successful poll,
            // so don't mark it live or alert again on an old stored reading.
            if (fetched.Count == 0)
            {
                LogFailure("Poll", new InvalidOperationException("No recent readings"));
                // Keep backing off, as for any poll without a new reading.
                if (!isManual)
                    _consecutiveStalePolls++;
                PostToUi(() =>
                {
                    State = new MonitorState.Error("No recent readings");
                    NotifyUpdate();
                });
                return false;
            }

            LogRecovery();
            var merged = MergeReadings(fetched, out var added);
            if (added > 0)
                SaveReadingsToDisk(merged);

            var latest = merged.Count > 0 ? merged[0] : null;

            var isStale = latest is not null && CurrentReading is not null && latest.Date == CurrentReading.Date;
            // Manual refreshes don't count toward the stale-poll backoff.
            if (!isStale)
                _consecutiveStalePolls = 0;
            // Finding nothing new before the next reading is due is expected.
            else if (!isManual && DateTime.UtcNow >= latest!.Date + ReadingInterval + UploadGrace)
                _consecutiveStalePolls++;

            _latestReadingDate = latest?.Date;

            PostToUi(() =>
            {
                // Stopped or reconnected before this update ran.
                if (_service != service) return;

                RecentReadings = merged;
                CurrentReading = latest;
                State = new MonitorState.Connected();
                LastUpdated = DateTime.UtcNow;
                NotifyUpdate();

                if (latest is not null)
                    EvaluateAlerts(latest);
            });

            succeeded = true;
            return !isStale;
        }
        finally
        {
            // A successful poll checks staleness in EvaluateAlerts; failed ones must too.
            // Not after a rejected login (_service is then null): a stale alert would
            // replace the "stopped monitoring" notification.
            if (!succeeded && _service == service)
                PostToUi(EvaluateStaleAlert);
            _pollLock.Release();
        }
    }

    /// <summary>Failed automatic polls back off too, unless the session was replaced.</summary>
    private void CountFailedPoll(DexcomService service, bool isManual)
    {
        if (!isManual && _service == service)
            _consecutiveStalePolls++;
    }

    private int FetchCountSinceLastReading()
    {
        var readings = RecentReadings;
        if (readings.Count == 0) return MaxFetchCount;
        var missed = (int)((DateTime.UtcNow - readings[0].Date) / ReadingInterval) + 2;
        return Math.Clamp(missed, 2, MaxFetchCount);
    }

    // -------------------------------------------------------------------------
    // Authentication with retry
    // -------------------------------------------------------------------------

    private async Task AuthenticateWithRetryAsync(DexcomService service, string username, string password)
    {
        Exception? lastEx = null;

        for (int attempt = 0; attempt < MaxAuthRetries; attempt++)
        {
            if (attempt > 0)
                await Task.Delay(RetryDelaysMs[attempt - 1], service.CancellationToken);

            try
            {
                await service.AuthenticateAsync(username, password);
                return; // success
            }
            catch (DexcomException ex) when (
                ex.ErrorType is DexcomErrorType.InvalidCredentials or DexcomErrorType.TooManyAttempts
                    or DexcomErrorType.RateLimited)
            {
                // Retrying won't fix invalid credentials, a lockout or rate limiting
                throw;
            }
            catch (Exception ex)
            {
                lastEx = ex;
            }
        }

        throw lastEx ?? new DexcomException(DexcomErrorType.Unknown, "Authentication failed.");
    }

    // -------------------------------------------------------------------------
    // Reading merge
    // -------------------------------------------------------------------------

    private List<GlucoseReading> MergeReadings(IEnumerable<GlucoseReading> incoming, out int added)
    {
        var merged = new List<GlucoseReading>(RecentReadings);
        var existing = new HashSet<DateTime>(merged.Select(r => r.Date));

        added = 0;
        foreach (var r in incoming)
        {
            if (existing.Add(r.Date))
            {
                merged.Add(r);
                added++;
            }
        }

        // Sort newest first and cap
        return merged
            .OrderByDescending(r => r.Date)
            .Take(MaxReadings)
            .ToList();
    }

    // -------------------------------------------------------------------------
    // Alerts
    // -------------------------------------------------------------------------

    private void EvaluateAlerts(GlucoseReading reading)
    {
        // The tray icon shows one balloon at a time, so everything due now is
        // collected and sent as a single notification.
        var due = new List<(string Title, string Message)>();

        // An old reading must not alert as if it were current; only the stale-data alert applies.
        if (DateTime.UtcNow - reading.Date > StaleThreshold)
        {
            QueueStaleAlert(due);
            SendAlerts(due);
            return;
        }

        // Level alerts — mutually exclusive, checked in priority order
        if (reading.Value < Settings.AlertUrgentLowThresholdMgdL && Settings.AlertUrgentLowEnabled)
        {
            TryQueueAlert(due, "UrgentLow",
                "Urgent Low Alert",
                $"Glucose is {reading.DisplayValue(Settings.Unit)} {reading.Trend.Arrow()} (Urgent Low)");
        }
        else if (reading.Value < Settings.AlertLowThresholdMgdL && Settings.AlertLowEnabled)
        {
            TryQueueAlert(due, "Low",
                "Low Alert",
                $"Glucose is {reading.DisplayValue(Settings.Unit)} {reading.Trend.Arrow()} (Low)");
        }
        else if (reading.Value > Settings.AlertUrgentHighThresholdMgdL && Settings.AlertUrgentHighEnabled)
        {
            TryQueueAlert(due, "UrgentHigh",
                "Urgent High Alert",
                $"Glucose is {reading.DisplayValue(Settings.Unit)} {reading.Trend.Arrow()} (Urgent High)");
        }
        else if (reading.Value > Settings.AlertHighThresholdMgdL && Settings.AlertHighEnabled)
        {
            TryQueueAlert(due, "High",
                "High Alert",
                $"Glucose is {reading.DisplayValue(Settings.Unit)} {reading.Trend.Arrow()} (High)");
        }

        // Trend alerts — independent of level alerts
        if (reading.Trend.IsRisingFast() && Settings.AlertRisingFastEnabled)
        {
            TryQueueAlert(due, "RisingFast",
                "Rising Fast",
                "Glucose is rising quickly");
        }

        if (reading.Trend.IsDroppingFast() && Settings.AlertDroppingFastEnabled)
        {
            TryQueueAlert(due, "DroppingFast",
                "Dropping Fast",
                "Glucose is dropping quickly");
        }

        // Stale data alert
        QueueStaleAlert(due);

        SendAlerts(due);
    }

    /// <summary>Stale-data check for failed polls. Must be called on the UI thread.</summary>
    private void EvaluateStaleAlert()
    {
        // With no reading at all there is nothing to call stale.
        if (CurrentReading is null) return;

        var due = new List<(string Title, string Message)>();
        QueueStaleAlert(due);
        SendAlerts(due);
    }

    private void QueueStaleAlert(List<(string Title, string Message)> due)
    {
        if (IsStale && Settings.AlertStaleDataEnabled)
        {
            TryQueueAlert(due, "StaleData",
                "Stale Data",
                "No readings in 20 minutes");
        }
    }

    /// <summary>Sends the queued alerts as one notification, titled by the first (highest priority).</summary>
    private void SendAlerts(List<(string Title, string Message)> due)
    {
        if (due.Count == 0) return;
        OnAlert?.Invoke(due[0].Title, string.Join("\n", due.Select(a => a.Message)));
    }

    private void TryQueueAlert(
        List<(string Title, string Message)> due, string key, string title, string message)
    {
        var now = DateTime.UtcNow;

        if (_alertCooldowns.TryGetValue(key, out var lastFired) &&
            now - lastFired < AlertCooldown)
        {
            return; // still in cooldown
        }

        _alertCooldowns[key] = now;
        due.Add((title, message));
    }

    // -------------------------------------------------------------------------
    // Disk persistence
    // -------------------------------------------------------------------------

    private void LoadReadingsFromDisk()
    {
        try
        {
            if (!File.Exists(ReadingsPath))
                return;

            var json = File.ReadAllText(ReadingsPath);
            var loaded = JsonSerializer.Deserialize<List<PersistedReading>>(json, JsonOptions);
            if (loaded is null) return;

            RecentReadings = loaded
                .Select(p => new GlucoseReading
                {
                    Id = p.Id,
                    Value = p.Value,
                    Trend = p.Trend,
                    Date = p.Date,
                    TrendRate = p.TrendRate
                })
                .OrderByDescending(r => r.Date)
                .Take(MaxReadings)
                .ToList();

            CurrentReading = RecentReadings.Count > 0 ? RecentReadings[0] : null;
            _latestReadingDate = CurrentReading?.Date;
        }
        catch (Exception ex)
        {
            // Non-fatal: start with empty readings, but keep the unreadable file
            // so the next save doesn't overwrite the history in it.
            RecentReadings = [];
            System.Diagnostics.Trace.WriteLine($"Failed to load readings: {ex}");
            try { File.Move(ReadingsPath, ReadingsPath + ".bak", overwrite: true); }
            catch (Exception moveEx)
            {
                System.Diagnostics.Trace.WriteLine($"Failed to back up readings: {moveEx}");
            }
        }
    }

    private bool SaveReadingsToDisk(List<GlucoseReading> readings)
    {
        try
        {
            var dir = Path.GetDirectoryName(ReadingsPath)!;
            Directory.CreateDirectory(dir);

            var persisted = readings.Select(r => new PersistedReading
            {
                Id = r.Id,
                Value = r.Value,
                Trend = r.Trend,
                Date = r.Date,
                TrendRate = r.TrendRate
            }).ToList();

            var json = JsonSerializer.Serialize(persisted, JsonOptions);
            // Write a temp file and swap it in, so a crash can't leave a truncated history.
            var tempPath = ReadingsPath + ".tmp";
            File.WriteAllText(tempPath, json);
            File.Move(tempPath, ReadingsPath, overwrite: true);
            return true;
        }
        catch (Exception ex)
        {
            // Non-fatal: disk save failure should not crash the app
            System.Diagnostics.Trace.WriteLine($"Failed to save readings: {ex}");
            return false;
        }
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    /// <summary>Posts an action back to the captured UI synchronization context.</summary>
    private void PostToUi(Action action) =>
        _syncContext.Post(_ => { if (!_disposed) action(); }, null);

    /// <summary>Fires OnUpdate. Must be called from the UI thread (inside PostToUi).</summary>
    private void NotifyUpdate() => OnUpdate?.Invoke();

    // -------------------------------------------------------------------------
    // IDisposable
    // -------------------------------------------------------------------------

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;

        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        _timer?.Dispose();
        _timer = null;
        // _pollLock is deliberately not disposed: a poll still in flight will release it.
        _service?.ClearSession();
        GC.SuppressFinalize(this);
    }

    // -------------------------------------------------------------------------
    // Private DTO for JSON persistence (avoids init-only property issues)
    // -------------------------------------------------------------------------

    private sealed class PersistedReading
    {
        public Guid Id { get; set; }
        public int Value { get; set; }
        public GlucoseTrend Trend { get; set; }
        public DateTime Date { get; set; }
        public double? TrendRate { get; set; }
    }
}
