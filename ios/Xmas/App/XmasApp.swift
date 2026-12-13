import SwiftUI
import Combine
import MapKit
import PhotosUI

let festiveRed = Color(red: 0.725, green: 0.145, blue: 0.188)
let deepFern = Color(red: 0.129, green: 0.302, blue: 0.231)

@main
struct XmasApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = CrawlStore()
    @State private var location = LocationSharing()
    @AppStorage("xmas.appearance") private var appearance = "System"
    @AppStorage("xmas.highContrast") private var highContrast = false
    @Environment(\.scenePhase) private var scene

    private var locationKey: String {
        let data = store.snapshot
        return "\(data?.event.id ?? "")|\(data?.event.sharingEndsAt.timeIntervalSince1970 ?? 0)|" +
          "\(data?.event.status ?? "")|\(data?.me.locationSharingEnabled ?? false)|\(store.backgroundAllowed)|\(store.deviceSharing)|" +
          "\(store.queue.contains { $0.op == "share_location" && $0.failure == nil })|\(scene)"
    }
    var body: some Scene {
        WindowGroup {
            RootView(store:store, location:location)
                .tint(highContrast ? Color(red:0.51,green:0.06,blue:0.11) : festiveRed)
                .font(.custom("DMSans-Regular",size:16,relativeTo:.body))
                .preferredColorScheme(appearance == "Dark" ? .dark : appearance == "Light" ? .light : nil)
                .task { await store.start(); configureLocation() }
                .onOpenURL { url in Task { await store.handleURL(url) } }
                .onChange(of: locationKey) { _,_ in configureLocation() }
                .onChange(of: scene) { _,value in store.scene(active:value == .active) }
                .onChange(of: store.gate) { _,value in
                    if value == .ready, store.pushAllowed { UIApplication.shared.registerForRemoteNotifications() }
                }
                .onReceive(NotificationCenter.default.publisher(for:PushRegistration.changed)) { _ in
                    if let value = PushRegistration.token { Task { await store.registerPush(token:value) } }
                }
                .onReceive(NotificationCenter.default.publisher(for:PushRegistration.opened)) { _ in
                    store.openCommunityFromPush = true
                }
        }
    }
    private func configureLocation() {
        guard let crawl = store.snapshot?.event, store.canPublish(eventID:crawl.id),
              (scene == .active || store.backgroundAllowed) else { location.stop(); return }
        location.configure(until:crawl.sharingEndsAt,background:store.backgroundAllowed) { point in
            Task {
                await store.publish(latitude:point.coordinate.latitude,longitude:point.coordinate.longitude,
                                    accuracy:point.horizontalAccuracy,at:point.timestamp,eventID:crawl.id)
            }
        }
    }
}

struct DisplayTitle: View {
    let text: String
    var size: CGFloat = 39
    var body: some View {
        Text(text).font(.custom("InstrumentSans-Regular",size:size,relativeTo:.largeTitle))
            .tracking(-size * 0.052).accessibilityAddTraits(.isHeader)
    }
}
struct FestiveCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment:.leading,spacing:11) { content }
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(15)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
            .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(Color(uiColor:.separator).opacity(0.4)) }
            .shadow(color:.black.opacity(0.055),radius:4,y:2)
    }
}
struct FestiveButton: View {
    let title: String
    var icon: String? = nil
    var prominent = true
    let action: () -> Void
    var body: some View {
        if prominent {
            Button(action:action) { label }.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius:12))
        } else {
            Button(action:action) { label }.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius:12))
        }
    }
    private var label: some View {
        HStack(spacing:8) {
            if let icon { Image(systemName:icon).accessibilityHidden(true) }
            Text(title).fontWeight(.semibold)
        }
        .frame(maxWidth:.infinity,minHeight:46)
        .multilineTextAlignment(.center)
    }
}
struct CrawlScroll<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) { content }
                .frame(maxWidth:640)
                .padding(18)
                .frame(maxWidth:.infinity)
        }
        .background(Color(uiColor:.systemGroupedBackground))
    }
}
struct ErrorText: View {
    let message: String?
    var body: some View {
        if let message, !message.isEmpty {
            Label(message,systemImage:"exclamationmark.circle")
                .font(.footnote).padding(11).frame(maxWidth:.infinity,alignment:.leading)
                .background(.red.opacity(0.09),in:RoundedRectangle(cornerRadius:10))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}
struct RulesView: View {
    var body: some View {
        FestiveCard {
            Text("Official rules").font(.headline).accessibilityAddTraits(.isHeader)
            Text("1. Dress up as Santa.")
            Text("2. Any dumbfuckery will be dealt with swiftly.")
        }
    }
}
struct AppAvatar: View {
    let store: CrawlStore
    var path: String?
    let name: String
    var size: CGFloat = 38
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Circle().fill(festiveRed.opacity(0.13))
            if let image { Image(uiImage:image).resizable().scaledToFill() }
            else { Text(String(name.prefix(1)).uppercased()).font(.headline).foregroundStyle(.primary) }
        }
        .frame(width:size,height:size).clipShape(Circle()).accessibilityHidden(true)
        .task(id:path) {
            image = nil
            if let path, let bytes = try? await store.media(path:path,bucket:"crawl-avatars"), !Task.isCancelled {
                image = UIImage(data:bytes)
            }
        }
    }
}
enum AppTab: String, CaseIterable, Identifiable {
    case today = "Today", map = "Map", scoreboard = "Scoreboard", route = "Route", community = "Community"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .today: "house"
        case .map: "map"
        case .scoreboard: "trophy"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        case .community: "person.2"
        }
    }
}
enum CrawlSheet: Identifiable {
    case profile, safety, consent, drinks, people, venue(Venue), location(LocationPin), admin
    var id: String {
        switch self {
        case .profile: "profile"
        case .safety: "safety"
        case .consent: "consent"
        case .drinks: "drinks"
        case .people: "people"
        case .venue(let venue): venue.id
        case .location(let pin): pin.id
        case .admin: "admin"
        }
    }
}
struct RootView: View {
    @Bindable var store: CrawlStore
    let location: LocationSharing
    @State private var tab = AppTab.today
    @State private var sheet: CrawlSheet?

    var body: some View {
        Group {
            if store.gate == .ready, let data = store.snapshot {
                TabView(selection:$tab) {
                    ForEach(AppTab.allCases) { destination in
                        NavigationStack {
                            tabContent(destination,data:data)
                                .navigationTitle("12 Bars of Xmas")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement:.topBarTrailing) {
                                        Button { sheet = .profile } label: {
                                            Image(systemName:"person.crop.circle").font(.title2)
                                        }.accessibilityLabel("Profile")
                                    }
                                }
                        }
                        .tabItem { Label(destination.rawValue,systemImage:destination.symbol) }
                        .tag(destination)
                    }
                }
            } else {
                WelcomeFlow(store:store)
            }
        }
        .sheet(item:$sheet) { page in
            NavigationStack {
                sheetContent(page)
                    .toolbar { ToolbarItem(placement:.cancellationAction) {
                        Button { sheet = nil } label: { Image(systemName:"xmark") }.accessibilityLabel("Close")
                    } }
            }
            .presentationDragIndicator(.visible)
        }
        .onChange(of:store.openCommunityFromPush) { _,value in
            if value { tab = .today; store.openCommunityFromPush = false }
        }
        .onChange(of:store.gate) { _,value in
            if value == .welcome { sheet = nil; tab = .today }
        }
    }
    @ViewBuilder private func tabContent(_ tab: AppTab, data: Snapshot) -> some View {
        switch tab {
        case .today: today(data)
        case .map:
            NativeMap(store:store,data:data,onVenue:{sheet = .venue($0)},onLocation:{sheet = .location($0)},
                      toggleSharing:{ toggle(data) })
        case .scoreboard: scores(data)
        case .route: CrawlScroll {
            DisplayTitle(text:"The route")
            if data.bars.isEmpty { Text("The organiser is preparing the route.").foregroundStyle(.secondary) }
            ForEach(data.bars) { venue in venueRow(venue,data) }
        }
        case .community: CommunityView(store:store)
        }
    }
    private func today(_ data: Snapshot) -> some View {
        CrawlScroll {
            if !store.online || store.queue.contains(where: { $0.failure == nil }) {
                let count = store.queue.filter { $0.failure == nil }.count
                Label([store.online ? "" : "Offline",count == 0 ? "" : "\(count) pending sync"].filter { !$0.isEmpty }.joined(separator:" · "),
                      systemImage:"wifi.slash").font(.footnote).foregroundStyle(.secondary)
            }
            ErrorText(message:store.error)
            ForEach(store.queue.filter { $0.failure != nil }) { item in
                FestiveCard {
                    ErrorText(message:item.failure)
                    HStack {
                        Button("Retry") { store.retry(item.id) }
                        Spacer()
                        Button("Dismiss",role:.destructive) { store.dismiss(item.id) }
                    }
                }
            }
            DisplayTitle(text:data.event.status == "finished" ? "See ya next Christmas." : "G’day, \(data.profile.displayName.split(separator:" ").first.map(String.init) ?? "Santa").")
            if let entry = data.announcements.first(where: { $0.expiresAt == nil || $0.expiresAt! > .now }) {
                FestiveCard {
                    Label("Organiser announcement",systemImage:"megaphone").font(.headline)
                    Text(entry.message)
                }
            }
            if data.event.live {
                if let current = data.current {
                    FestiveCard {
                        Label("Stop \(current.position) · Current",systemImage:"mappin.circle").font(.subheadline).foregroundStyle(.secondary)
                        Text(current.name).font(.title2.bold())
                        Text("\(current.address ?? "Address pending") · \(current.checkins) checked in").font(.footnote).foregroundStyle(.secondary)
                        venueActions(current,data:data)
                    }
                }
                if let next = data.next {
                    Text("Next watering hole").font(.headline).accessibilityAddTraits(.isHeader)
                    venueRow(next,data)
                }
                if let last = store.entries?.drinks.first {
                    Button("Undo latest entry",systemImage:"arrow.uturn.backward") { store.enqueue(Mutation(op:"undo",values:["target":.string(last.id)])) }
                        .frame(minHeight:44)
                }
                HStack {
                    FestiveButton(title:"+1 drink",icon:"mug") {
                        log(data.me.quickDrink ?? .beer)
                    }
                    FestiveButton(title:"Water",icon:"drop",prominent:false) { log(.water) }
                }
                FestiveButton(title:"Choose a drink type",icon:"list.bullet",prominent:false) { sheet = .drinks }
                FestiveButton(title:store.deviceSharing ? "Stop sharing location" : "Share location",icon:"location",prominent:false) { toggle(data) }
                    .disabled(!store.deviceSharing && !data.event.sharingOpen())
                totals(data)
            } else if data.event.status == "finished" {
                Text("Location sharing has ended.").foregroundStyle(.secondary)
                totals(data)
                Image("Santa").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:15)).accessibilityHidden(true)
                FestiveButton(title:"Open the recap",icon:"clock.arrow.circlepath",prominent:false) { tab = .community }
            } else {
                FestiveCard {
                    Text(CrawlDate.day(data.event.startsAt)).font(.title2.bold())
                    Text("\(CrawlDate.time(data.event.startsAt)) sharp · Wellington")
                    if data.event.startsAt > .now { Text(data.event.startsAt,style:.relative).font(.footnote).foregroundStyle(.secondary) }
                }
                FestiveButton(title:"Preview the route",icon:"map",prominent:false) { tab = .route }
                FestiveButton(title:"Who’s coming · \(data.scoreboard.count)",icon:"person.2",prominent:false) { sheet = .people }
                RulesView()
            }
            FestiveButton(title:"Get home safe",icon:"shield.checkered",prominent:false) { sheet = .safety }
        }
        .refreshable { await store.refresh() }
        .sensoryFeedback(.success,trigger:store.queue.count) { old,new in new > old }
    }
    private func totals(_ data: Snapshot) -> some View {
        let entries = store.entries
        let bars = Set(entries?.checkins.map(\.barId) ?? []).count
        let drinks = entries?.drinks.filter(\.drinkType.isAlcoholic).count ?? 0
        let water = entries?.drinks.filter { $0.drinkType == .water }.count ?? 0
        return HStack(spacing:8) {
            total("Drinks",drinks,icon:"mug")
            total("Water",water,icon:"drop")
            total("Bars",bars,icon:"checkmark.circle")
        }
    }
    private func total(_ label: String,_ count: Int,icon: String) -> some View {
        FestiveCard {
            Image(systemName:icon).foregroundStyle(.tint).accessibilityHidden(true)
            Text(count.formatted()).font(.title2.monospacedDigit())
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine)
    }
    private func scores(_ data: Snapshot) -> some View {
        CrawlScroll {
            DisplayTitle(text:"Scoreboard")
            Text("Sorted by bars visited, then water.").foregroundStyle(.secondary)
            ForEach(Array(data.scoreboard.enumerated()),id:\.element.id) { row in
                FestiveCard {
                    HStack(spacing:10) {
                        Text("\(row.offset + 1)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        AppAvatar(store:store,path:row.element.avatarPath,name:row.element.name)
                        VStack(alignment:.leading,spacing:3) {
                            Text(row.element.name + (row.element.id == data.me.id ? " · You" : "")).font(.headline)
                            Text(row.element.checkin ?? "No check-in yet").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(row.element.bars) bars").font(.footnote.monospacedDigit())
                        Text("\(row.element.water) water").font(.footnote.monospacedDigit())
                    }
                    if let value = row.element.drinks { Text("\(value) drinks shared").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }.refreshable { await store.refresh() }
    }
    private func venueRow(_ venue: Venue,_ data: Snapshot) -> some View {
        Button { sheet = .venue(venue) } label: {
            FestiveCard {
                HStack {
                    Text(String(format:"%02d",venue.position)).font(.title3.monospacedDigit()).foregroundStyle(.tint)
                        .frame(width:43,height:43).background(festiveRed.opacity(0.09),in:RoundedRectangle(cornerRadius:9))
                    VStack(alignment:.leading,spacing:4) {
                        Text(venue.name).font(.headline)
                        Text(venue.plannedArrival.map(CrawlDate.time) ?? "Time pending").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if venue.id == data.event.activeBarId { Text("Current").font(.caption.bold()).foregroundStyle(.tint) }
                    else if venue.status == "optional" { Text("Optional").font(.caption) }
                    Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary)
                }
            }
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func venueActions(_ venue: Venue, data: Snapshot) -> some View {
        let checked = store.entries?.checkins.contains(where: { $0.barId == venue.id }) == true
        HStack {
            FestiveButton(title:checked ? "Checked in" : "Check in",icon:"checkmark") {
                store.enqueue(Mutation(op:"checkin",values:["bar":.string(venue.id)]))
            }.disabled(checked || !data.event.live || venue.status == "skipped")
            if let lat = venue.latitude, let lon = venue.longitude {
                FestiveButton(title:"Directions",icon:"location",prominent:false) {
                    let item = MKMapItem(placemark:MKPlacemark(coordinate:.init(latitude:lat,longitude:lon)))
                    item.name = venue.name
                    item.openInMaps(launchOptions:[MKLaunchOptionsDirectionsModeKey:MKLaunchOptionsDirectionsModeWalking])
                }
            }
        }
    }
    private func toggle(_ data: Snapshot) {
        if store.deviceSharing {
            location.stop()
            Task { await store.disableSharing() }
        } else { sheet = .consent }
    }
    private func log(_ kind: DrinkKind) {
        store.enqueue(Mutation(op:"drink",values:["type":.string(kind.rawValue)]))
        sheet = nil
    }
    @ViewBuilder private func sheetContent(_ page: CrawlSheet) -> some View {
        if let data = store.snapshot {
            switch page {
            case .profile: ProfileView(store:store,data:data,stop:{toggle(data)},start:{ sheet = .consent })
            case .safety: SafetyView(crawl:data.event)
            case .consent: ConsentView(store:store,location:location,data:data,finished:{sheet = nil})
            case .drinks: CrawlScroll {
                DisplayTitle(text:"Log a drink")
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                    ForEach(DrinkKind.allCases) { kind in FestiveButton(title:kind.label,prominent:false) { log(kind) } }
                }
                Text("Grab some water and a bite.").foregroundStyle(.secondary)
            }
            case .people:
                List(data.scoreboard) { score in
                    HStack { AppAvatar(store:store,path:score.avatarPath,name:score.name); Text(score.name) }
                }.navigationTitle("Who’s coming")
            case .venue(let original):
                let venue = data.bars.first { $0.id == original.id } ?? original
                CrawlScroll {
                    DisplayTitle(text:venue.name)
                    Text("Stop \(venue.position) · \(venue.status.capitalized)")
                    Text(venue.address ?? "Address pending").foregroundStyle(.secondary)
                    Text(venue.plannedArrival.map(CrawlDate.time) ?? "Time pending").foregroundStyle(.secondary)
                    venueActions(venue,data:data)
                }
            case .location(let original):
                let item = data.locations.first { $0.id == original.id }
                CrawlScroll {
                    DisplayTitle(text:data.scoreboard.first { $0.id == original.id }?.name ?? "Participant")
                    if let item, item.age(at:.now) < 900 {
                        Text(item.subtitle(at:.now))
                        Text("Accuracy about \(Int(item.accuracyMetres)) metres").foregroundStyle(.secondary)
                    } else { Text("Location unavailable").foregroundStyle(.secondary) }
                }
            case .admin: OrganiserView(store:store)
            }
        }
    }
}
