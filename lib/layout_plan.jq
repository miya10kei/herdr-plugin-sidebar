# ペイン矩形のリストから、レイアウトを再構築するためのpane move手順を生成する
#
# 入力:  [{pane_id, rect: {x, y, width, height}}]  (元レイアウトのペイン一覧)
# 出力:  [{pane, target, split, ratio}]            (実行順のmove手順)
#
# 前提: herdrのレイアウトは二分木(ギロチン分割)なので、必ず全幅の水平カットか
# 全高の垂直カットが存在する。各グループの代表(最も左上のペイン)がそのグループの
# 領域全体を占有している状態で、カットのもう片側の代表をsibling挿入していく。
# 代表を左上に選ぶことで挿入方向は right / down のみで済む。
#
# ratio はherdr pane move --ratio の意味(分割後にターゲット側が保持する割合)

# 各defはグループ(ペイン配列)を入力に取る

def rep: min_by([.rect.y, .rect.x]) | .pane_id;

def bbox:
  {
    x: (map(.rect.x) | min),
    y: (map(.rect.y) | min),
    r: (map(.rect.x + .rect.width) | max),
    b: (map(.rect.y + .rect.height) | max)
  };

# グループを左右に完全分離できる垂直カットのx座標(無ければnull)
def vertical_cut:
  . as $g
  | bbox as $bb
  | [.[].rect | (.x + .width)]
  | unique
  | map(select(. > $bb.x and . < $bb.r))
  | map(select(. as $c
      | $g | all((.rect.x + .rect.width) <= $c or .rect.x >= $c)))
  | first // null;

# グループを上下に完全分離できる水平カットのy座標(無ければnull)
def horizontal_cut:
  . as $g
  | bbox as $bb
  | [.[].rect | (.y + .height)]
  | unique
  | map(select(. > $bb.y and . < $bb.b))
  | map(select(. as $c
      | $g | all((.rect.y + .rect.height) <= $c or .rect.y >= $c)))
  | first // null;

def build:
  . as $g
  | if length <= 1 then []
    else
      bbox as $bb
      | vertical_cut as $vc
      | horizontal_cut as $hc
      | if $vc != null then
          ($g | map(select((.rect.x + .rect.width) <= $vc))) as $left
          | ($g | map(select(.rect.x >= $vc))) as $right
          | [{pane: ($right | rep), target: ($left | rep), split: "right",
              ratio: (($vc - $bb.x) / ($bb.r - $bb.x))}]
            + ($left | build) + ($right | build)
        elif $hc != null then
          ($g | map(select((.rect.y + .rect.height) <= $hc))) as $top
          | ($g | map(select(.rect.y >= $hc))) as $bottom
          | [{pane: ($bottom | rep), target: ($top | rep), split: "down",
              ratio: (($hc - $bb.y) / ($bb.b - $bb.y))}]
            + ($top | build) + ($bottom | build)
        else
          error("ギロチン分割できないレイアウトです")
        end
    end;

build
