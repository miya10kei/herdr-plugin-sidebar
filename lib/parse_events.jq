# gwsのcalendar.events.listレスポンスを表示用イベント配列へ変換する
#   - items配列が無い入力(エラーレスポンス等)は全体をエラーにする
#   - cancelled / 自分がdeclinedしたイベントは除外
#   - 解析できないイベントは1件単位で ⚠ 付きの終日行へフォールバック
#   - ターミナルへのエスケープシーケンス注入・表示スプーフィングを防ぐため
#     制御文字(Cc)と書式文字(Cf: RLO/ZWSP等)を除去
#   - 終日イベントを先頭に、それ以外は開始時刻順
#   - 時刻表示(HM)はepochからローカルTZで導出(TZ環境変数に従う)
#   - Meet/ZoomのURLを1つ抽出する

def strip_control_chars: gsub("[\\p{Cc}\\p{Cf}]"; "");

def display_summary:
  ((.summary // "") | tostring | strip_control_chars)
  | if . == "" then "(無題)" else . end;

# "2026-08-05T11:00:00(.123)?(+09:00|-05:00|Z)" -> epoch秒
# jqのfromdateはUTC固定のためオフセットを自前で補正する。
# オフセット無しはTZを誤解釈した時刻を出すよりエラー(⚠フォールバック)に倒す。
# captureは不一致時にエラーではなく空を返すため、// で明示的にエラーにする
def to_epoch:
  (capture("^(?<naive>\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2})(?:\\.\\d+)?(?:Z|(?<sign>[+-])(?<oh>\\d{2}):(?<om>\\d{2}))$")
   // error("解析できないdateTime形式です"))
  | (.naive + "Z" | fromdate)
    - (if .sign == null then 0
       else (if .sign == "+" then 1 else -1 end)
            * ((.oh | tonumber) * 3600 + (.om | tonumber) * 60)
       end);

def meeting_url:
  ( .hangoutLink
    // ([.conferenceData.entryPoints[]? | select(.entryPointType == "video") | .uri] | first)
    // (((.location // "") + " " + (.description // ""))
       | [scan("https://(?:[A-Za-z0-9-]+\\.)*zoom\\.us/j/[^\\s\"'<>[:cntrl:]]+")]
       | first)
    // "" )
  | strip_control_chars
  | if . == "" then null else . end;

def epoch_to_local_hm: if . == null then null else strflocaltime("%H:%M") end;

def to_display_event:
  (.start | has("date")) as $allDay
  | (if $allDay then null else .start.dateTime | to_epoch end) as $startTs
  | (if $allDay then null else .end.dateTime | to_epoch end) as $endTs
  | {
      summary: display_summary,
      allDay: $allDay,
      startTs: $startTs,
      endTs: $endTs,
      startHM: ($startTs | epoch_to_local_hm),
      endHM: ($endTs | epoch_to_local_hm),
      url: meeting_url
    };

# 異常イベントは非表示にせず、時刻不明の警告行として見せる
def to_fallback_event:
  {
    summary: ("⚠ " + display_summary),
    allDay: true,
    startTs: null,
    endTs: null,
    startHM: null,
    endHM: null,
    url: null
  };

if (type == "object") and ((.items | type) == "array") then .
else error("レスポンスにitems配列がありません")
end
| [ .items[]
    | select(.status != "cancelled")
    | select(([.attendees[]? | select(.self == true) | .responseStatus] | first) != "declined")
    | . as $event
    | (try to_display_event catch ($event | to_fallback_event))
  ]
| sort_by([(if .allDay then 0 else 1 end), .startTs])
