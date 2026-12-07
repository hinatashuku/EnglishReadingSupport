# 英文リーダー（iOS アプリ）

英文（PDF・テキスト・URL）を読み込み、**英文1文 → 日本語訳1文** を交互に並べて表示し、
iPhone の英語音声で読み上げながら自動でスクロールする、自分用の iOS アプリです。

- 翻訳は **Apple の翻訳**（iPhone の中で動く無料の翻訳）だけを使います。API キーや料金は不要です。
- 訳は段落まるごとで作り（文脈を反映）、それを1文ずつに割り当てます。訳は保存され、同じ文書を開き直しても訳し直しません。
- 論文 PDF は二段組・見出し・図表を解析し、図表は本文で最初に言及された段落の直後に置きます。
- 読んでいる文書を、対訳のまま **PDF（A4・図表つき）** や **テキスト** に書き出せます。
- 引用（Smith et al., 2020）や [12] は読み上げで飛ばします。参考文献リストは読み上げ・翻訳しません。

## ファイルの役割

| ファイル | 中身 |
|---|---|
| `EnglishReaderApp.swift` | アプリの入口 |
| `LibraryView.swift` | 最初の画面（文書の一覧と読み込み） |
| `ReaderView.swift` | 対訳を読む画面・再生バー・目次 |
| `ReaderModel.swift` | 表示する行の組み立てと Apple 翻訳の呼び出し |
| `SpeechController.swift` | 読み上げ（1文ずつ・ロック画面からの操作） |
| `PaperPDFParser.swift` | 論文 PDF の解析（二段組・見出し・数式除去・図表の切り出し） |
| `TextProcessing.swift` | 段落・文の区切り、見出しの辞書訳、読み上げ用テキスト |
| `Aligner.swift` | 段落の訳を英文の各文に割り当てる |
| `Importer.swift` | PDF・テキスト・URL の読み込み |
| `Exporter.swift` | 対訳の PDF・テキストへの書き出し |
| `DocumentStore.swift` | 文書と訳の保存 |
| `Settings.swift` | 設定（声・速さ・文字サイズ・ハイライト色） |

## Mac で動かす手順

[ios/SETUP.md](SETUP.md) を見てください。
