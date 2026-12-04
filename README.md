# ClipySync — Clipyのスニペットを別のMacと同期するアプリ

Mac用クリップボードアプリ **Clipy** のスニペットを、別のMacと同期するメニューバーアプリです。
自宅と職場のMacなど、2台のMacで同じスニペットを使いたいときに使えます。

- メニューバーのアイコンから「今すぐ同期」を押すだけで、Clipyのスニペットをもう1台のMacとそろえます。フォルダ・タイトル・本文・並び順・有効/無効も同期します。
- iCloud Drive などの共有フォルダを使うので、ファイルを手で移したり、コマンドを打ったりする必要はありません。
- コピー履歴は同期しません。

> Clipyの公式アプリではありません。Clipyの開発元とは関係のない、個人が作ったアプリです。

## ダウンロード

**[最新版をダウンロード（ClipySync.zip）](https://github.com/Kazunori-Tonouchi/ClipySync/releases/latest)**

ページ下の「Assets」にある `ClipySync.zip` をダウンロードし、ダブルクリックで展開すると `ClipySync.app` ができます。両方のMacに入れてください。

## 必要なもの

- 両方のMacに Clipy 1.4 系（1.4.2 で確認）
- macOS 13 以降
- 2台で共有できるフォルダ（初期設定は iCloud Drive。Dropbox や Google Drive のフォルダも選べます）

## 初回の準備（各Macで1回だけ）

1. `ClipySync.app` を「アプリケーション」フォルダに入れて開きます。
   - 「開けません」と出た場合は、**システム設定 → プライバシーとセキュリティ** の下のほうにある「このまま開く」を押してください（Apple に登録していない自作アプリのため）。
2. メニューバーの ⟳ アイコン →「今すぐ同期」を押します。
   - 初回は確認の画面が出ます。件数を見て「同期する」を押してください。
   - iCloud Drive へのアクセス許可を求められたら「許可」を押してください。
3. もう1台のMacでも同じように「今すぐ同期」を押すと、1台目のスニペットが取り込まれます。
   - 両方に同じスニペット（フォルダ名・タイトル・本文が同じ）がある場合は、1つにまとめます。

必要なら、メニューの「ログイン時に起動」をオンにしてください。

## ふだんの使い方

スニペットを編集したMacで「今すぐ同期」→ もう1台で「今すぐ同期」。

- Clipyに反映する変更があるときだけ、Clipyを一度終了して起動し直します（数秒）。
- 片方で削除したものは、もう片方でも削除されます。
- iCloudへの反映が遅れていて、相手のMacの最新の変更がまだ届いていないこともあります。そのときは少し待ってからもう一度押してください。古いデータで新しい変更が巻き戻ることはありません。

## 2台で食い違ったとき

| 状況 | どうなるか |
|---|---|
| 2台で同じスニペットのタイトルか本文を別々に変更 | 新しいほうを残し、古いほうは「〇〇（競合・Mac名）」という別のスニペットとして残す |
| 片方はタイトル、もう片方は本文を変更 | 両方の変更を合わせる |
| 片方で削除、もう片方で編集 | 編集したほうを残す |
| 片方でフォルダを削除、もう片方でそのフォルダにスニペットを追加 | フォルダと追加したスニペットを残す |

食い違いがあったときは、同期のあとにメッセージで知らせます。

## バックアップと元に戻す方法

Clipyを書き換える前に、そのMacのスニペットを毎回バックアップします（最新30回分）。
メニューの「バックアップから戻す」で、その時点の状態に戻せます。戻した内容は、次に同期したときにほかのMacにも反映されます。

## 注意

- Clipyの公式の機能ではありません。Clipyのデータ（`~/Library/Application Support/com.clipy-app.Clipy/sqlite.db`）のスニペット部分を直接書き換えます。
- Clipyのアップデートでデータの形式が変わった場合は、何も書き換えずに止まります（「データ形式が想定と違う」と表示されます）。
- Clipyの設定で「終了時に履歴を消去」をオンにしているMacでは、同期でClipyを再起動したときにコピー履歴が消えます。
- 同期の最中にClipyでスニペットを編集しないでください。
- 無保証です。ご自身の判断でお使いください（Clipyを書き換える前には、毎回バックアップを取ります）。

## データの置き場所

| もの | 場所 |
|---|---|
| 同期フォルダ（2台で共有） | `iCloud Drive/ClipySync/devices/`（各Macが自分のファイルだけを書く） |
| このMacの同期状態 | `~/Library/Application Support/ClipySync/state.json` |
| バックアップ | `~/Library/Application Support/ClipySync/Backups/` |

## English

ClipySync is a small macOS menu bar app that syncs your **Clipy** snippets (folders, titles, contents, order) between two Macs through a shared folder (iCloud Drive by default). Install it on both Macs and press "今すぐ同期" (Sync Now) on each one. Requires macOS 13+ and Clipy 1.4.x. The interface is in Japanese. This is an unofficial app, not affiliated with the Clipy project. Released under the MIT License.

## 作り直す場合（開発者向け）

```bash
./build.sh        # build/ClipySync.app を作る（Apple シリコン / Intel 両対応）
swift test        # 同期の自動テスト
build/ClipySync.app/Contents/MacOS/ClipySync --dry-run   # 何も書き換えずに、同期したら何が起きるかを表示
```

## ライセンス

[MIT License](LICENSE) です。著作権表示とライセンス文を残せば、自由に使用・改造・再配布できます。
