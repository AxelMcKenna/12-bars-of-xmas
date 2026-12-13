import Foundation

enum JSON: Codable, Sendable {
    case string(String), bool(Bool), number(Double), null, object([String: JSON]), array([JSON])

    init(from decoder: Decoder) throws {
        let one = try decoder.singleValueContainer()
        if one.decodeNil() { self = .null }
        else if let value = try? one.decode(Bool.self) { self = .bool(value) }
        else if let value = try? one.decode(Double.self) { self = .number(value) }
        else if let value = try? one.decode(String.self) { self = .string(value) }
        else if let value = try? one.decode([String: JSON].self) { self = .object(value) }
        else { self = .array(try one.decode([JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var one = encoder.singleValueContainer()
        switch self {
        case .string(let value): try one.encode(value)
        case .bool(let value): try one.encode(value)
        case .number(let value): try one.encode(value)
        case .null: try one.encodeNil()
        case .object(let value): try one.encode(value)
        case .array(let value): try one.encode(value)
        }
    }

    static func text(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
    static func numeric(_ value: Double?) -> JSON { value.map(JSON.number) ?? .null }
}
typealias Payload = [String: JSON]

enum DrinkKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case beer, cider, wine, cocktail, shot, otherAlcohol = "other_alcohol", water, otherNonAlcohol = "other_non_alcohol"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .otherAlcohol: "Other drink"
        case .otherNonAlcohol: "Non-alcoholic"
        default: rawValue.capitalized
        }
    }
    var isAlcoholic: Bool { self != .water && self != .otherNonAlcohol }
}

struct Session: Codable, Sendable {
    struct User: Codable, Sendable { let id: String; let email: String? }
    let accessToken: String
    let refreshToken: String
    let expiresAt: Double?
    let user: User
    var needsRefresh: Bool { (expiresAt ?? 0) < Date().timeIntervalSince1970 + 90 }
}
struct Profile: Codable, Sendable {
    let id: String
    let displayName: String
    let avatarPath: String?
}
struct Membership: Codable, Sendable {
    let id: String
    let role: String
    let shareDrinkTotal: Bool
    let locationSharingEnabled: Bool
    let quickDrink: DrinkKind?
    var organiser: Bool { role == "organiser" }
}
struct Crawl: Codable, Sendable {
    let id: String
    let name: String
    let edition: Int
    let status: String
    let activeBarId: String?
    let startsAt: Date
    let sharingStartsAt: Date
    let sharingEndsAt: Date
    let organiserContact: String?
    let taxiUrl: String?
    let rideshareUrl: String?
    var live: Bool { status == "live" }
    func sharingOpen(at date: Date = .now) -> Bool {
        (status == "scheduled" || live) && date >= sharingStartsAt && date < sharingEndsAt
    }
}
struct Venue: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let position: Int
    let address: String?
    let latitude: Double?
    let longitude: Double?
    let plannedArrival: Date?
    let status: String
    let checkins: Int
}
struct Checkin: Codable, Sendable {
    let id: String
    let barId: String
    let checkedInAt: Date
}
struct Drink: Codable, Identifiable, Sendable {
    let id: String
    let drinkType: DrinkKind
    let loggedAt: Date
}
struct Announcement: Codable, Identifiable, Sendable {
    let id: String
    let message: String
    let expiresAt: Date?
}
struct LocationPin: Codable, Identifiable, Sendable {
    let participantId: String
    let latitude: Double
    let longitude: Double
    let capturedAt: Date
    let accuracyMetres: Double
    var id: String { participantId }
    func age(at date: Date) -> Int { Int(max(0,date.timeIntervalSince(capturedAt))) }
    func subtitle(at date: Date) -> String {
        let seconds = age(at: date)
        if seconds >= 300 { return "Gone walkabout · \(seconds / 60) min ago" }
        if seconds >= 60 { return "Last seen \(seconds / 60) min ago" }
        return "Updated \(seconds) sec ago"
    }
}
struct Score: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let avatarPath: String?
    let bars: Int
    let water: Int
    let drinks: Int?
    let checkin: String?
}
struct Person: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let role: String
    let status: String
}
struct Invitation: Codable, Identifiable, Sendable {
    let id: String
    let expiresAt: Date
    let maxUses: Int?
    let uses: Int
    let revokedAt: Date?
}
struct Snapshot: Codable, Sendable {
    let event: Crawl
    let me: Membership
    let profile: Profile
    let bars: [Venue]
    var checkins: [Checkin]
    var drinks: [Drink]
    var announcements: [Announcement]
    var locations: [LocationPin]
    var scoreboard: [Score]
    var people: [Person]
    var invites: [Invitation]
    var current: Venue? { bars.first { $0.id == event.activeBarId } }
    var next: Venue? {
        let position = current?.position ?? 0
        return bars.first { $0.position > position && !["skipped","visited"].contains($0.status) }
    }
    var offlineCopy: Snapshot {
        var copy = self
        copy.checkins = []
        copy.drinks = []
        copy.announcements = []
        copy.locations = []
        copy.scoreboard = []
        copy.people = []
        copy.invites = []
        return copy
    }
}
struct ReactionCount: Codable, Identifiable, Sendable {
    let reaction: String
    let count: Int
    let mine: Bool
    var id: String { reaction }
}
struct Post: Codable, Identifiable, Sendable {
    let reported: Bool?
    let id: String
    let kind: String
    let name: String
    let message: String
    let mine: Bool
    let path: String?
    let venue: String?
    let createdAt: Date
    let reactions: [ReactionCount]
}
struct Award: Codable, Identifiable, Sendable {
    let id: String
    let award: String
    let name: String
    let score: Int
    var title: String {
        switch award {
        case "best_santa": "Best Santa"
        case "route_champion": "Route Champion"
        case "water_champion": "Water Champion"
        default: award
        }
    }
}
struct Community: Codable, Sendable {
    var posts: [Post]
    let votingUntil: Date?
    let awardsAt: Date?
    let myVote: String?
    let tradition: String
    let tribute: String
    let recap: String
    let awards: [Award]
}
struct ArchiveEntry: Codable, Identifiable, Sendable {
    let id: String
    let slug: String
    let year: Int
    let edition: Int
    let name: String
    let startsAt: Date
    let recap: String
    let tradition: String
    let tribute: String
    let checkedIn: Int
    let water: Int
    let drinks: Int
    let participants: Int
    let awards: [Award]
}
struct CatalogueEntry: Codable, Identifiable, Sendable {
    let id: String
    let slug: String
    let year: Int
    let name: String
    let status: String
}
struct ActionResult: Codable, Sendable {
    let ok: Bool?
    let error: String?
    let code: String?
}
struct Bootstrap: Codable, Sendable {
    let member: Bool
    let profile: Profile?
}

struct Mutation: Codable, Identifiable, Sendable {
    let id: String
    let op: String
    let body: Payload
    var failure: String?
    init(op: String, values: Payload, now: Date = .now, id: String = UUID().uuidString.lowercased()) {
        self.id = id
        self.op = op
        self.body = values.merging(["id": .string(id), "at": .string(CrawlDate.encode(now))]) { _, new in new }
        self.failure = nil
    }
    func value(_ key: String) -> String? {
        if case .string(let value) = body[key] { return value }
        return nil
    }
}
struct Entries {
    var checkins: [Checkin]
    var drinks: [Drink]
    init(base: Snapshot, pending: [Mutation]) {
        checkins = base.checkins
        var drinksById = Dictionary(uniqueKeysWithValues: base.drinks.map { ($0.id, $0) })
        for item in pending where item.failure == nil {
            guard let at = item.value("at").flatMap(CrawlDate.decode) else { continue }
            switch item.op {
            case "checkin":
                if let bar = item.value("bar"), !checkins.contains(where: { $0.barId == bar }) {
                    checkins.append(Checkin(id: item.id, barId: bar, checkedInAt: at))
                }
            case "drink":
                if let type = item.value("type").flatMap(DrinkKind.init(rawValue:)) {
                    drinksById[item.id] = Drink(id: item.id, drinkType: type, loggedAt: at)
                }
            case "undo":
                if let target = item.value("target") { drinksById[target] = nil }
            default: break
            }
        }
        drinks = drinksById.values.sorted {
            $0.loggedAt == $1.loggedAt ? $0.id > $1.id : $0.loggedAt > $1.loggedAt
        }
    }
}
enum CrawlDate {
    static let zone = TimeZone(identifier: "Pacific/Auckland") ?? .gmt
    static func decode(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle(timeZoneSeparator: .colon).parse(value))
    }
    static func encode(_ date: Date) -> String {
        let microseconds = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        let fraction = (microseconds % 1_000_000 + 1_000_000) % 1_000_000
        let seconds = Date(timeIntervalSince1970: Double(microseconds - fraction) / 1_000_000)
        let iso = seconds.ISO8601Format(.iso8601(timeZone: .gmt))
        return String(iso.dropLast()) + String(format:".%06lldZ",fraction)
    }
    static func time(_ date: Date) -> String {
        let format = DateFormatter()
        format.timeZone = zone
        format.locale = Locale(identifier: "en_NZ")
        format.dateFormat = "h:mm a"
        return format.string(from: date)
    }
    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.timeZone = zone
        format.locale = Locale(identifier: "en_NZ")
        format.dateFormat = "EEEE d MMMM"
        return format.string(from: date)
    }
}
