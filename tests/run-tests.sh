#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # fetched_day等はsourceしたcalendar-pane.shで定義・使用される
set -euo pipefail

cd "$(dirname "$0")"

# fixtureの期待HM値はJST前提(HM表示はepochからローカルTZで導出されるため固定する)
export TZ=Asia/Tokyo

# 「ghが無い」テストでPATHから除外するため、スタブ追加前に実物のghが置かれている
# 全ディレクトリを控えておく(CI環境ではPATH上に複数のgh配置がある場合があるため、
# command -vが返す最初の1件だけでは不十分)
REAL_GH_DIRS=""
IFS=: read -r -a __path_dirs <<<"$PATH"
for __d in "${__path_dirs[@]}"; do
  [[ -n $__d && -x "$__d/gh" ]] && REAL_GH_DIRS+="$__d"$'\n'
done
unset __path_dirs __d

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
  local name="$1" input="$2" filter="${3:-../lib/parse_events.jq}"
  if echo "$input" | jq -f "$filter" >/dev/null 2>&1; then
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

# --- parse_runs.jq: gh run list/gh pr list をPR単位グループ化した表示用配列へ変換する ---
# 注意: $expected は後段のcalendar-pane.shテストが使い回すため、ここでは専用変数を使う
actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json)
expected_runs=$(jq . fixtures/expected_runs.json)
assert_eq "parse_runs: fixture全体の変換" "$expected_runs" "$actual"

actual=$(echo '{"repo": "o/r", "runs": [], "prs": []}' | jq -f ../lib/parse_runs.jq)
assert_eq "parse_runs: runsが空" "[]" "$actual"

assert_jq_fails "parse_runs: トップレベルが非オブジェクトはエラー" '[]' ../lib/parse_runs.jq
assert_jq_fails "parse_runs: runsが配列でない入力はエラー" '{"repo": "o/r", "runs": {}, "prs": []}' ../lib/parse_runs.jq
assert_jq_fails "parse_runs: prsが配列でない入力はエラー" '{"repo": "o/r", "runs": [], "prs": {}}' ../lib/parse_runs.jq

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "pr:12") | [.prNumber, .prState, .attention, .runCount]')
assert_eq "parse_runs: pull_requestイベントはdisplayTitle一致でPRへ紐づく" '[12,"OPEN","alert",3]' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "pr:11") | [.prNumber, .title, .prState]')
assert_eq "parse_runs: pushイベントは(#N)抽出でPRへ紐づく" '[11,"キャッシュ修正","MERGED"]' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "branch:develop") | [.prNumber, .title]')
assert_eq "parse_runs: (#N)接尾辞の無いpushは同名ブランチのPRに誤爆しない" '[null,"develop"]' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "branch:v2026.8.12.2") | .title')
assert_eq "parse_runs: releaseイベントはheadBranch(タグ名)でグループ化される" '"v2026.8.12.2"' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -r '.[] | select(.key == "pr:12") | .runs[] | select(.url == null) | .name')
assert_eq "parse_runs: workflowNameが空は(workflow不明)になる" "(workflow不明)" "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "pr:999") | [.prNumber, .title, .prState, .headingUrl]')
assert_eq "parse_runs: prsに無いPR番号はURLを直接構築しstateなしで残る" \
  '[999,"古い変更",null,"https://github.com/owner/repo/pull/999"]' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '.[] | select(.key == "branch:weird") | [.runs[0].class, .runs[0].createdTs, .runs[0].name]')
assert_eq "parse_runs: createdAt解析失敗は⚠付きneutralに倒れ全体を壊さない" '["neutral",0,"⚠ CI"]' "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -r '[.. | strings] | join("") | test("[\\p{Cc}\\p{Cf}]")')
assert_eq "parse_runs: 出力全体に制御文字が残らない" "false" "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -r '[.[] | .runs[] | select(.url != null)] | all(.url | startswith("https://github.com/"))')
assert_eq "parse_runs: urlはgithub.com以外null化される" "true" "$actual"

actual=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json | jq -c '[.[].latestTs] as $a | $a == ($a | sort | reverse)')
assert_eq "parse_runs: グループはlatestTs降順に並ぶ" "true" "$actual"

# to_epoch: タイムゾーンオフセットと小数秒を正しく解釈する(fixtureはZ終端のみのため別途検証)
expected_epoch=$(date -u -d "2026-01-01T00:30:00Z" +%s)
actual=$(jq -n '{repo:"o/r", prs:[], runs:[
  {workflowName:"CI",status:"completed",conclusion:"success",headBranch:"branch-a",event:"push",
   displayTitle:"tz offset test",createdAt:"2026-01-01T09:30:00+09:00",url:null},
  {workflowName:"CI",status:"completed",conclusion:"success",headBranch:"branch-b",event:"push",
   displayTitle:"fractional seconds test",createdAt:"2026-01-01T00:30:00.500Z",url:null}
]}' | jq -f ../lib/parse_runs.jq | jq -c '[.[] | .runs[0].createdTs] | sort')
assert_eq "parse_runs: to_epochはタイムゾーンオフセットと小数秒を正しく解釈する" \
  "[$expected_epoch,$expected_epoch]" "$actual"

# pull_requestイベントでタイトルがどのPRとも一致しない場合はブランチグループへフォールスルーする
actual=$(jq -n '{repo:"o/r", prs:[{number:1,title:"Something else",state:"OPEN",headRefName:"feature/x"}], runs:[
  {workflowName:"CI",status:"completed",conclusion:"success",headBranch:"feature/x",event:"pull_request",
   displayTitle:"Totally different title",createdAt:"2026-01-01T00:00:00Z",url:null}
]}' | jq -f ../lib/parse_runs.jq | jq -c '.[0] | [.key, .prNumber, .title]')
assert_eq "parse_runs: pull_requestイベントでタイトル不一致はブランチグループへフォールスルーする" \
  '["branch:feature/x",null,"feature/x"]' "$actual"

# pull_requestイベントとpush(#N)イベントが同一PRを指す場合は1グループに統合される
actual=$(jq -n '{repo:"o/r", prs:[{number:5,title:"Merge me",state:"OPEN",headRefName:"feature/merge"}], runs:[
  {workflowName:"CI",status:"completed",conclusion:"success",headBranch:"feature/merge",event:"pull_request",
   displayTitle:"Merge me",createdAt:"2026-01-01T00:00:00Z",url:null},
  {workflowName:"Deploy",status:"completed",conclusion:"success",headBranch:"main",event:"push",
   displayTitle:"Merge me (#5)",createdAt:"2026-01-02T00:00:00Z",url:null}
]}' | jq -f ../lib/parse_runs.jq | jq -c '[length, .[0].runCount, .[0].key]')
assert_eq "parse_runs: pull_requestとpush(#N)が同一PRを指す場合は1グループに統合される" '[1,2,"pr:5"]' "$actual"

# 制御文字のみのタイトル(サニタイズ後に空文字列)は(無題)になる。implodeで実行時に
# 制御文字を生成し、テストコード自体に生の制御文字/エスケープ表記を書かないようにする
actual=$(jq -n '{repo:"o/r", prs:[], runs:[
  {workflowName:"CI",status:"completed",conclusion:"success",
   headBranch:([27,7]|implode),event:"other",displayTitle:([27,7]|implode),
   createdAt:"2026-01-01T00:00:00Z",url:null}
]}' | jq -f ../lib/parse_runs.jq | jq -r '.[0].title')
assert_eq "parse_runs: 制御文字のみのタイトルは(無題)になる" "(無題)" "$actual"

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

# --- actions-pane.sh: 関数ユニットテスト ---
# calendar-pane.shと同名の関数(should_fetch/render/handle_key/cache_valid/
# load_cache/fallback_to_stale_cache等)を上書きsourceする。calendar側のテストは
# 既に完了しているため問題ない
# shellcheck disable=SC1091
source ../bin/actions-pane.sh
# sourceによりlib/pane-common.shのstderr_file=""が再実行されるため、
# resolve_login/fetch_runs等が使うstderr_fileを再設定する
stderr_file=$(mktemp)

actual=$(parse_github_repo "git@github.com:owner/repo.git")
assert_eq "parse_github_repo: git@形式(.git付き)" "owner/repo" "$actual"
actual=$(parse_github_repo "git@github.com:owner/repo")
assert_eq "parse_github_repo: git@形式(.git無し)" "owner/repo" "$actual"
actual=$(parse_github_repo "ssh://git@github.com/owner/repo.git")
assert_eq "parse_github_repo: ssh://形式" "owner/repo" "$actual"
actual=$(parse_github_repo "https://github.com/owner/repo")
assert_eq "parse_github_repo: https形式" "owner/repo" "$actual"
actual=$(parse_github_repo "https://github.com/owner/repo.git")
assert_eq "parse_github_repo: https形式(.git付き)" "owner/repo" "$actual"
parse_github_repo "git@gitlab.com:owner/repo.git" >/dev/null 2>&1 \
  && r=matched || r=rejected
assert_eq "parse_github_repo: GitHub以外のホストは拒否" "rejected" "$r"
parse_github_repo "https://github.com/owner/re;po" >/dev/null 2>&1 \
  && r=matched || r=rejected
assert_eq "parse_github_repo: 不正な文字を含むリポジトリ名は拒否" "rejected" "$r"

repo_test_dir=$(mktemp -d)
git -C "$repo_test_dir" init -q
git -C "$repo_test_dir" remote add origin git@github.com:acme/widgets.git
actual=$(detect_repo "$repo_test_dir")
assert_eq "detect_repo: originのGitHub remoteを検出する" "acme/widgets" "$actual"

repo_test_dir2=$(mktemp -d)
git -C "$repo_test_dir2" init -q
actual=$(detect_repo "$repo_test_dir2")
assert_eq "detect_repo: remote無しは空文字" "" "$actual"

repo_test_dir3=$(mktemp -d)
actual=$(detect_repo "$repo_test_dir3")
assert_eq "detect_repo: 非gitディレクトリは空文字" "" "$actual"

repo_test_dir4=$(mktemp -d)
git -C "$repo_test_dir4" init -q
git -C "$repo_test_dir4" remote add origin https://gitlab.com/acme/widgets.git
actual=$(detect_repo "$repo_test_dir4")
assert_eq "detect_repo: GitHub以外のremoteは空文字" "" "$actual"
rm -rf "$repo_test_dir" "$repo_test_dir2" "$repo_test_dir3" "$repo_test_dir4"

assert_eq "format_reltime: 60秒未満は今" "今" "$(format_reltime 999950 1000000 false)"
assert_eq "format_reltime: 分単位" "5m前" "$(format_reltime 999700 1000000 false)"
assert_eq "format_reltime: 時間単位" "2h前" "$(format_reltime 992800 1000000 false)"
assert_eq "format_reltime: 日単位" "3d前" "$(format_reltime 740800 1000000 false)"
assert_eq "format_reltime: 実行中(分未満)" "実行中" "$(format_reltime 999950 1000000 true)"
assert_eq "format_reltime: 実行中(分単位)" "実行中1m" "$(format_reltime 999910 1000000 true)"
assert_eq "format_reltime: 実行中(時間単位)" "実行中2h5m" "$(format_reltime 992500 1000000 true)"
assert_eq "format_reltime: createdTsが0は-" "-" "$(format_reltime 0 1000000 false)"

repo="o/r"
need_fetch=1 last_fetch_epoch=1000 fetch_error=""
should_fetch 1001 && r=fetch || r=skip
assert_eq "should_fetch: need_fetchで即時" "fetch" "$r"

repo=""
need_fetch=0 last_fetch_epoch=1000 fetch_error=""
should_fetch $((1000 + FETCH_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: リポジトリ未検出はneed_fetch以外では取得しない" "skip" "$r"

repo="o/r"
need_fetch=0 last_fetch_epoch=1000 fetch_error=""
should_fetch $((1000 + FETCH_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: FETCH_INTERVAL_SEC経過で定期取得" "fetch" "$r"

need_fetch=0 last_fetch_epoch=1000 fetch_error=""
should_fetch $((1000 + FETCH_INTERVAL_SEC - 1)) && r=fetch || r=skip
assert_eq "should_fetch: 間隔内は取得しない" "skip" "$r"

need_fetch=0 last_fetch_epoch=1000 fetch_error="⚠ 取得失敗"
should_fetch $((1000 + RETRY_INTERVAL_SEC - 1)) && r=fetch || r=skip
assert_eq "should_fetch: 失敗リトライは最短間隔内なら抑制" "skip" "$r"

need_fetch=0 last_fetch_epoch=1000 fetch_error="⚠ 取得失敗"
should_fetch $((1000 + RETRY_INTERVAL_SEC)) && r=fetch || r=skip
assert_eq "should_fetch: 失敗リトライは最短間隔経過で再試行" "fetch" "$r"

# --- resolve_login: ログイン名の解決 ---
login_stub_dir=$(mktemp -d)
cat > "$login_stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
[[ -n "${GH_STUB_CALLS:-}" ]] && echo "$*" >> "$GH_STUB_CALLS"
case "${GH_STUB_MODE:-ok}" in
  authfail) echo "gh auth login が必要です" >&2; exit 4 ;;
  badformat) [[ "$1 $2" == "api user" ]] && echo "not a valid login!!" ;;
  *) [[ "$1 $2" == "api user" ]] && echo "octocat" ;;
esac
STUB
chmod +x "$login_stub_dir/gh"
export PATH="$login_stub_dir:$PATH"
export GH_STUB_CALLS="$HERDR_PLUGIN_STATE_DIR/gh-login-calls"

GHA_RUN_USER=all
actual=$(resolve_login)
assert_eq "resolve_login: GHA_RUN_USER=allは空文字(gh呼ばない)" "" "$actual"
unset GHA_RUN_USER

GHA_RUN_USER=alice
actual=$(resolve_login)
assert_eq "resolve_login: GHA_RUN_USER指定はそれを使う" "alice" "$actual"
unset GHA_RUN_USER

: > "$GH_STUB_CALLS"
rm -f "$CACHE_DIR/gh-login"
actual=$(GH_STUB_MODE=ok resolve_login)
assert_eq "resolve_login: 未キャッシュ時はgh api userで解決する" "octocat" "$actual"
assert_contains "resolve_login: gh api userを呼ぶ" "$(cat "$GH_STUB_CALLS")" "api user"

: > "$GH_STUB_CALLS"
actual=$(GH_STUB_MODE=fail resolve_login)
assert_eq "resolve_login: キャッシュ済みならgh api userを呼ばない" "octocat" "$actual"
assert_eq "resolve_login: キャッシュヒット時はgh呼ばない" "" "$(cat "$GH_STUB_CALLS")"

# shellcheck disable=SC2016
printf '%s' 'x$(id)' > "$CACHE_DIR/gh-login"
: > "$GH_STUB_CALLS"
actual=$(GH_STUB_MODE=ok resolve_login)
assert_eq "resolve_login: 不正なキャッシュ内容は無視して再取得する" "octocat" "$actual"
rm -f "$CACHE_DIR/gh-login"

resolve_login_status=0
GH_STUB_MODE=authfail resolve_login >/dev/null 2>"$stderr_file" || resolve_login_status=$?
assert_eq "resolve_login: gh認証失敗時は1を返す" "1" "$resolve_login_status"

rm -f "$CACHE_DIR/gh-login"
resolve_login_status=0
GH_STUB_MODE=badformat resolve_login >/dev/null 2>"$stderr_file" || resolve_login_status=$?
assert_eq "resolve_login: ghが成功しても不正な形式の出力は1を返す" "1" "$resolve_login_status"
gh_login_cache_content=""
[[ -s $CACHE_DIR/gh-login ]] && gh_login_cache_content=$(cat "$CACHE_DIR/gh-login")
assert_eq "resolve_login: 不正な形式の出力はキャッシュに書かない" "" "$gh_login_cache_content"
rm -rf "$login_stub_dir"

# --- fetch_runs: ghスタブで成功/失敗経路を検証 ---
gh_stub_dir=$(mktemp -d)
cat > "$gh_stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
[[ -n "${GH_STUB_CALLS:-}" ]] && echo "$*" >> "$GH_STUB_CALLS"
case "${GH_STUB_MODE:-ok}" in
  authfail) echo "gh auth login が必要です" >&2; exit 4 ;;
  fail) echo "gh: boom" >&2; exit 1 ;;
  prfail)
    if [[ "$1 $2" == "pr list" ]]; then echo "pr boom" >&2; exit 1; fi
    case "$1 $2" in
      "api user") echo "octocat" ;;
      "run list") cat "$GH_STUB_RUNS" ;;
    esac
    ;;
  garbage) echo "this is not json" ;;
  timeout) exit 124 ;;
  *)
    case "$1 $2" in
      "api user") echo "octocat" ;;
      "run list") cat "$GH_STUB_RUNS" ;;
      "pr list") cat "$GH_STUB_PRS" ;;
    esac
    ;;
esac
STUB
chmod +x "$gh_stub_dir/gh"
export PATH="$gh_stub_dir:$PATH"
jq .runs fixtures/runs_input.json > "$gh_stub_dir/runs.json"
jq .prs fixtures/runs_input.json > "$gh_stub_dir/prs.json"
export GH_STUB_RUNS="$gh_stub_dir/runs.json"
export GH_STUB_PRS="$gh_stub_dir/prs.json"
export GH_STUB_CALLS="$HERDR_PLUGIN_STATE_DIR/gh-run-calls"
rm -f "$CACHE_DIR/gh-login"

repo="owner/repo"
fetched_repo="" groups_json="[]" fetch_error="" force_network=0 last_fetch_epoch=0
: > "$GH_STUB_CALLS"
GH_STUB_MODE=ok fetch_runs
assert_eq "fetch_runs: 成功時にfetched_repoが設定される" "owner/repo" "$fetched_repo"
assert_eq "fetch_runs: 成功時にfetch_errorが空" "" "$fetch_error"
assert_eq "fetch_runs: 成功時にグループ数が一致する" "$(jq length fixtures/expected_runs.json)" "$(jq length <<<"$groups_json")"
cache_file="$CACHE_DIR/$(repo_cache_key)"
assert_eq "fetch_runs: 成功時にキャッシュを書き込む" "$(jq . fixtures/expected_runs.json)" "$(jq . "$cache_file")"

: > "$GH_STUB_CALLS"
fetched_repo="" groups_json="[]"
fetch_runs
assert_eq "fetch_runs: 新鮮なキャッシュがあればghを呼ばない" "" "$(cat "$GH_STUB_CALLS")"
assert_eq "fetch_runs: キャッシュからグループを読み込む" "owner/repo" "$fetched_repo"

: > "$GH_STUB_CALLS"
force_network=1
GH_STUB_MODE=ok fetch_runs
assert_contains "fetch_runs: force_network時はキャッシュがあってもghを呼ぶ" "$(cat "$GH_STUB_CALLS")" "run list"

# GHA_RUN_USER=all は api user を呼ばず、run list に --user も付けない
: > "$GH_STUB_CALLS"
repo="owner/repo" fetched_repo="" groups_json="[]" force_network=1
GHA_RUN_USER=all GH_STUB_MODE=ok fetch_runs
assert_not_contains "fetch_runs: GHA_RUN_USER=allはapi userを呼ばない" "$(cat "$GH_STUB_CALLS")" "api user"
assert_not_contains "fetch_runs: GHA_RUN_USER=allはrun listに--userを付けない" "$(cat "$GH_STUB_CALLS")" "--user"
assert_contains "fetch_runs: GHA_RUN_USER=allでもrun listは呼ぶ" "$(cat "$GH_STUB_CALLS")" "run list"
unset GHA_RUN_USER

# repoが空(未検出)の場合、rでの手動更新時などにcwdから再検出を試みる
run_tests_dir=$(pwd)
repo_empty_test_dir=$(mktemp -d)
git -C "$repo_empty_test_dir" init -q
git -C "$repo_empty_test_dir" remote add origin git@github.com:owner/repo.git
cd "$repo_empty_test_dir"
repo="" fetched_repo="" groups_json="[]" force_network=1
: > "$GH_STUB_CALLS"
GH_STUB_MODE=ok fetch_runs
cd "$run_tests_dir"
assert_eq "fetch_runs: repo空時はcwdから再検出する" "owner/repo" "$repo"
assert_eq "fetch_runs: 再検出成功時はfetched_repoが設定される" "owner/repo" "$fetched_repo"
assert_contains "fetch_runs: 再検出成功時はghを呼ぶ" "$(cat "$GH_STUB_CALLS")" "run list"
rm -rf "$repo_empty_test_dir"

non_repo_test_dir=$(mktemp -d)
cd "$non_repo_test_dir"
repo="" fetched_repo="" groups_json="[]" force_network=1 last_fetch_epoch=0
: > "$GH_STUB_CALLS"
GH_STUB_MODE=ok fetch_runs
cd "$run_tests_dir"
assert_eq "fetch_runs: 再検出できなければrepoは空のまま" "" "$repo"
assert_eq "fetch_runs: 再検出失敗時はghを呼ばない" "" "$(cat "$GH_STUB_CALLS")"
assert_eq "fetch_runs: 再検出失敗時もlast_fetch_epochを更新する" "yes" \
  "$([[ $last_fetch_epoch -gt 0 ]] && echo yes || echo no)"
rm -rf "$non_repo_test_dir"

repo="owner/repo"
# 直前のrepo再検出テストでgroups_jsonを空にしているため、正常系で一度実データに戻してから
# groups_beforeを捕捉する(fallback_to_stale_cacheは新鮮なキャッシュを読むため、
# 失敗時も同じ実データのままであることを検証する)
force_network=1
GH_STUB_MODE=ok fetch_runs

groups_before="$groups_json"
force_network=1
GH_STUB_MODE=fail fetch_runs
assert_eq "fetch_runs: 失敗時にgroups_jsonを汚染しない" "$groups_before" "$groups_json"
assert_contains "fetch_runs: 失敗時にエラー表示を設定する" "$fetch_error" "取得失敗"

force_network=1
GH_STUB_MODE=authfail fetch_runs
assert_contains "fetch_runs: 認証エラーのヒントを含める" "$fetch_error" "gh auth login"

force_network=1
GH_STUB_MODE=prfail fetch_runs
assert_contains "fetch_runs: run listは成功しpr listのみ失敗しても全体失敗扱いにする" "$fetch_error" "取得失敗"

force_network=1
GH_STUB_MODE=garbage fetch_runs
assert_contains "fetch_runs: 不正JSON時に解析失敗を表示する" "$fetch_error" "解析失敗"

force_network=1
GH_STUB_MODE=timeout fetch_runs
assert_contains "fetch_runs: timeout時に専用メッセージを表示する" "$fetch_error" "タイムアウト"

# 古いキャッシュしか無い状態での取得失敗は、キャッシュをエラー表示付きで見せる
touch -d "10 minutes ago" "$cache_file"
fetched_repo="" groups_json="[]" force_network=0
GH_STUB_MODE=fail fetch_runs
assert_eq "fetch_runs: 失敗時に古いキャッシュへフォールバックする" "owner/repo" "$fetched_repo"
assert_contains "fetch_runs: フォールバック時もエラーを表示する" "$fetch_error" "取得失敗"

# 壊れたキャッシュ(不正JSON)は無視してghを呼び直し、キャッシュを修復する
printf '[{"title": "x", "attention": tru' > "$cache_file"
: > "$GH_STUB_CALLS"
fetched_repo="" groups_json="[]" force_network=0
GH_STUB_MODE=ok fetch_runs
assert_contains "fetch_runs: 壊れたキャッシュは無視してghを呼ぶ" "$(cat "$GH_STUB_CALLS")" "run list"
assert_eq "fetch_runs: 壊れたキャッシュ後に正しいデータを表示する" "$(jq . fixtures/expected_runs.json)" "$(jq . <<<"$groups_json")"
assert_eq "fetch_runs: 壊れたキャッシュが修復される" "$(jq . fixtures/expected_runs.json)" "$(jq . "$cache_file")"

# スキーマ不一致(改竄でcreatedTsが数値であるべきところに文字列)も弾く(算術評価インジェクション対策)
# shellcheck disable=SC2016  # $(id) は展開させない攻撃ペイロードのリテラル
printf '%s\n' '[{"key":"branch:x","prNumber":null,"title":"x","prState":null,"headingUrl":null,"attention":"neutral","latestTs":0,"runCount":1,"runs":[{"class":"neutral","name":"x","createdTs":"x[$(id)]","running":false,"url":null}]}]' > "$cache_file"
: > "$GH_STUB_CALLS"
fetched_repo="" groups_json="[]" force_network=0
GH_STUB_MODE=ok fetch_runs
assert_contains "fetch_runs: スキーマ不一致キャッシュは無視してghを呼ぶ" "$(cat "$GH_STUB_CALLS")" "run list"
assert_eq "fetch_runs: スキーマ不一致キャッシュ後に正しいデータを表示する" "$(jq . fixtures/expected_runs.json)" "$(jq . <<<"$groups_json")"

# 壊れたstaleキャッシュにはフォールバックしない
printf 'garbage' > "$cache_file"
touch -d "10 minutes ago" "$cache_file"
fetched_repo="" groups_json="[]" force_network=0
GH_STUB_MODE=fail fetch_runs
assert_eq "fetch_runs: 壊れたstaleキャッシュにはフォールバックしない" "[]" "$groups_json"
assert_contains "fetch_runs: 壊れたstaleキャッシュでもエラーは表示する" "$fetch_error" "取得失敗"
rm -f "$cache_file"

# ロック競合時は譲り、状態を変えない
exec 9>"$CACHE_DIR/.fetch-owner__repo.lock"
flock 9
: > "$GH_STUB_CALLS"
fetched_repo="" groups_json="[]" force_network=0 last_fetch_epoch=12345
GH_STUB_MODE=ok fetch_runs
assert_eq "fetch_runs: ロック競合時はghを呼ばない" "" "$(cat "$GH_STUB_CALLS")"
assert_eq "fetch_runs: ロック競合時はlast_fetch_epochを変えない" "12345" "$last_fetch_epoch"
exec 9>&-
rm -f "$cache_file"

# gh未インストール時は落とさずエラー表示のみに留める
# スタブだけでなく実物のghが入っている全ディレクトリをPATHから除く。
# bashのコマンドハッシュキャッシュが古いghのパスを覚えていないようクリアする
gh_missing_path=$(printf '%s' "$PATH" | tr ':' '\n' \
  | grep -vxF "$gh_stub_dir" | grep -vxF -f <(printf '%s' "$REAL_GH_DIRS") | paste -sd: -)
if PATH="$gh_missing_path" command -v gh >/dev/null 2>&1; then
  echo "NG: gh未インストールテストの前提が崩れている(PATH操作後もghが見つかる: $(PATH="$gh_missing_path" command -v gh))"
  failures=$((failures + 1))
fi
fetched_repo="" groups_json="[]" force_network=1
hash -r
PATH="$gh_missing_path" fetch_runs
hash -r
assert_contains "fetch_runs: gh未インストールでも例外にせずエラー表示する" "$fetch_error" "gh コマンドが必要です"
rm -rf "$gh_stub_dir"

# --- actions-pane.sh render: 表示内容の検証 ---
strip_osc8() { sed -e 's/\x1b\]8;;[^\x1b]*\x1b\\//g'; }

repo="owner/repo"
fetched_repo="owner/repo"
groups_json=$(jq -f ../lib/parse_runs.jq fixtures/runs_input.json)
last_fetch_hm="12:34"
fetch_error=""
out=$(render | strip_ansi | strip_osc8)
assert_contains "render: PR見出しに番号とタイトル" "$out" "#12 GHA表示機能追加"
assert_contains "render: mergedのPRには(merged)を付ける" "$out" "#11 キャッシュ修正 (merged)"
assert_contains "render: 成功runは✓" "$out" "✓ CI"
assert_contains "render: 実行中runは●" "$out" "● Web VRT"
assert_contains "render: workflowName空は(workflow不明)" "$out" "(workflow不明)"
assert_contains "render: プレフィックス無しのブランチグループ見出し" "$out" $'\ndevelop\n'
assert_not_contains "render: developブランチ見出しに#が付かない" "$out" "#develop"
assert_contains "render: グループ上限超過は件数を表示" "$out" "…他"
assert_contains "render: ステータス行に更新時刻" "$out" "更新 12:34"

# MAX_GROUPS/MAX_RUNSは呼び出しの都度参照されるため、直接上書きして検証できる
saved_max_groups="$MAX_GROUPS" saved_max_runs="$MAX_RUNS"
MAX_GROUPS=1 MAX_RUNS=1
out=$(render | strip_ansi | strip_osc8)
assert_contains "render: MAX_RUNS_PER_GROUPで省略件数を表示" "$out" "…他2件"
assert_contains "render: MAX_GROUPSで省略グループ数を表示" "$out" "…他8グループ"

# 既定のMAX_GROUPSでは5番目以降のグループ(failure/neutralを含む)が切り詰められるため、
# 一時的に上限を上げてマークを確認する
MAX_GROUPS=20 MAX_RUNS=20
out=$(render | strip_ansi | strip_osc8)
assert_contains "render: 失敗runは✗" "$out" "✗ CI"
assert_contains "render: neutral(cancelled等)のrunは-" "$out" "- Old Job"
MAX_GROUPS="$saved_max_groups" MAX_RUNS="$saved_max_runs"

# closedのPRラベルとTITLE_WIDTH切り詰めは、fixtureに該当データが無いため
# groups_jsonを直接組み立てて検証する
closed_groups=$(jq -c -n '[{key:"pr:9", prNumber:9, title:"旧PR", prState:"CLOSED",
  headingUrl:"https://github.com/owner/repo/pull/9", attention:"ok", latestTs:1700000000,
  runCount:1, runs:[{class:"success", name:"CI", createdTs:1700000000, running:false, url:null}]}]')
repo="owner/repo" fetched_repo="owner/repo" groups_json="$closed_groups" fetch_error=""
out=$(render | strip_ansi | strip_osc8)
assert_contains "render: closedのPRには(closed)を付ける" "$out" "#9 旧PR (closed)"

long_title_groups=$(jq -c -n '[{key:"pr:1", prNumber:1,
  title:"0123456789012345678901234567890123456789extra", prState:"OPEN", headingUrl:null,
  attention:"ok", latestTs:1700000000, runCount:1,
  runs:[{class:"success", name:"CI", createdTs:1700000000, running:false, url:null}]}]')
repo="owner/repo" fetched_repo="owner/repo" groups_json="$long_title_groups" fetch_error=""
out=$(render | strip_ansi | strip_osc8)
assert_contains "render: TITLE_WIDTH超過は切り詰めて…を付ける" "$out" "…"
assert_not_contains "render: TITLE_WIDTH超過部分は表示しない" "$out" "extra"

repo=""
fetched_repo=""
groups_json="[]"
out=$(render | strip_ansi)
assert_contains "render: リポジトリ未検出時のメッセージ" "$out" "GitHubリポジトリではありません"

repo="owner/repo"
fetched_repo=""
groups_json="[]"
fetch_error="⚠ 取得失敗 12:00 test"
out=$(render | strip_ansi)
assert_contains "render: 未取得時のメッセージ" "$out" "この画面のデータを取得できていません"
assert_contains "render: 未取得時もエラーを表示する" "$out" "⚠ 取得失敗 12:00 test"

repo="owner/repo"
fetched_repo="owner/repo"
groups_json="[]"
fetch_error=""
out=$(render | strip_ansi)
assert_contains "render: runがゼロ件のメッセージ" "$out" "直近のrunはありません"

need_fetch=0 force_network=0
handle_key "r"
assert_eq "handle_key: rで再取得フラグ" "1 1" "$need_fetch $force_network"
( handle_key "q" )
assert_eq "handle_key: qで終了する" "0" "$?"

# --- sync-panes.sh: herdrスタブでworkspace同期(冪等オープン、Calendar+Actions縦積み)を検証 ---
# Calendarは <ws>:p9(--direction right)、Actionsは <ws>:p8(--direction down、targetはp9)で開く
export HERDR_STUB_CALLS="$HERDR_PLUGIN_STATE_DIR/herdr-calls"
cat > "$stub_dir/herdr-stub" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "workspace list")
    echo '{"result": {"workspaces": [
      {"workspace_id": "w1", "active_tab_id": "w1:t1", "worktree": {"checkout_path": "/repos/w1"}},
      {"workspace_id": "w2", "active_tab_id": "w2:t1", "worktree": {"checkout_path": "/repos/w2"}},
      {"workspace_id": "w3", "active_tab_id": "w3:t1", "worktree": {"checkout_path": "/repos/w3"}}]}}'
    ;;
  "pane list")
    # HERDR_STUB_NO_CAL: Calendar/Actionsが1つも無い状態
    # HERDR_STUB_ORPHAN_ACT: w3にActionsだけが孤立して残っている状態
    # HERDR_STUB_HAS_ACT_W2: w2に既にCalendar+Actions両方がある状態
    # HERDR_STUB_2X2_W1: w1が2x2レイアウト(右端に全高ペインが無い)でCalendar/Actions無し
    # HERDR_STUB_FAIL_PANE_LIST: herdr pane list自体が失敗する状態
    if [[ -n "${HERDR_STUB_FAIL_PANE_LIST:-}" ]]; then
      echo "pane list に失敗しました(stub)" >&2
      exit 1
    elif [[ -n "${HERDR_STUB_2X2_W1:-}" ]]; then
      echo '{"result": {"panes": [
        {"pane_id": "w1:pA", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w1:pB", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w1:pC", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w1:pD", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"}]}}'
    elif [[ -n "${HERDR_STUB_NO_CAL:-}" ]]; then
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p1", "workspace_id": "w2", "tab_id": "w2:t1", "label": "shell"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"}]}}'
    elif [[ -n "${HERDR_STUB_ORPHAN_ACT:-}" ]]; then
      # w3に孤立Actionsが2件(p7, p8)残っている状態。全件closeされることを検証する
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p9", "workspace_id": "w2", "tab_id": "w2:t1", "label": "📅 Calendar"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"},
        {"pane_id": "w3:p7", "workspace_id": "w3", "tab_id": "w3:t1", "label": "🐙 Actions"},
        {"pane_id": "w3:p8", "workspace_id": "w3", "tab_id": "w3:t1", "label": "🐙 Actions"}]}}'
    elif [[ -n "${HERDR_STUB_HAS_ACT_W2:-}" ]]; then
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p9", "workspace_id": "w2", "tab_id": "w2:t1", "label": "📅 Calendar"},
        {"pane_id": "w2:p8", "workspace_id": "w2", "tab_id": "w2:t1", "label": "🐙 Actions"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"}]}}'
    else
      echo '{"result": {"panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "label": "shell"},
        {"pane_id": "w2:p9", "workspace_id": "w2", "tab_id": "w2:t1", "label": "📅 Calendar"},
        {"pane_id": "w3:p1", "workspace_id": "w3", "tab_id": "w3:t1", "label": "shell"}]}}'
    fi
    ;;
  "pane layout")
    # --pane <id> のタブレイアウトを返す。タブ全幅300・全高80。
    # :pA(2x2レイアウトのseed)照会時は右端に全高ペインが無い2x2グリッド、
    # :p9(Calendar)照会時は右split後(p0=100,p1=100,p9=100)、
    # :p8(Actions)照会時はp9をさらに上下split(p9=40,p8=40)した状態を返す
    pane="$4"
    ws="${pane%%:*}"
    case "$pane" in
      *:pA)
        echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 200, "height": 80}, "panes": [
          {"pane_id": "'"$ws"':pA", "rect": {"x": 0, "y": 0, "width": 100, "height": 40}},
          {"pane_id": "'"$ws"':pB", "rect": {"x": 100, "y": 0, "width": 100, "height": 40}},
          {"pane_id": "'"$ws"':pC", "rect": {"x": 0, "y": 40, "width": 100, "height": 40}},
          {"pane_id": "'"$ws"':pD", "rect": {"x": 100, "y": 40, "width": 100, "height": 40}}]}}}'
        ;;
      *:p9)
        echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 300, "height": 80}, "panes": [
          {"pane_id": "'"$ws"':p0", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}},
          {"pane_id": "'"$ws"':p1", "rect": {"x": 100, "y": 0, "width": 100, "height": 80}},
          {"pane_id": "'"$pane"'", "rect": {"x": 200, "y": 0, "width": 100, "height": 80}}]}}}'
        ;;
      *:p8)
        echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 300, "height": 80}, "panes": [
          {"pane_id": "'"$ws"':p0", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}},
          {"pane_id": "'"$ws"':p1", "rect": {"x": 100, "y": 0, "width": 100, "height": 80}},
          {"pane_id": "'"$ws"':p9", "rect": {"x": 200, "y": 0, "width": 100, "height": 40}},
          {"pane_id": "'"$pane"'", "rect": {"x": 200, "y": 40, "width": 100, "height": 40}}]}}}'
        ;;
      *)
        echo '{"result": {"layout": {"tab_id": "'"$ws"':t1", "area": {"width": 300, "height": 80}, "panes": [
          {"pane_id": "'"$ws"':p0", "rect": {"x": 0, "y": 0, "width": 100, "height": 80}},
          {"pane_id": "'"$ws"':p1", "rect": {"x": 100, "y": 0, "width": 200, "height": 80}}]}}}'
        ;;
    esac
    ;;
  "pane resize")
    echo "$*" >> "$HERDR_STUB_CALLS"
    echo '{}'
    ;;
  "pane move")
    echo "$*" >> "$HERDR_STUB_CALLS"
    is_new_tab=0
    for arg in "$@"; do [[ "$arg" == "--new-tab" ]] && is_new_tab=1; done
    if ((is_new_tab)); then
      if [[ -n "${HERDR_STUB_FAIL_NEWTAB:-}" ]]; then
        echo '{"error": {"code": "boom"}}'
      else
        echo '{"result": {"move_result": {"pane": {"tab_id": "w1:t2"}}}}'
      fi
    else
      echo '{"result": {"move_result": {"pane": {"pane_id": "moved"}}}}'
    fi
    ;;
  "plugin pane")
    echo "$*" >> "$HERDR_STUB_CALLS"
    if [[ "$3" == "close" ]]; then
      if [[ -n "${HERDR_STUB_FAIL_CLOSE:-}" && "$4" == "${HERDR_STUB_FAIL_CLOSE}" ]]; then
        echo '{"error": {"code": "boom"}}'
        exit 1
      fi
      echo '{"result": {"type": "plugin_pane_closed"}}'
      exit 0
    fi
    target="" direction="" prev=""
    for arg in "$@"; do
      case "$prev" in
        --target-pane) target="$arg" ;;
        --direction) direction="$arg" ;;
      esac
      prev="$arg"
    done
    ws="${target%%:*}"
    if [[ "$target" == "w1:p1" && -n "${HERDR_STUB_FAIL_W1:-}" ]]; then
      echo '{"error": {"code": "boom"}}'
    elif [[ "$target" == "w1:pA" && -n "${HERDR_STUB_FAIL_W1_REBUILD:-}" ]]; then
      echo '{"error": {"code": "boom"}}'
    elif [[ "$direction" == "down" && "$ws" == "w2" && -n "${HERDR_STUB_FAIL_ACTIONS_W2:-}" ]]; then
      echo '{"error": {"code": "boom"}}'
    elif [[ "$direction" == "down" ]]; then
      echo '{"result": {"plugin_pane": {"pane": {"pane_id": "'"$ws"':p8"}}}}'
    else
      echo '{"result": {"plugin_pane": {"pane": {"pane_id": "'"$ws"':p9"}}}}'
    fi
    ;;
esac
STUB
chmod +x "$stub_dir/herdr-stub"

: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/sync-panes.sh
assert_eq "sync-panes: Calendarはペインが無いworkspace数だけ開く" "2" \
  "$(grep -c -- '--entrypoint events' "$HERDR_STUB_CALLS")"
assert_eq "sync-panes: Actionsは全workspaceに開く" "3" \
  "$(grep -c -- '--entrypoint actions' "$HERDR_STUB_CALLS")"
assert_contains "sync-panes: w1のCalendarは右端ペインをsplitして開く" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint events --target-pane w1:p1 --direction right --no-focus --cwd /repos/w1"
assert_contains "sync-panes: w3のCalendarは右端ペインをsplitして開く" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w3:p1"
assert_not_contains "sync-panes: 既にCalendarがあるworkspaceには開かない(w2)" \
  "$(cat "$HERDR_STUB_CALLS")" "--entrypoint events --target-pane w2:p1"
assert_contains "sync-panes: w2は既存Calendarの下にActionsを開く" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint actions --target-pane w2:p9 --direction down --no-focus --cwd /repos/w2"
assert_contains "sync-panes: 新規作成したCalendarの下にもActionsを開く(w1)" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint actions --target-pane w1:p9 --direction down --no-focus --cwd /repos/w1"
# 幅100→50へ縮小: amount = (100 - 50) / 200 = 0.25
assert_contains "sync-panes: Calendarを指定幅へリサイズする" "$(cat "$HERDR_STUB_CALLS")" \
  "pane resize --pane w1:p9 --direction right --amount 0.25"
# 高さ40→32(80*40%)へ縮小: amount = (40 - 32) / 80 = 0.1
assert_contains "sync-panes: Actionsを指定比率の高さへリサイズする" "$(cat "$HERDR_STUB_CALLS")" \
  "pane resize --pane w1:p8 --direction down --amount 0.1"

# 両方既にあるworkspaceは何も開かない(冪等)
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_HAS_ACT_W2=1 bash ../bin/sync-panes.sh
assert_not_contains "sync-panes: Calendar/Actions両方あるworkspaceには何も開かない(w2)" \
  "$(cat "$HERDR_STUB_CALLS")" "target-pane w2:"

# Actionsだけが孤立している場合(複数残っていても全件)は閉じてから作り直す
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_ORPHAN_ACT=1 bash ../bin/sync-panes.sh
assert_contains "sync-panes: 孤立したActionsは全件closeする(1件目)" "$(cat "$HERDR_STUB_CALLS")" "plugin pane close w3:p7"
assert_contains "sync-panes: 孤立したActionsは全件closeする(2件目)" "$(cat "$HERDR_STUB_CALLS")" "plugin pane close w3:p8"
assert_contains "sync-panes: close後にCalendarを作り直す" "$(cat "$HERDR_STUB_CALLS")" "--entrypoint events --target-pane w3:p1"
assert_contains "sync-panes: Calendar再作成後にActionsも開き直す" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint actions --target-pane w3:p9"

# 孤立Actionsの一部closeが失敗した場合は、このサイクルでは新規Actionsを作らない
# (have_actを0にしないことで--entrypoint actionsの呼び出しを抑止する)
: > "$HERDR_STUB_CALLS"
sync_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_ORPHAN_ACT=1 HERDR_STUB_FAIL_CLOSE=w3:p7 \
  bash ../bin/sync-panes.sh 2>&1 >/dev/null) || true
assert_contains "sync-panes: 孤立Actionsのclose失敗をstderrに報告する" "$sync_err" \
  "workspace w3: 孤立したActionsペイン w3:p7 のcloseに失敗しました"
assert_contains "sync-panes: close失敗してもCalendarは作り直す" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint events --target-pane w3:p1"
# w1/w2は正常にActionsを開くため、w3向けの呼び出しに絞って確認する
assert_not_contains "sync-panes: close失敗時はこのサイクルでw3にActionsを作らない" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint actions --target-pane w3:"

# open失敗はstderrに報告しつつ、他のworkspaceの処理は継続する
: > "$HERDR_STUB_CALLS"
sync_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_FAIL_W1=1 \
  bash ../bin/sync-panes.sh 2>&1 >/dev/null) || true
assert_contains "sync-panes: Calendar open失敗をstderrに報告する" "$sync_err" \
  "workspace w1 へのpane作成に失敗しました"
assert_contains "sync-panes: Calendar open失敗後も他のworkspaceへ継続する" "$(cat "$HERDR_STUB_CALLS")" \
  "pane resize --pane w3:p9 --direction right --amount 0.25"
assert_not_contains "sync-panes: Calendar作成に失敗したworkspaceにはActionsも開かない(w1)" \
  "$(cat "$HERDR_STUB_CALLS")" "--entrypoint actions --target-pane w1:"

# Actions側だけのopen失敗もstderrに報告する
: > "$HERDR_STUB_CALLS"
sync_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_FAIL_ACTIONS_W2=1 \
  bash ../bin/sync-panes.sh 2>&1 >/dev/null) || true
assert_contains "sync-panes: Actions open失敗をstderrに報告する" "$sync_err" \
  "workspace w2: Actionsペインの作成に失敗しました"

# 無効化フラグがある間は自動オープンしない
disabled_flag="$HERDR_PLUGIN_STATE_DIR/panes-disabled"
touch "$disabled_flag"
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/sync-panes.sh 2>/dev/null
assert_eq "sync-panes: 無効化フラグ中は何も開かない" "" "$(cat "$HERDR_STUB_CALLS")"
rm -f "$disabled_flag"

# Actions個別無効化フラグはCalendarのオープンを妨げないが、Actionsは開かない
actions_disabled_flag="$HERDR_PLUGIN_STATE_DIR/pane-disabled-actions"
touch "$actions_disabled_flag"
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/sync-panes.sh 2>/dev/null
assert_contains "sync-panes: Actions無効化中でもCalendarは開く" "$(cat "$HERDR_STUB_CALLS")" "--entrypoint events"
assert_not_contains "sync-panes: Actions無効化中はActionsを開かない" "$(cat "$HERDR_STUB_CALLS")" "--entrypoint actions"
rm -f "$actions_disabled_flag"

# --- sync-panes.sh: rebuild_with_pane (右端に全高ペインが無い2x2レイアウトからの再構築) ---
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_2X2_W1=1 bash ../bin/sync-panes.sh 2>/dev/null
assert_contains "rebuild_with_pane: 右端全高ペインが無ければ退避を開始する(new-tab)" \
  "$(cat "$HERDR_STUB_CALLS")" "pane move w1:pB --new-tab --no-focus"
assert_contains "rebuild_with_pane: 他のペインも退避先タブへ移す" \
  "$(cat "$HERDR_STUB_CALLS")" "pane move w1:pC --tab w1:t2 --target-pane w1:pB --split right --no-focus"
assert_contains "rebuild_with_pane: seedの右にCalendarを開く(cwd付き)" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint events --target-pane w1:pA --direction right --no-focus --cwd /repos/w1"
assert_contains "rebuild_with_pane: 元レイアウトをratio込みで復元する(右カット)" "$(cat "$HERDR_STUB_CALLS")" \
  "pane move w1:pB --tab w1:t1 --target-pane w1:pA --split right --ratio 0.5 --no-focus"
assert_contains "rebuild_with_pane: 元レイアウトをratio込みで復元する(下カット1)" "$(cat "$HERDR_STUB_CALLS")" \
  "pane move w1:pC --tab w1:t1 --target-pane w1:pA --split down --ratio 0.5 --no-focus"
assert_contains "rebuild_with_pane: 元レイアウトをratio込みで復元する(下カット2)" "$(cat "$HERDR_STUB_CALLS")" \
  "pane move w1:pD --tab w1:t1 --target-pane w1:pB --split down --ratio 0.5 --no-focus"
assert_contains "rebuild_with_pane: Calendar作成後にActionsもその下に開く" "$(cat "$HERDR_STUB_CALLS")" \
  "--entrypoint actions --target-pane w1:p9 --direction down --no-focus --cwd /repos/w1"

# Calendar作成がrebuild中に失敗しても、退避したペインは必ず復元し、
# 失敗をstderrへ報告した上でActionsは開かない(誤ったペインIDの使い回しが起きないことの検証)
: > "$HERDR_STUB_CALLS"
sync_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_2X2_W1=1 HERDR_STUB_FAIL_W1_REBUILD=1 \
  bash ../bin/sync-panes.sh 2>&1 >/dev/null) || true
assert_contains "rebuild_with_pane: Calendar作成失敗をstderrに報告する" "$sync_err" \
  "workspace w1: Calendarペインの作成に失敗しました"
assert_contains "rebuild_with_pane: 失敗時も退避したペインは復元する" "$(cat "$HERDR_STUB_CALLS")" \
  "pane move w1:pD --tab w1:t1 --target-pane w1:pB --split down --ratio 0.5 --no-focus"
assert_not_contains "rebuild_with_pane: 失敗時はActionsを開かない(古いペインIDを使い回さない)" \
  "$(cat "$HERDR_STUB_CALLS")" "--entrypoint actions"

# --- toggle-pane.sh: Calendar/Actionsペインのトグル ---
# 引数無し(=all)はCalendar/Actions両方が対象。ペインが1つでもあれば全て閉じ、無効化フラグを立てる
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/toggle-pane.sh
assert_contains "toggle(all): Calendarを閉じる" "$(cat "$HERDR_STUB_CALLS")" "plugin pane close w2:p9"
assert_eq "toggle(all): 閉じたら無効化フラグを立てる" "yes" "$([[ -f $disabled_flag ]] && echo yes || echo no)"

# ペインが無ければ両フラグを外して全workspaceに開く(sync-panes経由)
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_NO_CAL=1 bash ../bin/toggle-pane.sh
assert_eq "toggle(all): 開いたら無効化フラグを外す" "no" "$([[ -f $disabled_flag ]] && echo yes || echo no)"
assert_eq "toggle(all): Actions個別無効化フラグも外す" "no" \
  "$([[ -f $actions_disabled_flag ]] && echo yes || echo no)"
assert_contains "toggle(all): 全workspaceへ開き直す(w1)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w1:p1"
assert_contains "toggle(all): 全workspaceへ開き直す(w2)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w2:p1"
assert_contains "toggle(all): 全workspaceへ開き直す(w3)" "$(cat "$HERDR_STUB_CALLS")" "--target-pane w3:p1"

# toggle actions: Actionsだけを対象にする
: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_HAS_ACT_W2=1 bash ../bin/toggle-pane.sh actions
assert_contains "toggle(actions): Actionsのみ閉じる" "$(cat "$HERDR_STUB_CALLS")" "plugin pane close w2:p8"
assert_not_contains "toggle(actions): Calendarは閉じない" "$(cat "$HERDR_STUB_CALLS")" "plugin pane close w2:p9"
assert_eq "toggle(actions): Actions無効化フラグを立てる" "yes" \
  "$([[ -f $actions_disabled_flag ]] && echo yes || echo no)"

: > "$HERDR_STUB_CALLS"
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/toggle-pane.sh actions
assert_eq "toggle(actions): 開いたらActions無効化フラグを外す" "no" \
  "$([[ -f $actions_disabled_flag ]] && echo yes || echo no)"
assert_contains "toggle(actions): sync-panes経由で開き直す" "$(cat "$HERDR_STUB_CALLS")" "--entrypoint actions"

# 全体が無効化中はActionsだけのトグルは何もしない
touch "$disabled_flag"
: > "$HERDR_STUB_CALLS"
toggle_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/toggle-pane.sh actions 2>&1 >/dev/null) || true
assert_contains "toggle(actions): 全体無効化中はメッセージを出して何もしない" "$toggle_err" "全ペインが無効化中"
assert_eq "toggle(actions): 全体無効化中はherdrを呼ばない" "" "$(cat "$HERDR_STUB_CALLS")"
rm -f "$disabled_flag" "$actions_disabled_flag"

# 不明な引数はエラー終了する
toggle_status=0
HERDR_BIN_PATH="$stub_dir/herdr-stub" bash ../bin/toggle-pane.sh bogus >/dev/null 2>&1 || toggle_status=$?
assert_eq "toggle: 不明な引数はエラー終了する" "1" "$toggle_status"

# herdr pane list自体の失敗はパイプ内で握りつぶさず、エラー終了する(all/actions両方)
toggle_status=0
toggle_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_FAIL_PANE_LIST=1 \
  bash ../bin/toggle-pane.sh all 2>&1 >/dev/null) || toggle_status=$?
assert_eq "toggle(all): herdr pane list失敗時はエラー終了する" "1" "$toggle_status"
assert_contains "toggle(all): herdr pane list失敗をstderrに報告する" "$toggle_err" "herdr pane list に失敗しました"

toggle_status=0
toggle_err=$(HERDR_BIN_PATH="$stub_dir/herdr-stub" HERDR_STUB_FAIL_PANE_LIST=1 \
  bash ../bin/toggle-pane.sh actions 2>&1 >/dev/null) || toggle_status=$?
assert_eq "toggle(actions): herdr pane list失敗時はエラー終了する" "1" "$toggle_status"
assert_contains "toggle(actions): herdr pane list失敗をstderrに報告する" "$toggle_err" "herdr pane list に失敗しました"

if ((failures > 0)); then
  echo "FAILED: $failures test(s)"
  exit 1
fi
echo "PASSED"
