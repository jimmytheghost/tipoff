import Foundation

// ESPN's public website data wraps the same event records as its daily feed.
enum ESPNWebsite {
    struct Week: Equatable {
        let year: Int
        let season: Int
        let number: Int
    }

    enum Schedule {
        case games([Game])
        case week(Week)
    }

    static func url(guide: ScheduleGuide, day: String, week: Week? = nil) -> URL {
        let date = day.replacingOccurrences(of: "-", with: "")
        let page = guide == .nhl ? "schedule" : "scoreboard"
        let parameters = week.map { "&year=\($0.year)&seasontype=\($0.season)&week=\($0.number)" } ?? ""
        return URL(string: "https://cdn.espn.com/core/\(guide.rawValue)/\(page)/_/date/\(date)?xhr=1\(parameters)")!
    }

    static func decode(_ data: Data, guide: ScheduleGuide, day: String) throws -> Schedule {
        let date = day.replacingOccurrences(of: "-", with: "")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [String: Any],
              content["league"] as? String == guide.rawValue else { throw FeedError.invalid }

        if guide == .nhl {
            guard content["activeDate"] as? String == date,
                  let schedule = content["schedule"] as? [String: [String: Any]],
                  let selected = schedule[date], selected["apiDate"] as? String == date,
                  let events = selected["games"] as? [[String: Any]] else { throw FeedError.invalid }
            return .games(try FeedDecoder.espnEvents(events, guide: guide))
        }
        guard let dates = content["dateParams"] as? [String: Any], dates["date"] as? String == date,
              let board = content["sbData"] as? [String: Any] else { throw FeedError.invalid }
        let games = try FeedDecoder.espnScoreboard(board, guide: guide)
        guard guide == .nfl else { return .games(games) }

        // The date parameter alone can return the current NFL week. Confirm which
        // week owns the requested date before using an empty or populated result.
        guard let league = (board["leagues"] as? [[String: Any]])?.first,
              let calendar = league["calendar"] as? [[String: Any]],
              let season = calendar.first(where: { covers($0, day: day) }),
              let seasonType = (season["value"] as? String).flatMap(Int.init) else { throw FeedError.invalid }
        if seasonType == 4 { return .games([]) } // Explicit off-season range in ESPN's calendar.
        guard let entry = (season["entries"] as? [[String: Any]])?.first(where: { covers($0, day: day) }),
              let weekNumber = (entry["value"] as? String).flatMap(Int.init),
              let seasonYear = (league["season"] as? [String: Any])?["year"] as? Int,
              let actualSeason = board["season"] as? [String: Any],
              let actualWeek = board["week"] as? [String: Any] else { throw FeedError.invalid }
        if actualSeason["year"] as? Int == seasonYear, actualSeason["type"] as? Int == seasonType,
           actualWeek["number"] as? Int == weekNumber {
            return .games(games.filter { $0.scheduleDay == day })
        }
        return .week(Week(year: seasonYear, season: seasonType, number: weekNumber))
    }

    private static func covers(_ range: [String: Any], day: String) -> Bool {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        guard let start = Dates.parse(range["startDate"] as? String),
              let end = Dates.parse(range["endDate"] as? String) else { return false }
        return Dates.key(start, timeZone: pacific) <= day && day <= Dates.key(end, timeZone: pacific)
    }
}
