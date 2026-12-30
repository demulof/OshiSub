import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    if store.google.isSignedIn {
                        LabeledContent("已登入", value: "\(store.subscriptions.count) 個訂閱頻道")
                        Button("登出並撤銷授權", role: .destructive) { Task { await store.signOut() } }
                    } else {
                        TextField("Google 用戶端 ID", text: $store.googleClientID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("登入 Google") { Task { await store.signIn() } }
                            .disabled(store.googleClientID.isEmpty)
                    }
                    if let error = store.errorText { Text(error).foregroundStyle(Theme.live) }
                } header: { Text("YouTube 訂閱") } footer: {
                    Text("登入後，看台會顯示訂閱頻道的直播。App 只能讀取，不能更改你的帳號；訂閱清單只存在這支 iPhone。")
                }

                Section {
                    SecureField("Holodex 金鑰", text: $store.holodexKey)
                    SecureField("Gemini 金鑰（選填）", text: $store.geminiKey)
                    Link("取得 Holodex 金鑰", destination: URL(string: "https://holodex.net/settings")!)
                    Link("取得 Gemini 金鑰", destination: URL(string: "https://aistudio.google.com/apikey")!)
                } header: { Text("金鑰") } footer: { Text("金鑰只存在這支 iPhone。") }

                Section {
                    Picker("翻譯方式", selection: $store.engine) {
                        ForEach(TranslationEngine.allCases) { Text($0.label).tag($0) }
                    }
                    if !store.geminiKey.isEmpty {
                        TextField("Gemini 模型", text: $store.geminiModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Picker("擷取範圍", selection: $store.scope) {
                        ForEach(CaptureScope.allCases) { Text($0.label).tag($0) }
                    }
                } header: { Text("即時翻譯") } footer: {
                    Text("「Gemini 語音」會把擷取到的聲音即時送到 Google 翻譯；「手機辨識加 Gemini 修正」只送出辨識後的文字。兩者都計入你的 Gemini 用量，免費額度的內容可能被 Google 用來改進產品。「只用手機內建」不會送出內容。")
                }

                Section("字幕") {
                    Picker("全螢幕字幕位置", selection: $store.placement) {
                        ForEach(CaptionPlacement.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("同時顯示日文", isOn: $store.showSource)
                    VStack(alignment: .leading) {
                        Text("中文字幕大小").font(.system(size: store.fontSize, weight: .semibold))
                        Slider(value: $store.fontSize, in: 16...40, step: 1) { Text("字幕大小") }
                    }
                    NavigationLink("譯名詞庫") { GlossaryView() }
                }

                Section("關於") {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    Link("直播資料由 Holodex 提供", destination: URL(string: "https://holodex.net")!)
                    Link("Google 隱私權政策", destination: URL(string: "https://policies.google.com/privacy")!)
                    Link("YouTube 服務條款", destination: URL(string: "https://www.youtube.com/t/terms")!)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("設定")
        }
    }
}

struct GlossaryView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach($store.glossary) { $entry in
                    HStack {
                        TextField("日文", text: $entry.source)
                        Image(systemName: "arrow.right").foregroundStyle(Theme.faded).accessibilityHidden(true)
                        TextField("不使用", text: $entry.target)
                    }
                }
                .onDelete { store.glossary.remove(atOffsets: $0) }
                Button("新增譯名") { store.glossary.append(GlossaryEntry(source: "", target: "")) }
            } header: { Text("我的譯名") } footer: {
                Text("和內建詞庫重複時，以這裡為準。向左滑可以刪除。")
            }

            Section {
                Toggle("使用內建詞庫", isOn: $store.usesBuiltinGlossary)
                if store.usesBuiltinGlossary {
                    ForEach(BuiltinGlossary.categories, id: \.self) { category in
                        NavigationLink(category) { BuiltinGlossaryView(category: category) }
                    }
                }
            } header: { Text("內建詞庫（\(BuiltinGlossary.terms.count)）") } footer: {
                Text("App 會依頻道和標題，選用所屬團體的名單。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .navigationTitle("譯名詞庫")
    }
}

struct BuiltinGlossaryView: View {
    let category: String
    @Environment(AppStore.self) private var store
    @State private var query = ""

    private var terms: [BuiltinTerm] {
        BuiltinGlossary.terms.filter {
            $0.category == category && (query.isEmpty || $0.source.localizedStandardContains(query)
                || store.target(of: $0).localizedStandardContains(query))
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(terms) { term in
                    HStack {
                        Text(term.source).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.right").foregroundStyle(Theme.faded).accessibilityHidden(true)
                        TextField("不使用", text: Binding(get: { store.target(of: term) },
                                                         set: { store.setTarget($0, of: term) }))
                            .accessibilityLabel("\(term.source) 的譯名")
                    }
                }
            } footer: { Text("點中文可以修改，清空就不使用這個詞。") }
        }
        .searchable(text: $query, prompt: "搜尋日文或中文")
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .navigationTitle(category)
        .navigationBarTitleDisplayMode(.inline)
    }
}
