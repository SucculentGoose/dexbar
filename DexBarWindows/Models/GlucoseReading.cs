namespace DexBarWindows.Models;

public class GlucoseReading
{
    public Guid Id { get; init; } = Guid.NewGuid();

    /// <summary>Always stored in mg/dL.</summary>
    public int Value { get; init; }

    public GlucoseTrend Trend { get; init; }

    public DateTime Date { get; init; }

    public double? TrendRate { get; init; }

    public double MmolL => Value / 18.0;

    /// <summary>Outside the sensor's 40–400 mg/dL range Dexcom sends a placeholder, not a measurement.</summary>
    public bool IsOutOfRange => Value < 40 || Value > 400;

    public string DisplayValue(GlucoseUnit unit)
    {
        if (IsOutOfRange) return Value < 40 ? "LOW" : "HIGH";
        return unit == GlucoseUnit.MmolL ? MmolL.ToString("F1") : Value.ToString();
    }

    public string MenuBarLabel(GlucoseUnit unit) =>
        $"{DisplayValue(unit)}{Trend.Arrow()}";
}
