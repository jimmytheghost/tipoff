using System.Globalization;
using System.Text.Json;

namespace Tipoff.Core;

// ESPN's public website data wraps the same event records as its daily feed.
internal static class EspnWebsite
{
    internal sealed record Week(int Year, int Season, int Number);
    internal sealed record Schedule(IReadOnlyList<Game> Games, Week? RequiredWeek = null);
    private static readonly TimeZoneInfo Pacific = Dates.FindZone("Pacific Standard Time", "America/Los_Angeles");

    internal static string Address(ScheduleGuide guide, string day, Week? week)
    {
        var sport = guide.ToString().ToLowerInvariant();
        var date = day.Replace("-", "", StringComparison.Ordinal);
        var page = guide == ScheduleGuide.Nhl ? "schedule" : "scoreboard";
        var parameters = week is null ? "" : $"&year={week.Year}&seasontype={week.Season}&week={week.Number}";
        return $"https://cdn.espn.com/core/{sport}/{page}/_/date/{date}?xhr=1{parameters}";
    }

    internal static Schedule Decode(string json, ScheduleGuide guide, string day)
    {
        using var document = JsonDocument.Parse(json);
        var content = document.RootElement.GetProperty("content");
        var date = day.Replace("-", "", StringComparison.Ordinal);
        if (FeedDecoder.Text(content, "league") != guide.ToString().ToLowerInvariant())
            throw new FeedException("ESPN's website returned the wrong league.");

        if (guide == ScheduleGuide.Nhl)
        {
            var selected = content.GetProperty("schedule").GetProperty(date);
            if (FeedDecoder.Text(content, "activeDate") != date || FeedDecoder.Text(selected, "apiDate") != date)
                throw new FeedException("ESPN's website returned the wrong date.");
            return new(FeedDecoder.EspnEvents(selected.GetProperty("games"), guide));
        }

        if (FeedDecoder.Text(content.GetProperty("dateParams"), "date") != date)
            throw new FeedException("ESPN's website returned the wrong date.");
        var board = content.GetProperty("sbData");
        var games = FeedDecoder.EspnScoreboard(board, guide);
        if (guide != ScheduleGuide.Nfl) return new(games);

        // The date alone can return the current NFL week. Use ESPN's calendar
        // to confirm coverage for the requested day and to choose the right week.
        var league = board.GetProperty("leagues")[0];
        var season = league.GetProperty("calendar").EnumerateArray().FirstOrDefault(range => Covers(range, day));
        if (season.ValueKind == JsonValueKind.Undefined)
            throw new FeedException("ESPN's football calendar does not cover this date.");
        var seasonType = ReadNumber(season, "value");
        if (seasonType == 4) return new(Array.Empty<Game>());
        var entry = season.GetProperty("entries").EnumerateArray().FirstOrDefault(range => Covers(range, day));
        var weekNumber = ReadNumber(entry, "value");
        var seasonYear = league.GetProperty("season").GetProperty("year").GetInt32();
        var actualSeason = board.GetProperty("season");
        if (actualSeason.GetProperty("year").GetInt32() == seasonYear &&
            actualSeason.GetProperty("type").GetInt32() == seasonType &&
            board.GetProperty("week").GetProperty("number").GetInt32() == weekNumber)
            return new(games.Where(game => game.ScheduleDay == day).ToList());
        return new(Array.Empty<Game>(), new Week(seasonYear, seasonType, weekNumber));
    }

    private static bool Covers(JsonElement range, string day)
    {
        if (!DateTimeOffset.TryParse(FeedDecoder.Text(range, "startDate"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var start) ||
            !DateTimeOffset.TryParse(FeedDecoder.Text(range, "endDate"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var end))
            return false;
        var first = Dates.Key(DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(start, Pacific).DateTime));
        var last = Dates.Key(DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(end, Pacific).DateTime));
        return string.CompareOrdinal(first, day) <= 0 && string.CompareOrdinal(day, last) <= 0;
    }

    private static int ReadNumber(JsonElement value, string name) =>
        int.TryParse(FeedDecoder.Text(value, name), NumberStyles.None, CultureInfo.InvariantCulture, out var number)
            ? number : throw new FeedException("ESPN's football calendar returned an unexpected format.");
}
