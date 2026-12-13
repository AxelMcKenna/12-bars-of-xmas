import SwiftUI
import MapKit

struct OrganiserView: View {
    @Bindable var store: CrawlStore
    @State private var section = "Event"
    @State private var venueSheet: VenueEdit?
    @State private var newsSheet: NewsEdit?
    @State private var confirm: Confirmation?
    @State private var inviteText = ""
    @State private var votingUntil = Date().addingTimeInterval(3600)
    @State private var tradition = ""
    @State private var tribute = ""
    @State private var recap = ""
    @State private var sharingStart = Date()
    @State private var sharingEnd = Date().addingTimeInterval(3600)
    @State private var contact = ""
    @State private var taxi = ""
    @State private var rideshare = ""
    @State private var inviteUses = 20
    @State private var createYearDate = Date().addingTimeInterval(365 * 86400)

    struct Confirmation {
        let title: String
        let op: String
        let body: Payload
        var community = false
    }
    struct VenueEdit: Identifiable {
        var venue: Venue?
        var id: String { venue?.id ?? "new" }
    }
    struct NewsEdit: Identifiable {
        var announcement: Announcement?
        var id: String { announcement?.id ?? "new" }
    }

    var body: some View {
        Group {
            if let data = store.snapshot, data.me.organiser {
                Form {
                    Picker("Section",selection:$section) {
                        ForEach(["Event","Route","People","News","V2"],id:\.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    ErrorText(message:store.error)
                    switch section {
                    case "Event": event(data)
                    case "Route": route(data)
                    case "People": people(data)
                    case "News": news(data)
                    default: community(data)
                    }
                }.environment(\.timeZone,CrawlDate.zone)
                    .task(id:data.event.id) {
                        sharingStart = data.event.sharingStartsAt; sharingEnd = data.event.sharingEndsAt
                        contact = data.event.organiserContact ?? ""; taxi = data.event.taxiUrl ?? ""; rideshare = data.event.rideshareUrl ?? ""
                        await store.loadCommunity(kind:"photo")
                        tradition = store.feed?.tradition ?? ""; tribute = store.feed?.tribute ?? ""; recap = store.feed?.recap ?? ""
                        if let until = store.feed?.votingUntil { votingUntil = until }
                    }
            } else {
                ContentUnavailableView("Organiser access required",systemImage:"lock")
            }
        }
        .navigationTitle("Manage the crawl")
        .sheet(item:$venueSheet) { edit in NavigationStack { VenueEditor(store:store,original:edit.venue) } }
        .sheet(item:$newsSheet) { edit in NavigationStack { AnnouncementEditor(store:store,original:edit.announcement) } }
        .confirmationDialog(confirm?.title ?? "Confirm",isPresented:Binding(get:{confirm != nil},set:{if !$0 { confirm = nil }}),titleVisibility:.visible) {
            Button("Confirm",role:.destructive) {
                if let confirm { execute(confirm.op,body:confirm.body,community:confirm.community) }
            }
        }
    }
    private func execute(_ operation: String,body: Payload = [:],community: Bool = false) {
        Task {
            await store.perform {
                _ = try await store.run(operation,body,community:community)
                if community { await store.loadCommunity(kind:"photo"); await store.loadCatalogue() }
            }
        }
    }
    @ViewBuilder private func event(_ data: Snapshot) -> some View {
        Section("Crawl status") {
            LabeledContent("Status",value:data.event.status.capitalized)
            LabeledContent("Participants",value:data.scoreboard.count.formatted())
            if data.event.status == "draft" {
                Button("Schedule the crawl") { execute("event_update",body:["status":.string("scheduled")]) }
            }
            if data.event.status == "scheduled" {
                Button("Open the crawl") { confirm = Confirmation(title:"Open the crawl?",op:"event_update",body:["status":.string("live")]) }
            }
            if data.event.live {
                Button("Close the crawl",role:.destructive) {
                    confirm = Confirmation(title:"Close the crawl and clear shared locations?",op:"event_update",body:["status":.string("finished")])
                }
            }
        }
        Section("Location sharing · Wellington time") {
            DatePicker("Starts",selection:$sharingStart)
            DatePicker("Ends",selection:$sharingEnd)
            TextField("Organiser phone or email",text:$contact)
            TextField("Taxi link",text:$taxi).keyboardType(.URL)
            TextField("Rideshare link",text:$rideshare).keyboardType(.URL)
            Button("Save event settings") {
                execute("event_update",body:[
                  "sharing_starts_at":.string(CrawlDate.encode(sharingStart)), "sharing_ends_at":.string(CrawlDate.encode(sharingEnd)),
                  "contact":.string(contact),"taxi":.string(taxi),"rideshare":.string(rideshare)
                ])
            }.disabled(sharingStart >= sharingEnd || store.busy)
        }
        Section("Future crawls") {
            DatePicker("Next event · Wellington time",selection:$createYearDate)
            Button("Create new crawl year") {
                var calendar = Calendar(identifier:.gregorian)
                calendar.timeZone = CrawlDate.zone
                let year = calendar.component(.year,from:createYearDate)
                confirm = Confirmation(title:"Create the \(year) crawl?",op:"new_year",
                    body:["year":.number(Double(year)),"starts_at":.string(CrawlDate.encode(createYearDate))],community:true)
            }
        }
    }
    @ViewBuilder private func route(_ data: Snapshot) -> some View {
        Section("Itinerary") {
            Button("Add a venue",systemImage:"plus") { venueSheet = VenueEdit(venue:nil) }
            ForEach(data.bars) { venue in
                VStack(alignment:.leading,spacing:8) {
                    Text("\(venue.position). \(venue.name)").font(.headline)
                    Text(venue.id == data.event.activeBarId ? "Current" : venue.status.capitalized).font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("Move earlier",systemImage:"arrow.up") { execute("bar_order",body:["id":.string(venue.id),"direction":.number(-1)]) }
                            .labelStyle(.iconOnly).accessibilityLabel("Move \(venue.name) earlier")
                            .disabled(data.bars.first?.id == venue.id)
                        Button("Move later",systemImage:"arrow.down") { execute("bar_order",body:["id":.string(venue.id),"direction":.number(1)]) }
                            .labelStyle(.iconOnly).accessibilityLabel("Move \(venue.name) later")
                            .disabled(data.bars.last?.id == venue.id)
                        Button("Edit") { venueSheet = VenueEdit(venue:venue) }
                        if venue.id != data.event.activeBarId && venue.status != "skipped" {
                            Button("Set current") { execute("active_bar",body:["id":.string(venue.id)]) }
                        }
                    }.buttonStyle(.borderless).disabled(store.busy)
                }.padding(.vertical,5)
            }
        }
        if let next = data.next {
            Section("Next stop reminder") {
                LabeledContent("Venue",value:next.name)
                Button("Schedule a 10-minute push",systemImage:"bell.badge") {
                    execute("schedule_reminder",body:["venue":.string(next.id)],community:true)
                }.disabled(next.plannedArrival.map { $0 <= .now } ?? true)
            }
        }
    }
    @ViewBuilder private func people(_ data: Snapshot) -> some View {
        Section("Invitations") {
            Stepper("Maximum uses: \(inviteUses)",value:$inviteUses,in:1...100)
            Button("Generate invitation") {
                Task { await store.perform {
                    let reply = try await store.run("invite_create",["uses":.number(Double(inviteUses))])
                    if let code = reply.code {
                        inviteText = "12 Bars of Xmas · \(store.slug)\nInvite code: \(code)\nxmascrawl://join?year=\(store.slug)&invite=\(code)"
                    }
                } }
            }
            if !inviteText.isEmpty {
                Text(inviteText).font(.footnote).textSelection(.enabled)
                ShareLink(item:inviteText) { Label("Share invitation",systemImage:"square.and.arrow.up") }
            }
            ForEach(data.invites) { invite in
                HStack {
                    Text("\(invite.uses) used · \(invite.revokedAt == nil ? CrawlDate.day(invite.expiresAt) : "Revoked")")
                    Spacer()
                    if invite.revokedAt == nil {
                        Button("Revoke",role:.destructive) {
                            confirm = Confirmation(title:"Revoke invitation?",op:"invite_revoke",body:["id":.string(invite.id)])
                        }.buttonStyle(.borderless)
                    }
                }
            }
        }
        Section("Participants") {
            ForEach(data.people) { person in
                HStack {
                    VStack(alignment:.leading) { Text(person.name); Text(person.status == "active" ? person.role : person.status).font(.footnote).foregroundStyle(.secondary) }
                    Spacer()
                    if person.id != data.me.id && person.status == "active" {
                        Menu("Actions") {
                            if person.role != "organiser" {
                                Button("Make organiser") {
                                    confirm = Confirmation(title:"Make \(person.name) an organiser?",op:"person_update",
                                        body:["id":.string(person.id),"role":.string("organiser")])
                                }
                            }
                            Button("Remove",role:.destructive) {
                                confirm = Confirmation(title:"Remove \(person.name)?",op:"person_update",
                                    body:["id":.string(person.id),"status":.string("removed")])
                            }
                            Button("Ban",role:.destructive) {
                                confirm = Confirmation(title:"Ban \(person.name)?",op:"person_update",
                                    body:["id":.string(person.id),"status":.string("banned")])
                            }
                        }
                    }
                }
            }
        }
    }
    @ViewBuilder private func news(_ data: Snapshot) -> some View {
        Section("Announcements") {
            Button("New announcement",systemImage:"megaphone") { newsSheet = NewsEdit(announcement:nil) }
            ForEach(data.announcements) { entry in
                VStack(alignment:.leading,spacing:10) {
                    Text(entry.message)
                    HStack {
                        Button("Edit") { newsSheet = NewsEdit(announcement:entry) }
                        Button("Send push") {
                            confirm = Confirmation(title:"Notify opted-in crawlers?",op:"push_announcement",body:["id":.string(entry.id)],community:true)
                        }
                        Button("Remove",role:.destructive) {
                            confirm = Confirmation(title:"Remove announcement?",op:"announcement",body:["id":.string(entry.id),"remove":.bool(true)])
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }
    }
    @ViewBuilder private func community(_ data: Snapshot) -> some View {
        Section("Voting and awards") {
            DatePicker("Voting closes",selection:$votingUntil)
            Button("Open Best Santa voting") { execute("community_settings",body:["voting_until":.string(CrawlDate.encode(votingUntil))],community:true) }
                .disabled(store.feed?.awardsAt != nil || votingUntil <= .now)
            Button("Close voting") { execute("community_settings",body:["voting_until":.null],community:true) }
                .disabled(store.feed?.votingUntil == nil)
            Button("Publish awards") {
                confirm = Confirmation(title:"Publish the final crawl awards?",op:"publish_awards",body:[:],community:true)
            }.disabled(data.event.status != "finished" || store.feed?.awardsAt != nil)
        }
        Section("Tradition, tribute and recap") {
            TextField("Tradition",text:$tradition,axis:.vertical).lineLimit(2...6)
            TextField("Tribute (optional)",text:$tribute,axis:.vertical).lineLimit(2...6)
            TextField("Annual recap",text:$recap,axis:.vertical).lineLimit(2...6)
            Button("Save archive copy") {
                execute("community_settings",body:["tradition":.string(tradition),"tribute":.string(tribute),"recap":.string(recap)],community:true)
            }.disabled([tradition,tribute,recap].contains { $0.count > 3000 })
        }
    }
}

struct VenueEditor: View {
    @Bindable var store: CrawlStore
    let original: Venue?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var status = "upcoming"
    @State private var lat = ""
    @State private var lon = ""
    @State private var time = Date()
    @State private var includeTime = false
    @State private var marked = false
    @State private var remove = false
    private var coordinate: CLLocationCoordinate2D? {
        guard let latitude = Double(lat), let longitude = Double(lon), (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return CLLocationCoordinate2D(latitude:latitude,longitude:longitude)
    }

    var body: some View {
        Form {
            Section("Venue") {
                TextField("Name",text:$name)
                TextField("Address",text:$address)
                Picker("Status",selection:$status) {
                    ForEach(["upcoming","optional","visited","skipped"],id:\.self) { Text($0.capitalized) }
                }
                Toggle("Set arrival",isOn:$includeTime)
                if includeTime { DatePicker("Wellington arrival",selection:$time) }
            }
            Section("Map pin") {
                TextField("Latitude",text:$lat).keyboardType(.numbersAndPunctuation)
                TextField("Longitude",text:$lon).keyboardType(.numbersAndPunctuation)
                Button("Preview pin") { marked.toggle() }.disabled(coordinate == nil)
                if marked, let point = coordinate {
                    Map(initialPosition:.region(.init(center:point,span:.init(latitudeDelta:0.012,longitudeDelta:0.012)))) {
                        Marker(name.isEmpty ? "Venue" : name,coordinate:point)
                    }.frame(height:170).clipShape(RoundedRectangle(cornerRadius:12))
                }
            }
            ErrorText(message:store.error)
            if original != nil { Button("Remove venue",role:.destructive) { remove = true } }
        }
        .environment(\.timeZone,CrawlDate.zone)
        .navigationTitle(original == nil ? "Add venue" : "Edit venue")
        .onAppear {
            if let original {
                name = original.name; address = original.address ?? ""; status = original.status
                lat = original.latitude.map { String($0) } ?? ""; lon = original.longitude.map { String($0) } ?? ""
                if let arrival = original.plannedArrival { time = arrival; includeTime = true }
            }
        }
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("Save") {
                    Task { await store.perform {
                        _ = try await store.run("bar_change",[
                            "id":.text(original?.id),"name":.string(name),"address":.text(address.isEmpty ? nil : address),
                            "lat":.numeric(coordinate?.latitude),"lng":.numeric(coordinate?.longitude),
                            "arrival":.text(includeTime ? CrawlDate.encode(time) : nil),"status":.string(status)
                        ])
                        dismiss()
                    } }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || store.busy || ((!lat.isEmpty || !lon.isEmpty) && coordinate == nil))
            }
        }
        .confirmationDialog("Remove venue from the route?",isPresented:$remove,titleVisibility:.visible) {
            Button("Remove venue",role:.destructive) {
                if let original {
                    Task { await store.perform { _ = try await store.run("bar_change",["id":.string(original.id),"status":.string("removed")]); dismiss() } }
                }
            }
        }
    }
}
struct AnnouncementEditor: View {
    @Bindable var store: CrawlStore
    let original: Announcement?
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var expiry = false
    @State private var expires = Date().addingTimeInterval(1800)

    var body: some View {
        Form {
            TextField("Announcement",text:$message,axis:.vertical).lineLimit(3...8)
            Toggle("Set expiry",isOn:$expiry)
            if expiry { DatePicker("Expiry · Wellington time",selection:$expires) }
            ErrorText(message:store.error)
        }
        .environment(\.timeZone,CrawlDate.zone)
        .navigationTitle(original == nil ? "New announcement" : "Edit announcement")
        .onAppear {
            message = original?.message ?? ""
            if let value = original?.expiresAt { expiry = true; expires = value }
        }
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("Publish") {
                    Task { await store.perform {
                        _ = try await store.run("announcement",["id":.text(original?.id),"message":.string(message),
                            "expires":.text(expiry ? CrawlDate.encode(expires) : nil)])
                        dismiss()
                    } }
                }.disabled(message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || message.count > 480 || store.busy)
            }
        }
    }
}
