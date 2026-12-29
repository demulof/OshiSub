import SwiftUI

struct ChannelsView: View {
    @Environment(AppStore.self) private var store
    @State private var org = "Hololive"
    @State private var channels: [Channel] = []
    @State private var query = ""
    @State private var errorText: String?
    @State private var isLoading = false

    private let orgs = ["Hololive", "Nijisanji", "VSpo", "Independents"]

    var body: some View {
        NavigationStack {
            List {
                if !store.pinned.isEmpty, query.isEmpty {
                    Section("已釘選") { ForEach(store.pinned) { row($0) } }
                }
                Section {
                    Picker("團體", selection: $org) { ForEach(orgs, id: \.self) { Text($0) } }
                    if let errorText { Text(errorText).foregroundStyle(Theme.live) }
                    if isLoading { ProgressView("讀取中") }
                    ForEach(channels.filter { $0.matches(query) }) { row($0) }
                } header: { Text("尋找 VTuber") }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .searchable(text: $query, prompt: "用日文或英文名字搜尋")
            .navigationTitle("頻道")
            .task(id: org + store.holodexKey) { await load() }
        }
    }

    private func row(_ channel: Channel) -> some View {
        Button { store.togglePin(channel) } label: {
            HStack(spacing: 12) {
                AsyncImage(url: channel.photo.flatMap(URL.init(string:))) { $0.resizable() } placeholder: { Theme.rule }
                    .frame(width: 40, height: 40).clipShape(Circle()).accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(channel.name).foregroundStyle(Theme.ink).lineLimit(1)
                    if let english = channel.englishName {
                        Text(english).font(.footnote).foregroundStyle(Theme.faded)
                    }
                }
                Spacer()
                Image(systemName: store.isPinned(channel) ? "pin.fill" : "pin")
                    .foregroundStyle(store.isPinned(channel) ? Theme.live : Theme.faded)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint(store.isPinned(channel) ? "取消釘選" : "釘選")
    }

    private func load() async {
        channels = []
        errorText = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let found = try await store.holodex.channels(org: org)
            if !Task.isCancelled { channels = found }
        } catch {
            if !Task.isCancelled { errorText = error.localizedDescription }
        }
    }
}
