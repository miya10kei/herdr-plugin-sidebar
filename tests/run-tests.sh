#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # fetched_day等はsourceしたcalendar-pane.shで定義・使用される
set -euo pipefail

cd "$(dirname "$0")"

# fixtureの期待HM値はJST前提(HM表示はepochからローカルTZで導出されるため固定する)
export TZ=Asia/Tokyo

failures=0

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "ok: $name"
  else
    echo "NG: $name"
    diff <(echo "$expected") <(echo "$actual") | sed 's/^/  /' || true
    failures=$((failures + 1))
  fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "ok: $name"
  else
    echo "NG: $name (「$needle」が含まれない: $haystack)"
    failures=$((failures + 1))
  fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "NG: $name (「$needle」が含まれている: $haystack)"
    failures=$((failures + 1))
  else
    echo "ok: $name"
  fi
}

assert_jq_fails() {
  local name="$1" input="$2"
  if echo "$input" | jq -f ../lib/parse_events.jq >/dev/null 2>&1; then
    echo "NG: $name (エラーになるべき入力が成功した)"
    failures=$((failures + 1))
  else
    echo "ok: $name"
  fi
}

# --- parse_events.jq: gwsレスポンスを表示用イベント配列へ変換する ---
actual=$(jq -f ../lib/parse_events.jq fixtures/events_response.json)
expected=$(jq . fixtures/expected_events.json)
assert_eq "parse_events: fixture全体の変換" "$expected" "$actual"

actual=$(echo '{"items": []}' | jq -f ../lib/parse_events.jq)
assert_eq "parse_events: itemsが空" "[]" "$actual"

assert_jq_fails "parse_events: itemsが無い入力はエラー" '{}'
assert_jq_fails "parse_events: itemsがnullの入力はエラー" '{"items": null}'
assert_jq_fails "parse_events: エラーレスポンスはエラー" '{"error": {"code": 401, "message": "Invalid Credentials"}}'

actual=$(jq -f ../lib/parse_events.jq <<'EOF' | jq -r '.[0].summary'
{"items": [{"status": "confirmed", "summary": "オフセット無し",
  "start": {"dateTime": "2026-08-05T10:00:00"}, "end": {"dateTime": "2026-08-05T11:00:00"}}]}
EOF
)
assert_eq "parse_events: オフセット無しdateTimeは⚠フォールバック" "⚠ オフセット無し" "$actual"

actual=$(jq -f ../lib/parse_events.jq <<'EOF' | jq -r '.[0].summary'
{"items": [{"status": "confirmed", "summary": 123,
  "start": {"date": "2026-08-05"}, "end": {"date": "2026-08-06"}}]}
EOF
)
assert_eq "parse_events: 非文字列summaryはtostringされる" "123" "$actual"

# --- layout_plan.jq: レイアウト再構築のmove手順生成 ---
actual=$(jq -c -f ../lib/layout_plan.jq <<'EOF'
[{"pane_id": "p1", "rect": {"x": 0, "y": 0, "width": 100, "height": 40}},
 {"pane_id": "p3", "rect": {"x": 100, "y": 0, "width": 100, "height": 40}},
 {"pane_id": "p2", "rect": {"x": 0, "y": 40, "width": 100, "height": 40}},
 {"pane_id": "p4", "rect": {"x": 100, "y": 40, "width": 100, "height": 40}}]
EOF
)
expected_plan='[{"pane":"p3","target":"p1","split":"right","ratio":0.5},{"pane":"p2","target":"p1","split":"down","ratio":0.5},{"pane":"p4","target":"p3","split":"down","ratio":0.5}]'
assert_eq "layout_plan: 2x2は右カット→各列の下カットの順で復元する" "$expected_plan" "$actual"

actual=$(jq -c -f ../lib/layout_plan.jq <<'EOF'
[{"pane_id": "a", "rect": {"x": 0, "y": 0, "width": 120, "height": 80}},
 {"pane_id": "b", "rect": {"x": 120, "y": 0, "width": 80, "height": 40}},
 {"pane_id": "c", "rect": {"x": 120, "y": 40, "width": 80, "height": 40}}]
EOF
)
expected_plan='[{"pane":"b","target":"a","split":"right","ratio":0.6},{"pane":"c","target":"b","split":"down","ratio":0.5}]'
assert_eq "layout_plan: 全高+右スタックのネスト構成を復元する" "$expected_plan" "$actual"

actual=$(echo '[{"pane_id": "only", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}}]' \
  | jq -c -f ../lib/layout_plan.jq)
assert_eq "layout_plan: 1ペインなら手順なし" "[]" "$actual"

# --- calendar-pane.sh: 関数ユニットテスト (mainガードによりsource可能) ---
# 共有キャッシュはテスト用の一時ディレクトリに向ける(source前に設定が必要)
HERDR_PLUGIN_STATE_DIR=$(mktemp -d)
export HERDR_PLUGIN_STATE_DIR
# shellcheck disable=SC1091
source ../bin/calendar-pane.sh

day_offset=0 need_fetch=0
handle_key "l"
assert_eq "handle_key: lで翌日+再取得" "1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key "h"
assert_eq "handle_key: hで前日+再取得" "-1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key $'\e[C'
assert_eq "handle_key: →で翌日" "1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key $'\e[D'
assert_eq "handle_key: ←で前日" "-1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key $'\eOC'
assert_eq "handle_key: →(application mode)で翌日" "1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key $'\eOD'
assert_eq "handle_key: ←(application mode)で前日" "-1 1" "$day_offset $need_fetch"

day_offset=0 need_fetch=0
handle_key "t"
assert_eq "handle_key: 今日表示中のtは何もしない" "0 0" "$day_offset $need_fetch"

day_offset=3 need_fetch=0
handle_key "t"
assert_eq "handle_key: tで今日へ+再取得" "0 1" "$day_offset $need_fetch"

assert_eq "classify_event: 終了済み" "past" "$(classify_event 100 200 300 "")"
assert_eq "classify_event: 進行中" "current" "$(classify_event 100 400 300 "")"
assert_eq "classify_event: 次の予定が5分前以内" "soon" "$(classify_event 500 600 300 500)"
assert_eq "classify_event: 次の予定でも5分超なら通常" "future" "$(classify_event 700 800 300 700)"
assert_eq "classify_event: 次の予定でない未来" "future" "$(classify_event 550 650 300 500)"
assert_eq "classify_event: next_start無し(別日表示)は強調しない" "future" "$(classify_event 301 400 300 "")"

day_offset=0
assert_eq "target_date: 今日" "$(date +%F)" "$(target_date)"
day_offset=1
assert_eq "target_date: 翌日" "$(date -d tomorrow +%F)" "$(target_date)"
day_offset=-1
assert_eq "target_date: 前日" "$(date -d yesterday +%F)" "$(target_date)"
day_offset=0

# --- fetch_events: gwsスタブで成功/失敗経路を検証 ---
stub_dir=$(mktemp -d)
stderr_file=$(mktemp)
trap 'rm -rf "$stub_dir" "$stderr_file" "$HERDR_PLUGIN_STATE_DIR"' EXIT
cat > "$stub_dir/gws" <<'STUB'
#!/usr/bin/env bash
[[ -n "${GWS_STUB_CALLS:-}" ]] && echo "called" >> "$GWS_STUB_CALLS"
case "${GWS_STUB_MODE:-ok}" in
  fail)
    echo "error[auth]: token expired" >&2
    exit 1
    ;;
  garbage)
    echo "this is not json"
    ;;
  timeout)
    exit 124
    ;;
  *)
    cat "$GWS_STUB_RESPONSE"
    ;;
esac
STUB
chmod +x "$stub_dir/gws"
export PATH="$stub_dir:$PATH"
export GWS_STUB_RESPONSE="$PWD/fixtures/events_response.json"

export GWS_STUB_CALLS="$HERDR_PLUGIN_STATE_DIR/gws-calls"
cache_file="$HERDR_PLUGIN_STATE_DIR/cache/events-$(date +%F).json"

day_offset=0
GWS_STUB_MODE=ok fetch_events
assert_eq "fetch_events: 成功時にfetched_dayが対象日になる" "$(date +%F)" "$fetched_day"
assert_eq "fetch_events: 成功時にfetch_errorが空" "" "$fetch_error"
assert_eq "fetch_events: 成功時にイベントがパースされる" "$expected" "$(jq . <<<"$events_json")"
assert_eq "fetch_events: 成功時にキャッシュを書き込む" "$expected" "$(jq . <"$cache_file")"

# 新鮮なキャッシュがあればgwsを呼ばずにキャッシュから読む
: > "$GWS_STUB_CALLS"
events_json="[]" fetched_day=""
fetch_events
assert_eq "fetch_events: 新鮮なキャッシュがあればgwsを呼ばない" "" "$(cat "$GWS_STUB_CALLS")"
assert_eq "fetch_events: キャッシュからイベントを読み込む" "$expected" "$(jq . <<<"$events_json")"
assert_eq "fetch_events: キャッシュ読込でもfetched_dayが設定される" "$(date +%F)" "$fetched_day"

# r(手動更新)はキャッシュを無視して再取得する
: > "$GWS_STUB_CALLS"
force_network=1
GWS_STUB_MODE=ok fetch_events
assert_eq "fetch_events: force_network時はキャッシュがあってもgwsを呼ぶ" "called" "$(cat "$GWS_STUB_CALLS")"

events_before="$events_json"
fetched_day_before="$fetched_day"
export GWS_STUB_MODE=fail
force_network=1
fetch_events
assert_eq "fetch_events: 失敗時にevents_jsonを汚染しない" "$events_before" "$events_json"
assert_eq "fetch_events: 失敗時にfetched_dayを更新しない" "$fetched_day_before" "$fetched_day"
assert_contains "fetch_events: 失敗時にエラー表示を設定する" "$fetch_error" "取得失敗"
assert_contains "fetch_events: 失敗時にstderrのヒントを含める" "$fetch_error" "token expired"

export GWS_STUB_MODE=garbage
force_network=1
fetch_events
assert_eq "fetch_events: 不正JSON時にevents_jsonを汚染しない" "$events_before" "$events_json"
assert_contains "fetch_events: 不正JSON時に解析失敗を表示する" "$fetch_error" "解析失敗"

export GWS_STUB_MODE=timeout
force_network=1
fetch_events
assert_contains "fetch_events: timeout時に専用メッセージを表示する" "$fetch_error" "タイムアウト"

# 古いキャッシュしか無い状態での取得失敗は、キャッシュをエラー表示付きで見せる
touch -d "10 minutes ago" "$cache_file"
events_json="[]" fetched_day="" force_network=0
export GWS_STUB_MODE=fail
fetch_events
assert_eq "fetch_events: 失敗時に古いキャッシュへフォールバックする" "$expected" "$(jq . <<<"$events_json")"
assert_eq "fetch_events: フォールバック時もfetched_dayが設定される" "$(date +%F)" "$fetched_day"
assert_contains "fetch_events: フォールバック時もエラーを表示する" "$fetch_error" "取得失敗"
unset GWS_STUB_MODE

# 壊れたキャッシュ(不正JSON)は無視してネットワークから取得し直し、キャッシュを修復する
printf '[{"summary": "x", "allDay": fal' > "$cache_file"
: > "$GWS_STUB_CALLS"
events_json="[]" fetched_day="" force_network=0
GWS_STUB_MODE=ok fetch_events
assert_contains "fetch_events: 壊れたキャッシュは無視してgwsを呼ぶ" "$(cat "$GWS_STUB_CALLS")" "called"
assert_eq "fetch_events: 壊れたキャッシュ後に正しいデータを表示する" "$expected" "$(jq . <<<"$events_json")"
assert_eq "fetch_events: 壊れたキャッシュが修復される" "$expected" "$(jq . <"$cache_file")"

# スキーマ不一致(改竄で数値であるべきstartTsが文字列)も弾く(算術評価インジェクション対策)
# shellcheck disable=SC2016  # $(id) は展開させない攻撃ペイロードのリテラル
printf '%s\n' '[{"summary": "x", "allDay": false, "startTs": "x[$(id)]", "endTs": 0, "startHM": "00:00", "endHM": "01:00", "url": null}]' > "$cache_file"
: > "$GWS_STUB_CALLS"
events_json="[]" fetched_day="" force_network=0
GWS_STUB_MODE=ok fetch_events
assert_contains "fetch_events: スキーマ不一致キャッシュは無視してgwsを呼ぶ" "$(cat "$GWS_STUB_CALLS")" "called"
assert_eq "fetch_events: スキーマ不一致キャッシュ後に正しいデータを表示する" "$expected" "$(jq . <<<"$events_json")"

# 壊れたstaleキャッシュにはフォールバックしない
printf 'garbage' > "$cache_file"
touch -d "10 minutes ago" "$cache_file"
events_json="[]" fetched_day="" force_network=0
GWS_STUB_MODE=fail fetch_events
assert_eq "fetch_events: 壊れたstaleキャッシュにはフォールバックしない" "[]" "$events_json"
assert_contains "fetch_events: 壊れたstaleキャッシュでもエラーは表示する" "$fetch_error" "取得失敗"
rm -f "$cache_file"

# ロック競合時は譲り、状態を変えない(次のtickで勝者のキャッシュを拾えるようにする)
exec 8>"$HERDR_PLUGIN_STATE_DIR/cache/.fetch.lock"
flock 8
: > "$GWS_STUB_CALLS"
events_json="[]" fetched_day="" force_network=0 last_fetch_epoch=12345
GWS_STUB_MODE=ok fetch_events
assert_eq "fetch_events: ロック競合時はgwsを呼ばない" "" "$(cat "$GWS_STUB_CALLS")"
assert_eq "fetch_events: ロック競合時はlast_fetch_epochを変えない" "12345" "$last_fetch_epoch"
exec 8>&-

# --- should_fetch: 再取得タイミングの判定 ---
day_offset=0
today=$(date +%F)

need_fetch=1 last_fetch_epoch=1000 fetched_day="$today" fetch_error=""
should_fetch 1001 && r=fetch || r=skip
assert_eq "should_fetch: need_fetchで即時" "fetch" "$r"

need_fetch=0 last_fetch_epoch=1000 fetched_day="$today" fetch_error=""
should_fetch $((1000 + FETCH_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: 5分経過で定期取得" "fetch" "$r"

need_fetch=0 last_fetch_epoch=1000 fetched_day="$today" fetch_error=""
should_fetch $((1000 + FETCH_INTERVAL_SEC - 1)) && r=fetch || r=skip
assert_eq "should_fetch: 日付一致+間隔内は取得しない" "skip" "$r"

need_fetch=0 last_fetch_epoch=1000 fetched_day="1999-01-01" fetch_error=""
should_fetch 1001 && r=fetch || r=skip
assert_eq "should_fetch: 成功状態からの日付変化(0時跨ぎ)は即時" "fetch" "$r"

need_fetch=0 last_fetch_epoch=1000 fetched_day="1999-01-01" fetch_error="⚠ 取得失敗"
should_fetch $((1000 + RETRY_INTERVAL_SEC - 1)) && r=fetch || r=skip
assert_eq "should_fetch: 失敗リトライは最短間隔内なら抑制" "skip" "$r"

need_fetch=0 last_fetch_epoch=1000 fetched_day="1999-01-01" fetch_error="⚠ 取得失敗"
should_fetch $((1000 + RETRY_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: 失敗リトライは最短間隔経過で再試行" "fetch" "$r"

# 当日データを保持したままの失敗は、60sリトライではなく通常の5分周期に従う(意図した設計)
need_fetch=0 last_fetch_epoch=1000 fetched_day="$today" fetch_error="⚠ 取得失敗"
should_fetch $((1000 + RETRY_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: 当日データ保持中の失敗は5分周期を待つ" "skip" "$r"

# --- render: 表示内容の検証 (ANSIエスケープを除去して比較) ---
strip_ansi() { sed -e 's/\x1b\[[0-9;?]*[a-zA-Z]//g'; }

now=$(date +%s)
day_offset=0
fetched_day=$(date +%F)
fetch_error=""
last_fetch_hm="12:34"
events_json=$(jq -n --argjson now "$now" '[
  {summary: "終日イベント", allDay: true, startTs: null, endTs: null, startHM: null, endHM: null, url: null},
  {summary: "終了済み", allDay: false, startTs: ($now - 7200), endTs: ($now - 3600),
   startHM: "01:00", endHM: "02:00", url: "https://meet.google.com/aaa-bbbb-ccc"},
  {summary: "進行中", allDay: false, startTs: ($now - 600), endTs: ($now + 600),
   startHM: "03:00", endHM: "04:00", url: null},
  {summary: "次の予定 C:\\dir", allDay: false, startTs: ($now + 120), endTs: ($now + 3600),
   startHM: "05:00", endHM: "06:00", url: null}
]')
out=$(render | strip_ansi)
assert_contains "render: 終日イベントは■付き" "$out" "■ 終日イベント"
assert_contains "render: 終了済みイベントの行に●が付く" "$out" "● 01:00-02:00 終了済み"
assert_contains "render: URL行" "$out" "https://meet.google.com/aaa-bbbb-ccc"
assert_contains "render: 進行中は▶付き" "$out" "▶ 03:00-04:00 進行中"
assert_contains "render: 5分前の次の予定は⏰付き+バックスラッシュ復元" "$out" $'⏰ 05:00-06:00 次の予定 C:\\dir'
assert_contains "render: ステータス行に更新時刻" "$out" "更新 12:34"

events_json="[]"
out=$(render | strip_ansi)
assert_contains "render: イベントゼロ件は予定なしメッセージ" "$out" "予定はありません"

fetched_day="1999-01-01"
fetch_error="⚠ 取得失敗 12:35 test"
out=$(render | strip_ansi)
assert_contains "render: 日付不一致時は未取得メッセージ" "$out" "この日付の予定を取得できていません"
assert_contains "render: 日付不一致時にエラーを表示" "$out" "⚠ 取得失敗 12:35 test"
assert_not_contains "render: 日付不一致時に別日のイベントを表示しない" "$out" "終了済み"
fetched_day=""
fetch_error=""

# --- sync-panes.sh: herdrスタブでworkspace同期(冪等オープン)を検証 ---
export HERDR_STUB_CALLS="$HERDR_PLUGIN_STATE_DIR/herdr-calls"
cat > "$stub_dir/herdr-stub" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "workspace list")
    echo '{"result": {"workspaces": [
      {"workspace_id": "w1", "active_tab_id": "w1:t1"},
      {"workspace_id": "w2", "active_tab_id": "w2:t1"},
      {"workspace_id": "w3", "active_tab_id": "w3:t1"}]}}'
    ;;
  "pane list")
    # HERDR_STUB_NO_CAL: Calendarペインが1つも無い状態を表現する
    if [[ -n "${HERDR_STUB_NO_CAL:-}" ]]; then
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p1", "workspace_id": "w2", "tab_id": "w2:t1", "label": "shell"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"}]}}'
    else
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p9", "workspace_id": "w2", "tab_id": "w2:t1", "label": "📅 Calendar"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"}]}}'
    fi
    ;;
  "pane layout")
    # --pane <id> のタブレイアウトを返す。タブ全幅300・全高80で、p0とp1(右端・全高)の2ペイン構成。
    # split後(:p9)はp1が分割され p1=100 + p9=100 になる(親split=200 ≠ タブ全幅300)
    pane="$4"
    ws="${pane%%:*}"
    if [[ "$pane" == *:p9 ]]; then
      echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 300, "height": 80}, "panes": [
        {"pane_id": "'"$ws"':p0", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}},
        {"pane_id": "'"$ws"':p1", "rect": {"x": 100, "y": 0, "width": 100, "height": 80}},
        {"pane_id": "'"$pane"'", "rect": {"x": 200, "y": 0, "width": 100, "height": 80}}]}}}'
    else
      echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 300, "height": 80}, "panes": [
        {"pane_id": "'"$ws"':p0", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}},
        {"pane_id": "'"$ws"':p1", "rect": {"x": 100, "y": 0, "width": 200, "height": 80}}]}}}'
    fi
    ;;
  "pane resize")
    echo "$*" >> "$HERDR_STUB_CALLS"
    echo '{}'
    ;;
  "plugin pane")
    echo "$*" >> "$HERDR_STUB_CALLS"
    if [[ "$3" == "close" ]]; then
      echo '{"result": {"type": "plugin_pane_closed"}}'
      exit 0
    fi
    target=""
    prev=""
    for arg in "$@"; do
      [[ "$prev" == "--target-pane" ]] && target="$arg"
      prev="$arg"
    done
    if [[ "$target" == "w1:p1" && -n "${HERDR_STUB_FAIL_W1:-}" ]]; then
      echo '{"error": {"code": "boom"}}'
    else
      echo '{"result": {"plugin_pane": {"pane": {"pane_id": "'"${target%%:*}"':p9"}}}}'
    fi
    ;;
esac
STUB
chmod +x "$stub_dir/herdr-stub"

: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/sync-panes.sh
assert_eq "sync-panes: ペインが無いworkspace数だけ開く" "2" \
  "$(grep -c 'plugin pane open' "$HERDR_STUB_CALLS")"
assert_contains "sync-panes: w1の右端ペインをsplitして開く" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w1:p1"
assert_contains "sync-panes: w3の右端ペインをsplitして開く" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w3:p1"
# 幅100→50へ縮小: amount = (100 - 50) / 200 = 0.25
assert_contains "sync-panes: 開いたペインを指定幅へリサイズする" "$(cat "$HERDR_STUB_CALLS")" \
  "pane resize --pane w1:p9 --direction right --amount 0.25"
assert_not_contains "sync-panes: ペインが既にあるworkspaceには開かない" \
  "$(cat "$HERDR_STUB_CALLS")" "--target-pane w2:"

# open失敗はstderrに報告しつつ、他のworkspaceの処理は継続する
: > "$HERDR_STUB_CALLS"
sync_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_FAIL_W1=1 \
  bash ../bin/sync-panes.sh 2>&1 >/dev/null) || true
assert_contains "sync-panes: open失敗をstderrに報告する" "$sync_err" \
  "workspace w1 へのpane作成に失敗しました"
assert_contains "sync-panes: open失敗後も他のworkspaceへ継続する" "$(cat "$HERDR_STUB_CALLS")" \
  "pane resize --pane w3:p9 --direction right --amount 0.25"

# 無効化フラグがある間は自動オープンしない
disabled_flag="$HERDR_PLUGIN_STATE_DIR/panes-disabled"
touch "$disabled_flag"
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/sync-panes.sh 2>/dev/null
assert_eq "sync-panes: 無効化フラグ中は何も開かない" "" "$(cat "$HERDR_STUB_CALLS")"
rm -f "$disabled_flag"

# --- toggle-pane.sh: 全workspaceのペインを一括トグル ---
# ペインが1つでもあれば全て閉じ、無効化フラグを立てる
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/toggle-pane.sh
assert_contains "toggle: ペインがあれば全て閉じる" "$(cat "$HERDR_STUB_CALLS")" \
  "plugin pane close w2:p9"
assert_eq "toggle: 閉じたら無効化フラグを立てる" "yes" "$([[ -f $disabled_flag ]] && echo yes || echo no)"

# ペインが無ければフラグを外して全workspaceに開く(sync-panes経由)
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_NO_CAL=1 bash ../bin/toggle-pane.sh
assert_eq "toggle: 開いたら無効化フラグを外す" "no" "$([[ -f $disabled_flag ]] && echo yes || echo no)"
assert_contains "toggle: 全workspaceへ開き直す(w1)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w1:p1"
assert_contains "toggle: 全workspaceへ開き直す(w2)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w2:p1"
assert_contains "toggle: 全workspaceへ開き直す(w3)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w3:p1"

if ((failures > 0)); then
  echo "FAILED: $failures test(s)"
  exit 1
fi
echo "PASSED"
