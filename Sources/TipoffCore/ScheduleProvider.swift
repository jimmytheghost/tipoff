import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol ScheduleLoading: Sendable {
    func load(day: Date, timeZone: TimeZone) async throws -> ScheduleSnapshot
    func load(day: Date, timeZone: TimeZone, guide: ScheduleGuide) async throws -> ScheduleSnapshot
}

public extension ScheduleLoading {
    func load(day: Date, timeZone: TimeZone, guide: ScheduleGuide) async throws -> ScheduleSnapshot {
        guard guide == .nba else { throw FeedError.unavailable }
        return try await load(day: day, timeZone: timeZone)
    }
}

public actor ScheduleProvider: ScheduleLoading {
    private let altitude: AltitudeProvider
    private let session: URLSession
    public init(session: URLSession? = nil, altitude: AltitudeProvider = AltitudeProvider()) {
        self.altitude = altitude
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = session ?? URLSession(configuration: config)
    }
    // Both services group games by Eastern date. Fetch all such dates intersecting the user's day.
    public static func sourceDays(day: Date, timeZone: TimeZone) -> [String] {
        var local = Calendar(identifier: .gregorian); local.timeZone = timeZone
        let start = local.startOfDay(for: day)
        let end = local.date(byAdding: .day, value: 1, to: start)!.addingTimeInterval(-1)
        var eastern = Calendar(identifier: .gregorian); eastern.timeZone = TimeZone(identifier: "America/New_York")!
        var cursor = eastern.startOfDay(for: start)
        var days: [String] = []
        while cursor <= end {
            days.append(Dates.key(cursor, timeZone: eastern.timeZone))
            cursor = eastern.date(byAdding: .day, value: 1, to: cursor)!
        }
        return days
    }
    public func load(day: Date, timeZone: TimeZone) async throws -> ScheduleSnapshot {
        let days = Self.sourceDays(day: day, timeZone: timeZone)
        let games: [Game]
        let source: String
        let limited: Bool
        do {
            games = try await fetchDays(days) { day in
                let url = URL(string: "https://www.nba.com/games?date=\(day)")!
                return try FeedDecoder.nbaPage(await self.fetch(url), expectedDay: day)
            }
            source = "NBA.com"; limited = false
        } catch {
            try Task.checkCancellation()
            games = try await fetchESPNDays(days, guide: .nba)
            source = "ESPN fallback"; limited = true
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        var seen = Set<String>()
        var selected = games.filter { $0.falls(on: day, calendar: calendar) && seen.insert($0.id).inserted }
        var warning: String?
        var usedAltitude = false
        if selected.contains(where: { $0.homeCode == "DEN" || $0.awayCode == "DEN" }) {
            let supplement = try await altitude.load()
            warning = supplement.warning
            if let schedule = supplement.schedule {
                selected = selected.map { game in
                    let result = AltitudeDecoder.enrich(game, with: schedule, saved: supplement.saved)
                    if let issue = result.warning { warning = [warning, issue].compactMap { $0 }.joined(separator: " ") }
                    if result.game.altitude != nil { usedAltitude = true }
                    return result.game
                }
            }
        }
        var snapshot = ScheduleSnapshot(games: Dates.sorted(selected), day: Dates.key(day, timeZone: timeZone),
            timeZone: timeZone.identifier, source: source + (usedAltitude ? " + Altitude" : ""), limitedCoverage: limited)
        snapshot.altitudeWarning = warning
        return snapshot
    }
    public func load(day: Date, timeZone: TimeZone, guide: ScheduleGuide) async throws -> ScheduleSnapshot {
        if guide == .nba { return try await load(day: day, timeZone: timeZone) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let days = Self.sourceDays(day: day, timeZone: timeZone)
        var games: [Game] = []
        let source: String
        let limited: Bool
        if guide == .nhl || guide == .mlb {
            do {
                games = try await fetchDays(days) { sourceDay in
                    let address = guide == .nhl ? "https://api-web.nhle.com/v1/schedule/\(sourceDay)"
                        : "https://statsapi.mlb.com/api/v1/schedule?sportId=1&date=\(sourceDay)&hydrate=broadcasts"
                    let data = try await self.fetch(URL(string: address)!)
                    return try guide == .nhl ? LeagueFeedDecoder.nhl(data, expectedDay: sourceDay) : LeagueFeedDecoder.mlb(data, expectedDay: sourceDay)
                }
                source = guide == .nhl ? "NHL.com" : "MLB.com"
                limited = guide == .nhl // The league TV list can omit streaming options.
            } catch {
                try Task.checkCancellation()
                games = try await fetchESPNDays(days, guide: guide)
                source = "ESPN · \(guide.title) fallback"; limited = true
            }
        } else {
            games = try await fetchESPNDays(days, guide: guide)
            source = "ESPN · \(guide.title)"; limited = true
        }
        var seen = Set<String>()
        let selected = games.filter { game in
            let inWindow: Bool
            if let time = game.start { inWindow = time >= start && time < end }
            else { inWindow = game.scheduleDay >= Dates.key(start, timeZone: timeZone) && game.scheduleDay < Dates.key(end, timeZone: timeZone) }
            return inWindow && seen.insert(game.id).inserted
        }
        var snapshot = ScheduleSnapshot(games: selected.sorted {
            if guide == .nfl && $0.isBroncos != $1.isBroncos { return $0.isBroncos }
            let dayA = $0.start.map { Dates.key($0, timeZone: timeZone) } ?? $0.scheduleDay
            let dayB = $1.start.map { Dates.key($0, timeZone: timeZone) } ?? $1.scheduleDay
            if dayA != dayB { return dayA < dayB }
            let a = $0.start ?? .distantFuture, b = $1.start ?? .distantFuture
            return a == b ? $0.id < $1.id : a < b
        }, day: Dates.key(day, timeZone: timeZone), timeZone: timeZone.identifier,
            source: source, limitedCoverage: limited)
        snapshot.guide = guide
        return snapshot
    }
    private func fetchESPNDays(_ days: [String], guide: ScheduleGuide) async throws -> [Game] {
        do {
            return try await fetchDays(days) { day in
                let address = "https://site.api.espn.com/apis/site/v2/sports/\(guide.espnPath)/scoreboard?dates=\(day.replacingOccurrences(of: "-", with: ""))&limit=100"
                let games = try FeedDecoder.espn(await self.fetch(URL(string: address)!), guide: guide)
                guard games.allSatisfy({ $0.scheduleDay == day }) else { throw FeedError.invalid }
                return games
            }
        } catch {
            try Task.checkCancellation()
            return try await fetchDays(days) { day in
                var schedule = try await self.fetchESPNWebsite(day: day, guide: guide)
                if case .week(let week) = schedule {
                    schedule = try await self.fetchESPNWebsite(day: day, guide: guide, week: week)
                }
                guard case .games(let games) = schedule,
                      games.allSatisfy({ $0.scheduleDay == day }) else { throw FeedError.invalid }
                return games
            }
        }
    }
    private func fetchESPNWebsite(day: String, guide: ScheduleGuide, week: ESPNWebsite.Week? = nil) async throws -> ESPNWebsite.Schedule {
        let data = try await fetch(ESPNWebsite.url(guide: guide, day: day, week: week))
        return try ESPNWebsite.decode(data, guide: guide, day: day)
    }
    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 Tipoff/0.4", forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FeedError.invalid }
        guard http.statusCode == 200 else { throw FeedError.http(http.statusCode) }
        return data
    }
    private func fetchDays(_ days: [String], fetchDay: (String) async throws -> [Game]) async throws -> [Game] {
        // The Linux runtime stalled when failed NBA requests shared a session
        // concurrently. A failed date can now move directly to the next source.
        var games: [Game] = []
        for day in days {
            try Task.checkCancellation()
            games += try await fetchDay(day)
        }
        return games
    }
}

public struct ScheduleCache: Sendable {
    public let directory: URL
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tipoff/Schedules", isDirectory: true)
    }
    private func url(day: String, timeZone: String, guide: ScheduleGuide = .nba) -> URL {
        let zone = timeZone.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("\(guide == .nba ? "" : guide.rawValue + "-")\(day)-\(zone).json")
    }
    public func read(day: String, timeZone: String, guide: ScheduleGuide = .nba) -> ScheduleSnapshot? {
        guard let data = try? Data(contentsOf: url(day: day, timeZone: timeZone, guide: guide)),
              let snapshot = try? JSONDecoder().decode(ScheduleSnapshot.self, from: data),
              snapshot.day == day, snapshot.timeZone == timeZone, snapshot.selectedGuide == guide else { return nil }
        return snapshot
    }
    public func write(_ snapshot: ScheduleSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url(day: snapshot.day, timeZone: snapshot.timeZone, guide: snapshot.selectedGuide), options: .atomic)
        // Bound the cache; retain at most 45 daily snapshots.
        let files = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]).filter { $0.pathExtension == "json" }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(45) { try? FileManager.default.removeItem(at: file) }
    }
}
