# herdr-plugin-sidebar

Googleカレンダーの予定とGitHub Actionsの実行状況を、サイドバー風のsplitペインに表示する [herdr](https://github.com/ogulcancelik/herdr) プラグイン。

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

────────────────────────────
🐙 Actions owner/repo

#12 GHA表示機能追加
  ● Web VRT             実行中2m
  ✗ Backend CI          5m前
#11 develop -> main (merged)
  ✓ Auto update branch  昨日   …他3件

更新 10:56
r:更新 q:終了
```

## 機能

### Googleカレンダー

- primaryカレンダーの当日の予定をリスト表示(終日イベントは上部に別枠)
- Google Meet / Zoom のURLがある予定はURLを併記(ターミナルのリンク機能でそのまま参加)
- 終了した予定はローライト、進行中は `▶`、次の予定は開始5分前から `⏰` で強調(1分毎に再描画)
- 予定は5分毎に自動再取得
- 自分が辞退(declined)した予定とキャンセル済みの予定は非表示
- 時刻を解析できない異常な予定は `⚠` 付きの警告行として表示(1件の異常で全体は壊れない)
- 取得失敗時は同じ日付の前回データ(またはキャッシュ)を維持し、ステータス行にエラー原因を表示(日付移動直後の失敗時は別日のデータを出さない)

### GitHub Actions

- ペインのworkspaceのリポジトリ(git remote origin)を自動検出し、直近のworkflow runを表示。GitHubリポジトリでないworkspaceではその旨を1行表示
- 自分がトリガーしたrun(`gh run list --user`)をPR単位でグループ化して表示。マージ後のpush由来runも `(#N)` からPR番号を復元して同じグループにまとめる(同名ブランチの使い回しでの誤爆は起きない)
- 状態アイコン: 成功 `✓` / 失敗 `✗` / 実行中・待機中 `●` / それ以外 `-`。失敗・実行中を含むグループを強調し、全成功グループはローライト
- workflow名・PRタイトルはリンク(ターミナルのハイパーリンク機能でrun/PRページを開ける)
- グループ内・グループ数それぞれに表示上限があり、超過分は `…他N件` / `…他Nグループ` と表示(件数は設定で調整可)
- 90秒毎に自動再取得(設定で変更可)
- `gh` 未インストール・未認証・API失敗時はステータス行にエラー表示のみで、既存の表示は壊さない

### 共通

- イベント名・PRタイトル・URL等からのエスケープシーケンス注入を防ぐため、制御文字は除去して表示
- **全workspace同期**: herdr起動時と新しいworkspace/worktree作成時に、各workspaceへ両ペインを自動で開く。どのworkspaceに移動しても見えるサイドバー風の常駐表示になる
- Calendarはタブの**一番右に全高**で、幅 `GCAL_PANE_WIDTH` 列(デフォルト50、丸めで±数列)に配置される。2x2分割のような右端に全高ペインが無いレイアウトでも、他のペインを一時タブへ退避→復元することで全高カラムを作る(herdrにroot分割APIが無いための回避策。復元は元の分割比率を維持)。ActionsはCalendarの下に高さ `GHA_PANE_RATIO` %(デフォルト40)で縦積みされる
- 取得結果はキャッシュに保存し(Calendarは日付単位、Actionsはリポジトリ単位)、複数ペイン間でAPI呼び出しを1つに集約(ロックで同時取得も抑止)
- 各ペインのcwdはworkspaceのcheckout_pathを明示的に指定して開く(herdrはプラグインペインのcwdを省略時プラグイン自身のディレクトリにすることがあるため)

## キー操作

| キー | ペイン | 動作 |
|---|---|---|
| `h` / `←` | Calendar | 前日へ |
| `l` / `→` | Calendar | 翌日へ |
| `t` | Calendar | 今日へ戻る |
| `r` | 両方 | 手動更新 |
| `q` | 両方 | 終了 |

## Requirements

| 要件 | 備考 |
|---|---|
| Linux | GNU coreutils(`date -d`・`timeout`)に依存するためmacOS/BSDは未対応 |
| [herdr](https://github.com/ogulcancelik/herdr) >= 0.7.5 | プラグイン機構(`herdr plugin`)、および `plugin pane open` の `--direction down` / `--cwd` が必要 |
| Bash | ペインスクリプトの実行に使用 |
| [gws (Google Workspace CLI)](https://github.com/googleworkspace/cli) | Googleカレンダー表示に使用。認証セットアップ済みで `gws calendar events list` が実行できること。セットアップ自体は本プラグインのスコープ外 |
| [gh (GitHub CLI)](https://cli.github.com/) | GitHub Actions表示に使用。認証済み(`gh auth login`)で `gh run list` / `gh pr list` が実行できること。未インストール・未認証でもActionsペインがエラー表示になるだけでCalendarには影響しない |
| [jq](https://jqlang.org/) | 1.6以上(`strflocaltime` を使用) |

## インストール

```sh
herdr plugin install miya10kei/herdr-plugin-sidebar
```

ローカル開発時:

```sh
herdr plugin link /path/to/herdr-plugin-sidebar
```

> [!NOTE]
> v0.3.0でプラグインIDを `miya10kei.google-calendar` から `miya10kei.sidebar` に変更しました。旧バージョンから更新する場合は `herdr plugin uninstall miya10kei.google-calendar`(または `unlink`)の後に再インストールし、keybindingの `command` を `miya10kei.sidebar.toggle` に書き換えてください。

## 使い方

herdr起動時に全workspaceへ自動でCalendar/Actions両方のペインが開きます。手動で操作する場合:

```sh
# 現在のworkspaceにCalendarを開く
herdr plugin pane open --plugin miya10kei.sidebar --entrypoint events

# 現在のworkspaceにActionsを開く
herdr plugin pane open --plugin miya10kei.sidebar --entrypoint actions

# ペインが無い全workspaceへ一括で開く(Calendar+Actions)
herdr plugin action invoke miya10kei.sidebar.sync-panes

# 全workspaceのペインを一括トグル(Calendar+Actions)
herdr plugin action invoke miya10kei.sidebar.toggle

# Actionsペインだけトグル
herdr plugin action invoke miya10kei.sidebar.toggle-actions
```

`toggle` は全workspaceのCalendar/Actions両方をまとめて開閉します。閉じている間は無効化フラグが立ち、herdr再起動や新workspace作成時の自動オープンも止まります(もう一度toggleすると解除して全workspaceに開き直す)。`toggle-actions` はActionsだけを対象にした個別フラグで、Calendarには影響しません(全体が無効化中は個別トグルできません。先に `toggle` で全体を開いてください)。`q` で個別に閉じた場合はどちらのフラグも立たないため、次のsync時に復活します。

キーバインドでトグルする場合は、herdrの `config.toml` に以下を追加します:

```toml
[[keys.command]]
key = "ctrl+shift+g"
type = "plugin_action"
command = "miya10kei.sidebar.toggle"
description = "toggle sidebar panes"

[[keys.command]]
key = "ctrl+shift+h"
type = "plugin_action"
command = "miya10kei.sidebar.toggle-actions"
description = "toggle actions pane"
```

## 設定

### Googleカレンダー

- `GCAL_CALENDAR_ID`: 表示するカレンダーID(デフォルト: `primary`)
- `GCAL_PANE_WIDTH`: 自動配置時のCalendarペイン幅(列数、デフォルト: `50`)

### GitHub Actions

- `GHA_RUN_USER`: 表示対象のGitHubログイン名(デフォルト: 未設定=自分自身を `gh api user` で解決)。`all` を指定すると全ユーザーのrunを表示
- `GHA_FETCH_INTERVAL_SEC`: 自動再取得の間隔(秒、デフォルト: `90`)
- `GHA_PANE_RATIO`: 自動配置時のActionsペインの高さ(Calendar+Actionsの合計に対する割合%、1-99、デフォルト: `40`)
- `GHA_MAX_GROUPS`: 表示するPR/ブランチグループ数の上限(デフォルト: `4`)
- `GHA_MAX_RUNS_PER_GROUP`: 各グループ内で表示するrun数の上限(デフォルト: `3`)
- `GHA_TITLE_WIDTH`: PRタイトルの表示幅(文字数、デフォルト: `40`)

## 既知の制限

- 1日あたり最大100件まで表示(ページネーション非対応、Calendar)
- 時刻表示は実行環境のローカルタイムゾーン基準
- PRとrunの紐づけはヒューリスティック(`pull_request` イベントはタイトル一致、`push` イベントは `(#N)` サフィックス抽出)。squash merge等でこのサフィックスが付かないpushはブランチ名でのグループ化にフォールバックする
- `GHA_RUN_USER` は「自分がトリガーしたrun」のみを対象にする。他人が自分のPRをマージ・pushした場合のrunは表示されない(`GHA_RUN_USER=all` で全ユーザーのrunに切り替え可能)
- `gh pr list` の取得件数は直近50件まで。それより古いPRに紐づくrunはstate(open/merged/closed)なしで表示される

## 開発

```sh
./tests/run-tests.sh
```
