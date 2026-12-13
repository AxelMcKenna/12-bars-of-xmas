import Foundation
import Observation
import Network
import UIKit

@MainActor @Observable
final class CrawlStore {
    enum Gate: Equatable { case welcome, email, code, join, loading, ready }

    var gate: Gate = .welcome
    var snapshot: Snapshot?
    var profile: Profile?
    var feed: Community?
    var messages: Community?
    var archive: [ArchiveEntry] = []
    var catalogue: [CatalogueEntry] = []
    var queue: [Mutation] = []
    var email = ""
    var invite = ""
    var slug = "2026"
    var error: String?
    var notice: String?
    var busy = false
    var online = true
    var openCommunityFromPush = false
    var deviceSharing = false
    var backgroundAllowed = false
    var pushAllowed = false

    let api: Backend
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var streamTask: Task<Void,Never>?
    @ObservationIgnored private var timerTask: Task<Void,Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var started = false
    @ObservationIgnored private var scope = UUID()
    @ObservationIgnored private var mediaCache: [String:Data] = [:]

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let address = (info["SUPABASE_URL"] as? String) ?? "https://omwlyeyjwvphddhktmif.supabase.co"
        let key = (info["SUPABASE_PUBLISHABLE_KEY"] as? String) ?? ""
        api = Backend(base: URL(string: address) ?? URL(string:"https://omwlyeyjwvphddhktmif.supabase.co")!, publishableKey: key)
    }
    var userID: String? { session?.user.id }
    var entries: Entries? { snapshot.map { Entries(base: $0, pending: queue) } }
    var isOrganiser: Bool { snapshot?.me.organiser ?? false }

    func start() async {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.online = satisfied
                if satisfied, self.gate == .ready, self.foreground {
                    await self.refresh()
                    await self.flush()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "nz.xmascrawl.path"))
        if let saved = LocalStore.readSession() {
            await api.restore(saved)
            session = saved
            if invite.isEmpty, let preferred = UserDefaults.standard.string(forKey: "xmas.year.\(saved.user.id)") { slug = preferred }
            await bootstrap()
        }
    }
    func scene(active: Bool) {
        foreground = active
        if active && gate == .ready {
            Task { await refresh(); await flush() }
            startRealtime()
        } else if !active {
            streamTask?.cancel()
            timerTask?.cancel()
            streamTask = nil
            timerTask = nil
        }
    }
    func showSignIn() { error = nil; gate = .email }
    func sendCode() async {
        let address = email.trimmingCharacters(in:.whitespacesAndNewlines)
        guard address.contains("@") else { error = "Enter your email address."; return }
        await perform {
            try await api.requestCode(email: address, create: !normalizedInvite().isEmpty)
            gate = .code
        }
    }
    func signIn(password: String) async {
        await perform {
            let value = try await api.signIn(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
            try LocalStore.save(value)
            session = value
            await bootstrap()
        }
    }
    func verify(_ code: String) async {
        guard code.count >= 6, code.count <= 10, code.allSatisfy({ $0.isNumber }) else { error = "Enter the code from your email."; return }
        await perform {
            let value = try await api.verify(email: email.trimmingCharacters(in:.whitespacesAndNewlines), code: code)
            try LocalStore.save(value)
            session = value
            await bootstrap()
        }
    }
    func handleURL(_ url: URL) async {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return }
        let fragment = URLComponents(string: "?" + (parts.fragment ?? ""))?.queryItems ?? []
        let values = (parts.queryItems ?? []) + fragment
        if let code = values.first(where: { $0.name == "invite" })?.value {
            invite = code
            if let year = values.first(where: { $0.name == "year" })?.value, validSlug(year) { slug = year }
            if session == nil { showSignIn() } else { await bootstrap() }
        }
        if let hash = values.first(where: { $0.name == "token_hash" })?.value {
            let type = values.first(where: { $0.name == "type" })?.value ?? "email"
            guard ["email","magiclink","signup"].contains(type) else { return }
            await perform {
                let value = try await api.consumeLink(hash, type:type)
                try LocalStore.save(value)
                session = value
                await bootstrap()
            }
        }
    }
    func acceptInvite(_ value: String) {
        if let url = URL(string:value), let scheme = url.scheme, ["xmascrawl","https"].contains(scheme) {
            let parts = URLComponents(url:url,resolvingAgainstBaseURL:false)
            let query = (parts?.queryItems ?? []) + (URLComponents(string: "?" + (parts?.fragment ?? ""))?.queryItems ?? [])
            if let code = query.first(where: { $0.name == "invite" })?.value {
                invite = code
                if let year = query.first(where: { $0.name == "year" })?.value, validSlug(year) { slug = year }
                return
            }
        }
        invite = value
    }
    private func normalizedInvite() -> String { invite.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
    private func validSlug(_ value: String) -> Bool { value.count == 4 && value.unicodeScalars.allSatisfy { (48...57).contains($0.value) } }

    func join(name: String) async {
        await perform {
            let code = normalizedInvite()
            guard !code.isEmpty, validSlug(slug) else { throw CrawlError(status:400,message:"Enter your invitation code and crawl year.") }
            let endpoint = code.hasPrefix("org_") ? "claim_crawl_organiser" : "crawl_event"
            let _: ActionResult = try await api.call("join", slug:slug, body:["code":.string(code),"name":.string(name)],endpoint:endpoint)
            invite = ""
            await bootstrap()
        }
    }
    func switchEvent(_ year: String) async {
        guard validSlug(year), year != slug, !busy else { return }
        let old = slug
        if deviceSharing {
            await disableSharing(for: old)
        }
        slug = year
        scope = UUID()
        streamTask?.cancel(); timerTask?.cancel()
        refreshing = false
        snapshot = nil; feed = nil; messages = nil; mediaCache.removeAll()
        await bootstrap()
    }
    private func bootstrap() async {
        guard let user = userID else { gate = .welcome; return }
        let requested = slug
        let token = scope
        gate = .loading
        queue = LocalStore.get([Mutation].self,user:user,slug:requested,kind:"queue") ?? []
        deviceSharing = UserDefaults.standard.bool(forKey: "xmas.deviceSharing.\(user).\(requested)")
        backgroundAllowed = UserDefaults.standard.bool(forKey: "xmas.background.\(user).\(requested)")
        pushAllowed = UserDefaults.standard.bool(forKey: "xmas.push.\(user)")
        do {
            let info: Bootstrap = try await api.call("bootstrap",slug:requested)
            guard scope == token, userID == user else { return }
            profile = info.profile
            if info.member {
                let data: Snapshot = try await api.call("snapshot",slug:requested)
                guard scope == token, userID == user else { return }
                snapshot = data
                gate = .ready
                UserDefaults.standard.set(requested,forKey:"xmas.year.\(user)")
                try? LocalStore.put(data.offlineCopy,user:user,slug:requested,kind:"route")
                startRealtime()
                await loadCatalogue()
                await flush()
            } else {
                snapshot = nil
                if catalogue.isEmpty { await loadCatalogue() }
                guard scope == token else { return }
                if invite.isEmpty, let active = catalogue.first(where: { $0.status != "finished" && $0.slug != requested }) {
                    slug = active.slug
                    await bootstrap()
                    return
                }
                gate = .join
            }
            await persistSession()
        } catch {
            guard scope == token, userID == user else { return }
            if let problem = error as? CrawlError, !problem.transient, [400,401].contains(problem.status) {
                await signOut()
                self.error = "Sign in again to open the crawl."
            } else if let saved = LocalStore.get(Snapshot.self,user:user,slug:requested,kind:"route") {
                snapshot = saved
                gate = .ready
                self.error = "Offline itinerary. Reconnect for live updates."
                startRealtime()
            } else {
                gate = .join
                self.error = error.localizedDescription
            }
        }
    }
    func refresh() async {
        guard online, let user = userID, gate == .ready, !refreshing else { return }
        refreshing = true
        let requested = slug
        let token = scope
        defer { if scope == token { refreshing = false } }
        do {
            let data: Snapshot = try await api.call("snapshot",slug:requested)
            guard scope == token else { return }
            snapshot = data
            if deviceSharing && !data.event.sharingOpen() {
                setDeviceSharing(false)
                setBackground(false)
            }
            if error == "Offline itinerary. Reconnect for live updates." { error = nil }
            try? LocalStore.put(data.offlineCopy,user:user,slug:requested,kind:"route")
            await persistSession()
        } catch let problem as CrawlError where [401,403].contains(problem.status) {
            if scope == token {
                snapshot = nil
                gate = .join
                error = problem.message
            }
        } catch { }
    }
    private func startRealtime() {
        guard foreground, gate == .ready, let eventID = snapshot?.event.id else { return }
        if streamTask == nil {
            streamTask = Task { [weak self] in
                while !Task.isCancelled, let self {
                    do {
                        let updates = try await api.events(crawlId: eventID)
                        for await _ in updates {
                            if Task.isCancelled { return }
                            await refresh()
                            if feed != nil { await loadCommunity(kind: "photo") }
                            if messages != nil { await loadCommunity(kind: "message") }
                        }
                    } catch { }
                    try? await Task.sleep(for: .seconds(7))
                }
            }
        }
        if timerTask == nil {
            timerTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    if Task.isCancelled { return }
                    await self?.refresh()
                    await self?.flush()
                }
            }
        }
    }
    func enqueue(_ item: Mutation) {
        queue.append(item)
        guard saveQueue() else { queue.removeAll { $0.id == item.id }; return }
        Task { await flush() }
    }
    func retry(_ id: String) {
        if let index = queue.firstIndex(where: { $0.id == id }) { queue[index].failure = nil }
        _ = saveQueue()
        Task { await flush() }
    }
    func dismiss(_ id: String) {
        queue.removeAll { $0.id == id }
        _ = saveQueue()
    }
    private func saveQueue() -> Bool {
        guard let user = userID else { return false }
        do { try LocalStore.put(queue,user:user,slug:slug,kind:"queue"); return true }
        catch { self.error = "Couldn’t save the offline queue."; return false }
    }
    func flush() async {
        guard online, gate == .ready, userID != nil, !flushing else { return }
        flushing = true
        defer { flushing = false }
        let queued = queue
        let requested = slug
        let token = scope
        for item in queued where item.failure == nil {
            guard scope == token, online else { break }
            if item.op == "undo", let target = item.value("target"), queue.contains(where: { $0.id == target && $0.failure != nil }) {
                if let index = queue.firstIndex(where: { $0.id == item.id }) { queue[index].failure = "The original drink hasn’t synced." }
                _ = saveQueue()
                continue
            }
            do {
                let _: ActionResult = try await api.call(item.op,slug:requested,body:item.body)
                guard scope == token else { break }
                let data: Snapshot = try await api.call("snapshot",slug:requested)
                guard scope == token else { break }
                snapshot = data
                queue.removeAll { $0.id == item.id }
                _ = saveQueue()
            } catch let problem as CrawlError where !problem.transient {
                guard scope == token else { break }
                if let index = queue.firstIndex(where: { $0.id == item.id }) { queue[index].failure = problem.message }
                _ = saveQueue()
            } catch { break }
        }
        await persistSession()
    }
    func run(_ op: String, _ body: Payload = [:], community: Bool = false) async throws -> ActionResult {
        let result: ActionResult = try await api.call(op,slug:slug,body:body,endpoint:community ? "crawl_community" : "crawl_event")
        await refresh()
        await persistSession()
        return result
    }
    func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do { try await action() }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    func loadCatalogue() async {
        if let list: [CatalogueEntry] = try? await api.call("catalogue",slug:slug,endpoint:"crawl_community") { catalogue = list }
    }
    func loadArchive() async {
        await perform { archive = try await api.call("archive",slug:slug,endpoint:"crawl_community") }
    }
    func archiveFeed(slug: String) async throws -> Community {
        try await api.call("community",slug:slug,body:["kind":.string("photo")],endpoint:"crawl_community")
    }
    func loadCommunity(kind: String, more: Bool = false) async {
        let requested = slug
        let previous = kind == "photo" ? feed : messages
        var body: Payload = ["kind":.string(kind)]
        if more, let oldest = previous?.posts.last {
            body["before"] = .string(CrawlDate.encode(oldest.createdAt))
            body["before_id"] = .string(oldest.id)
        }
        do {
            var value: Community = try await api.call("community",slug:requested,body:body,endpoint:"crawl_community")
            guard requested == slug else { return }
            if more, let previous { value.posts = previous.posts + value.posts }
            if !more, let previous, previous.posts.count > 50, let end = value.posts.last {
                value.posts += previous.posts.filter { $0.createdAt < end.createdAt || ($0.createdAt == end.createdAt && $0.id < end.id) }
            }
            if kind == "photo" { feed = value } else { messages = value }
        } catch { self.error = error.localizedDescription }
    }
    func sendPost(text: String, photo: Data? = nil, venue: String? = nil) async throws {
        guard let data = snapshot else { return }
        let id = UUID().uuidString.lowercased()
        let kind = photo == nil ? "message" : "photo"
        let path = "\(data.event.id)/\(data.me.id)/\(id).jpg"
        if let photo { try await api.upload(bucket:"crawl-photos",year:slug,id:id,data:photo) }
        do {
            let _: ActionResult = try await api.call("post",slug:slug,body:[
                "id":.string(id),"kind":.string(kind),"message":.string(text),"venue":.text(venue)],endpoint:"crawl_community")
        } catch let failure as CrawlError where !failure.transient {
            if photo != nil { try? await api.deletePhoto(path:path) }
            throw failure
        }
        await loadCommunity(kind:kind)
    }
    func media(path: String, bucket: String = "crawl-photos") async throws -> Data {
        let key = bucket + "/" + path
        if let value = mediaCache[key] { return value }
        let token = scope
        let value = try await api.media(bucket:bucket,path:path)
        guard scope == token else { throw CancellationError() }
        if mediaCache.count >= 32, let oldest = mediaCache.keys.first { mediaCache[oldest] = nil }
        mediaCache[key] = value
        return value
    }
    func saveAvatar(_ image: Data) async throws {
        guard let user = userID else { return }
        let path = "\(user)/avatar.jpg"
        try await api.upload(bucket:"crawl-avatars",year:slug,data:image)
        mediaCache["crawl-avatars/" + path] = image
        _ = try await run("native_avatar",community:true)
    }
    func enableSharing(background: Bool) async throws {
        _ = try await run("share_location",["enabled":.bool(true)])
        setDeviceSharing(true)
        setBackground(background)
    }
    func disableSharing(for year: String? = nil) async {
        setDeviceSharing(false)
        setBackground(false)
        do {
            let _: ActionResult = try await api.call("share_location",slug:year ?? slug,body:["enabled":.bool(false)])
            await refresh()
        } catch {
            // Stop device updates immediately and retry only the disable flag.
            if year == nil || year == slug {
                enqueue(Mutation(op:"share_location",values:["enabled":.bool(false)]))
            }
            self.error = "Stopped on this iPhone. The shared pin will clear when you reconnect or its retention window expires."
        }
    }
    func canPublish(eventID: String) -> Bool {
        deviceSharing && snapshot?.event.id == eventID && snapshot?.event.sharingOpen() == true &&
        snapshot?.me.locationSharingEnabled == true &&
        !queue.contains { $0.op == "share_location" && $0.failure == nil }
    }
    func publish(latitude: Double, longitude: Double, accuracy: Double, at: Date, eventID: String) async {
        guard online, canPublish(eventID: eventID), abs(at.timeIntervalSinceNow) < 60 else { return }
        let year = slug
        do {
            let _: ActionResult = try await api.call("location",slug:year,body:[
                "lat":.number(latitude),"lng":.number(longitude),"accuracy":.number(accuracy),
                "captured":.string(CrawlDate.encode(at))])
            await persistSession()
        } catch let problem as CrawlError where !problem.transient {
            await refresh()
        } catch { }
    }
    private func setDeviceSharing(_ value: Bool) {
        deviceSharing = value
        if let user = userID { UserDefaults.standard.set(value,forKey:"xmas.deviceSharing.\(user).\(slug)") }
    }
    func setBackground(_ value: Bool) {
        backgroundAllowed = value
        if let user = userID { UserDefaults.standard.set(value,forKey:"xmas.background.\(user).\(slug)") }
    }
    func registerPush(token: String) async {
        guard pushAllowed, gate == .ready else { return }
        let environment = (Bundle.main.object(forInfoDictionaryKey:"XMAS_APNS_ENVIRONMENT") as? String) ?? "development"
        _ = try? await run("push_enable",["token":.string(token),"environment":.string(environment)],community:true)
    }
    func setPush(_ value: Bool) async {
        pushAllowed = value
        if let user = userID { UserDefaults.standard.set(value,forKey:"xmas.push.\(user)") }
        if value {
            if await PushRegistration.request() == false {
                pushAllowed = false
                if let user = userID { UserDefaults.standard.set(false,forKey:"xmas.push."+user) }
                error = "Notifications are off. You can enable them in iPhone Settings."
            }
        }
        else {
            if let token = PushRegistration.token {
                _ = try? await run("push_disable",["token":.string(token)],community:true)
            }
            UIApplication.shared.unregisterForRemoteNotifications()
        }
    }
    private func persistSession() async {
        if let value = await api.currentSession(), let user = userID, value.user.id == user {
            session = value
            try? LocalStore.save(value)
        }
    }
    func signOut() async {
        if pushAllowed { await setPush(false) }
        if deviceSharing { await disableSharing() }
        let user = userID
        scope = UUID()
        streamTask?.cancel(); timerTask?.cancel()
        streamTask = nil; timerTask = nil
        session = nil
        await api.signOut()
        try? LocalStore.save(nil)
        if let user { LocalStore.clear(user:user) }
        snapshot = nil; profile = nil; feed = nil; messages = nil
        archive = []; catalogue = []; queue = []; mediaCache.removeAll()
        email = ""; invite = ""; error = nil; notice = nil; slug = "2026"
        refreshing = false; deviceSharing = false; backgroundAllowed = false; pushAllowed = false
        gate = .welcome
    }
}
