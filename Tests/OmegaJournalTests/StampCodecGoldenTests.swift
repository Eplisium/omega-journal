import Testing
import Foundation
@testable import OmegaJournalCore
@testable import OmegaJournal

/// Golden strings for the trailing `<!-- stamp: … -->` comment. Written against the two
/// separate codecs before they were merged onto one parser: every expectation here is the
/// byte-exact output of the original EntryStampCodec / PlaceStampCodec and the three
/// "add a paragraph before the stamp" sites.
@Suite("Stamp codecs: golden round trips")
struct StampCodecGoldenTests {
    struct SplitCase: Sendable, CustomTestStringConvertible {
        let body: String
        let entry: EntryStamp?
        let place: PlaceStamp?
        let rest: String
        var testDescription: String { body.debugDescription }
    }

    nonisolated static let splitCases: [SplitCase] = [
        SplitCase(body: "Hello", entry: nil, place: nil, rest: "Hello"),
        SplitCase(body: "", entry: nil, place: nil, rest: ""),
        SplitCase(body: "A <!-- comment --> b", entry: nil, place: nil, rest: "A <!-- comment --> b"),
        SplitCase(body: "Hello\n\n<!-- stamp: loc=Paris; wx=Sunny -->",
                  entry: EntryStamp(location: "Paris", weather: "Sunny"),
                  place: PlaceStamp(location: "Paris", weather: "Sunny"), rest: "Hello"),
        SplitCase(body: "Hi\r\n\r\n<!-- stamp: loc=New%20York%3B; wx=Rain; geo=40.7128,-74.0060 -->  \n",
                  entry: EntryStamp(location: "New York;", weather: "Rain", geo: "40.7128,-74.0060"),
                  place: PlaceStamp(location: "New York;", weather: "Rain",
                                    coordinate: PlaceCoordinate(latitude: 40.7128, longitude: -74.006)),
                  rest: "Hi"),
        SplitCase(body: "<!-- stamp: wx=Cloudy -->", entry: EntryStamp(weather: "Cloudy"),
                  place: PlaceStamp(weather: "Cloudy"), rest: ""),
        SplitCase(body: "Body\n\n<!-- stamp: foo=bar; loc=Rome -->", entry: EntryStamp(location: "Rome"),
                  place: PlaceStamp(location: "Rome"), rest: "Body"),
        SplitCase(body: "<!-- stamp: loc=X -->\nmore", entry: nil, place: nil, rest: "<!-- stamp: loc=X -->\nmore"),
        SplitCase(body: "Body\n<!-- stamp: loc=X -->", entry: EntryStamp(location: "X"),
                  place: PlaceStamp(location: "X"), rest: "Body\n"),
        SplitCase(body: "B\n\n<!--stamp:loc=A;wx=B-->", entry: EntryStamp(location: "A", weather: "B"),
                  place: PlaceStamp(location: "A", weather: "B"), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: geo=0,0 -->", entry: EntryStamp(geo: "0,0"), place: PlaceStamp(), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: geo=91,10 -->", entry: EntryStamp(geo: "91,10"), place: PlaceStamp(), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: geo= 12.5 , 7 -->", entry: EntryStamp(geo: " 12.5 , 7"),
                  place: PlaceStamp(coordinate: PlaceCoordinate(latitude: 12.5, longitude: 7)), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: loc=A; loc=B -->", entry: EntryStamp(location: "B"),
                  place: PlaceStamp(location: "B"), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: loc=%ZZ; wx=ok -->", entry: EntryStamp(location: "", weather: "ok"),
                  place: PlaceStamp(location: "", weather: "ok"), rest: "B"),
        SplitCase(body: "Café ☕️\n\n<!-- stamp: loc=Caf%C3%A9 -->", entry: EntryStamp(location: "Café"),
                  place: PlaceStamp(location: "Café"), rest: "Café ☕️"),
        SplitCase(body: "B\n\n<!-- stamp: loc=a=b; LOC=c; loc =d; nokey -->", entry: EntryStamp(location: "a=b"),
                  place: PlaceStamp(location: "a=b"), rest: "B"),
        SplitCase(body: "B\n\n<!-- stamp: -->", entry: EntryStamp(), place: PlaceStamp(), rest: "B"),
    ]

    @Test(arguments: splitCases)
    func splitsBothCodecs(_ c: SplitCase) {
        let e = EntryStampCodec.split(c.body)
        #expect(e.stamp == c.entry)
        #expect(e.rest == c.rest)
        let p = PlaceStampCodec.split(c.body)
        #expect(p.stamp == c.place)
        #expect(p.rest == c.rest)
    }

    struct EntryJoinCase: Sendable, CustomTestStringConvertible {
        let stamp: EntryStamp?
        let rest: String
        let out: String
        var testDescription: String { out.debugDescription }
    }

    nonisolated static let entryJoins: [EntryJoinCase] = [
        EntryJoinCase(stamp: nil, rest: "Hello", out: "Hello"),
        EntryJoinCase(stamp: EntryStamp(), rest: "Hello", out: "Hello"),
        EntryJoinCase(stamp: EntryStamp(location: "Paris", weather: "Sunny 21°"), rest: "Hello",
                      out: "Hello\n\n<!-- stamp: loc=Paris; wx=Sunny 21%C2%B0 -->"),
        EntryJoinCase(stamp: EntryStamp(location: "New York; NY"), rest: "",
                      out: "<!-- stamp: loc=New York%3B NY -->"),
        EntryJoinCase(stamp: EntryStamp(location: " Oslo \n", geo: "40.7128, -74.0060 x"), rest: "R",
                      out: "R\n\n<!-- stamp: loc=Oslo; geo=40.7128,-74.0060 -->"),
        EntryJoinCase(stamp: EntryStamp(location: "  ", weather: "\n"), rest: "R", out: "R"),
        EntryJoinCase(stamp: EntryStamp(geo: "abc"), rest: "R", out: "R"),
        EntryJoinCase(stamp: EntryStamp(location: "Zürich, Café (old) O'Neil/2_+"), rest: "R",
                      out: "R\n\n<!-- stamp: loc=Z%C3%BCrich, Caf%C3%A9 (old) O'Neil/2_+ -->"),
        EntryJoinCase(stamp: EntryStamp(location: "🏠"), rest: "R", out: "R\n\n<!-- stamp: loc=%F0%9F%8F%A0 -->"),
        EntryJoinCase(stamp: EntryStamp(location: "a=b<>-->"), rest: "R",
                      out: "R\n\n<!-- stamp: loc=a%3Db%3C%3E%2D%2D%3E -->"),
    ]

    @Test(arguments: entryJoins)
    func entryJoin(_ c: EntryJoinCase) {
        #expect(EntryStampCodec.join(stamp: c.stamp, rest: c.rest) == c.out)
    }

    struct PlaceJoinCase: Sendable, CustomTestStringConvertible {
        let stamp: PlaceStamp?
        let rest: String
        let out: String
        var testDescription: String { out.debugDescription }
    }

    nonisolated static let placeJoins: [PlaceJoinCase] = [
        PlaceJoinCase(stamp: nil, rest: "Hello", out: "Hello"),
        PlaceJoinCase(stamp: PlaceStamp(location: "Paris", coordinate: PlaceCoordinate(latitude: 48.8566, longitude: 2.3522)),
                      rest: "Body", out: "Body\n\n<!-- stamp: loc=Paris; geo=48.85660,2.35220 -->"),
        PlaceJoinCase(stamp: PlaceStamp(coordinate: PlaceCoordinate(latitude: 0, longitude: 0)), rest: "Body", out: "Body"),
        PlaceJoinCase(stamp: PlaceStamp(weather: "Fog", coordinate: PlaceCoordinate(latitude: -33.8688, longitude: 151.2093)),
                      rest: "", out: "<!-- stamp: wx=Fog; geo=-33.86880,151.20930 -->"),
        PlaceJoinCase(stamp: PlaceStamp(location: "a;b", weather: "c d"), rest: "x",
                      out: "x\n\n<!-- stamp: loc=a%3Bb; wx=c d -->"),
    ]

    @Test(arguments: placeJoins)
    func placeJoin(_ c: PlaceJoinCase) {
        #expect(PlaceStampCodec.join(stamp: c.stamp, rest: c.rest) == c.out)
    }

    @Test func roundTripsAreStable() {
        let bodies = [
            "Hello\n\n<!-- stamp: loc=Paris; wx=Sunny 21%C2%B0 -->",
            "<!-- stamp: loc=New York%3B NY; geo=40.7128,-74.0060 -->",
            "Text\n\n<!-- stamp: loc=Oslo; wx=Snow; geo=59.91390,10.75220 -->",
        ]
        for body in bodies {
            let e = EntryStampCodec.split(body)
            #expect(EntryStampCodec.join(stamp: e.stamp, rest: e.rest) == body)
        }
        // Non-ASCII is always percent-encoded (Foundation ignores non-ASCII in the allowed set).
        // Place re-save normalises coordinates to 5 decimals; entry re-save keeps them raw.
        let raw = "B\n\n<!-- stamp: loc=Rome; geo=41.9,12.5 -->"
        let p = PlaceStampCodec.split(raw)
        #expect(PlaceStampCodec.join(stamp: p.stamp, rest: p.rest) == "B\n\n<!-- stamp: loc=Rome; geo=41.90000,12.50000 -->")
        let e = EntryStampCodec.split(raw)
        #expect(EntryStampCodec.join(stamp: e.stamp, rest: e.rest) == raw)
        // Place output stays readable by the entry codec.
        #expect(EntryStampCodec.split("B\n\n<!-- stamp: loc=Rome; geo=41.90000,12.50000 -->").stamp
                == EntryStamp(location: "Rome", geo: "41.90000,12.50000"))
    }

    @Test func settingPlaceKeepsWeather() {
        let out = PlaceStampCodec.settingPlace("Lyon", coordinate: PlaceCoordinate(latitude: 45.764, longitude: 4.8357),
                                               on: "Day\n\n<!-- stamp: loc=Paris; wx=Rain; geo=48.8566,2.3522 -->")
        #expect(out == "Day\n\n<!-- stamp: loc=Lyon; wx=Rain; geo=45.76400,4.83570 -->")
        #expect(PlaceStampCodec.settingPlace("Home", coordinate: nil, on: "Day") == "Day\n\n<!-- stamp: loc=Home -->")
    }

    // MARK: - The three append sites

    static let stamped = "Body  \n\n<!-- stamp: loc=Paris; geo=48.8566,2.3522 -->"

    @Test func transcriptAppendKeepsRawGeo() {
        #expect(TranscriptText.appending("hello  world", to: Self.stamped)
                == "Body\n\n*Voice memo transcript*\n\nhello world\n\n\n<!-- stamp: loc=Paris; geo=48.8566,2.3522 -->")
        #expect(TranscriptText.appending("x", to: "") == "*Voice memo transcript*\n\nx\n")
        #expect(TranscriptText.appending("   ", to: Self.stamped) == Self.stamped)
        #expect(TranscriptText.appending("x", to: "\n\n<!-- stamp: wx=Sun -->")
                == "*Voice memo transcript*\n\nx\n\n\n<!-- stamp: wx=Sun -->")
    }

    @Test func contextEventsAppendNormalisesGeo() {
        let block = "**Today's calendar**\n- All day · X"
        #expect(ContextFormatting.insertingEvents(block, into: Self.stamped)
                == "Body\n\n**Today's calendar**\n- All day · X\n\n<!-- stamp: loc=Paris; geo=48.85660,2.35220 -->")
        let once = ContextFormatting.insertingEvents(block, into: Self.stamped)
        #expect(ContextFormatting.insertingEvents(block, into: once) == once)
        #expect(ContextFormatting.insertingEvents(block, into: "") == block)
        #expect(ContextFormatting.insertingEvents(block, into: "Plain\n\n\n") == "Plain\n\n" + block)
    }

    @Test func intentAppendTrimsAddition() {
        #expect(IntentEntryQueryLogic.appending("  more \n", to: "Body  \n\n<!-- stamp: wx=Sun -->")
                == "Body\n\nmore\n\n<!-- stamp: wx=Sun -->")
        #expect(IntentEntryQueryLogic.appending(" \n", to: "Body") == "Body")
        #expect(IntentEntryQueryLogic.appending("more", to: "  \n") == "more")
        #expect(IntentEntryQueryLogic.appending("more", to: "\n lead") == "\n lead\n\nmore")
        #expect(IntentEntryQueryLogic.appending("more", to: Self.stamped)
                == "Body\n\nmore\n\n<!-- stamp: loc=Paris; geo=48.85660,2.35220 -->")
    }
}
