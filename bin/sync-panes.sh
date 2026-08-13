#!/usr/bin/env bash
# Calendar/Actionsペインが無いworkspaceに --no-focus でペインを開く(冪等)
# startup / workspace作成イベント / sync-panesアクション / toggle から呼ばれる
#   - Calendarはタブの一番右に全高で配置し、GCAL_PANE_WIDTH 列(デフォルト50、丸めで±数列)へ
#     リサイズする。右端に全高ペインが無いレイアウト(2x2等)は、他のペインを一時タブへ退避
#     →復元することで全高カラムを作る(herdrにroot分割APIが無いための回避策。復元は元の
#     分割比率を維持)
#   - ActionsはCalendarの下にGHA_PANE_RATIO%(デフォルト40)の高さで縦積みする
#   - 各ペインのcwdはworkspaceのcheckout_pathを明示的に渡す(--cwdを省略すると、herdrが
#     プラグインペインのcwdをプラグイン自身のディレクトリにすることがあるため必須)
set -u

HERDR="${HERDR_BIN_PATH:-herdr}"
PLUGIN_ID="${HERDR_PLUGIN_ID:-miya10kei.sidebar}"
CAL_LABEL="📅 Calendar"
ACT_LABEL="🐙 Actions"
PANE_WIDTH="${GCAL_PANE_WIDTH:-50}"
ACT_RATIO="${GHA_PANE_RATIO:-40}"
STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-sidebar}"
# toggleで全ペインを閉じた状態の記録。存在する間は自動オープンしない
DISABLED_FLAG="$STATE_DIR/panes-disabled"
# Actionsだけを個別にtoggleで閉じた状態の記録
ACTIONS_DISABLED_FLAG="$STATE_DIR/pane-disabled-actions"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plan_filter="$script_dir/../lib/layout_plan.jq"

# open_beside/open_belowが開いたペインのIDを呼び出し元へ返すためのグローバル
OPENED_PANE_ID=""

main() {
  local lock_fd workspaces_json panes_json ws active_tab cwd
  local cal_pane have_act act_pane_orphan first_pane orphan_close_ok
  if ! [[ $PANE_WIDTH =~ ^[0-9]+$ ]]; then
    echo "GCAL_PANE_WIDTH が数値ではないためデフォルト(50)を使います: $PANE_WIDTH" >&2
    PANE_WIDTH=50
  fi
  if ! [[ $ACT_RATIO =~ ^[0-9]+$ ]] || ((ACT_RATIO < 1 || ACT_RATIO > 99)); then
    echo "GHA_PANE_RATIO が1-99の数値ではないためデフォルト(40)を使います: $ACT_RATIO" >&2
    ACT_RATIO=40
  fi

  # イベントの多重発火による同時実行を抑止する
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
  exec {lock_fd}>"$STATE_DIR/.sync-panes.lock"
  if ! flock -w 10 "$lock_fd"; then
    echo "別のsync-panesが実行中のためスキップしました" >&2
    exit 0
  fi

  if ! workspaces_json=$("$HERDR" workspace list) || [[ -z $workspaces_json ]]; then
    echo "herdr workspace list に失敗しました" >&2
    exit 1
  fi
  if ! panes_json=$("$HERDR" pane list) || [[ -z $panes_json ]]; then
    echo "herdr pane list に失敗しました" >&2
    exit 1
  fi

  if [[ -f $DISABLED_FLAG ]]; then
    echo "toggleで無効化中のため自動オープンをスキップします" >&2
    exit 0
  fi

  while IFS=$'\t' read -r ws active_tab cwd; do
    cal_pane=$(jq -r --arg ws "$ws" --arg label "$CAL_LABEL" \
      '.result.panes[] | select(.workspace_id == $ws and .label == $label) | .pane_id' \
      <<<"$panes_json" | head -n1)
    have_act=$(jq -r --arg ws "$ws" --arg label "$ACT_LABEL" \
      '[.result.panes[] | select(.workspace_id == $ws and .label == $label)] | length' <<<"$panes_json")

    if [[ -z $cal_pane ]]; then
      # Actionsだけが残っているとCalendarの全高カラム検出を邪魔するため、
      # 先に閉じてから作り直す(縦分割の下半分にCalendarがsplitされるのを防ぐ)。
      # 複数残っている場合は全て閉じる。1件でもcloseに失敗した場合はhave_actを0に
      # しないことで、このサイクルでは新規Actionsを作らず重複を避ける(ただしCalendar
      # 作成自体は続行するため、close失敗した孤立ペインはレイアウトに残ったままになる。
      # 稀なherdr API失敗時のみ発生し、`q`やtoggleでの手動closeで解消できる)
      if ((have_act > 0)); then
        orphan_close_ok=1
        while IFS= read -r act_pane_orphan; do
          "$HERDR" plugin pane close "$act_pane_orphan" >/dev/null || {
            echo "workspace $ws: 孤立したActionsペイン $act_pane_orphan のcloseに失敗しました" >&2
            orphan_close_ok=0
          }
        done < <(jq -r --arg ws "$ws" --arg label "$ACT_LABEL" \
          '.result.panes[] | select(.workspace_id == $ws and .label == $label) | .pane_id' \
          <<<"$panes_json")
        ((orphan_close_ok)) && have_act=0
      fi
      first_pane=$(jq -r --arg tab "$active_tab" \
        '[.result.panes[] | select(.tab_id == $tab)] | first.pane_id // empty' <<<"$panes_json")
      [[ -z $first_pane ]] && continue
      if ! open_pane "$ws" "$first_pane" "$cwd"; then
        echo "workspace $ws へのpane作成に失敗しました" >&2
        continue
      fi
      cal_pane="$OPENED_PANE_ID"
    fi

    [[ -f $ACTIONS_DISABLED_FLAG ]] && continue
    ((have_act > 0)) && continue
    [[ -z $cal_pane ]] && continue
    open_below "$ws" "$cal_pane" "$cwd" \
      || echo "workspace $ws: Actionsペインの作成に失敗しました" >&2
  done < <(jq -r '.result.workspaces[] | [.workspace_id, .active_tab_id, (.worktree.checkout_path // "")] | @tsv' \
    <<<"$workspaces_json")
  exec {lock_fd}>&-
}

# 指定ペインの右にentrypointのペインを開き、指定幅へリサイズする。
# ペイン作成の成否のみを戻り値で返し、幅調整の失敗は警告に留める。
# 開いたペインのIDはOPENED_PANE_IDに格納する
open_beside() {
  local ws="$1" target="$2" entrypoint="$3" cwd="$4" new_pane new_width parent_width amount
  local -a cwd_opt=()
  # 呼び出し元が失敗を検知した際に、直前の成功時の値を誤って使い回さないようにする
  OPENED_PANE_ID=""
  [[ -n $cwd ]] && cwd_opt=(--cwd "$cwd")

  # 注意: --workspace を併用するとherdr 0.7.5では target-pane が無視され
  # invalid_paramsになるため、target-pane のみ指定する(workspaceはtargetから決まる)
  new_pane=$("$HERDR" plugin pane open --plugin "$PLUGIN_ID" --entrypoint "$entrypoint" \
    --target-pane "$target" --direction right --no-focus "${cwd_opt[@]}" \
    | jq -r '.result.plugin_pane.pane.pane_id // empty') || return 1
  [[ -z $new_pane ]] && return 1
  OPENED_PANE_ID="$new_pane"

  # resizeのamountはタブ全幅ではなく親split矩形(分割相手+新ペイン)に対する割合。
  # --direction right は右端ペインの縮小
  read -r new_width parent_width < <("$HERDR" pane layout --pane "$new_pane" \
    | jq -r --arg new "$new_pane" --arg target "$target" '
        .result.layout.panes as $panes
        | ($panes[] | select(.pane_id == $new) | .rect.width) as $nw
        | ($panes[] | select(.pane_id == $target) | .rect.width) as $tw
        | "\($nw) \($nw + $tw)"') || true
  if ! [[ ${new_width:-} =~ ^[0-9]+$ && ${parent_width:-} =~ ^[0-9]+$ ]] || ((parent_width == 0)); then
    echo "workspace $ws: 幅調整用のレイアウト取得に失敗しました($new_pane は既定幅のまま)" >&2
    return 0
  fi
  if ((new_width > PANE_WIDTH)); then
    amount=$(jq -n --argjson w "$new_width" --argjson d "$PANE_WIDTH" --argjson a "$parent_width" \
      '($w - $d) / $a')
    "$HERDR" pane resize --pane "$new_pane" --direction right --amount "$amount" >/dev/null \
      || echo "workspace $ws: ペイン幅の調整に失敗しました($new_pane)" >&2
  fi
  return 0
}

# 指定のCalendarペインの下にActionsペインを開き、GHA_PANE_RATIO%の高さへリサイズする。
# 開いたペインのIDはOPENED_PANE_IDに格納する
open_below() {
  local ws="$1" cal_pane="$2" cwd="$3" new_pane new_height parent_height desired amount
  local -a cwd_opt=()
  # 呼び出し元が失敗を検知した際に、直前の成功時の値を誤って使い回さないようにする
  OPENED_PANE_ID=""
  [[ -n $cwd ]] && cwd_opt=(--cwd "$cwd")

  new_pane=$("$HERDR" plugin pane open --plugin "$PLUGIN_ID" --entrypoint actions \
    --target-pane "$cal_pane" --direction down --no-focus "${cwd_opt[@]}" \
    | jq -r '.result.plugin_pane.pane.pane_id // empty') || return 1
  [[ -z $new_pane ]] && return 1
  OPENED_PANE_ID="$new_pane"

  # resizeのamountは親split矩形(Calendar+Actions)に対する割合。--direction down は下側ペインの縮小
  read -r new_height parent_height < <("$HERDR" pane layout --pane "$new_pane" \
    | jq -r --arg new "$new_pane" --arg target "$cal_pane" '
        .result.layout.panes as $panes
        | ($panes[] | select(.pane_id == $new) | .rect.height) as $nh
        | ($panes[] | select(.pane_id == $target) | .rect.height) as $th
        | "\($nh) \($nh + $th)"') || true
  if ! [[ ${new_height:-} =~ ^[0-9]+$ && ${parent_height:-} =~ ^[0-9]+$ ]] || ((parent_height == 0)); then
    echo "workspace $ws: 高さ調整用のレイアウト取得に失敗しました($new_pane は既定の高さのまま)" >&2
    return 0
  fi
  desired=$(jq -n --argjson h "$parent_height" --argjson r "$ACT_RATIO" '($h * $r / 100) | floor')
  if ((new_height > desired)); then
    amount=$(jq -n --argjson nh "$new_height" --argjson d "$desired" --argjson ph "$parent_height" \
      '($nh - $d) / $ph')
    "$HERDR" pane resize --pane "$new_pane" --direction down --amount "$amount" >/dev/null \
      || echo "workspace $ws: Actionsペインの高さ調整に失敗しました($new_pane)" >&2
  fi
  return 0
}

# アクティブタブのレイアウトを見て、右端の全高ペインを分割するか、
# 無ければレイアウトを再構築して全高カラムを作る。Calendarペインをentrypoint=eventsで開く
open_pane() {
  local ws="$1" tab_pane="$2" cwd="$3" layout_json target
  layout_json=$("$HERDR" pane layout --pane "$tab_pane") || return 1

  target=$(jq -r '.result.layout as $l
    | ([$l.panes[].rect | .x + .width] | max) as $right_edge
    | [$l.panes[] | select(
        (.rect.x + .rect.width) == $right_edge
        and .rect.height == $l.area.height)]
    | first.pane_id // empty' <<<"$layout_json")
  if [[ -n $target ]]; then
    open_beside "$ws" "$target" "events" "$cwd"
    return
  fi
  rebuild_with_pane "$ws" "$layout_json" "$cwd"
}

# 右端に全高ペインが無いタブ: seed(最左上のペイン)以外を一時タブへ退避し、
# seedの右にCalendarペインを全高で開いてから、元のレイアウトを比率込みで復元する
rebuild_with_pane() {
  local ws="$1" layout_json="$2" cwd="$3" main_tab panes_json seed hold_first hold_tab p
  local pane target split ratio cal_status=0
  main_tab=$(jq -r '.result.layout.tab_id' <<<"$layout_json")
  panes_json=$(jq -c '[.result.layout.panes[] | {pane_id, rect}]' <<<"$layout_json")
  seed=$(jq -r 'min_by([.rect.y, .rect.x]) | .pane_id' <<<"$panes_json")
  local others=()
  mapfile -t others < <(jq -r --arg s "$seed" \
    '.[] | select(.pane_id != $s) | .pane_id' <<<"$panes_json")

  echo "workspace $ws: 右端に全高ペインが無いためレイアウトを再構築します" >&2

  hold_first="${others[0]}"
  hold_tab=$("$HERDR" pane move "$hold_first" --new-tab --no-focus \
    | jq -r '.result.move_result.pane.tab_id // .result.pane.tab_id // empty')
  if [[ -z $hold_tab ]]; then
    echo "workspace $ws: 退避用タブの作成に失敗しました" >&2
    return 1
  fi
  for p in "${others[@]:1}"; do
    "$HERDR" pane move "$p" --tab "$hold_tab" --target-pane "$hold_first" \
      --split right --no-focus >/dev/null \
      || echo "workspace $ws: $p の退避に失敗しました" >&2
  done

  if ! open_beside "$ws" "$seed" "events" "$cwd"; then
    echo "workspace $ws: Calendarペインの作成に失敗しました" >&2
    cal_status=1
  fi

  # 元レイアウトの復元。Calendar作成の成否に関わらず、退避したペインは必ず戻す。
  # 失敗したペインはseedの下に戻して取り残しを防ぐ
  while IFS=$'\t' read -r pane target split ratio; do
    "$HERDR" pane move "$pane" --tab "$main_tab" --target-pane "$target" \
      --split "$split" --ratio "$ratio" --no-focus >/dev/null && continue
    echo "workspace $ws: $pane の復元に失敗したためseedの下へ戻します" >&2
    "$HERDR" pane move "$pane" --tab "$main_tab" --target-pane "$seed" \
      --split down --no-focus >/dev/null \
      || echo "workspace $ws: $pane を戻せませんでした(タブ $hold_tab に残っています)" >&2
  done < <(jq -r -f "$plan_filter" <<<"$panes_json" \
    | jq -r '.[] | [.pane, .target, .split, (.ratio | tostring)] | @tsv')
  return "$cal_status"
}

main
