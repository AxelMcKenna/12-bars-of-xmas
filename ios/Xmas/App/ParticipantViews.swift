import SwiftUI
import MapKit
import PhotosUI
import CoreLocation

struct WelcomeFlow: View {
    @Bindable var store: CrawlStore
    @State private var password = ""
    @State private var usingPassword = false
    @State private var code = ""
    @State private var name = ""
    @FocusState private var focusedCode: Bool

    var body: some View {
        NavigationStack {
            CrawlScroll {
                switch store.gate {
                case .welcome:
                    DisplayTitle(text:"12 Bars\nof Xmas.",size:72).foregroundStyle(festiveRed)
                    Label("Saturday 19 December",systemImage:"calendar").font(.headline)
                    Text("1:00pm sharp · Wellington").foregroundStyle(.secondary)
                    FestiveButton(title:"Join the crawl",icon:"arrow.right") { store.showSignIn() }
                    Image("Santa").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:19))
                        .overlay(alignment:.bottomTrailing) {
                            VStack(spacing:1) { Text("16th").font(.title.bold()); Text("annual").font(.caption) }
                                .foregroundStyle(festiveRed).padding(11).background(.white,in:Circle()).padding(12).rotationEffect(.degrees(-8))
                        }
                        .accessibilityLabel("Santa in jandals by Wellington Harbour")
                    RulesView()
                case .email:
                    DisplayTitle(text:"Join the crawl")
                    FestiveCard {
                        TextField("Invitation code or link if you’re new",text:Binding(get:{store.invite},set:store.acceptInvite))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        TextField("Email address",text:$store.email).keyboardType(.emailAddress).textContentType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    }
                    if usingPassword {
                        SecureField("Password", text: $password)
                            .textContentType(.password).textFieldStyle(.roundedBorder)
                        FestiveButton(title: "Sign in") {
                            Task {
                                await store.signIn(password: password)
                                password = ""
                            }
                        }.disabled(store.busy || password.isEmpty)
                    } else {
                        FestiveButton(title:"Send sign-in email",icon:"envelope") { Task { await store.sendCode() } }.disabled(store.busy)
                    }
                    Button(usingPassword ? "Use an email code" : "Use an existing password") {
                        password = ""
                        usingPassword.toggle()
                    }.disabled(store.busy)
                case .code:
                    DisplayTitle(text:"Check your email")
                    Text("Enter the code or copy the sign-in link from the email sent to \(store.email).").foregroundStyle(.secondary)
                    TextField("Code or sign-in link",text:$code).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.oneTimeCode)
                        .textFieldStyle(.roundedBorder).focused($focusedCode).onAppear { focusedCode = true }
                    FestiveButton(title:"Verify email",icon:"checkmark") { Task { await store.verify(code) } }.disabled(store.busy)
                    FestiveButton(title:"Resend email",prominent:false) { Task { await store.sendCode() } }.disabled(store.busy)
                case .join:
                    DisplayTitle(text:"G’day, Santa.")
                    if let profile = store.profile { Text("Signed in as \(profile.displayName)") }
                    else {
                        TextField("Display name",text:$name).textContentType(.nickname).textFieldStyle(.roundedBorder)
                    }
                    TextField("Private invitation code",text:Binding(get:{store.invite},set:store.acceptInvite))
                        .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Crawl year",text:$store.slug).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    FestiveButton(title:"Join the event") { Task { await store.join(name:name) } }.disabled(store.busy)
                    DeleteAccountButton(store: store)
                    FestiveButton(title:"Sign out",prominent:false) { Task { await store.signOut() } }
                case .loading, .ready:
                    ProgressView("Opening the crawl…").frame(maxWidth:.infinity,minHeight:180)
                }
                ErrorText(message:store.error)
            }
            .navigationTitle("12 Bars of Xmas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.gate == .email || store.gate == .code {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Back",systemImage:"chevron.left") {
                            store.error = nil
                            store.gate = store.gate == .code ? .email : .welcome
                        }
                    }
                }
            }
        }
    }
}

private struct DeleteAccountButton: View {
    let store: CrawlStore
    @State private var confirming = false

    var body: some View {
        Button("Delete account", role: .destructive) { confirming = true }
            .disabled(store.busy)
            .alert("Permanently delete your account?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Delete account", role: .destructive) {
                    Task {
                        await store.perform {
                            try await store.api.deleteAccount()
                            await store.signOut()
                        }
                    }
                }
            } message: {
                Text("This removes your profile, event memberships, photos, messages and activity across all crawl years.")
            }
    }
}

struct ConsentView: View {
    @Bindable var store: CrawlStore
    let location: LocationSharing
    let data: Snapshot
    let finished: () -> Void
    @State private var background = false

    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"Share your location?")
            Text("Only invited crawl members can see your latest position. Sharing ends on \(CrawlDate.day(data.event.sharingEndsAt)) at \(CrawlDate.time(data.event.sharingEndsAt)) Wellington time, or when the organiser closes the crawl.")
            FestiveCard {
                Toggle("Share while iPhone is locked",isOn:$background)
                Text("This lets iOS keep updating your shared pin while you’re using another app or the screen is off. iOS may pause updates. You can stop sharing at any time.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Your route is never stored. Check-ins work without location access.").font(.footnote).foregroundStyle(.secondary)
            ErrorText(message:store.error)
            FestiveButton(title:"Continue to iPhone permissions",icon:"location") {
                Task {
                    await store.perform {
                        guard await location.authorize() else { throw CrawlError(status:400,message:"Location access is off. You can enable it in iPhone Settings or check in manually.") }
                        try await store.enableSharing(background:background)
                        if background { location.requestBackground() }
                        finished()
                    }
                }
            }.disabled(store.busy || !data.event.sharingOpen())
        }
    }
}

struct NativeMap: View {
    @Bindable var store: CrawlStore
    let data: Snapshot
    let onVenue: (Venue) -> Void
    let onLocation: (LocationPin) -> Void
    let toggleSharing: () -> Void
    @State private var people = true
    @State private var listOnly = false
    @State private var position: MapCameraPosition = .region(Self.city)

    private static let city = MKCoordinateRegion(center:.init(latitude:-41.2924,longitude:174.7762),
        span:.init(latitudeDelta:0.055,longitudeDelta:0.052))

    var body: some View {
        TimelineView(.periodic(from:.now,by:15)) { clock in
            let points = data.event.sharingOpen(at:clock.date) ? data.locations.filter { $0.age(at:clock.date) < 900 } : []
            CrawlScroll {
                DisplayTitle(text:"Where are the Santas?")
                ErrorText(message:store.error)
                HStack {
                    FestiveButton(title:listOnly ? "Show map" : "List view",icon:listOnly ? "map" : "list.bullet",prominent:false) { listOnly.toggle() }
                    FestiveButton(title:people ? "Hide people" : "Show people",icon:"person.2",prominent:false) { people.toggle() }
                }
                if !listOnly {
                    Map(position:$position) {
                        ForEach(data.bars.filter { $0.status != "skipped" }) { venue in
                            if let lat = venue.latitude, let lon = venue.longitude {
                                Annotation(venue.name,coordinate:.init(latitude:lat,longitude:lon),anchor:.center) {
                                    Button { onVenue(venue) } label: {
                                        Text("\(venue.position)").font(.callout.bold()).monospacedDigit()
                                            .foregroundStyle(.white).frame(width:44,height:44)
                                            .background(venue.id == data.event.activeBarId ? festiveRed :
                                              venue.id == data.next?.id ? deepFern : Color(uiColor:.systemGray),in:Circle())
                                    }.buttonStyle(.plain).accessibilityLabel(venue.name)
                                }
                            }
                        }
                        if people {
                            ForEach(points) { point in
                                let name = data.scoreboard.first { $0.id == point.id }?.name ?? "Santa"
                                Annotation(name,coordinate:.init(latitude:point.latitude,longitude:point.longitude),anchor:.center) {
                                    Button { onLocation(point) } label: {
                                        Image(systemName:point.age(at:clock.date) >= 300 ? "location.slash.fill" : "person.fill")
                                            .foregroundStyle(.black).frame(width:44,height:44)
                                            .background(point.age(at:clock.date) >= 300 ? .gray : .yellow,in:Circle())
                                    }.buttonStyle(.plain).accessibilityLabel(name + ", " + point.subtitle(at:clock.date))
                                }
                            }
                        }
                    }
                    .mapControls { MapCompass(); MapScaleView() }.frame(height:320).clipShape(RoundedRectangle(cornerRadius:17))
                    FestiveButton(title:"Fit venues",icon:"arrow.up.left.and.arrow.down.right",prominent:false) { fitVenues() }
                }
                FestiveButton(title:store.deviceSharing ? "Stop sharing location" : "Share location",
                              icon:"location",prominent:false,action:toggleSharing)
                    .disabled(!store.deviceSharing && !data.event.sharingOpen(at:clock.date))
                if store.deviceSharing && data.me.locationSharingEnabled && store.backgroundAllowed {
                    Label("Background sharing on",systemImage:"location.fill").font(.footnote).foregroundStyle(.secondary)
                }
                if people {
                    Text("People").font(.headline).accessibilityAddTraits(.isHeader)
                    if points.isEmpty { Text("No recent shared locations.").foregroundStyle(.secondary) }
                    else if points.contains(where: { $0.age(at:clock.date) >= 300 }) {
                        Label("A Santa’s location is out of date.",systemImage:"clock.badge.exclamationmark")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(points) { point in
                        Button { onLocation(point) } label: {
                            FestiveCard {
                                Label(data.scoreboard.first { $0.id == point.id }?.name ?? "Santa",systemImage:"person.crop.circle").font(.headline)
                                Text(point.subtitle(at:clock.date)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
                Text("Venues").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(data.bars) { venue in
                    Button { onVenue(venue) } label: {
                        FestiveCard {
                            Text(venue.name).font(.headline)
                            Text(venue.address ?? "Address pending").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }.refreshable { await store.refresh() }
    }
    private func fitVenues() {
        let points = data.bars.compactMap { venue -> CLLocationCoordinate2D? in
            guard let lat = venue.latitude, let lon = venue.longitude, venue.status != "skipped" else { return nil }
            return .init(latitude:lat,longitude:lon)
        }
        guard let minLat = points.map(\.latitude).min(), let maxLat = points.map(\.latitude).max(),
              let minLon = points.map(\.longitude).min(), let maxLon = points.map(\.longitude).max() else {
            position = .region(Self.city); return
        }
        position = .region(.init(center:.init(latitude:(minLat+maxLat)/2,longitude:(minLon+maxLon)/2),
            span:.init(latitudeDelta:max(0.012,(maxLat-minLat)*1.5),longitudeDelta:max(0.012,(maxLon-minLon)*1.5))))
    }
}

struct SafetyView: View {
    let crawl: Crawl
    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"Get home safe")
            if let emergency = URL(string:"tel:111") {
                Link(destination:emergency) {
                    Label("Emergency? Call 111.",systemImage:"phone.fill").font(.title3.bold())
                        .frame(maxWidth:.infinity,minHeight:54)
                }.buttonStyle(.borderedProminent)
            }
            FestiveCard {
                Text("Contact the organiser").font(.headline)
                if let contact = crawl.organiserContact, !contact.isEmpty {
                    let digits = contact.filter { $0.isNumber || $0 == "+" }
                    if let call = URL(string:"tel:" + digits), !digits.isEmpty, !contact.contains("@") {
                        Link(contact,destination:call).frame(minHeight:44)
                    } else if let mail = URL(string:"mailto:" + contact), contact.contains("@") {
                        Link(contact,destination:mail).frame(minHeight:44)
                    } else { Text(contact) }
                } else { Text("Contact details pending.").foregroundStyle(.secondary) }
            }
            FestiveCard {
                Text("Taxi and rideshare").font(.headline)
                if let raw = crawl.taxiUrl, let link = URL(string:raw), link.scheme == "https" { Link("Book a taxi",destination:link).frame(minHeight:44) }
                if let raw = crawl.rideshareUrl, let link = URL(string:raw), link.scheme == "https" { Link("Open rideshare",destination:link).frame(minHeight:44) }
                if crawl.taxiUrl == nil && crawl.rideshareUrl == nil { Text("Transport links pending.").foregroundStyle(.secondary) }
            }
            Text("Drink some water, grab food and plan a ride. Drink counts can’t tell you whether you’re safe to drive.")
                .foregroundStyle(.secondary)
        }
    }
}

enum PhotoEncoding {
    @MainActor static func jpeg(_ bytes: Data, maxEdge: CGFloat, maxBytes: Int) throws -> Data {
        guard bytes.count < 24_000_000, let picture = UIImage(data:bytes), picture.size.width > 0, picture.size.height > 0 else {
            throw CrawlError(status:400,message:"Choose a smaller photo.")
        }
        let original = picture.size
        let ratio = min(1,maxEdge/max(original.width,original.height))
        let size = CGSize(width:ceil(original.width*ratio),height:ceil(original.height*ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size:size,format:format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin:.zero,size:size))
            picture.draw(in:CGRect(origin:.zero,size:size))
        }
        for quality in [0.85,0.68,0.5] {
            if let data = image.jpegData(compressionQuality:quality), data.count <= maxBytes { return data }
        }
        throw CrawlError(status:400,message:"Choose a smaller photo.")
    }
}

struct ProfileView: View {
    @Bindable var store: CrawlStore
    let data: Snapshot
    let stop: () -> Void
    let start: () -> Void
    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @AppStorage("xmas.appearance") private var appearance = "System"
    @AppStorage("xmas.highContrast") private var contrast = false

    var body: some View {
        let current = store.snapshot ?? data
        Form {
            Section("My profile") {
                HStack {
                    AppAvatar(store:store,path:current.profile.avatarPath,name:current.profile.displayName,size:52)
                    TextField("Display name",text:$name).textContentType(.nickname)
                }
                Button("Save name") { Task { await store.perform { _ = try await store.run("profile",["name":.string(name)]) } } }.disabled(name.isEmpty || store.busy)
                Text("Selected profile photos are sent to OpenAI for safety screening before sharing.").font(.footnote)
                PhotosPicker(selection:$photo,matching:.images) { Label("Choose avatar",systemImage:"photo") }
            }
            Section("Privacy and notifications") {
                Toggle("Share drink total",isOn:Binding(get:{current.me.shareDrinkTotal},set:{ value in
                    Task { await store.perform { _ = try await store.run("privacy",["share":.bool(value)]) } }
                }))
                Button(store.deviceSharing ? "Stop sharing location" : "Share location") {
                    (store.deviceSharing ? stop : start)()
                }.disabled(!store.deviceSharing && !current.event.sharingOpen())
                if store.deviceSharing && current.me.locationSharingEnabled {
                    Toggle("Background sharing",isOn:Binding(get:{store.backgroundAllowed},set:{ enabled in
                        if enabled { start() } else { store.setBackground(false) }
                    }))
                }
                NavigationLink("Privacy notice") { NativePrivacyView() }
                Toggle("Crawl notifications",isOn:Binding(get:{store.pushAllowed},set:{ value in
                    Task { await store.setPush(value) }
                }))
            }
            Section("My drink log") {
                Picker("Quick drink",selection:Binding(get:{ current.me.quickDrink ?? .beer },set:{ value in
                    Task { await store.perform { _ = try await store.run("privacy",["quick":.string(value.rawValue)]) } }
                })) {
                    ForEach(DrinkKind.allCases.filter { $0 != .water }) { type in Text(type.label).tag(type) }
                }
                if let first = store.entries?.drinks.first, current.event.live {
                    Button("Undo latest entry",systemImage:"arrow.uturn.backward") {
                        store.enqueue(Mutation(op:"undo",values:["target":.string(first.id)]))
                    }
                }
                ForEach(store.entries?.drinks ?? []) { drink in
                    LabeledContent(drink.drinkType.label,value:CrawlDate.time(drink.loggedAt))
                }
            }
            Section("Appearance") {
                Picker("Theme",selection:$appearance) {
                    ForEach(["System","Light","Dark"],id:\.self) { Text($0) }
                }
                Toggle("High contrast controls",isOn:$contrast)
            }
            Section("Crawl") {
                ForEach(store.catalogue.filter { $0.slug != store.slug }) { year in
                    Button("Open \(year.year) crawl") { Task { await store.switchEvent(year.slug) } }
                }
                if current.me.organiser { NavigationLink("Organiser tools") { OrganiserView(store:store) } }
                NavigationLink("Get home safe") { SafetyView(crawl:current.event) }
                DeleteAccountButton(store: store)
                Button("Sign out",role:.destructive) { Task { await store.signOut() } }
            }
            if store.error != nil { ErrorText(message:store.error) }
        }
        .navigationTitle("Profile")
        .onAppear { name = current.profile.displayName }
        .onChange(of:photo) { _,item in
            guard let item else { return }
            Task {
                await store.perform {
                    guard let bytes = try await item.loadTransferable(type:Data.self) else {
                        throw CrawlError(status:400,message:"Couldn’t open this photo.")
                    }
                    try await store.saveAvatar(PhotoEncoding.jpeg(bytes,maxEdge:350,maxBytes:270_000))
                }
                photo = nil
            }
        }
    }
}


struct NativePrivacyView: View {
    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"Privacy")
            Link("Privacy policy", destination: URL(string: "https://omwlyeyjwvphddhktmif.supabase.co/functions/v1/xmas-help/privacy")!)
            Link("Contact support", destination: URL(string: "https://omwlyeyjwvphddhktmif.supabase.co/functions/v1/xmas-help/support")!)
            FestiveCard {
                Text("Sign-in and event access").font(.headline)
                Text("We use your email to sign you in and your display name for the guest list. Invited crawl members can see your profile, posts and check-ins. Photos and posts are optional.")
            }
            FestiveCard {
                Text("Location").font(.headline)
                Text("Location sharing is off until you turn it on for this iPhone and crawl. Only invited members see the latest shared pin. No movement trail is kept. Turn it off in Map or Profile to stop. Shared locations are cleared when the crawl closes or the allowed window ends.")
            }
            FestiveCard {
                Text("Stats and notifications").font(.headline)
                Text("Your drink log is private. Sharing your drink total and turning on Apple push notifications are optional. Check-ins and published awards can appear in the event archive.")
            }
            FestiveCard {
                Text("Remove your content").font(.headline)
                Text("You can remove your own posts in Community. Use Delete account to erase your account across all crawl years.")
            }
        }.navigationTitle("Privacy")
    }
}
