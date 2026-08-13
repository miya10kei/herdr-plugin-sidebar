#!/usr/bin/env bash
# shellcheck disable=SC2154  # stderr_file等はlib/pane-common.shで定義・使用される
# GitHub Actionsの実行状況をPR単位でグループ表示するherdr pane
#   r: 手動更新  q: 終了
#   データ取得はGHA_FETCH_INTERVAL_SEC秒(既定90)毎、描画は1分毎
#   取得結果はリポジトリ単位で共有キャッシュに保存し、複数workspaceに開いた
#   インスタンス間でAPI呼び出しを1つに集約する
#   対象リポジトリはペインのcwd(herdrの--cwdで明示的に渡される)から検出する。
#   herdrは--cwd省略時、プラグインペインのcwdをプラグイン自身のディレクトリに
#   することがあるため、sync-panes.sh側で必ず--cwdを渡す必要がある
set -u

FETCH_INTERVAL_SEC="${GHA_FETCH_INTERVAL_SEC:-90}"
CACHE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-sidebar}/cache"
GH_TIMEOUT_SEC=15
RETRY_INTERVAL_SEC=60
MAX_GROUPS="${GHA_MAX_GROUPS:-4}"
MAX_RUNS="${GHA_MAX_RUNS_PER_GROUP:-3}"
TITLE_WIDTH="${GHA_TITLE_WIDTH:-40}"
RUN_LIMIT=20
PR_LIMIT=50

C_RESET=$'\e[0m'
C_DIM=$'\e[2;90m'
C_HEADER=$'\e[1m'
C_ERROR=$'\e[31m'
C_SUCCESS=$'\e[32m'
C_FAILURE=$'\e[1;31m'
C_RUNNING=$'\e[1;33m'
C_NEUTRAL=$'\e[90m'

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
parse_filter="$script_dir/../lib/parse_runs.jq"
# shellcheck source=../lib/pane-common.sh disable=SC1091
source "$script_dir/../lib/pane-common.sh"

repo=""
groups_json="[]"
fetched_repo=""
need_fetch=0
force_network=0
last_fetch_epoch=0
last_fetch_hm="--:--"
fetch_error=""

main() {
  if ! command -v jq >/dev/null; then
    echo "エラー: jq が必要です" >&2
    exit 1
  fi
  repo=$(detect_repo "$PWD")
  if ! [[ $MAX_GROUPS =~ ^[0-9]+$ ]]; then
    echo "GHA_MAX_GROUPS が数値ではないためデフォルト(4)を使います: $MAX_GROUPS" >&2
    MAX_GROUPS=4
  fi
  if ! [[ $MAX_RUNS =~ ^[0-9]+$ ]]; then
    echo "GHA_MAX_RUNS_PER_GROUP が数値ではないためデフォルト(3)を使います: $MAX_RUNS" >&2
    MAX_RUNS=3
  fi
  pane_common_init
  run_pane_loop
}

pane_fetch() { fetch_runs; }

# 次の再描画までの待ち秒数。実行中runの経過時間表示を追従させつつ、
# 分境界を待たずFETCH_INTERVAL_SEC(既定90秒)で確実に再取得を試みる
next_timeout() {
  local ts=$((FETCH_INTERVAL_SEC - ($(date +%s) - last_fetch_epoch)))
  ((ts < 1)) && ts=1
  ((ts > 60)) && ts=60
  printf '%s' "$ts"
}

# git remote URLから owner/repo を抽出する。GitHub以外・解析不能の場合は
# 何も出力せず1を返す(呼び出し側は空文字として扱う)
parse_github_repo() {
  local url="$1" owner name
  if [[ $url =~ ^git@github\.com:([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)$ ]] \
    || [[ $url =~ ^ssh://git@github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)$ ]] \
    || [[ $url =~ ^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)$ ]]; then
    owner="${BASH_REMATCH[1]}"
    name="${BASH_REMATCH[2]%.git}"
    [[ -z $name ]] && return 1
    printf '%s/%s' "$owner" "$name"
    return 0
  fi
  return 1
}

# 指定ディレクトリのgit remote(origin優先、無ければupstream、それも無ければ
# 先頭のremote)からGitHubリポジトリ(owner/repo)を検出する。非git・GitHub以外は空文字
detect_repo() {
  local dir="$1" url="" remote_name
  url=$(git -C "$dir" remote get-url origin 2>/dev/null)
  if [[ -z $url ]]; then
    url=$(git -C "$dir" remote get-url upstream 2>/dev/null)
  fi
  if [[ -z $url ]]; then
    remote_name=$(git -C "$dir" remote 2>/dev/null | head -n1)
    [[ -n $remote_name ]] && url=$(git -C "$dir" remote get-url "$remote_name" 2>/dev/null)
  fi
  [[ -z $url ]] && return 0
  parse_github_repo "$url" || true
}

repo_cache_key() { printf 'runs-%s.json' "${repo//\//__}"; }

# 表示に使うGitHubログイン名を解決する。GHA_RUN_USER=all なら空文字(=全ユーザー)、
# 指定があればそれを使う。無ければキャッシュ→ gh api user の順で解決する
resolve_login() {
  local login_cache="$CACHE_DIR/gh-login" cached
  if [[ ${GHA_RUN_USER:-} == "all" ]]; then
    printf ''
    return 0
  fi
  if [[ -n ${GHA_RUN_USER:-} ]]; then
    printf '%s' "$GHA_RUN_USER"
    return 0
  fi
  if [[ -s $login_cache ]]; then
    cached=$(<"$login_cache")
    if [[ $cached =~ ^[A-Za-z0-9-]+$ ]]; then
      printf '%s' "$cached"
      return 0
    fi
  fi
  cached=$(timeout "$GH_TIMEOUT_SEC" gh api user -q .login 2>"$stderr_file") || return 1
  [[ $cached =~ ^[A-Za-z0-9-]+$ ]] || return 1
  mkdir -p "$CACHE_DIR" && chmod 700 "$CACHE_DIR"
  printf '%s' "$cached" >"$login_cache" 2>/dev/null
  printf '%s' "$cached"
  return 0
}

# キャッシュ内容のスキーマ検証。破損・改竄されたキャッシュを表示に到達させないための多層防御
cache_valid() {
  jq -e 'type == "array" and all(.[];
      (.title | type == "string")
      and ((.prNumber | type) == "number" or .prNumber == null)
      and ((.prState | type) == "string" or .prState == null)
      and ((.headingUrl | type) == "string" or .headingUrl == null)
      and (.attention | type == "string")
      and (.runs | type == "array")
      and all(.runs[];
          (.class | type == "string")
          and (.name | type == "string")
          and (.createdTs | type == "number")
          and (.running | type == "boolean")
          and ((.url | type) == "string" or .url == null)))' "$1" >/dev/null 2>&1
}

# 取得失敗時、同リポジトリの古いキャッシュがあればエラー表示付きでそれを見せる
fallback_to_stale_cache() {
  local cache_file="$1" attempt_epoch="$2"
  [[ -s $cache_file ]] || return 0
  cache_valid "$cache_file" || return 0
  load_cache "$cache_file"
  # リトライ間隔の基準はキャッシュ時刻ではなく今回の試行時刻に置く
  last_fetch_epoch="$attempt_epoch"
}

# キャッシュファイルを表示状態に読み込む(更新時刻はキャッシュのmtime基準)
load_cache() {
  local file="$1" mtime
  groups_json=$(<"$file")
  mtime=$(stat -c %Y "$file")
  fetched_repo="$repo"
  last_fetch_epoch="$mtime"
  last_fetch_hm=$(date -d "@$mtime" +%H:%M)
}

fetch_runs() {
  local cache_file attempt_epoch gh_status hint login runs_json prs_json combined parsed

  if [[ -z $repo ]]; then
    # rでの手動更新時などにcwdからの再検出を試みる。それでも空なら何もしない
    repo=$(detect_repo "$PWD")
    if [[ -z $repo ]]; then
      last_fetch_epoch=$(date +%s)
      return
    fi
  fi
  cache_file="$CACHE_DIR/$(repo_cache_key)"

  # 他インスタンスが取得済みの新鮮なキャッシュがあればAPIを呼ばない
  if ((force_network == 0)) && cache_fresh "$cache_file" && cache_valid "$cache_file"; then
    load_cache "$cache_file"
    fetch_error=""
    return
  fi

  mkdir -p "$CACHE_DIR" && chmod 700 "$CACHE_DIR"
  if [[ ! -w $CACHE_DIR ]]; then
    fetch_error="⚠ キャッシュディレクトリに書き込めません: $CACHE_DIR"
    last_fetch_epoch=$(date +%s)
    return
  fi
  # 同時fetchの抑止: リポジトリ単位のロックで他インスタンスに譲る
  acquire_fetch_lock "$CACHE_DIR/.fetch-${repo//\//__}.lock" || return 0
  # ロック待ちの間に他インスタンスが取得完了した可能性を再確認する
  if ((force_network == 0)) && cache_fresh "$cache_file" && cache_valid "$cache_file"; then
    release_fetch_lock
    load_cache "$cache_file"
    fetch_error=""
    return
  fi
  force_network=0

  if ! command -v gh >/dev/null; then
    fetch_error="⚠ gh コマンドが必要です(https://cli.github.com)"
    last_fetch_epoch=$(date +%s)
    release_fetch_lock
    return
  fi

  attempt_epoch=$(date +%s)
  last_fetch_epoch=$attempt_epoch

  if ! login=$(resolve_login); then
    hint=$(error_hint)
    fetch_error="⚠ 認証情報の取得に失敗しました $(date +%H:%M)${hint:+ $hint}"
    fallback_to_stale_cache "$cache_file" "$attempt_epoch"
    release_fetch_lock
    return
  fi

  gh_status=0
  if [[ -n $login ]]; then
    runs_json=$(timeout "$GH_TIMEOUT_SEC" gh run list -R "$repo" --user "$login" \
      --limit "$RUN_LIMIT" \
      --json workflowName,status,conclusion,headBranch,event,displayTitle,createdAt,url \
      2>"$stderr_file") || gh_status=$?
  else
    runs_json=$(timeout "$GH_TIMEOUT_SEC" gh run list -R "$repo" \
      --limit "$RUN_LIMIT" \
      --json workflowName,status,conclusion,headBranch,event,displayTitle,createdAt,url \
      2>"$stderr_file") || gh_status=$?
  fi
  if ((gh_status == 0)); then
    prs_json=$(timeout "$GH_TIMEOUT_SEC" gh pr list -R "$repo" --author @me --state all \
      --limit "$PR_LIMIT" --json number,title,state,headRefName 2>"$stderr_file") || gh_status=$?
  fi
  if ((gh_status != 0)); then
    if ((gh_status == 124)); then
      hint="ghが${GH_TIMEOUT_SEC}秒でタイムアウトしました"
    else
      hint=$(error_hint)
    fi
    fetch_error="⚠ 取得失敗 $(date +%H:%M)${hint:+ $hint}"
    fallback_to_stale_cache "$cache_file" "$attempt_epoch"
    release_fetch_lock
    return
  fi

  # runs/prsの生JSONをrepoと合成してparse_runs.jqへ渡す。個々の不正JSONは
  # fromjsonのエラーとしてここで検出し、片方の失敗でも全体を失敗扱いにする。
  # jq失敗時にset -eで呼び出し元ごと落ちないよう明示的にcombined=""へ倒す
  combined=$(jq -n --arg repo "$repo" --arg runs_raw "$runs_json" --arg prs_raw "$prs_json" '
      { repo: $repo, runs: ($runs_raw | fromjson), prs: ($prs_raw | fromjson) }
    ' 2>"$stderr_file") || combined=""
  if [[ -z $combined ]] || ! parsed=$(jq -f "$parse_filter" <<<"$combined" 2>"$stderr_file") \
    || [[ -z $parsed ]]; then
    hint=$(error_hint)
    fetch_error="⚠ 解析失敗 $(date +%H:%M)${hint:+ $hint}"
    fallback_to_stale_cache "$cache_file" "$attempt_epoch"
    release_fetch_lock
    return
  fi

  groups_json="$parsed"
  fetched_repo="$repo"
  fetch_error=""
  last_fetch_hm=$(date +%H:%M)
  write_cache_atomic "$CACHE_DIR" "$cache_file" "$parsed"
  # 閲覧しなくなったリポジトリのキャッシュを掃除する
  prune_cache "$CACHE_DIR" 'runs-*.json' 7
  release_fetch_lock
}

handle_key() {
  local key="$1"
  case "$key" in
    r)
      need_fetch=1
      force_network=1
      ;;
    q) exit 0 ;;
  esac
}

# 再取得すべきか判定する。手動更新(r)は即時、定期はFETCH_INTERVAL_SEC毎。
# リポジトリ未検出時はneed_fetchによる手動再検出以外では取得しない。
# 失敗中はRETRY_INTERVAL_SEC(既定60秒)まで再試行を抑制する
should_fetch() {
  local now="$1"
  ((need_fetch)) && return 0
  [[ -z $repo ]] && return 1
  ((now - last_fetch_epoch >= FETCH_INTERVAL_SEC)) && return 0
  [[ -z $fetch_error ]] && return 1
  ((now - last_fetch_epoch >= RETRY_INTERVAL_SEC))
}

# createdTs(epoch秒)から相対時刻を作る。running=trueなら経過時間表記にする
format_reltime() {
  local created_ts="$1" now="$2" running="$3" diff
  ((created_ts == 0)) && { printf -- '-'; return; }
  diff=$((now - created_ts))
  ((diff < 0)) && diff=0
  if [[ $running == true ]]; then
    if ((diff < 60)); then
      printf '実行中'
    elif ((diff < 3600)); then
      printf '実行中%dm' $((diff / 60))
    else
      printf '実行中%dh%dm' $((diff / 3600)) $(((diff % 3600) / 60))
    fi
    return
  fi
  if ((diff < 60)); then
    printf '今'
  elif ((diff < 3600)); then
    printf '%dm前' $((diff / 60))
  elif ((diff < 86400)); then
    printf '%dh前' $((diff / 3600))
  else
    printf '%dd前' $((diff / 86400))
  fi
}

# OSC 8 ハイパーリンクでlabelをurlにリンクさせる(非対応端末では単なるテキスト表示)
osc8_link() {
  local url="$1" label="$2"
  # shellcheck disable=SC1003  # \e\\ はOSC 8のST終端子(ESC \)であり、クォートの誤りではない
  printf '\e]8;;%s\e\\%s\e]8;;\e\\' "$url" "$label"
}

# groups_jsonをMAX_GROUPS/MAX_RUNSで切り詰めた描画用TSV行列へ変換する
#   G: prNumber title prState headingUrl attention
#   R: class name createdTs running url
#   MR: グループ内の省略件数
#   MG: 省略グループ数
render_rows() {
  # IFS=タブは連続タブを1つに潰しフィールドがずれるため、空値は番兵 "-" で埋める
  # (calendar-pane.shのrender()と同じ対策)
  jq -r --argjson mg "$MAX_GROUPS" --argjson mr "$MAX_RUNS" '
    .[0:$mg] as $shown
    | ((. | length) - ($shown | length)) as $more_groups
    | ( $shown[]
        | ( [ "G", (.prNumber // "-" | tostring), .title, (.prState // "-"), (.headingUrl // "-"), .attention ] ),
          ( .runs[0:$mr][] | [ "R", .class, .name, (.createdTs | tostring), (.running | tostring), (.url // "-") ] ),
          ( if (.runs | length) > $mr
            then [ "MR", ((.runs | length) - $mr | tostring) ]
            else empty
            end )
      ),
      ( if $more_groups > 0 then [ "MG", ($more_groups | tostring) ] else empty end )
    | @tsv
  ' <<<"$groups_json"
}

render() {
  local buf="" now row_count=0
  now=$(date +%s)

  buf+="${C_HEADER}🐙 Actions${C_RESET}"
  [[ -n $repo ]] && buf+=" ${C_DIM}${repo}${C_RESET}"
  buf+=$'\n\n'

  if [[ -z $repo ]]; then
    buf+="${C_DIM}GitHubリポジトリではありません${C_RESET}"$'\n'
  elif [[ $repo != "$fetched_repo" ]]; then
    buf+="${C_DIM}この画面のデータを取得できていません${C_RESET}"$'\n'
  else
    local type a b c d e
    while IFS=$'\t' read -r type a b c d e; do
      row_count=$((row_count + 1))
      case "$type" in
        G)
          local heading state_label="" style=""
          heading=${b//\\\\/\\}
          ((${#heading} > TITLE_WIDTH)) && heading="${heading:0:TITLE_WIDTH}…"
          [[ $a != "-" ]] && heading="#$a $heading"
          case "$c" in
            MERGED) state_label=" (merged)" ;;
            CLOSED) state_label=" (closed)" ;;
          esac
          case "$e" in
            alert) style="$C_HEADER" ;;
            ok) style="$C_DIM" ;;
          esac
          if [[ $d != "-" ]]; then
            buf+="${style}$(osc8_link "$d" "${heading}${state_label}")${C_RESET}"$'\n'
          else
            buf+="${style}${heading}${state_label}${C_RESET}"$'\n'
          fi
          ;;
        R)
          # a=class b=name c=createdTs d=running e=url
          local mark run_style label rel
          label=${b//\\\\/\\}
          case "$a" in
            success) mark="✓" run_style="$C_SUCCESS" ;;
            failure) mark="✗" run_style="$C_FAILURE" ;;
            running) mark="●" run_style="$C_RUNNING" ;;
            *) mark="-" run_style="$C_NEUTRAL" ;;
          esac
          rel=$(format_reltime "$c" "$now" "$d")
          if [[ $e != "-" ]]; then
            buf+="  ${run_style}${mark} $(osc8_link "$e" "$label")  ${rel}${C_RESET}"$'\n'
          else
            buf+="  ${run_style}${mark} ${label}  ${rel}${C_RESET}"$'\n'
          fi
          ;;
        MR)
          buf+="  ${C_DIM}…他${a}件${C_RESET}"$'\n'
          ;;
        MG)
          buf+="${C_DIM}…他${a}グループ${C_RESET}"$'\n'
          ;;
      esac
    done < <(render_rows)
    ((row_count == 0)) && buf+="${C_DIM}直近のrunはありません${C_RESET}"$'\n'
  fi

  buf+=$'\n'"${C_DIM}更新 ${last_fetch_hm}${C_RESET}"
  [[ -n $fetch_error ]] && buf+="  ${C_ERROR}${fetch_error}${C_RESET}"
  buf+=$'\n'"${C_DIM}r:更新 q:終了${C_RESET}"

  printf '\e[H\e[2J%s\n' "$buf"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main
fi
