#!/usr/bin/env bash
# Googleカレンダーの予定をリスト表示するherdr pane
#   h/l: 前日/翌日  t: 今日  r: 手動更新  q: 終了
#   データ取得は5分毎、描画は1分毎(終了予定のローライト・開始5分前の⏰強調)
#   取得結果は日付単位で共有キャッシュに保存し、複数workspaceに開いた
#   インスタンス間でAPI呼び出しを1つに集約する
set -u

CALENDAR_ID="${GCAL_CALENDAR_ID:-primary}"
CACHE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-google-calendar}/cache"
FETCH_INTERVAL_SEC=300
GWS_TIMEOUT_SEC=15
RETRY_INTERVAL_SEC=60
SOON_SEC=300

C_RESET=$'\e[0m'
C_DIM=$'\e[2;90m'
C_ALLDAY=$'\e[36m'
C_NOW=$'\e[1;32m'
C_SOON=$'\e[1;33m'
C_URL=$'\e[4;34m'
C_URL_DIM=$'\e[2;4;90m'
C_HEADER=$'\e[1m'
C_ERROR=$'\e[31m'

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
parse_filter="$script_dir/../lib/parse_events.jq"

day_offset=0
events_json="[]"
fetched_day=""
need_fetch=0
force_network=0
last_fetch_epoch=0
last_fetch_hm="--:--"
fetch_error=""
stderr_file=""

main() {
  if ! command -v gws >/dev/null || ! command -v jq >/dev/null; then
    echo "エラー: gws と jq が必要です" >&2
    exit 1
  fi
  stderr_file=$(mktemp)
  trap cleanup EXIT
  trap 'exit 0' INT TERM
  trap : WINCH
  printf '\e[?25l'
  local timeout key rest read_status
  while :; do
    if should_fetch "$(date +%s)"; then
      need_fetch=0
      fetch_events
    fi
    render
    timeout=$((60 - 10#$(date +%S)))
    ((timeout < 1)) && timeout=1
    key=""
    IFS= read -rsn1 -t "$timeout" key
    read_status=$?
    # 1: EOF(stdin喪失) / >128: タイムアウトまたはシグナル
    ((read_status == 1)) && exit 0
    ((read_status > 128)) && key=""
    if [[ $key == $'\e' ]]; then
      rest=""
      IFS= read -rsn2 -t 0.05 rest || rest=""
      key="$key$rest"
    fi
    [[ -n $key ]] && handle_key "$key"
  done
}

# キャッシュが存在し、5分以内に取得されたものかを判定する
cache_fresh() {
  local file="$1" mtime
  [[ -s $file ]] || return 1
  mtime=$(stat -c %Y "$file") || return 1
  (($(date +%s) - mtime < FETCH_INTERVAL_SEC))
}

# キャッシュ内容のスキーマ検証。破損・改竄されたキャッシュを表示や
# 算術評価(classify_event)に到達させないための多層防御
cache_valid() {
  jq -e 'type == "array" and all(.[];
      (.allDay | type == "boolean")
      and ((.startTs | type) == "number" or .startTs == null)
      and ((.endTs | type) == "number" or .endTs == null)
      and (.summary | type == "string"))' "$1" >/dev/null 2>&1
}

classify_event() {
  local start_ts="$1" end_ts="$2" now="$3" next_start="${4:-}"
  if ((end_ts <= now)); then
    echo past
  elif ((start_ts <= now)); then
    echo current
  elif [[ -n $next_start ]] && ((start_ts == next_start && next_start - now <= SOON_SEC)); then
    echo soon
  else
    echo future
  fi
}

cleanup() {
  [[ -n $stderr_file ]] && rm -f "$stderr_file"
  printf '\e[?25h\e[0m\n'
}

date_label() {
  local day="$1" weekdays=(月 火 水 木 金 土 日) weekday offset_label
  weekday=${weekdays[$(date -d "$day" +%u) - 1]}
  case "$day_offset" in
    0) offset_label=" 今日" ;;
    -1) offset_label=" 昨日" ;;
    1) offset_label=" 明日" ;;
    *) offset_label="" ;;
  esac
  printf '%s (%s)%s' "$day" "$weekday" "$offset_label"
}

# 直近のstderrから制御文字・書式文字を除いた末尾1行(先頭80文字)を返す
# (認証切れ等の切り分け用。除去はイベント本文と同じくCc/Cf対象)
error_hint() {
  local line
  line=$(grep -v '^[[:space:]]*$' "$stderr_file" | tail -n 1 \
    | jq -Rr 'gsub("[\\p{Cc}\\p{Cf}]"; "")')
  printf '%s' "${line:0:80}"
}

# 取得失敗時、同日の古いキャッシュがあればエラー表示付きでそれを見せる
fallback_to_stale_cache() {
  local cache_file="$1" day="$2" attempt_epoch="$3"
  [[ -s $cache_file ]] || return 0
  cache_valid "$cache_file" || return 0
  load_cache "$cache_file" "$day"
  # リトライ間隔の基準はキャッシュ時刻ではなく今回の試行時刻に置く
  last_fetch_epoch="$attempt_epoch"
}

fetch_events() {
  local day cache_file attempt_epoch time_min time_max params response parsed
  local gws_status hint lock_fd cache_tmp
  day=$(target_date)
  cache_file="$CACHE_DIR/events-$day.json"

  # 他インスタンスが取得済みの新鮮なキャッシュがあればAPIを呼ばない
  if ((force_network == 0)) && cache_fresh "$cache_file" && cache_valid "$cache_file"; then
    load_cache "$cache_file" "$day"
    fetch_error=""
    return
  fi

  # 予定情報を含むため所有者のみアクセス可にする
  mkdir -p "$CACHE_DIR" && chmod 700 "$CACHE_DIR"
  if [[ ! -w $CACHE_DIR ]]; then
    fetch_error="⚠ キャッシュディレクトリに書き込めません: $CACHE_DIR"
    last_fetch_epoch=$(date +%s)
    return
  fi
  # 同時fetchの抑止: 他インスタンスが取得中なら譲る。last_fetch_epochを
  # 更新せずに戻ることで、次のtickで勝者が書いたキャッシュを拾える
  exec {lock_fd}>"$CACHE_DIR/.fetch.lock"
  if ! flock -n "$lock_fd"; then
    exec {lock_fd}>&-
    return
  fi
  # ロック待ちの間に他インスタンスが取得完了した可能性を再確認する
  if ((force_network == 0)) && cache_fresh "$cache_file" && cache_valid "$cache_file"; then
    exec {lock_fd}>&-
    load_cache "$cache_file" "$day"
    fetch_error=""
    return
  fi
  force_network=0

  attempt_epoch=$(date +%s)
  last_fetch_epoch=$attempt_epoch

  time_min=$(date --iso-8601=seconds -d "$day")
  time_max=$(date --iso-8601=seconds -d "$day + 1 day")
  params=$(jq -n --arg cal "$CALENDAR_ID" --arg tmin "$time_min" --arg tmax "$time_max" '{
    calendarId: $cal,
    timeMin: $tmin,
    timeMax: $tmax,
    singleEvents: true,
    orderBy: "startTime",
    maxResults: 100
  }')
  gws_status=0
  response=$(timeout "$GWS_TIMEOUT_SEC" gws calendar events list --params "$params" 2>"$stderr_file") \
    || gws_status=$?
  if ((gws_status != 0)); then
    if ((gws_status == 124)); then
      hint="gwsが${GWS_TIMEOUT_SEC}秒でタイムアウトしました"
    else
      hint=$(error_hint)
    fi
    fetch_error="⚠ 取得失敗 $(date +%H:%M)${hint:+ $hint}"
    fallback_to_stale_cache "$cache_file" "$day" "$attempt_epoch"
    exec {lock_fd}>&-
    return
  fi
  if ! parsed=$(jq -f "$parse_filter" <<<"$response" 2>"$stderr_file") || [[ -z $parsed ]]; then
    hint=$(error_hint)
    fetch_error="⚠ 解析失敗 $(date +%H:%M)${hint:+ $hint}"
    fallback_to_stale_cache "$cache_file" "$day" "$attempt_epoch"
    exec {lock_fd}>&-
    return
  fi
  events_json="$parsed"
  fetched_day="$day"
  fetch_error=""
  last_fetch_hm=$(date +%H:%M)
  cache_tmp=$(mktemp -p "$CACHE_DIR")
  printf '%s\n' "$parsed" >"$cache_tmp" && mv "$cache_tmp" "$cache_file"
  # 閲覧しなくなった日付のキャッシュを掃除する
  find "$CACHE_DIR" -name 'events-*.json' -mtime +7 -delete 2>/dev/null
  exec {lock_fd}>&-
}

handle_key() {
  local key="$1"
  case "$key" in
    h | $'\e[D' | $'\eOD')
      day_offset=$((day_offset - 1))
      need_fetch=1
      ;;
    l | $'\e[C' | $'\eOC')
      day_offset=$((day_offset + 1))
      need_fetch=1
      ;;
    t)
      if ((day_offset != 0)); then
        day_offset=0
        need_fetch=1
      fi
      ;;
    r)
      need_fetch=1
      force_network=1
      ;;
    q) exit 0 ;;
  esac
}

# キャッシュファイルを表示状態に読み込む(更新時刻はキャッシュのmtime基準)
load_cache() {
  local file="$1" day="$2" mtime
  events_json=$(<"$file")
  mtime=$(stat -c %Y "$file")
  fetched_day="$day"
  last_fetch_epoch="$mtime"
  last_fetch_hm=$(date -d "@$mtime" +%H:%M)
}

render() {
  local now next_start buf="" row_count=0
  now=$(date +%s)

  buf+="${C_HEADER}📅 $(date_label "$(target_date)")${C_RESET}"$'\n\n'

  if [[ $(target_date) != "$fetched_day" ]]; then
    # 表示中の日付のデータが未取得(取得失敗直後など)。別日のイベントは出さない
    buf+="${C_DIM}この日付の予定を取得できていません${C_RESET}"$'\n'
  else
    next_start=""
    if ((day_offset == 0)); then
      next_start=$(jq -r --argjson now "$now" \
        '[.[] | .startTs // empty | select(. > $now)] | min // empty' <<<"$events_json")
    fi

    # IFS=タブは連続タブを1つに潰しフィールドがずれるため、空値は番兵 "-" で埋める
    local allday startTs endTs startHM endHM url summary mark style url_style
    while IFS=$'\t' read -r allday startTs endTs startHM endHM url summary; do
      row_count=$((row_count + 1))
      [[ $url == "-" ]] && url=""
      # @tsvが \ を \\ にエスケープするため復元する(タブ等は制御文字除去済み)
      summary=${summary//\\\\/\\}
      url=${url//\\\\/\\}
      if [[ $allday == "true" ]]; then
        buf+="${C_ALLDAY}■ ${summary}${C_RESET}"$'\n'
        continue
      fi
      # 予定の切れ目が分かるよう、行頭にマーカーを付ける(進行中/直前は専用マーク)
      mark="● "
      style=""
      url_style="$C_URL"
      case $(classify_event "$startTs" "$endTs" "$now" "$next_start") in
        past)
          style="$C_DIM"
          url_style="$C_URL_DIM"
          ;;
        current)
          mark="▶ "
          style="$C_NOW"
          ;;
        soon)
          mark="⏰ "
          style="$C_SOON"
          ;;
      esac
      buf+="${style}${mark}${startHM}-${endHM} ${summary}${C_RESET}"$'\n'
      [[ -n $url ]] && buf+="  ${url_style}${url}${C_RESET}"$'\n'
    done < <(jq -r '.[] | [
        .allDay,
        .startTs // 0,
        .endTs // 0,
        .startHM // "-",
        .endHM // "-",
        (if (.url // "") == "" then "-" else .url end),
        .summary
      ] | @tsv' <<<"$events_json")

    ((row_count == 0)) && buf+="${C_DIM}予定はありません${C_RESET}"$'\n'
  fi

  buf+=$'\n'"${C_DIM}更新 ${last_fetch_hm}${C_RESET}"
  [[ -n $fetch_error ]] && buf+="  ${C_ERROR}${fetch_error}${C_RESET}"
  buf+=$'\n'"${C_DIM}h:前日 l:翌日 t:今日 r:更新 q:終了${C_RESET}"

  printf '\e[H\e[2J%s\n' "$buf"
}

# 再取得すべきか判定する。日付移動・手動(r)は即時、定期は5分毎。
# fetched_day不一致は、成功状態からの日付変化(0時跨ぎ・初回)なら即時、
# 失敗リトライならブロッキング呼び出しの連発を避けるため最短間隔を課す
should_fetch() {
  local now="$1"
  ((need_fetch)) && return 0
  ((now - last_fetch_epoch >= FETCH_INTERVAL_SEC)) && return 0
  [[ $(target_date) == "$fetched_day" ]] && return 1
  [[ -z $fetch_error ]] && return 0
  ((now - last_fetch_epoch >= RETRY_INTERVAL_SEC))
}

target_date() { date -d "today $day_offset day" +%F; }

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main
fi
