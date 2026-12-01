import Foundation
import Testing
@testable import ito_runner

@Suite("Shelf and tile catalog contract")
struct HomeShelfTests {
    private func item(_ key: String = "m") -> ShelfItem {
        ShelfItem(entry: .manga(Manga(key: key, title: "M")))
    }

    private func rule(_ value: HomeComponentValue) -> CatalogContractViolation.Rule? {
        do {
            try CatalogValidation.home(HomeLayout(components: [HomeComponent(value: value)]))
            return nil
        } catch let violation as CatalogContractViolation {
            return violation.rule
        } catch {
            Issue.record("Unexpected error: \(error)")
            return nil
        }
    }

    private func shelf(_ items: [ShelfItem]) -> HomeComponentValue {
        .shelf(ShelfComponent(style: 0, items: items))
    }

    @Test func stylesAreRawAndAllFieldsRoundTrip() throws {
        let encoder = ItoPostcardEncoder(abiVersion: 3)
        let decoder = ItoPostcardDecoder(abiVersion: 3)
        for style: Int32 in [0, 1, 2, 3, -1, .max] {
            let component = ShelfComponent(style: style, items: [ShelfItem(
                entry: item().entry, rank: 999, rating: 10,
                updates: [ShelfUpdate(number: 1_000_000, title: "Update", date: -CatalogLimits.maxAbsDate, locked: true),
                          ShelfUpdate(number: 999_999, locked: false)],
                banner: "HTTPS://example.test/banner", caption: "New")],
                listing: Listing(id: "all", name: "All", kind: -1))
            let bytes = try encoder.encode(HomeComponentValue.shelf(component))
            #expect(bytes.first == 18)
            guard case .shelf(let decoded) = try decoder.decode(HomeComponentValue.self, from: bytes) else {
                Issue.record("Not a shelf"); return
            }
            #expect(decoded.style == style)
            #expect(decoded.items[0].updates.count == 2)
            #expect(decoded.items[0].updates[0].number == 1_000_000)
            #expect(decoded.items[0].updates[0].date == -CatalogLimits.maxAbsDate)
            #expect(decoded.items[0].updates[0].locked)
            #expect(decoded.items[0].updates[1].number == 999_999)
            #expect(!decoded.items[0].updates[1].locked)
            #expect(decoded.listing?.kind == -1)
            #expect(try encoder.encode(HomeComponentValue.shelf(decoded)) == bytes)
            #expect(rule(.shelf(decoded)) == nil)
        }
        #expect(HomeComponentValue.CodingKeys.featured.rawValue == 17)
        #expect(HomeComponentValue.CodingKeys.shelf.rawValue == 18)
        #expect(HomeComponentValue.CodingKeys.tiles.rawValue == 19)
        #expect(HomeFeatures.shelves.rawValue == 2)
        #expect(!HomeFeatures.shelves.contains(.featured))
    }

    @Test func collectionEdgesAndExactIdentities() {
        #expect(rule(shelf([])) == .countShelfItems)
        #expect(rule(shelf((0..<50).map { item("\($0)") })) == nil)
        #expect(rule(shelf((0..<51).map { item("\($0)") })) == .countShelfItems)
        #expect(rule(shelf([item(), item()])) == .duplicateKey)
        #expect(rule(shelf([item(), ShelfItem(entry: .anime(Anime(key: "m", title: "A")))])) == nil)
        #expect(rule(shelf([item("\u{e9}"), item("e\u{301}")])) == nil)
        #expect(rule(.tiles([])) == .countTiles)
        let tile = Tile(title: "Open", value: .url("https://example.test"))
        #expect(rule(.tiles(Array(repeating: tile, count: 40))) == nil)
        #expect(rule(.tiles(Array(repeating: tile, count: 41))) == .countTiles)
    }

    @Test func shelfFirstViolationOrder() {
        var broken = item()
        broken.banner = "file://x"
        broken.caption = ""
        broken.rank = 0
        broken.rating = .nan
        broken.updates = [ShelfUpdate(number: -1, title: "", date: .infinity)]
        #expect(rule(shelf([broken, item()])) == .urlScheme)
        broken.banner = ""
        #expect(rule(shelf([broken])) == .lengthURL)
        broken.banner = nil
        #expect(rule(shelf([broken])) == .lengthText)
        broken.caption = nil
        #expect(rule(shelf([broken])) == .numberRange)
        broken.rank = nil
        broken.rating = nil
        #expect(rule(shelf([broken])) == .numberRange)
        broken.updates[0].number = nil
        #expect(rule(shelf([broken])) == .lengthText)
        broken.updates[0].title = nil
        #expect(rule(shelf([broken])) == .numberDate)
        broken.updates = [ShelfUpdate()]
        #expect(rule(shelf([broken])) == .numberRange)
        // The count is checked before any update's fields, and updates are checked in order.
        broken.updates = Array(repeating: ShelfUpdate(), count: CatalogLimits.shelfUpdates + 1)
        #expect(rule(shelf([broken])) == .countShelfUpdates)
        broken.updates = [ShelfUpdate(number: 1), ShelfUpdate(number: 2, title: ""), ShelfUpdate(number: -1)]
        #expect(rule(shelf([broken])) == .lengthText)
        broken.updates = [ShelfUpdate(number: 1), ShelfUpdate(number: -1), ShelfUpdate(title: "")]
        #expect(rule(shelf([broken])) == .numberRange)
    }

    @Test func updateCountBoundary() {
        var value = item()
        value.updates = (0..<CatalogLimits.shelfUpdates).map { ShelfUpdate(number: Double($0), locked: $0 % 2 == 0) }
        #expect(rule(shelf([value])) == nil)
        value.updates.append(ShelfUpdate(number: 9))
        #expect(rule(shelf([value])) == .countShelfUpdates)
        #expect(CatalogContractViolation.Rule.countShelfUpdates.rawValue == "count.shelf_updates")
        #expect(CatalogLimits.shelfUpdates == 4)
    }

    @Test func updatesAndLockedHaveTheSDKWireLayout() throws {
        let encoder = ItoPostcardEncoder(abiVersion: 3)
        // Absent number, title and date are one zero byte each, then the locked byte.
        #expect(try encoder.encode(ShelfUpdate()) == [0, 0, 0, 0])
        #expect(try encoder.encode(ShelfUpdate(locked: true)) == [0, 0, 0, 1])
        // A list is its varint length followed by its elements in order.
        #expect(try encoder.encode([ShelfUpdate(), ShelfUpdate(locked: true)]) == [2, 0, 0, 0, 0, 0, 0, 0, 1])
    }

    @Test func numericAndUTF8Boundaries() {
        for invalid in [-Double.infinity, .infinity, .nan, -0.1, 10.1] {
            var value = item()
            value.rating = invalid
            #expect(rule(shelf([value])) == .numberRange)
        }
        for invalid in [-Double.infinity, .infinity, .nan, -0.1, 1_000_001] {
            var value = item()
            value.updates = [ShelfUpdate(number: invalid)]
            #expect(rule(shelf([value])) == .numberRange)
        }
        var value = item()
        value.caption = String(repeating: "é", count: 32)
        value.updates = [ShelfUpdate(title: String(repeating: "é", count: 128))]
        #expect(rule(shelf([value])) == nil)
        value.caption = String(repeating: "é", count: 32) + "a"
        #expect(rule(shelf([value])) == .lengthText)
        value.caption = nil
        value.updates = [ShelfUpdate(title: String(repeating: "é", count: 128) + "a")]
        #expect(rule(shelf([value])) == .lengthText)
    }

    @Test func tileFirstViolationOrderAndDestinations() {
        var tile = Tile(title: "", value: .url("file://x"), image: "", accent: 0x1000000)
        #expect(rule(.tiles([tile])) == .lengthText)
        tile.title = "Open"
        #expect(rule(.tiles([tile])) == .lengthURL)
        tile.image = "file://x"
        #expect(rule(.tiles([tile])) == .urlScheme)
        tile.image = nil
        #expect(rule(.tiles([tile])) == .colorRange)
        tile.accent = 0xffffff
        #expect(rule(.tiles([tile])) == .urlScheme)
        tile.value = .url("")
        #expect(rule(.tiles([tile])) == .lengthURL)
        tile.value = .listing(Listing(id: "", name: "", kind: .max))
        #expect(rule(.tiles([tile])) == nil)
        tile.value = .manga(Manga(key: "m", title: "M", chapters: [Chapter(key: "")]))
        #expect(rule(.tiles([tile])) == .lengthKey)
    }

    @Test func carriedEntriesAreCheckedBeforeDecorationWithoutChangingLegacyLinks() {
        let entry = Manga(key: "m", title: "M", chapters: [Chapter(key: "")])
        let invalid = ShelfItem(entry: .manga(entry), banner: "file://x")
        #expect(rule(shelf([invalid])) == .lengthKey)
        #expect(rule(.links([Link(title: "", value: .url("file://x"))])) == nil)
        #expect(rule(.bigScroller([], nil)) == nil)
        #expect(rule(.mangaList(false, -1, [], nil)) == nil)
    }

    @Test func carriedCatalogErrorsAreRejectedInTilesAndLegacyLinks() {
        let catalog = ChapterCatalog(scope: .visible, completeness: .complete)
        let cases: [([Chapter]?, CatalogContractViolation.Rule)] = [
            ([Chapter(key: "same"), Chapter(key: "same")], .duplicateKey),
            ([Chapter(key: "chapter", chapter: .infinity)], .numberRange),
            (nil, .catalogWithoutChapters)
        ]
        for (chapters, expected) in cases {
            let values: [LinkValue] = [
                .manga(Manga(key: "m", title: "M", chapters: chapters, catalog: catalog)),
                .novel(Novel(key: "n", title: "N", chapters: chapters, catalog: catalog))
            ]
            for value in values {
                #expect(rule(.tiles([Tile(title: "Open", value: value)])) == expected)
                #expect(rule(.links([Link(title: "", value: value)])) == expected)
            }
        }
    }

    @Test func legacyLinksTolerateAbsentValuesLabelsAndNonWebURLs() {
        #expect(rule(.links([
            Link(title: ""),
            Link(title: String(repeating: "x", count: CatalogLimits.shelfTextBytes + 1), value: .url("file:///legacy")),
            Link(title: "", value: .url(""))
        ])) == nil)
    }

    @Test func entryTraversalIncludesEveryShelfAndEntryValuedTile() {
        let values: [Tile] = [
            Tile(title: "M", value: .manga(Manga(key: "m", title: "M"))),
            Tile(title: "A", value: .anime(Anime(key: "a", title: "A"))),
            Tile(title: "N", value: .novel(Novel(key: "n", title: "N"))),
            Tile(title: "URL", value: .url("https://example.test")),
            Tile(title: "Listing", value: .listing(Listing(id: "all", name: "All", kind: 0)))
        ]
        #expect(HomeComponentValue.tiles(values).entries.map(\.kind) == [.manga, .anime, .novel])
        #expect(shelf([item("1"), item("2")]).entries.map(\.key) == ["1", "2"])
    }
}
