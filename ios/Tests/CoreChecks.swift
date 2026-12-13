import Foundation

@main
struct CoreChecks {
    static func main() throws {
        let at = try required(CrawlDate.decode("2026-12-19T00:00:00.123456+00:00"))
        let encoded = CrawlDate.encode(at)
        let roundTrip = try required(CrawlDate.decode(encoded))
        check(abs(roundTrip.timeIntervalSince(at)) < 0.000002,"PostgreSQL timestamps round trip")
        let year = try Backend.decoder().decode([CatalogueEntry].self,from:Data("""
          [{"id":"c1","slug":"2026","year":2026,"name":"Crawl","status":"live"}]
        """.utf8))
        check(year.first?.slug == "2026","real event catalogue shape decodes")
        let data = try Backend.decoder().decode(Snapshot.self,from:Data("""
          {
            "event":{"id":"c1","name":"Crawl","edition":16,"status":"live","active_bar_id":"v1",
            "starts_at":"2026-12-19T00:00:00+00:00","sharing_starts_at":"2026-12-18T23:00:00+00:00","sharing_ends_at":"2026-12-19T10:59:00+00:00"},
            "me":{"id":"m1","role":"participant","share_drink_total":false,"location_sharing_enabled":true},
            "profile":{"id":"u1","display_name":"Santa"},
            "bars":[{"id":"v1","name":"First","position":1,"status":"upcoming","checkins":1},
            {"id":"v2","name":"Skip","position":2,"status":"skipped","checkins":0},
            {"id":"v3","name":"Next","position":3,"status":"optional","checkins":0}],
            "checkins":[{"id":"ci","bar_id":"v1","checked_in_at":"2026-12-19T00:00:00+00:00"}],
            "drinks":[{"id":"w1","drink_type":"water","logged_at":"2026-12-19T00:00:00+00:00"}],
            "locations":[{"participant_id":"m1","latitude":-41.29,"longitude":174.77,"captured_at":"2026-12-19T00:00:00+00:00","accuracy_metres":20}],
            "announcements":[],"scoreboard":[],"people":[],"invites":[]
          }
        """.utf8))
        check(data.current?.id == "v1" && data.next?.id == "v3","route skips unavailable stops without assuming count")
        check(data.event.sharingOpen(at:at),"location is available during the window")
        check(!data.event.sharingOpen(at:data.event.sharingEndsAt),"the sharing end is exclusive")
        check(data.offlineCopy.locations.isEmpty && data.offlineCopy.drinks.isEmpty,"offline itinerary excludes precise location and personal log")
        check(data.locations[0].subtitle(at:at.addingTimeInterval(340)).contains("Gone walkabout"),"location freshness labels old pins")
        let pending = [
            Mutation(op:"checkin",values:["bar":.string("v1")],now:at,id:"replay"),
            Mutation(op:"drink",values:["type":.string("water")],now:at,id:"w1"),
            Mutation(op:"undo",values:["target":.string("w1")],now:at,id:"undo"),
        ]
        let result = Entries(base:data,pending:pending)
        check(result.checkins.count == 1 && result.drinks.isEmpty,"offline replay neither duplicates check-ins nor restores an undone drink")
        let toEncode = try JSONEncoder().encode(["body":JSON.object(pending[0].body)])
        check(String(decoding:toEncode,as:UTF8.self).contains("v1"),"native RPC JSON encodes real identifiers")
    }

    static func check(_ value: Bool,_ name: String) {
        precondition(value,"FAIL "+name)
        print("PASS "+name)
    }
    static func required<T>(_ item: T?) throws -> T {
        guard let item else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
}
