#!/usr/bin/env bash
# 全workspaceのCalendarペインを一括トグルする(toggleアクションから呼ばれる)
#   閉じるときは無効化フラグを立て、sync-panesの自動オープンも止める。
#   開くときはフラグを外し、開き方を揃えるためsync-panes.shに委譲する
set -u

HERDR="${HERDR_BIN_PATH:-herdr}"
PANE_LABEL="📅 Calendar"
STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/herdr-plugin-google-calendar}"
DISABLED_FLAG="$STATE_DIR/panes-disabled"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

main() {
  local panes pane
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"

  panes=$("$HERDR" pane list | jq -r --arg label "$PANE_LABEL" \
    '.result.panes[] | select(.label == $label) | .pane_id')
  if [[ -n $panes ]]; then
    touch "$DISABLED_FLAG"
    while IFS= read -r pane; do
      "$HERDR" plugin pane close "$pane" >/dev/null \
        || echo "pane $pane のcloseに失敗しました" >&2
    done <<<"$panes"
  else
    rm -f "$DISABLED_FLAG"
    exec bash "$script_dir/sync-panes.sh"
  fi
}

main
