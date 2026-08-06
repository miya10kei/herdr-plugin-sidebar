#!/usr/bin/env bash
# Calendarペインが無いworkspaceに --no-focus でペインを開く(冪等)
# startup / workspace作成イベント / sync-panesアクション / toggle から呼ばれる
#   - タブの一番右に全高で配置し、GCAL_PANE_WIDTH 列(デフォルト50)へリサイズする
#   - 右端に全高ペインが無いレイアウト(2x2等)は、他のペインを一時タブへ退避して
#     全高カラムを作ってから元の配置を復元する(herdrにroot分割APIが無いため)
set -u

HERDR="${HERDR_BIN_PATH:-herdr}"
PLUGIN_ID="${HERDR_PLUGIN_ID:-miya10kei.google-calendar}"
PANE_LABEL="📅 Calendar"
PANE_WIDTH="${GCAL_PANE_WIDTH:-50}"
STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-google-calendar}"
# toggleで全ペインを閉じた状態の記録。存在する間は自動オープンしない
DISABLED_FLAG="$STATE_DIR/panes-disabled"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plan_filter="$script_dir/../lib/layout_plan.jq"

main() {
  local lock_fd workspaces_json panes_json have ws active_tab first_pane
  if ! [[ $PANE_WIDTH =~ ^[0-9]+$ ]]; then
    echo "GCAL_PANE_WIDTH が数値ではないためデフォルト(50)を使います: $PANE_WIDTH" >&2
    PANE_WIDTH=50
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
  have=$(jq -r --arg label "$PANE_LABEL" \
    '.result.panes[] | select(.label == $label) | .workspace_id' <<<"$panes_json")

  if [[ -f $DISABLED_FLAG ]]; then
    echo "toggleで無効化中のため自動オープンをスキップします" >&2
    exit 0
  fi

  while IFS=$'\t' read -r ws active_tab; do
    grep -qxF -- "$ws" <<<"$have" && continue
    first_pane=$(jq -r --arg tab "$active_tab" \
      '[.result.panes[] | select(.tab_id == $tab)] | first.pane_id // empty' <<<"$panes_json")
    [[ -z $first_pane ]] && continue
    open_pane "$ws" "$first_pane" || echo "workspace $ws へのpane作成に失敗しました" >&2
  done < <(jq -r '.result.workspaces[] | [.workspace_id, .active_tab_id] | @tsv' <<<"$workspaces_json")
  exec {lock_fd}>&-
}

# 指定ペインの右にCalendarペインを開き、指定幅へリサイズする。
# ペイン作成の成否のみを戻り値で返し、幅調整の失敗は警告に留める
open_beside() {
  local ws="$1" target="$2" new_pane new_width parent_width amount

  # 注意: --workspace を併用するとherdr 0.7.5では target-pane が無視され
  # invalid_paramsになるため、target-pane のみ指定する(workspaceはtargetから決まる)
  new_pane=$("$HERDR" plugin pane open --plugin "$PLUGIN_ID" --entrypoint events \
    --target-pane "$target" --direction right --no-focus \
    | jq -r '.result.plugin_pane.pane.pane_id // empty') || return 1
  [[ -z $new_pane ]] && return 1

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

# アクティブタブのレイアウトを見て、右端の全高ペインを分割するか、
# 無ければレイアウトを再構築して全高カラムを作る
open_pane() {
  local ws="$1" tab_pane="$2" layout_json target
  layout_json=$("$HERDR" pane layout --pane "$tab_pane") || return 1

  target=$(jq -r '.result.layout as $l
    | ([$l.panes[].rect | .x + .width] | max) as $right_edge
    | [$l.panes[] | select(
        (.rect.x + .rect.width) == $right_edge
        and .rect.height == $l.area.height)]
    | first.pane_id // empty' <<<"$layout_json")
  if [[ -n $target ]]; then
    open_beside "$ws" "$target"
    return
  fi
  rebuild_with_pane "$ws" "$layout_json"
}

# 右端に全高ペインが無いタブ: seed(最左上のペイン)以外を一時タブへ退避し、
# seedの右にCalendarペインを全高で開いてから、元のレイアウトを比率込みで復元する
rebuild_with_pane() {
  local ws="$1" layout_json="$2" main_tab panes_json seed hold_first hold_tab p
  local pane target split ratio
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

  open_beside "$ws" "$seed" \
    || echo "workspace $ws: Calendarペインの作成に失敗しました" >&2

  # 元レイアウトの復元。失敗したペインはseedの下に戻して取り残しを防ぐ
  while IFS=$'\t' read -r pane target split ratio; do
    "$HERDR" pane move "$pane" --tab "$main_tab" --target-pane "$target" \
      --split "$split" --ratio "$ratio" --no-focus >/dev/null && continue
    echo "workspace $ws: $pane の復元に失敗したためseedの下へ戻します" >&2
    "$HERDR" pane move "$pane" --tab "$main_tab" --target-pane "$seed" \
      --split down --no-focus >/dev/null \
      || echo "workspace $ws: $pane を戻せませんでした(タブ $hold_tab に残っています)" >&2
  done < <(jq -r -f "$plan_filter" <<<"$panes_json" \
    | jq -r '.[] | [.pane, .target, .split, (.ratio | tostring)] | @tsv')
  return 0
}

main
