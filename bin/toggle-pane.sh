#!/usr/bin/env bash
# Calendar/Actionsペインをトグルする(toggle/toggle-actionsアクションから呼ばれる)
#   引数: all(既定、両ペイン一括) | actions(Actionsのみ)
#   閉じるときは無効化フラグを立て、sync-panesの自動オープンも止める。
#   開くときはフラグを外し、開き方を揃えるためsync-panes.shに委譲する
set -u

HERDR="${HERDR_BIN_PATH:-herdr}"
CAL_LABEL="📅 Calendar"
ACT_LABEL="🐙 Actions"
STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-sidebar}"
DISABLED_FLAG="$STATE_DIR/panes-disabled"
ACTIONS_DISABLED_FLAG="$STATE_DIR/pane-disabled-actions"
TARGET="${1:-all}"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

main() {
  local panes pane
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"

  case "$TARGET" in
    all) toggle_all ;;
    actions) toggle_actions ;;
    *)
      echo "不明なtoggle対象です: $TARGET (all または actions を指定してください)" >&2
      exit 1
      ;;
  esac
}

# Calendar/Actionsを一括でトグルする。開くときは個別無効化フラグも解除する
toggle_all() {
  local panes_json panes pane
  if ! panes_json=$("$HERDR" pane list) || [[ -z $panes_json ]]; then
    echo "herdr pane list に失敗しました" >&2
    exit 1
  fi
  panes=$(jq -r --arg cal "$CAL_LABEL" --arg act "$ACT_LABEL" \
    '.result.panes[] | select(.label == $cal or .label == $act) | .pane_id' <<<"$panes_json")
  if [[ -n $panes ]]; then
    touch "$DISABLED_FLAG"
    while IFS= read -r pane; do
      "$HERDR" plugin pane close "$pane" >/dev/null \
        || echo "pane $pane のcloseに失敗しました" >&2
    done <<<"$panes"
  else
    rm -f "$DISABLED_FLAG" "$ACTIONS_DISABLED_FLAG"
    exec bash "$script_dir/sync-panes.sh"
  fi
}

# Actionsだけをトグルする。全体が無効化中は対象外(まずtoggle allで復帰させる)
toggle_actions() {
  local panes_json panes pane
  if [[ -f $DISABLED_FLAG ]]; then
    echo "全ペインが無効化中のためActionsだけのトグルはできません(toggleで先に全体を開いてください)" >&2
    return 0
  fi
  if ! panes_json=$("$HERDR" pane list) || [[ -z $panes_json ]]; then
    echo "herdr pane list に失敗しました" >&2
    exit 1
  fi
  panes=$(jq -r --arg label "$ACT_LABEL" \
    '.result.panes[] | select(.label == $label) | .pane_id' <<<"$panes_json")
  if [[ -n $panes ]]; then
    touch "$ACTIONS_DISABLED_FLAG"
    while IFS= read -r pane; do
      "$HERDR" plugin pane close "$pane" >/dev/null \
        || echo "pane $pane のcloseに失敗しました" >&2
    done <<<"$panes"
  else
    rm -f "$ACTIONS_DISABLED_FLAG"
    exec bash "$script_dir/sync-panes.sh"
  fi
}

main
