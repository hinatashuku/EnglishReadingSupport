# English Reader — 英文読解補助ツール

英語論文の PDF や英文テキストを読み込むと、一文ごとに「英文 → 日本語訳」を交互に表示し（訳は段落の文脈ごと翻訳）、
文単位で読み上げる Web ツールです。サーバー不要の静的サイトで、すべてブラウザ内で動作します。

## 主な機能

- **PDF の読み込みと整形（論文 PDF モード）** — `paper2text.py` のロジックを JavaScript に移植
  - 二段組レイアウトの読み順復元（左カラム → 右カラム）
  - 行末ハイフンで分断された単語の結合
  - ヘッダー / フッター / ページ番号 / arXiv 透かしの除去
  - 引用番号（`[1]` 形式・上付き数字）の除去
  - 図・表をページから画像として切り出し、本文の元の位置にキャプションの対訳つきで表示
  - 別行立て数式（式番号付き）と数式断片行の除去
  - タイトル・セクション見出しの検出と段落分け
- **対訳表示** — 段落単位の自動翻訳（Google 翻訳、定番の見出しは辞書訳）または手動貼り付け訳。元の段落・改行を保持。縦（上下）/ 左右レイアウト切替
- **読み上げ** — Web Speech API による文単位の読み上げ。クリック再生・速度調整・音声選択・章送り
- **広告バー** — 画面下部に固定表示される Google AdSense 対応の広告枠

## ファイル構成

| ファイル | 内容 |
|---|---|
| `index.html` | 本体（ツール全体・広告バーを含む単一ファイル） |
| `privacy.html` | プライバシーポリシー・免責事項（AdSense 掲載に必要） |
| `ads.txt` | AdSense 用 ads.txt のテンプレート |
| `pdf.min.js` / `pdf.worker.min.js` | PDF 解析ライブラリ（pdfjs-dist 3.11.174 を同梱） |

## 公開手順（Vercel・一般公開版）

一般公開版は `site` ブランチを Vercel（無料の Hobby プラン）で公開します。

1. Vercel で **Add New… → Project** からこのリポジトリを Import（Root Directory は `./`、Framework Preset は Other）
2. **Settings → Environments → Production → Branch Tracking** を `site` にする
3. **Analytics** を Enable にすると、アクセス数が見られます（`〜.vercel.app` で開いたときだけ計測）

## 公開手順（GitHub Pages）

1. このリポジトリの **Settings → Pages** を開く
2. **Source: Deploy from a branch**、Branch にデフォルトブランチ（`main` など）と `/ (root)` を選んで保存
3. 数分後に `https://<ユーザー名>.github.io/EnglishReadingSupport/` で公開されます

独自ドメインを使う場合は、Pages 設定の Custom domain に設定してください（AdSense 審査にはサブドメインでない独自ドメインの方が通りやすいと言われています）。

## 広告（Google AdSense）の設定

1. [Google AdSense](https://adsense.google.com/) にサイトを登録し、審査を通す
   - 審査時に「プライバシーポリシーの設置」が求められます（`privacy.html` を用意済み）
2. 審査通過後、AdSense 管理画面で **ディスプレイ広告ユニット** を作成し、
   `data-ad-client`（`ca-pub-…`）と `data-ad-slot` の値を控える
3. `index.html` の先頭付近にある設定を書き換える:

   ```js
   const ADSENSE = {
     client: 'ca-pub-XXXXXXXXXXXXXXXX',
     slot: 'XXXXXXXXXX'
   };
   ```

4. `ads.txt` の `pub-0000000000000000` を自分の ID に書き換え、コメント（`# `）を外す
5. 未設定の間は、広告バーにプレースホルダー（「広告スペース」）が表示されます

> 補足: 画面下部の固定広告はコンテンツに重ならないよう本文側に余白を確保しています。
> モバイルでのアンカー広告は、AdSense の「自動広告」からアンカー広告を有効にする方法もあります
> （その場合はこの広告バーと重複しないよう、どちらか一方にしてください）。

## 注意事項

- 自動翻訳はブラウザから `translate.googleapis.com`（非公式エンドポイント）へ段落単位でリクエストします。
  無保証であり、将来利用できなくなる可能性があります。その場合は「自分で訳文を貼り付ける」モードを利用してください。
- 読み上げ音声はブラウザ依存です。Chrome / Edge を推奨します。
- 入力した文書はサーバーに保存されません（localStorage による端末内保存のみ）。

## ローカルでの開発・確認

静的ファイルのみなので、リポジトリのフォルダで簡易サーバーを立てるだけで確認できます:

```bash
python3 -m http.server 8000
# → http://localhost:8000/
```

PDF 解析ライブラリ（pdf.js）は同梱してあるため、ネット接続がなくても PDF の読み込みと
手動訳モードは動作します（自動翻訳のみネット接続が必要です）。
