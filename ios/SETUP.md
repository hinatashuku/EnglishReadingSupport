# MacBook Air で iPhone に入れるまでの手順

無料の Apple ID だけで、自分の iPhone に入れて試せます（有料の開発者登録は不要）。
所要時間の目安：Xcode のダウンロードに 30分〜1時間、その後の作業は 15分ほど。

## 0. 必要なもの

- MacBook Air（macOS 15 以降推奨）
- iPhone（iOS 18 以降）と、Mac につなぐケーブル
- Apple ID（いつも使っているもので OK）

## 1. Xcode を入れる

1. Mac の **App Store** で「Xcode」を検索してインストール（無料・とても大きいので時間がかかります）。
2. 一度起動し、追加コンポーネントのインストールを求められたら「Install」。
   「iOS」のプラットフォームを入れるか聞かれたら、チェックを入れて入れてください。

## 2. コードを Mac に持ってくる

**ターミナル**（Launchpad →「その他」→ ターミナル）を開き、次の2行を1行ずつ貼り付けて Enter。

1行目は「書類」フォルダへ移動、2行目は GitHub からこのアプリのコードを取ってくるコマンドです。
初回は「git コマンドを使うにはデベロッパツールが必要」と出ることがあります。その場合は「インストール」を押し、終わったら2行目をもう一度実行してください。

```
cd ~/Documents
git clone -b claude/project-thread-4knv6q https://github.com/hinatashuku/englishreadingsupport.git
```

あとでコードが更新されたときは、次のコマンドで最新にできます（ZIP のダウンロードは不要です）。

```
cd ~/Documents/englishreadingsupport && git fetch && git checkout claude/project-thread-4knv6q && git pull
```

## 3. Xcode でプロジェクトを開く

Finder で `書類 → englishreadingsupport → ios → EnglishReader.xcodeproj` をダブルクリック。

## 4. 署名（自分の Apple ID で動かす設定）

1. Xcode のメニュー **Xcode → Settings… → Accounts** で「＋」→ Apple ID を追加。
2. 左の一覧のいちばん上の青いアイコン「EnglishReader」→ 中央の TARGETS「EnglishReader」→ 上のタブ **Signing & Capabilities**。
3. **Team** で「（あなたの名前）(Personal Team)」を選ぶ。
4. 赤いエラーで「Bundle Identifier が使えない」と出たら、**Bundle Identifier** の `com.hinatashuku.englishreader` を
   `com.hina.englishreader2` のように、世界で重ならない名前に変えてください。

## 5. iPhone の準備

1. iPhone をケーブルで Mac につなぎ、iPhone に「このコンピュータを信頼しますか？」と出たら「信頼」。
2. iPhone の **設定 → プライバシーとセキュリティ → デベロッパモード** をオン（再起動を求められます）。
   ※ この項目は、一度 Xcode につないだ後に表示されます。見当たらなければ手順 6 を先に試してください。

## 6. 実行

1. Xcode の上部中央、実行先の欄で **自分の iPhone** を選ぶ。
2. 左上の **▶（Run）** を押す。初回はビルドに数分かかります。
3. iPhone に「信頼されていない開発元」と出たら：
   **設定 → 一般 → VPN とデバイス管理** → 自分の Apple ID → 「信頼」。もう一度 ▶。

> 無料の Apple ID で入れたアプリは **7日で起動できなくなります**。そのときは Mac につないで ▶ を押せば、また7日使えます。

## 7. 使い方と最初の設定

- 右上の ＋ から PDF・URL・テキストを読み込みます。ファイルアプリや Safari の共有メニューから「英文リーダー」で開くこともできます。
- 初めて翻訳するとき「英語と日本語の翻訳データをダウンロードしますか？」と出るので、ダウンロードしてください（以後はオフラインでも訳せます）。
- 読んでいる画面の右上の共有ボタン（□↑）から、対訳を **PDF** または **テキスト** で書き出せます。「"ファイル"に保存」やAirDrop、印刷を選べます。
- 文をタップすると、そこから読み上げます。右上の「目次」で見出しへ移動、「Aa」で声・速さ・文字サイズ・ハイライト色を変えられます。
- **声をもっと自然に**：iPhone の **設定 → アクセシビリティ → 読み上げコンテンツ → 声 → 英語** で、
  「拡張」や「プレミアム」と付いた声（例：Ava（プレミアム））をダウンロードすると、アプリの声の一覧に出てきます。

## うまくいかないとき

- ビルドで赤いエラーが出たら、エラーの文（Xcode 左側の ⚠️/⛔️ 一覧）をそのまま Claude に送ってください。
- **おすすめ**：Mac に Claude デスクトップアプリを入れ、**設定 → Claude Code → Remote Control → フォルダを追加** で
  `書類/englishreadingsupport` を追加しておくと、Claude が Mac 上で直接ビルドしてエラーを直せます。
- シミュレーター（Mac 上の仮想 iPhone）でも動きますが、**Apple の翻訳はシミュレーターでは動きません**。翻訳は実機で確認してください。
