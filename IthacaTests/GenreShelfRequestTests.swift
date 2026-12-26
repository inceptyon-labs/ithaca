import Foundation
import Testing
@testable import Ithaca

/// Genre shelves ask the server for a genre's titles. They must not fall back
/// to reading a library title by title, which is one request each.
@Suite("Genre shelf requests")
@MainActor
struct GenreShelfRequestTests {
    /// Section 1 has a single Horror title besides the watched one; section 2
    /// has no Horror at all.
    private func stub(horrorTitles: Int = 1, hasGenreList: Bool = true) throws -> PlexServerStub {
        let viewedAt = Int(Date().timeIntervalSince1970) - 3600
        return try PlexServerStub { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            func movie(_ key: Int, _ genre: String) -> String {
                #"{"ratingKey":"\#(key)","key":"/library/metadata/\#(key)","type":"movie","title":"Movie \#(key)","Genre":[{"tag":"\#(genre)"}]}"#
            }
            switch url.path {
            case "/library/sections":
                return #"""
                    {"MediaContainer":{"Directory":[
                      {"key":"1","title":"Movies","type":"movie","agent":"tv.plex.agents.movie"},
                      {"key":"2","title":"Kids","type":"movie","agent":"tv.plex.agents.movie"}]}}
                    """#
            case "/library/sections/1/filters", "/library/sections/2/filters":
                guard hasGenreList else { return #"{"MediaContainer":{"Directory":[]}}"# }
                let section = url.pathComponents[3]
                return #"{"MediaContainer":{"Directory":[{"filter":"genre","key":"/library/sections/\#(section)/genre","title":"Genre"}]}}"#
            case "/library/sections/1/genre":
                return #"{"MediaContainer":{"Directory":[{"key":"7","title":"Horror"}]}}"#
            case "/library/sections/2/genre":
                return #"{"MediaContainer":{"Directory":[{"key":"8","title":"Family"}]}}"#
            case "/status/sessions/history/all":
                guard value("librarySectionID") == "1", value("X-Plex-Container-Start") == "0" else {
                    return #"{"MediaContainer":{"size":0}}"#
                }
                return #"{"MediaContainer":{"Metadata":[{"historyKey":"/h/1","ratingKey":"1","type":"movie","title":"Movie 1","viewedAt":\#(viewedAt),"accountID":1}]}}"#
            case "/library/metadata/1":
                return #"{"MediaContainer":{"Metadata":[\#(movie(1, "Horror"))]}}"#
            case "/library/sections/1/all" where value("genre") == "7" || !hasGenreList:
                let start = value("X-Plex-Container-Start").flatMap(Int.init) ?? 0
                let size = value("X-Plex-Container-Size").flatMap(Int.init) ?? 0
                let page = (0..<horrorTitles).dropFirst(start).prefix(size).map { movie(100 + $0, "Horror") }
                return #"{"MediaContainer":{"size":\#(page.count),"totalSize":\#(horrorTitles),"Metadata":[\#(page.joined(separator: ","))]}}"#
            case "/library/sections/1/all", "/library/sections/2/all":
                return #"{"MediaContainer":{"size":2,"totalSize":2,"Metadata":[\#(movie(3, "Drama")),\#(movie(4, "Drama"))]}}"#
            default:
                return nil
            }
        }
    }

    private func library(on stub: PlexServerStub) throws -> PlexLibrary {
        try stub.service.decodeJSON(
            PlexLibrary.self,
            from: Data(#"{"key":"1","title":"Movies","type":"movie","agent":"tv.plex.agents.movie"}"#.utf8),
            serverID: stub.serverID
        )
    }

    private func isFiltered(_ url: URL) -> Bool { url.query?.contains("genre=7") == true }

    @Test("A library page trusts a short answer from the server's genre filter")
    func libraryShelves() async throws {
        let stub = try stub()
        _ = try await LibraryRecommendationEngine(library: library(on: stub), plexService: stub.service)
            .loadResult(itemsPerShelf: 10)
        let listings = stub.requests(to: "/library/sections/1/all")
        #expect(!listings.isEmpty)
        #expect(listings.allSatisfy(isFiltered))
    }

    /// The page order changes daily, so several days cover both orders.
    /// Pages hold 40 titles with a genre list and 60 without one.
    @Test("A last page with one title on it, read first, doesn't cost the shelf", arguments: [(41, true), (61, false)])
    func shortLastPageFirst(titles: Int, hasGenreList: Bool) async throws {
        let stub = try stub(horrorTitles: titles, hasGenreList: hasGenreList)
        let library = try library(on: stub)
        for day in 0..<8 {
            let now = Date().addingTimeInterval(Double(day) * 86_400)
            let result = try await LibraryRecommendationEngine(
                library: library, plexService: stub.service, nowProvider: { now }
            ).loadResult(itemsPerShelf: 10)
            #expect(result.shelves.first?.items.count == 10, "day \(day)")
            let home = try await HomeRecommendationEngine(plexService: stub.service, nowProvider: { now })
                .loadShelves(itemsPerShelf: 10)
            #expect(home.first?.items.count == 10, "Home, day \(day)")
        }
    }

    @Test("Home trusts it too, and skips a library whose genre list lacks the genre")
    func homeShelves() async throws {
        let stub = try stub()
        _ = try await HomeRecommendationEngine(plexService: stub.service).loadShelves(itemsPerShelf: 10)
        let listings = stub.requests(to: "/library/sections/1/all")
        #expect(!listings.isEmpty)
        #expect(listings.allSatisfy(isFiltered))
        #expect(stub.requests(to: "/library/sections/2/all").isEmpty)
    }
}
