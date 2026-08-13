# gh run list / gh pr list のレスポンスをPR単位グループ化した表示用配列へ変換する
#   - 入力は {repo, runs, prs} の1オブジェクト。runs/prsが配列でない・
#     トップレベルが非オブジェクトの入力はエラーにする
#   - PR紐づけの優先順:
#       ①pull_requestイベント: displayTitleとPRタイトルの一致
#       ②pushイベント: displayTitle末尾の "(#N)" からPR番号抽出
#         (prsに無ければ https://github.com/<repo>/pull/<n> を直接構築、stateはnull)
#       ③どちらも不可: headBranch でグループ化(releaseイベントはheadBranchが
#         タグ名になるためそのままグループの見出しになる)
#     headRefNameの一致だけでは紐づけない(developのような使い回しブランチで誤爆するため)
#   - displayTitle/workflowName/headBranch/PRタイトル/urlは制御文字(Cc/Cf)を除去
#   - urlは https://github.com/ で始まるもの以外はnullにする(OSC 8注入対策)
#   - createdAtを解析できないrunは1件単位で⚠付きのneutral runへフォールバックする
#     (全体は壊さない)
#   - グループのattentionは "alert"(失敗or実行中を含む) / "ok"(全成功) / "neutral"
#   - グループはlatestTs(所属run中の最大createdTs)降順、グループ内runはcreatedTs降順。
#     表示件数の切詰めはrender側の責務とし、ここでは行わない

def strip_control_chars: gsub("[\\p{Cc}\\p{Cf}]"; "");

def san: (. // "" | tostring | strip_control_chars);

# "2026-08-12T11:23:45(.123)?(+09:00|-05:00|Z)" -> epoch秒
# オフセット無しはTZを誤解釈した時刻を出すよりエラー(呼び出し側で⚠フォールバック)に倒す
def to_epoch:
  (capture("^(?<naive>\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2})(?:\\.\\d+)?(?:Z|(?<sign>[+-])(?<oh>\\d{2}):(?<om>\\d{2}))$")
   // error("解析できないdate形式です"))
  | (.naive + "Z" | fromdate)
    - (if .sign == null then 0
       else (if .sign == "+" then 1 else -1 end)
            * ((.oh | tonumber) * 3600 + (.om | tonumber) * 60)
       end);

def safe_url:
  san as $u | if ($u | startswith("https://github.com/")) then $u else null end;

def run_class:
  if .status != "completed" then "running"
  elif .conclusion == "success" then "success"
  elif (.conclusion as $c | ["failure", "timed_out", "startup_failure"] | index($c) != null) then "failure"
  else "neutral"
  end;

# runオブジェクトをサニタイズ済みの表示用run + 紐づけ用の内部フィールドへ変換する
def to_display_run:
  . as $r
  | ($r.workflowName | san) as $name0
  | (if $name0 == "" then "(workflow不明)" else $name0 end) as $name
  | ($r.displayTitle | san) as $title
  | ($r.headBranch | san) as $branch
  | ($r.url | safe_url) as $url
  | (try ($r.createdAt | to_epoch) catch null) as $ts
  | {
      class: (if $ts == null then "neutral" else ($r | run_class) end),
      name: (if $ts == null then "⚠ " + $name else $name end),
      createdTs: ($ts // 0),
      running: ($r.status != "completed"),
      url: $url,
      _title: $title,
      _branch: $branch,
      _event: ($r.event // "")
    };

# 表示用runにPR/ブランチのグループ情報を合成する
def resolve_group($repo; $prs_by_title; $prs_by_number):
  . as $r
  | (($prs_by_title[$r._title] // []) | first) as $title_match
  | if $r._event == "pull_request" and $title_match != null then
      { key: ("pr:" + ($title_match.number | tostring)), prNumber: $title_match.number,
        title: $title_match.title, prState: $title_match.state, headingUrl: $title_match.headingUrl }
    elif $r._event == "push"
        and (($r._title | [capture("\\(#(?<n>[0-9]+)\\)$")] | first) != null) then
      ($r._title | capture("\\(#(?<n>[0-9]+)\\)$") | .n | tonumber) as $n
      | (($prs_by_number[$n | tostring] // []) | first) as $number_match
      | if $number_match != null then
          { key: ("pr:" + ($n | tostring)), prNumber: $n,
            title: $number_match.title, prState: $number_match.state, headingUrl: $number_match.headingUrl }
        else
          { key: ("pr:" + ($n | tostring)), prNumber: $n,
            title: ($r._title | sub("\\s*\\(#[0-9]+\\)$"; "")), prState: null,
            headingUrl: ("https://github.com/" + $repo + "/pull/" + ($n | tostring)) }
        end
    else
      { key: ("branch:" + $r._branch), prNumber: null, title: $r._branch,
        prState: null, headingUrl: null }
    end;

if (type == "object") then . else error("入力はオブジェクトである必要があります") end
| if ((.runs | type) == "array") then . else error("runsが配列ではありません") end
| if ((.prs | type) == "array") then . else error("prsが配列ではありません") end
| ((.repo // "") | san) as $repo
| [ .prs[] | {
      number,
      title: (.title | san),
      state,
      headingUrl: ("https://github.com/" + $repo + "/pull/" + (.number | tostring))
    } ] as $prs
| ($prs | group_by(.title) | map({key: .[0].title, value: .}) | from_entries) as $prs_by_title
| ($prs | group_by(.number | tostring) | map({key: (.[0].number | tostring), value: .}) | from_entries) as $prs_by_number
| [ .runs[] | to_display_run | . + resolve_group($repo; $prs_by_title; $prs_by_number) ]
| group_by(.key)
| map({
    key: .[0].key,
    prNumber: .[0].prNumber,
    # 制御文字除去後にタイトルが空文字になった場合、IFS=タブでのTSV読み取り時に
    # フィールドがずれるのを防ぐため空文字を許さない(parse_events.jqの"(無題)"と同じ方針)
    title: (.[0].title as $t | if ($t // "") == "" then "(無題)" else $t end),
    prState: .[0].prState,
    headingUrl: .[0].headingUrl,
    latestTs: (map(.createdTs) | max),
    runCount: length,
    attention: (
      if any(.[]; .class == "failure" or .class == "running") then "alert"
      elif all(.[]; .class == "success") then "ok"
      else "neutral"
      end),
    runs: (sort_by(-.createdTs) | map({class, name, createdTs, running, url}))
  })
| sort_by(-.latestTs)
