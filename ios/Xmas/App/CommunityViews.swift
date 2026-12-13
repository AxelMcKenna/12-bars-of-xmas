import SwiftUI
import PhotosUI

enum CommunitySection: String, CaseIterable, Identifiable {
    case photos = "Photos", chat = "Chat", awards = "Awards", history = "History"
    var id: String { rawValue }
}
struct CommunityView: View {
    @Bindable var store: CrawlStore
    @State private var section = CommunitySection.photos
    @State private var photo: PhotosPickerItem?
    @State private var photoDraft: PhotoDraft?
    @State private var message = ""
    @State private var remove: Post?

    struct PhotoDraft: Identifiable {
        let id = UUID()
        let bytes: Data
    }
    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"Community")
            Picker("Community section",selection:$section) {
                ForEach(CommunitySection.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            ErrorText(message:store.error)
            switch section {
            case .photos: photos
            case .chat: chat
            case .awards: awards
            case .history: history
            }
        }
        .task(id:section) { await load() }
        .refreshable { await load() }
        .onChange(of:photo) { _,value in
            guard let value else { return }
            Task {
                await store.perform {
                    guard let bytes = try await value.loadTransferable(type:Data.self) else {
                        throw CrawlError(status:400,message:"Couldn’t open this photo.")
                    }
                    photoDraft = PhotoDraft(bytes:try PhotoEncoding.jpeg(bytes,maxEdge:1500,maxBytes:3_500_000))
                }
                photo = nil
            }
        }
        .sheet(item:$photoDraft) { draft in
            NavigationStack {
                PublishPhoto(store:store,bytes:draft.bytes,onPublished:{ photoDraft = nil })
            }
        }
        .confirmationDialog("Remove this post?",isPresented:Binding(get:{remove != nil},set:{if !$0 { remove = nil }}),titleVisibility:.visible) {
            Button("Remove post",role:.destructive) {
                guard let post = remove else { return }
                Task {
                    await store.perform {
                        _ = try await store.run("remove_post",["id":.string(post.id)],community:true)
                        if let path = post.path, post.mine { try? await store.api.deletePhoto(path:path) }
                        await store.loadCommunity(kind:post.kind)
                    }
                }
            }
        }
    }
    private func load() async {
        switch section {
        case .photos, .awards: await store.loadCommunity(kind:"photo")
        case .chat: await store.loadCommunity(kind:"message")
        case .history:
            await store.loadArchive()
            await store.loadCommunity(kind:"photo")
        }
    }
    private var photos: some View {
        VStack(alignment:.leading,spacing:16) {
            if store.snapshot?.event.live == true {
                PhotosPicker(selection:$photo,matching:.images) {
                    Label("Add a photo",systemImage:"camera").frame(maxWidth:.infinity,minHeight:46)
                }.buttonStyle(.borderedProminent)
            }
            if let feed = store.feed {
                if feed.posts.isEmpty { Text("Bar photos will appear here.").foregroundStyle(.secondary) }
                ForEach(feed.posts) { post in postCard(post) }
                if feed.posts.count >= 50 {
                    FestiveButton(title:"Load older photos",prominent:false) { Task { await store.loadCommunity(kind:"photo",more:true) } }
                }
            } else { ProgressView() }
        }
    }
    private var chat: some View {
        VStack(alignment:.leading,spacing:14) {
            if store.snapshot?.event.live == true {
                FestiveCard {
                    TextField("Message the crawl",text:$message,axis:.vertical).lineLimit(1...4)
                    FestiveButton(title:"Send message",icon:"paperplane") {
                        let text = message.trimmingCharacters(in:.whitespacesAndNewlines)
                        Task { await store.perform { try await store.sendPost(text:text); message = "" } }
                    }.disabled(message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || message.count > 600 || store.busy)
                }
            }
            if let messages = store.messages {
                if messages.posts.isEmpty { Text("No messages yet.").foregroundStyle(.secondary) }
                ForEach(messages.posts) { post in postCard(post) }
                if messages.posts.count >= 50 {
                    FestiveButton(title:"Load older messages",prominent:false) { Task { await store.loadCommunity(kind:"message",more:true) } }
                }
            } else { ProgressView() }
        }
    }
    private func postCard(_ post: Post) -> some View {
        FestiveCard {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(post.name).font(.headline)
                    let when = post.venue.map { $0 + " · " } ?? ""
                    Text(when + CrawlDate.time(post.createdAt)).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    if !post.mine {
                        Button("Report post", systemImage: "flag") { moderate("report_post", post) }
                        Button("Block author", systemImage: "person.slash") { moderate("block_author", post) }
                    }
                    if store.isOrganiser && post.reported == true {
                        Button("Dismiss report") { moderate("dismiss_reports", post) }
                    }
                    if post.mine || store.isOrganiser {
                        Button("Remove post", systemImage: "trash", role: .destructive) { remove = post }
                    }
                } label: {
                    Image(systemName: post.reported == true ? "flag.fill" : "ellipsis.circle").frame(width:44,height:44)
                }.accessibilityLabel(post.reported == true ? "Reported post actions" : "Post actions")
            }
            if let path = post.path { PrivatePhoto(store:store,path:path) }
            if !post.message.isEmpty { Text(post.message) }
            HStack {
                reaction(post,key:"love",title:"Love",icon:"heart")
                reaction(post,key:"cheer",title:"Cheer",icon:"hands.clap")
                reaction(post,key:"santa",title:"Santa",icon:"gift")
            }
        }
    }
    private func moderate(_ action: String, _ post: Post) {
        Task {
            await store.perform {
                _ = try await store.run(action, ["id": .string(post.id)], community: true)
                store.feed = nil
                store.messages = nil
                await store.loadCommunity(kind: post.kind)
                if action == "report_post" { store.notice = "Reported to the event organisers." }
            }
        }
    }
    private func reaction(_ post: Post,key: String,title: String,icon: String) -> some View {
        let state = post.reactions.first { $0.reaction == key }
        return Button {
            Task { await store.perform {
                _ = try await store.run("reaction",["id":.string(post.id),"reaction":.string(key),
                    "enabled":.bool(!(state?.mine ?? false))],community:true)
                await store.loadCommunity(kind:post.kind)
            } }
        } label: {
            Label(String(state?.count ?? 0),systemImage:icon + ((state?.mine ?? false) ? ".fill" : ""))
                .font(.footnote).frame(minWidth:48,minHeight:44)
        }.buttonStyle(.bordered)
            .accessibilityLabel("\(title), \(state?.count ?? 0)")
            .accessibilityAddTraits(state?.mine == true ? .isSelected : [])
    }
    private var awards: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Best Santa vote").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let cfg = store.feed, let until = cfg.votingUntil, until > .now, cfg.awardsAt == nil {
                Text("Voting closes at \(CrawlDate.time(until)) Wellington time.").font(.footnote).foregroundStyle(.secondary)
                if let data = store.snapshot {
                    ForEach(data.scoreboard.filter { $0.id != data.me.id }) { score in
                        Button {
                            Task { await store.perform {
                                _ = try await store.run("vote",["nominee":.string(score.id)],community:true)
                                await store.loadCommunity(kind:"photo")
                            } }
                        } label: {
                            FestiveCard {
                                HStack {
                                    AppAvatar(store:store,path:score.avatarPath,name:score.name)
                                    Text(score.name).font(.headline)
                                    Spacer()
                                    if cfg.myVote == score.id { Label("Your vote",systemImage:"checkmark.circle.fill").font(.footnote) }
                                }
                            }
                        }.buttonStyle(.plain)
                    }
                }
            } else { Text("Voting is closed.").foregroundStyle(.secondary) }
            Text("Crawl awards").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let awards = store.feed?.awards, !awards.isEmpty { AwardsList(awards:awards) }
            else { Text("Best Santa, Route Champion and Water Champion appear after the crawl.").foregroundStyle(.secondary) }
        }
    }
    private var history: some View {
        VStack(alignment:.leading,spacing:13) {
            NavigationLink {
                TraditionView(tradition:store.feed?.tradition ?? "",tribute:store.feed?.tribute ?? "")
            } label: { Label("Tradition and tribute",systemImage:"heart.text.square").frame(minHeight:44) }
            Text("Past crawls").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if store.archive.isEmpty { Text("Your completed crawls will appear here.").foregroundStyle(.secondary) }
            ForEach(store.archive) { entry in
                NavigationLink {
                    ArchiveDetail(store:store,entry:entry)
                } label: {
                    FestiveCard {
                        HStack {
                            VStack(alignment:.leading) {
                                Text(String(entry.year)).font(.title3.bold())
                                Text("\(entry.checkedIn) bars · \(entry.water) water · \(entry.drinks) drinks")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                        }
                    }
                }.buttonStyle(.plain)
            }
            let past = store.archive.flatMap(\.awards)
            Text("Hall of fame").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if past.isEmpty { Text("Published winners will appear here.").foregroundStyle(.secondary) }
            ForEach(store.archive.filter { !$0.awards.isEmpty }) { entry in
                Text(String(entry.year)).font(.headline)
                AwardsList(awards:entry.awards)
            }
        }
    }
}
struct AwardsList: View {
    let awards: [Award]
    var body: some View {
        ForEach(awards) { award in
            FestiveCard {
                Label(award.title,systemImage:"trophy.fill").font(.headline).foregroundStyle(.tint)
                Text(award.name).font(.title3.bold())
                Text(award.award == "best_santa" ? "\(award.score) votes" : award.award == "route_champion" ? "\(award.score) bars" : "\(award.score) waters")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
struct TraditionView: View {
    let tradition: String
    let tribute: String
    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"Tradition & tribute")
            Image("Santa").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:16)).accessibilityHidden(true)
            Text(tradition.isEmpty ? "Every December, Wellington’s Santas get together for 12 Bars of Xmas." : tradition)
            if !tribute.isEmpty {
                FestiveCard { Text("In our thoughts").font(.headline); Text(tribute) }
            }
        }.navigationTitle("Tradition")
    }
}
struct ArchiveDetail: View {
    let store: CrawlStore
    let entry: ArchiveEntry
    @State private var photos: [Post] = []
    @State private var error: String?

    var body: some View {
        CrawlScroll {
            DisplayTitle(text:"\(entry.year) recap")
            Text(CrawlDate.day(entry.startsAt)).foregroundStyle(.secondary)
            if !entry.recap.isEmpty { FestiveCard { Text(entry.recap) } }
            FestiveCard {
                Text("Your stats").font(.headline)
                Text("\(entry.checkedIn) bars · \(entry.water) water · \(entry.drinks) drinks")
                Text("\(entry.participants) crawlers").font(.footnote).foregroundStyle(.secondary)
            }
            AwardsList(awards:entry.awards)
            if !entry.tradition.isEmpty || !entry.tribute.isEmpty {
                NavigationLink("Tradition and tribute") { TraditionView(tradition:entry.tradition,tribute:entry.tribute) }
            }
            ErrorText(message:error)
            ForEach(photos) { post in
                if let path = post.path {
                    FestiveCard { Text(post.venue ?? post.name).font(.headline); PrivatePhoto(store:store,path:path)
                        if !post.message.isEmpty { Text(post.message) }
                    }
                }
            }
        }.task(id:entry.slug) {
            do { photos = try await store.archiveFeed(slug:entry.slug).posts }
            catch { self.error = error.localizedDescription }
        }
    }
}
struct PrivatePhoto: View {
    let store: CrawlStore
    let path: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:12))
                    .accessibilityLabel("Crawl photo")
            } else if failed { Label("Photo unavailable",systemImage:"photo").padding().foregroundStyle(.secondary) }
            else { ProgressView().frame(maxWidth:.infinity,minHeight:100) }
        }.task(id:path) {
            failed = false; image = nil
            do {
                let bytes = try await store.media(path:path)
                guard !Task.isCancelled else { return }
                if let value = UIImage(data:bytes) { image = value }
                else { failed = true }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
struct PublishPhoto: View {
    @Bindable var store: CrawlStore
    let bytes: Data
    let onPublished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""
    @State private var venue: String?

    var body: some View {
        Form {
            if let image = UIImage(data:bytes) {
                Image(uiImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:14))
            }
            Section("Photo details") {
                Text("Posting sends this photo to OpenAI for safety screening before other members can see it.").font(.footnote)
                TextField("Caption (optional)",text:$caption,axis:.vertical)
                Picker("Stop",selection:$venue) {
                    Text("No stop").tag(Optional<String>.none)
                    ForEach(store.snapshot?.bars ?? []) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            ErrorText(message:store.error)
        }
        .navigationTitle("Add a photo")
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("Post") {
                    Task { await store.perform { try await store.sendPost(text:caption,photo:bytes,venue:venue); onPublished() } }
                }.disabled(store.busy || caption.count > 600)
            }
        }
        .onAppear { venue = store.snapshot?.event.activeBarId }
    }
}
