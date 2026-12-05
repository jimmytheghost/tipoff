import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import TipoffCore

private func websiteFixture(_ sport: String) throws -> Data {
    let url = Bundle.module.url(forResource: "espn-website-\(sport).json", withExtension: nil, subdirectory: "Fixtures")!
    return try Data(contentsOf: url)
}

@Test func espnWebsitePreservesNbaListingsAndRejectsAnUnconfirmedDay() throws {
    let data = try websiteFixture("nba")
    guard case .games(let games) = try ESPNWebsite.decode(data, guide: .nba, day: "2026-12-05") else {
        Issue.record("Expected a daily schedule")
        return
    }
    #expect(games.count == 2)
    #expect(games.allSatisfy { $0.broadcasts == [Broadcast(name: "Prime Video", category: "National")] })
    #expect(throws: (any Error).self) { try ESPNWebsite.decode(data, guide: .nba, day: "2026-12-06") }
    #expect(throws: (any Error).self) { try ESPNWebsite.decode(data, guide: .wnba, day: "2026-12-05") }
    #expect(throws: (any Error).self) { try FeedDecoder.espn(Data(#"{"events":[]}"#.utf8)) }
}

@Test func espnWebsiteChecksTheNflWeekBeforeAcceptingAnEmptyDay() throws {
    let fixture = String(decoding: try websiteFixture("nfl"), as: UTF8.self)
    for (day, expected) in [("2026-12-06", 1), ("2026-12-05", 0)] {
        let data = Data(fixture.replacingOccurrences(of: "20261206", with: day.replacingOccurrences(of: "-", with: "")).utf8)
        guard case .games(let games) = try ESPNWebsite.decode(data, guide: .nfl, day: day) else {
            Issue.record("Expected the games for the requested day")
            continue
        }
        #expect(games.count == expected)
        #expect(games.allSatisfy { $0.isBroncos })
    }
    let earlier = Data(fixture.replacingOccurrences(of: "20261206", with: "20260825").utf8)
    guard case .week(let week) = try ESPNWebsite.decode(earlier, guide: .nfl, day: "2026-08-25") else {
        Issue.record("Expected the earlier preseason week")
        return
    }
    #expect(week == ESPNWebsite.Week(year: 2026, season: 1, number: 3))
    let outside = Data(fixture.replacingOccurrences(of: "20261206", with: "20250825").utf8)
    #expect(throws: (any Error).self) { try ESPNWebsite.decode(outside, guide: .nfl, day: "2025-08-25") }
}

@Test func espnWebsiteNhlRequiresAnExplicitDatedSchedule() throws {
    let data = Data(#"{"content":{"league":"nhl","activeDate":"20261205","schedule":{"20261205":{"apiDate":"20261205","games":[]}}}}"#.utf8)
    guard case .games(let games) = try ESPNWebsite.decode(data, guide: .nhl, day: "2026-12-05") else {
        Issue.record("Expected a daily schedule")
        return
    }
    #expect(games.isEmpty)
    #expect(throws: (any Error).self) { try ESPNWebsite.decode(data, guide: .nhl, day: "2026-12-06") }
    let missing = Data(#"{"content":{"league":"nhl","activeDate":"20261205","schedule":{}}}"#.utf8)
    #expect(throws: (any Error).self) { try ESPNWebsite.decode(missing, guide: .nhl, day: "2026-12-05") }
}

private final class ESPNBlockedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let url = request.url!
            let status = url.host == "cdn.espn.com" ? 200 : 403
            let body: Data
            switch url.path {
            case "/core/nba/scoreboard/_/date/20261205":
                body = try websiteFixture("nba")
            case "/core/nba/scoreboard/_/date/20261206":
                body = Data(#"{"content":{"league":"nba","dateParams":{"date":"20261206"},"sbData":{"leagues":[{"abbreviation":"NBA"}],"events":[]}}}"#.utf8)
            default:
                body = Data()
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@Test func nbaProviderRestoresMountainListingsWhenBothUsualHostsFail() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ESPNBlockedProtocol.self]
    let provider = ScheduleProvider(session: URLSession(configuration: config))
    let result = try await provider.load(day: Dates.parse("2026-12-05T19:00:00Z")!, timeZone: TimeZone(identifier: "America/Denver")!)
    #expect(result.games.map(\.awayCode) == ["BOS", "MEM"])
    #expect(result.source == "ESPN fallback" && result.limitedCoverage)
}
