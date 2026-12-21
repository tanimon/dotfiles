# check-conventions.sh が chezmoi のテンプレート(*.tmpl)を shfmt に渡す前の前処理。入力は原文(-R -s)。
# 行番号を保つため、行全体がテンプレートのアクションだけの行は空行にし、行内のアクションは語に置き換える。
# .chezmoi.executable は chezmoi の実行ファイル、.chezmoi.sourceDir は run_ スクリプトの $CHEZMOI_SOURCE_DIR と
# 同じものを指すので、それぞれ chezmoi と ${CHEZMOI_SOURCE_DIR} にして、chezmoi add と helper の検査に掛ける。
# jq の正規表現の ^ と $ は行ではなく文字列の端に当たるので、行に分けてから置き換える
def action: "\\{\\{(?:(?!\\}\\}).)*\\}\\}";

split("\n")
| map(
    if test("^[ \\t]*(?:" + action + "[ \\t]*)+$") then ""
    else
        gsub("\\{\\{(?:(?!\\}\\}).)*\\.chezmoi\\.executable(?:(?!\\}\\}).)*\\}\\}"; "chezmoi")
        | gsub("\\{\\{(?:(?!\\}\\}).)*\\.chezmoi\\.sourceDir(?:(?!\\}\\}).)*\\}\\}"; "${CHEZMOI_SOURCE_DIR}")
        | gsub(action; "__TMPL__")
    end)
| join("\n")
