import Foundation
var failed = 0, count = 0
func check(_ ok: Bool, _ name: String) { count += 1; if !ok { failed += 1; print("FAIL", name) } }

let id = "dQw4w9WgXcQ"
for u in [id, "https://www.youtube.com/watch?v=\(id)&t=5", "youtu.be/\(id)?si=x", "https://youtube.com/shorts/\(id)?feature=share",
          "https://m.youtube.com/live/\(id)", " https://www.youtube.com/embed/\(id) "] { check(YouTubeLink.videoID(from: u) == id, u) }
for u in ["", "hello", "https://evil.com/watch?v=\(id)", "https://notyoutube.com/watch?v=\(id)", "https://youtube.com/@name"] { check(YouTubeLink.videoID(from: u) == nil, "bad " + u) }

check(GeminiClient.seconds("01:05") == 65, "mmss"); check(GeminiClient.seconds("1:00:01") == 3601, "hmmss")
check(GeminiClient.seconds("5") == nil && GeminiClient.seconds("a:b") == nil && GeminiClient.seconds("") == nil, "bad stamps")
let subs = GeminiClient.parseSubtitles(#"[{"start":"00:10","end":"00:12","ja":"b","zh":"乙"},{"start":"00:01","end":"00:01","ja":"a","zh":"甲"},{"start":"x","end":"y","ja":"c","zh":"丙"}]"#)
check(subs.map(\.target) == ["甲", "乙"], "sorted, bad dropped"); check(subs[0].end == 2.5, "min length")
let t = SubtitleTimeline(subs)
check(t.line(at: 0) == nil && t.line(at: 1)?.target == "甲" && t.line(at: 5) == nil && t.line(at: 11)?.target == "乙" && t.line(at: 99) == nil, "timeline")
check(SubtitleTimeline([]).line(at: 1) == nil, "empty timeline")

let g = Glossary(custom: [GlossaryEntry(source: "歌", target: "X"), GlossaryEntry(source: "歌枠", target: "歌回"), GlossaryEntry(source: "", target: "壞")])
check(g.apply(to: "今日は歌枠です") == "今日は歌回です", "longest first")
check(g.prompt(for: "無関係") == "", "glossary filter")

let v = try JSONDecoder().decode([Video].self, from: Data(#"[{"id":"a","title":"t","type":"stream","status":"live","duration":0,"start_actual":"2026-12-29T08:00:00.000Z","live_viewers":12,"channel":{"id":"UC1","name":"n","english_name":null}},{"id":"b","title":"t","status":"upcoming","start_scheduled":"2026-12-30T08:00:00Z","channel_id":"UC2"}]"#.utf8))
check(v[0].isLive && v[0].ownerID == "UC1" && v[0].date != nil, "live decode"); check(v[1].isUpcoming && v[1].ownerID == "UC2" && v[1].date != nil, "upcoming decode")
let r = try HolodexClient(apiKey: "k").request("/users/live", ["channels": "a,b"])
check(r.url?.absoluteString == "https://holodex.net/api/v2/users/live?channels=a,b" && r.value(forHTTPHeaderField: "X-APIKEY") == "k", "request")
check((try? HolodexClient(apiKey: "").request("/live")) == nil, "no key")

func resp(_ s: String, _ c: Int) -> Result<String, Error> { Result { try GeminiClient.parseResponse(Data(s.utf8), status: c) } }
check((try? resp(#"{"candidates":[{"content":{"parts":[{"text":"想","thought":true},{"text":"好"}]}}]}"#, 200).get()) == "好", "gemini ok")
check((try? resp(#"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"["}]}}]}"#, 200).get()) == nil, "truncated")
check((try? resp("<html>", 500).get()) == nil && (try? resp("{}", 200).get()) == nil, "gemini errors")
var q = TranslationQueue(); let a = UUID(), b = UUID()
check(q.next() == nil, "queue empty")
q.setPartial("うわ"); check(q.next() == nil, "short partial skipped")
q.setPartial("うわ綺麗"); check(q.next() == .partial("うわ綺麗") && q.next() == nil, "partial once")
q.setPartial("うわ綺麗だ"); q.add(a); q.add(b)
check(q.next() == .line(b) && q.next() == .line(a) && q.next() == nil, "newest first, none dropped, stale partial cleared")

let sm = LiveProtocol.setup(instruction: LiveProtocol.instruction(channel: "c", title: "t\"x", glossary: g))
let so = (try JSONSerialization.jsonObject(with: Data(sm.utf8)) as! [String: Any])["setup"] as! [String: Any]
let tc = (so["generationConfig"] as! [String: Any])["translationConfig"] as! [String: Any]
check(so["model"] as? String == "models/gemini-4-live-translate" && tc["targetLanguageCode"] as? String == "zh-Hant", "live setup")
check(LiveProtocol.url(apiKey: "a&b")?.absoluteString.hasSuffix("?key=a%26b") == true, "live url")
check(LiveProtocol.parse(Data(#"{"setupComplete":{}}"#.utf8)).isReady && LiveProtocol.parse(Data("x".utf8)) == .init(), "live ready")
let le = LiveProtocol.parse(Data(#"{"serverContent":{"outputTranscription":{"text":"你好"},"inputTranscription":{"text":"やあ"},"turnComplete":true}}"#.utf8))
check(le.target == "你好" && le.source == "やあ" && le.turnEnded, "live transcript")
var ta = TranscriptAssembler()
ta.add(source: "きれい", target: "哇，真"); check(ta.take(force: false) == nil, "no end yet")
ta.add(source: "だね", target: "漂亮。然後"); check(ta.take(force: false) == .init(source: "きれいだね", target: "哇，真漂亮。") && ta.target == "然後", "split at end")
check(ta.take(force: true)?.target == "然後" && ta.take(force: true) == nil, "force")
ta.add(source: "", target: "對啊"); ta.add(source: "", target: "對啊就是"); check(ta.target == "對啊就是", "cumulative")
ta = .init(); ta.add(source: "", target: "嗯。"); check(ta.take(force: false) == nil, "short waits")

// 截圖裡的情況：連續說話、系統一直不確定，每次多幾個字。
let talk = "そうなんだ幽霊がいたりとかあったらしいのよちょっていなんかその画面の切り替えを忘れてたのコーデがいねおっかいね明るくできるそうそうそうそうここでほら色がはいじゃ行くね。ここはまだねわかりやすそうだけどうんこんな感じうん"
var seg = LiveSegmenter(), out: [String] = [], longest = 0
for n in stride(from: 3, through: talk.count, by: 3) {
    out += seg.update(String(talk.prefix(n)))
    longest = max(longest, seg.open.count)
}
out += seg.finalize(talk)
if let last = seg.flush() { out.append(last) }
print(out.joined(separator: " / "), "longest", longest)
check(out.joined() == talk, "nothing lost or repeated")
check(longest <= LiveSegmenter.hardLimit + 6 && out.allSatisfy { $0.count <= LiveSegmenter.hardLimit } && out.count >= 3, "bounded")
// 切開之後系統改寫前文並補標點，不可重複或漏字。
seg = .init()
_ = seg.update("これは昨日の話なんですけど友達と一緒に買い物に行ってき"); let first = seg.update("これは昨日の話なんですけど友達と一緒に買い物に行ってきて")
check(first == ["これは昨日の話なんですけど"], "clause cut \(first)")
check(seg.finalize("これはきのうの話なんですけど、友達と一緒に買い物に行ってきました。") == ["友達と一緒に買い物に行ってきました。"] && seg.open.isEmpty, "realigned")
// 短片段不可切碎。
seg = .init()
check(seg.update("それ高く").isEmpty && seg.update("それ高くになって").isEmpty && seg.finalize("それ高くになって").isEmpty && seg.update("てください").isEmpty && seg.finalize("てください。") == ["それ高くになってください。"].map { _ in "それ高くになっててください。" }, "fragments joined")
// 停頓收尾後，系統才補上句號。
seg = .init(); _ = seg.update("うわ綺麗"); check(seg.flush() == "うわ綺麗" && seg.finalize("うわ綺麗。").isEmpty && seg.open.isEmpty, "late period ignored")
_ = seg.update("次いこう"); check(seg.open == "次いこう" && seg.finalize("次いこう！") == ["次いこう！"], "next sentence")
seg = .init(); check(seg.flush() == nil && seg.update("").isEmpty && seg.finalize("").isEmpty, "empty segmenter")

check(Caption.tail("短句", limit: 40) == "短句" && Caption.tail("一二三四，五六七八九十", limit: 10) == "五六七八九十", "caption tail")
ta = .init(); ta.add(source: "", target: String(repeating: "字", count: 49)); check(ta.take(force: false)?.target.count == 49, "voice cap")
ta = .init(); ta.add(source: "", target: String(repeating: "字", count: 20) + "，" + String(repeating: "字", count: 15)); check(ta.take(force: false)?.target.count == 21 && ta.target.count == 15, "voice comma")

let cid = "123-abc.apps.googleusercontent.com"
check(GoogleOAuth.isValid(clientID: cid) && !GoogleOAuth.isValid(clientID: ".apps.googleusercontent.com") && !GoogleOAuth.isValid(clientID: "x"), "client id")
check(GoogleOAuth.redirect(clientID: cid) == "com.googleusercontent.apps.123-abc:/oauth2redirect", "redirect")
let cb = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?state=s&code=4%2F0A")!
check((try? GoogleOAuth.code(from: cb, state: "s")) == "4/0A" && (try? GoogleOAuth.code(from: cb, state: "z")) == nil, "code and state")
check(String(decoding: GoogleOAuth.form(["b": "a/b c", "a": "1"]), as: UTF8.self) == "a=1&b=a%2Fb%20c", "form")
let (subsList, next) = try YouTubeClient.parseSubscriptions(Data(#"{"nextPageToken":"p2","items":[{"snippet":{"title":"甲","resourceId":{"channelId":"UCabc"},"thumbnails":{"default":{"url":"u"}}}}]}"#.utf8))
check(subsList.first?.id == "UCabc" && subsList.first?.photo == "u" && next == "p2", "subscriptions")
check(YouTubeClient.streamPlaylist(channelID: "UCabc") == "UULVabc", "live playlist")
let yv = try YouTubeClient.parseVideos(Data(#"{"items":[{"id":"L","snippet":{"title":"t","channelId":"UC1","channelTitle":"n","liveBroadcastContent":"live"},"liveStreamingDetails":{"actualStartTime":"2026-12-29T08:00:00Z","concurrentViewers":"12"}},{"id":"N","snippet":{"title":"t","channelId":"UC1","channelTitle":"n","liveBroadcastContent":"none"}}]}"#.utf8))
check(yv.count == 1 && yv[0].isLive && yv[0].liveViewers == 12, "live only")
func throwsNotFound(_ s: Int) -> Bool { do { try YouTubeClient.check(Data(), status: s); return false } catch is YouTubeClient.NotFound { return true } catch { return false } }
check(throwsNotFound(404) && !throwsNotFound(403) && !throwsNotFound(200), "not found")
func vid(_ id: String, _ st: String, _ ch: String, _ n: Int = 0, _ at: String? = nil) -> Video { Video(id: id, title: id, status: st, startScheduled: at, liveViewers: n, channelID: ch) }
check(VideoList.live([vid("a", "live", "P", 1)], [vid("a", "live", "P", 1), vid("b", "live", "Q", 9), vid("c", "live", "R", 99)], pinned: ["P"]).map(\.id) == ["a", "c", "b"], "merge live")
let t0 = Video.parseDate("2026-12-29T00:00:00Z")!
check(VideoList.upcoming([], [vid("free", "upcoming", "P", 0, "2027-12-31T00:00:00Z"), vid("z", "upcoming", "P", 0, "2026-12-30T00:00:00Z"), vid("y", "upcoming", "P", 0, "2026-12-29T05:00:00Z")], now: t0).map(\.id) == ["y", "z"], "upcoming window")

let bt = BuiltinGlossary.terms
check(bt.count == 697 && Set(bt.map(\.source)).count == 697 && BuiltinGlossary.categories.count == 14, "builtin loaded \(bt.count)")
check(bt.first { $0.source == "みこち" }?.target == "mikochi" && bt.first { $0.source == "げんぬ" }?.target == "こかげ", "user edits kept")
func gr(_ c: String, _ o: String = "", _ t: String = "") -> Set<VTuberGroup> { BuiltinGlossary.groups(channel: c, org: o, title: t) }
check(gr("Miko Ch. さくらみこ") == [.hololive] && gr("x", "Hololive") == [.hololive] && gr("x", "VSpo") == [.vspo] && gr("Kanae Channel", "Nijisanji") == [.nijisanji], "groups")
check(gr("叶 / Kanae") == [.nijisanji] && gr("願いが叶う") == [] && gr("個人勢ちゃん", "", "雑談") == [], "short names")
check(gr("兎田ぺこら", "", "葛葉さんと花芽すみれさん") == [.hololive, .vspo], "collab")
let pg = Glossary(custom: [GlossaryEntry(source: "ぺこーら", target: "我"), GlossaryEntry(source: "雑談", target: "")], channel: "兎田ぺこら", org: "", title: "")
check(pg.apply(to: "ぺこーらと宝鐘マリンの雑談") == "我と寶鐘瑪琳の雑談", "custom wins \(pg.apply(to: "ぺこーらと宝鐘マリンの雑談"))")
check(!pg.prompt().contains("葛葉") && !pg.prompt().contains("雑談→") && pg.prompt().hasPrefix("ぺこーら→我"), "prompt scope")
let ng = Glossary(custom: [], channel: "", org: "Nijisanji", title: "")
check(ng.apply(to: "フレンドとマナーの話、フレンさん") == "フレンドとマナーの話、芙蓮さん", "word edges \(ng.apply(to: "フレンドとマナーの話、フレンさん"))")
check(ng.apply(to: "無理に叶える") == "無理に叶える" && ng.prompt(for: "ひばさん").contains("ひば→雲雀"), "short is hint only")
for o in ["Hololive", "VSpo", "Nijisanji"] {
    let x = Glossary(custom: [], channel: "", org: o, title: ""), full = x.prompt(), cut = x.prompt(limit: 3500)
    print(o, x.builtin.count, "terms", full.count, "chars, voice", cut.split(separator: "\n").count, cut.count)
    check(cut.count <= 3500 && x.builtin.filter { $0.group != nil }.allSatisfy { cut.contains($0.source + "→" + $0.target) }, "names fit \(o)")
}
let started = Date(); for _ in 0..<100 { _ = ng.apply(to: String(repeating: "今日はフレンドと歌枠の話", count: 5)) }
print("apply ms", Date().timeIntervalSince(started) * 10)

func scans() async throws {
for _ in 0..<20 {
    let all = (0..<300).map { "UC\($0)" }
    let r = try await ChannelScanner.scan(all) { id in
        try await Task.sleep(nanoseconds: UInt64.random(in: 1...500_000))
        return id.hasSuffix("7") ? nil : [id + "-a", id + "-b"]
    }
    check(Set(r.missing) == Set(all.filter { $0.hasSuffix("7") }) && r.missing.count == 30, "scan missing")
    check(Set(r.ids).count == 540 && r.ids.count == 540, "scan ids")
}
do {
    _ = try await ChannelScanner.scan(["a", "b", "c"]) { if $0 == "b" { throw ServiceError(message: "x") }; return [$0] }
    check(false, "scan error")
} catch { check((error as? ServiceError)?.message == "x", "scan error") }
let none = try await ChannelScanner.scan([]) { _ in nil }
check(none.ids.isEmpty && none.missing.isEmpty, "scan empty")

}
try await scans()
print("\(count - failed)/\(count) passed"); exit(failed == 0 ? 0 : 1)
