# shellcheck shell=bash
# 全ペインスクリプト共通のメインループ・キャッシュ・ロック処理。
# sourceして使う(直接実行しない)。利用側は以下のフック関数を定義してから
# pane_common_init → run_pane_loop の順で呼び出す:
#   should_fetch <now_epoch>  再取得すべきか(0=取得, 1=skip)
#   pane_fetch                実際のデータ取得処理
#   render                    描画
#   handle_key <key>          キー入力ハンドラ
# next_timeout(次の再描画までの待ち秒数。既定は次の分境界)は上書き可能

stderr_file=""
PANE_LOCK_FD=""

pane_common_init() {
  stderr_file=$(mktemp)
  trap pane_common_cleanup EXIT
  trap 'exit 0' INT TERM
  trap : WINCH
  printf '\e[?25l'
}

pane_common_cleanup() {
  [[ -n $stderr_file ]] && rm -f "$stderr_file"
  printf '\e[?25h\e[0m\n'
}

# 次の再描画までの待ち秒数の既定実装(次の分境界)。ペイン側で必要なら上書きする
next_timeout() {
  local ts=$((60 - 10#$(date +%S)))
  ((ts < 1)) && ts=1
  printf '%s' "$ts"
}

# メインループ骨格。should_fetch/pane_fetch/render/handle_key/next_timeout の
# 5フックはsource元のスクリプトが定義する
run_pane_loop() {
  local timeout key rest read_status
  while :; do
    if should_fetch "$(date +%s)"; then
      # shellcheck disable=SC2034  # source元のペインスクリプトがグローバルとして参照する
      need_fetch=0
      pane_fetch
    fi
    render
    timeout=$(next_timeout)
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

# キャッシュが存在し、グローバル FETCH_INTERVAL_SEC 以内に取得されたものかを判定する
cache_fresh() {
  local file="$1" mtime
  [[ -s $file ]] || return 1
  mtime=$(stat -c %Y "$file") || return 1
  (($(date +%s) - mtime < FETCH_INTERVAL_SEC))
}

# 直近のstderrから制御文字・書式文字を除いた末尾1行(先頭80文字)を返す
# (認証切れ等の切り分け用。除去はイベント本文と同じくCc/Cf対象)
error_hint() {
  local line
  line=$(grep -v '^[[:space:]]*$' "$stderr_file" | tail -n 1 \
    | jq -Rr 'gsub("[\\p{Cc}\\p{Cf}]"; "")')
  printf '%s' "${line:0:80}"
}

# 指定ロックファイルを排他ロックする(非ブロッキング)。取得できなければ1を返す
acquire_fetch_lock() {
  local lockfile="$1" fd
  exec {fd}>"$lockfile"
  if ! flock -n "$fd"; then
    exec {fd}>&-
    return 1
  fi
  PANE_LOCK_FD="$fd"
  return 0
}

# acquire_fetch_lockで取得したロックを解放する。未取得なら何もしない
release_fetch_lock() {
  [[ -n $PANE_LOCK_FD ]] || return 0
  exec {PANE_LOCK_FD}>&-
  PANE_LOCK_FD=""
}

# キャッシュディレクトリ内にmktempしてから書き込み、mvでアトミックに置き換える
write_cache_atomic() {
  local cache_dir="$1" file="$2" content="$3" tmp
  tmp=$(mktemp -p "$cache_dir")
  printf '%s\n' "$content" >"$tmp" && mv "$tmp" "$file"
}

# glob(例: 'events-*.json')に一致し、days日より古いキャッシュを削除する
prune_cache() {
  local cache_dir="$1" glob="$2" days="$3"
  find "$cache_dir" -name "$glob" -mtime "+$days" -delete 2>/dev/null
}
