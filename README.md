# 推看（OshiSub）0.1

在 iPhone 上看 YouTube 直播與影片，並顯示繁體中文字幕。使用時不需要電腦。

## 需求
- iOS 27 以上
- 安裝時需要 Windows 或 Mac 一次；用免費 Apple 帳號安裝，約 7 天要重新簽署

## 編譯與安裝
1. 在 GitHub 建立私人儲存庫，把這個資料夾的內容推到 `main`。
2. 到 Actions 等「編譯 iPhone App」完成，下載 `OshiSub-ipa` 並解壓縮。
3. 用 Sideloadly 或 AltStore 把 `OshiSub.ipa` 裝到 iPhone。
4. iPhone 依提示開啟「開發者模式」，並在「設定 → 一般 → VPN 與裝置管理」信任自己的帳號。

## 第一次測試
1. 不填金鑰，直接貼上一支日文 YouTube 影片連結並播放。
2. 按「即時翻譯」，同意下載語言資料與擷取畫面。
3. 看右側音量條有沒有跳動。沒有跳動時，到「設定」更換擷取範圍再試。

## 檔案
- `App/Core`：資料、連結解析、Holodex、Gemini、字幕與詞庫
- `App/Capture`：系統聲音擷取、日文辨識、翻譯流程
- `App/Player`：YouTube 官方嵌入播放器
- `App/Views`：畫面
- `App/Store`：設定與金鑰
- `Tests`：核心邏輯測試

直播資料由 [Holodex](https://holodex.net) 提供。
