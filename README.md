# herdr-plugin-sidebar

Googleカレンダーの予定をサイドバー風のsplitペインに表示する [herdr](https://github.com/ogulcancelik/herdr) プラグイン。

```
📅 2026-01-15 (木) 今日

■ 社内イベント
09:00-09:30 朝会                  ← 終了した予定はローライト
▶ 10:00-11:00 チーム定例          ← 進行中の予定
  https://meet.google.com/xxx-xxxx-xxx   ← Meet/ZoomのURL(クリックで参加)
⏰ 11:00-11:30 1on1               ← 開始5分前になると強調
15:00-16:00 プロジェクトレビュー

更新 10:55
h:前日 l:翌日 t:今日 r:更新 q:終了
```

## 機能

- primaryカレンダーの当日の予定をリスト表示(終日イベントは上部に別枠)
- Google Meet / Zoom のURLがある予定はURLを併記(ターミナルのリンク機能でそのまま参加)
- 終了した予定はローライト、進行中は `▶`、次の予定は開始5分前から `⏰` で強調(1分毎に再描画)
- 予定は5分毎に自動再取得
- 自分が辞退(declined)した予定とキャンセル済みの予定は非表示
- 時刻を解析できない異常な予定は `⚠` 付きの警告行として表示(1件の異常で全体は壊れない)
- イベント名やURL経由のエスケープシーケンス注入を防ぐため、制御文字は除去して表示
- 取得失敗時は同じ日付の前回データ(またはキャッシュ)を維持し、ステータス行にエラー原因を表示(日付移動直後の失敗時は別日のデータを出さない)
- **全workspace同期**: herdr起動時と新しいworkspace/worktree作成時に、各workspaceへペインを自動で開く。どのworkspaceに移動しても見えるサイドバー風の常駐表示になる
- ペインはタブの**一番右に全高**で、幅 `GCAL_PANE_WIDTH` 列(デフォルト50、丸めで±数列)で配置される。2x2分割のような右端に全高ペインが無いレイアウトでも、他のペインを一時タブへ退避→復元することで全高カラムを作る(herdrにroot分割APIが無いための回避策。復元は元の分割比率を維持)
- 取得結果は日付単位の共有キャッシュに保存し、複数ペイン間でAPI呼び出しを1つに集約(ロックで同時取得も抑止)

## キー操作

| キー | 動作 |
|---|---|
| `h` / `←` | 前日へ |
| `l` / `→` | 翌日へ |
| `t` | 今日へ戻る |
| `r` | 手動更新 |
| `q` | 終了 |

## Requirements

| 要件 | 備考 |
|---|---|
| Linux | GNU coreutils(`date -d`・`timeout`)に依存するためmacOS/BSDは未対応 |
| [herdr](https://github.com/ogulcancelik/herdr) >= 0.7.0 | プラグイン機構(`herdr plugin`)が必要 |
| Bash | ペインスクリプトの実行に使用 |
| [gws (Google Workspace CLI)](https://github.com/googleworkspace/cli) | 認証セットアップ済みで `gws calendar events list` が実行できること。セットアップ自体は本プラグインのスコープ外 |
| [jq](https://jqlang.org/) | 1.6以上(`strflocaltime` を使用) |

## インストール

```sh
herdr plugin install miya10kei/herdr-plugin-sidebar
```

ローカル開発時:

```sh
herdr plugin link /path/to/herdr-plugin-sidebar
```

## 使い方

herdr起動時に全workspaceへ自動でペインが開きます。手動で操作する場合:

```sh
# 現在のworkspaceに開く
herdr plugin pane open --plugin miya10kei.google-calendar --entrypoint events

# ペインが無い全workspaceへ一括で開く
herdr plugin action invoke miya10kei.google-calendar.sync-panes

# 全workspaceのペインを一括トグル
herdr plugin action invoke miya10kei.google-calendar.toggle
```

`toggle` は全workspaceのペインをまとめて開閉します。閉じている間は無効化フラグが立ち、herdr再起動や新workspace作成時の自動オープンも止まります(もう一度toggleすると解除して全workspaceに開き直す)。`q` で個別に閉じた場合はフラグが立たないため、次のsync時に復活します。

キーバインドでトグルする場合は、herdrの `config.toml` に以下を追加します:

```toml
[[keys.command]]
key = "ctrl+shift+g"
type = "plugin_action"
command = "miya10kei.google-calendar.toggle"
description = "toggle calendar pane"
```

## 設定

- `GCAL_CALENDAR_ID`: 表示するカレンダーID(デフォルト: `primary`)
- `GCAL_PANE_WIDTH`: 自動配置時のペイン幅(列数、デフォルト: `50`)

## 既知の制限

- 1日あたり最大100件まで表示(ページネーション非対応)
- 時刻表示は実行環境のローカルタイムゾーン基準

## 開発

```sh
./tests/run-tests.sh
```
