import SwiftUI

struct HomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var link = ""
    @State private var linkError = false
    @State private var path: [WatchItem] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    linkField
                    if let error = store.errorText {
                        Text(error).font(.callout).foregroundStyle(Theme.live)
                    }
                    if !store.google.isSignedIn, store.pinned.isEmpty {
                        hint("到「設定」登入 Google 帳號，這裡就會顯示你訂閱的頻道有誰在直播。也可以填入 Holodex 金鑰後釘選 VTuber，或直接貼上連結。")
                    } else {
                        section("直播中", store.live, empty: "目前沒有人在直播")
                        section("即將開始", Array(store.upcoming.prefix(20)), empty: "目前沒有預告")
                        if !store.pinned.isEmpty {
                            section("釘選頻道的影片", Array(store.recent.prefix(30)), empty: "還沒有影片")
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.paper)
            .navigationTitle("看台")
            .refreshable { await store.refresh(force: true) }
            .navigationDestination(for: WatchItem.self) { WatchView(item: $0) }
        }
        .task(id: store.pinned.map(\.id)) { await store.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
    }

    private var linkField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("貼上 YouTube 連結", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(openLink)
                Button("觀看", action: openLink).fontWeight(.semibold).disabled(link.isEmpty)
            }
            .frame(minHeight: 44)
            Rectangle().fill(Theme.ink).frame(height: 1)
            if linkError {
                Text("這不是 YouTube 影片連結").font(.footnote).foregroundStyle(Theme.live)
            }
        }
    }

    private func openLink() {
        guard let id = YouTubeLink.videoID(from: link) else {
            linkError = true
            return
        }
        linkError = false
        path.append(WatchItem(video: .pasted(id: id), isShorts: YouTubeLink.isShorts(link)))
        link = ""
    }

    private func hint(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.faded).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func section(_ title: String, _ videos: [Video], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionRule(title: title)
            if videos.isEmpty { hint(store.isLoading ? "讀取中" : empty) }
            ForEach(videos) { video in
                NavigationLink(value: WatchItem(video: video, isShorts: false)) {
                    VideoRow(video: video, channel: store.channelName(for: video))
                }
                .buttonStyle(.plain)
                if video.id != videos.last?.id { Rectangle().fill(Theme.rule).frame(height: 1) }
            }
        }
    }
}

struct WatchItem: Hashable {
    let video: Video
    let isShorts: Bool
}

struct VideoRow: View {
    let video: Video
    let channel: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/mqdefault.jpg")) { image in
                image.resizable().scaledToFill()
            } placeholder: { Theme.rule }
            .frame(width: 128, height: 72)
            .clipped()
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(video.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text(channel).font(.footnote).foregroundStyle(Theme.faded).lineLimit(1)
                Text(status).font(.footnote).foregroundStyle(video.isLive ? Theme.live : Theme.faded)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        if video.isLive {
            guard let viewers = video.liveViewers, viewers > 0 else { return "直播中" }
            return "直播中，\(viewers.formatted()) 人觀看"
        }
        guard let date = video.date else { return "" }
        return date.formatted(.dateTime.locale(Locale(identifier: "zh_TW")).month().day().weekday().hour().minute())
    }
}
