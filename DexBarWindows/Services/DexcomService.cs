using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using DexBarWindows.Models;

namespace DexBarWindows.Services;

public enum DexcomErrorType
{
    InvalidCredentials,
    TooManyAttempts,
    SessionExpired,
    RateLimited,
    NetworkError,
    ParseError,
    Unknown
}

public class DexcomException : Exception
{
    public DexcomErrorType ErrorType { get; }

    public DexcomException(DexcomErrorType errorType, string message, Exception? inner = null)
        : base(message, inner)
    {
        ErrorType = errorType;
    }
}

public class DexcomService
{
    private static readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(30) };
    private static readonly JsonSerializerOptions _jsonOptions = new() { PropertyNameCaseInsensitive = true };
    private static readonly Regex _wtRegex = new(@"\d+", RegexOptions.Compiled);
    private const string AppId = "d8665ade-9673-4e27-9ff6-92db4ce13d13";
    private const string EmptyGuid = "00000000-0000-0000-0000-000000000000";

    // Note: _sessionId is not thread-safe. The monitor ensures only one poll runs at a time.
    private string? _sessionId;
    private readonly DexcomRegion _region;
    private readonly CancellationTokenSource _cancellation = new();

    /// <summary>Cancelled once this service has been replaced or stopped.</summary>
    public CancellationToken CancellationToken => _cancellation.Token;

    /// <summary>Aborts requests in flight. The service can't be used afterwards.</summary>
    public void Cancel() => _cancellation.Cancel();

    private static readonly Dictionary<string, GlucoseTrend> TrendNameMap =
        new(StringComparer.OrdinalIgnoreCase)
        {
            ["DoubleUp"] = GlucoseTrend.DoubleUp,
            ["SingleUp"] = GlucoseTrend.SingleUp,
            ["FortyFiveUp"] = GlucoseTrend.FortyFiveUp,
            ["Flat"] = GlucoseTrend.Flat,
            ["FortyFiveDown"] = GlucoseTrend.FortyFiveDown,
            ["SingleDown"] = GlucoseTrend.SingleDown,
            ["DoubleDown"] = GlucoseTrend.DoubleDown,
            ["NotComputable"] = GlucoseTrend.NotComputable,
            ["RateOutOfRange"] = GlucoseTrend.RateOutOfRange
        };

    public DexcomService(DexcomRegion region)
    {
        _region = region;
    }

    /// <summary>
    /// Authenticates against the Dexcom Share API and stores the resulting session ID.
    /// </summary>
    public async Task AuthenticateAsync(string username, string password)
    {
        var baseUrl = _region.BaseUrl();

        // Step 1: authenticate account → accountId
        var authBody = JsonSerializer.Serialize(new
        {
            accountName = username,
            password,
            applicationId = AppId
        });

        string accountId;
        try
        {
            var authResponse = await PostJsonAsync(
                $"{baseUrl}/General/AuthenticatePublisherAccount",
                authBody,
                CancellationToken);

            accountId = ParseIdReply(authResponse);
            if (string.IsNullOrEmpty(accountId) || accountId == EmptyGuid)
                throw new DexcomException(DexcomErrorType.InvalidCredentials, "Invalid Dexcom credentials.");
        }
        catch (DexcomException)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new DexcomException(DexcomErrorType.NetworkError,
                "Failed to authenticate with Dexcom.", ex);
        }

        // Step 2: login with accountId → sessionId
        var loginBody = JsonSerializer.Serialize(new
        {
            accountId,
            password,
            applicationId = AppId
        });

        try
        {
            var loginResponse = await PostJsonAsync(
                $"{baseUrl}/General/LoginPublisherAccountById",
                loginBody,
                CancellationToken);

            var sessionId = ParseIdReply(loginResponse);
            if (string.IsNullOrEmpty(sessionId) || sessionId == EmptyGuid)
                throw new DexcomException(DexcomErrorType.InvalidCredentials, "Invalid Dexcom credentials.");

            _sessionId = sessionId;
        }
        catch (DexcomException)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new DexcomException(DexcomErrorType.NetworkError,
                "Failed to obtain Dexcom session.", ex);
        }
    }

    /// <summary>
    /// Fetches the latest glucose readings. AuthenticateAsync must be called first.
    /// </summary>
    public async Task<List<GlucoseReading>> GetLatestReadingsAsync(int maxCount = 2)
    {
        if (_sessionId is null)
            throw new DexcomException(DexcomErrorType.SessionExpired,
                "No active session. Call AuthenticateAsync first.");

        var url = $"{_region.BaseUrl()}/Publisher/ReadPublisherLatestGlucoseValues" +
                  $"?sessionId={Uri.EscapeDataString(_sessionId)}&minutes=1440&maxCount={maxCount}";

        HttpResponseMessage response;
        try
        {
            response = await _http.GetAsync(url, CancellationToken);
        }
        catch (Exception ex)
        {
            throw new DexcomException(DexcomErrorType.NetworkError,
                "Network error fetching glucose readings.", ex);
        }

        if (response.StatusCode == HttpStatusCode.TooManyRequests)
            throw RateLimitedError();

        if (response.StatusCode == HttpStatusCode.InternalServerError)
        {
            var errorBody = await response.Content.ReadAsStringAsync();
            var mapped = MapServerError(errorBody);
            if (mapped.ErrorType is DexcomErrorType.SessionExpired or DexcomErrorType.InvalidCredentials)
                _sessionId = null;
            throw mapped;
        }

        response.EnsureSuccessStatusCode();

        var json = await response.Content.ReadAsStringAsync();

        List<DexcomRawReading> rawReadings;
        try
        {
            rawReadings = JsonSerializer.Deserialize<List<DexcomRawReading>>(json, _jsonOptions)
                ?? [];
        }
        catch (Exception ex)
        {
            throw new DexcomException(DexcomErrorType.ParseError,
                "Failed to parse glucose readings.", ex);
        }

        // Readings without a usable timestamp are dropped (matches the Swift version).
        return rawReadings.Select(ParseRawReading).OfType<GlucoseReading>().ToList();
    }

    /// <summary>Clears the stored session ID, forcing re-authentication on next use.</summary>
    public void ClearSession() => _sessionId = null;

    // -------------------------------------------------------------------------
    // Private helpers
    // -------------------------------------------------------------------------

    private static async Task<string> PostJsonAsync(string url, string jsonBody, CancellationToken token)
    {
        using var content = new StringContent(jsonBody, Encoding.UTF8, "application/json");

        HttpResponseMessage response;
        try
        {
            response = await _http.PostAsync(url, content, token);
        }
        catch (Exception ex)
        {
            throw new DexcomException(DexcomErrorType.NetworkError,
                "Can't reach Dexcom.", ex);
        }

        if (response.StatusCode == HttpStatusCode.TooManyRequests)
            throw RateLimitedError();

        if (response.StatusCode == HttpStatusCode.InternalServerError)
        {
            var errorBody = await response.Content.ReadAsStringAsync();
            throw MapServerError(errorBody);
        }

        response.EnsureSuccessStatusCode();

        return await response.Content.ReadAsStringAsync();
    }

    private static DexcomException RateLimitedError() =>
        new(DexcomErrorType.RateLimited, "Dexcom is limiting requests, try again later.");

    /// <summary>
    /// Maps a Dexcom HTTP 500 error body to the appropriate exception type.
    /// SessionIdNotFound/SessionNotValid means the session expired; a Code
    /// mentioning Password or AccountNotFound means the credentials are wrong;
    /// anything else (including an unparseable body) is treated as a transient,
    /// retryable server fault.
    /// </summary>
    private static DexcomException MapServerError(string body)
    {
        string? code = null;
        try
        {
            code = JsonSerializer.Deserialize<DexcomErrorBody>(body, _jsonOptions)?.Code;
        }
        catch
        {
            // Unparseable body — fall through to the transient/unknown mapping below.
        }

        if (code is "SessionIdNotFound" or "SessionNotValid")
            return new DexcomException(DexcomErrorType.SessionExpired, "Dexcom session expired.");

        if (code is not null && code.Contains("MaxAttempts", StringComparison.OrdinalIgnoreCase))
            return new DexcomException(DexcomErrorType.TooManyAttempts, "Too many login attempts, try again later.");

        if (code is not null &&
            (code.Contains("Password", StringComparison.OrdinalIgnoreCase) ||
             code.Contains("AccountNotFound", StringComparison.OrdinalIgnoreCase)))
            return new DexcomException(DexcomErrorType.InvalidCredentials, "Invalid Dexcom credentials.");

        return new DexcomException(DexcomErrorType.Unknown, "Dexcom server error (HTTP 500).");
    }

    /// <summary>
    /// Reads a login reply, which must be a JSON string holding a UUID. Anything else
    /// (such as a proxy or maintenance page) is a retryable parse error.
    /// </summary>
    private static string ParseIdReply(string body)
    {
        string? id = null;
        try
        {
            id = JsonSerializer.Deserialize<string>(body);
        }
        catch (JsonException)
        {
            // Not a JSON string; rejected below.
        }

        if (id is null || (id.Length > 0 && !Guid.TryParse(id, out _)))
            throw new DexcomException(DexcomErrorType.ParseError, "Unexpected login reply from Dexcom.");

        return id;
    }

    private static GlucoseReading? ParseRawReading(DexcomRawReading raw)
    {
        if (ParseWtTimestamp(raw.WT) is not DateTime date) return null;
        TrendNameMap.TryGetValue(raw.Trend ?? string.Empty, out var trend);

        return new GlucoseReading
        {
            Value = raw.Value,
            Trend = trend,
            Date = date,
            TrendRate = raw.TrendRate
        };
    }

    /// <summary>
    /// Parses a Dexcom WT timestamp of the form "Date(1234567890000)" into a UTC DateTime.
    /// </summary>
    private static DateTime? ParseWtTimestamp(string? wt)
    {
        if (wt is null) return null;

        // Extract the numeric milliseconds from "Date(ms)"
        var match = _wtRegex.Match(wt);
        if (!match.Success || !long.TryParse(match.Value, out var ms))
            return null;

        return DateTimeOffset.FromUnixTimeMilliseconds(ms).UtcDateTime;
    }

    // -------------------------------------------------------------------------
    // Internal DTO for JSON deserialization
    // -------------------------------------------------------------------------

    private sealed record DexcomErrorBody(string? Code, string? Message);

    private sealed class DexcomRawReading
    {
        [JsonPropertyName("WT")]
        public string? WT { get; set; }

        [JsonPropertyName("Value")]
        public int Value { get; set; }

        [JsonPropertyName("Trend")]
        public string? Trend { get; set; }

        [JsonPropertyName("TrendRate")]
        public double? TrendRate { get; set; }
    }
}
