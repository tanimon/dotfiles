# shfmt -ln bash --to-json の構文木から、語の値を読む関数。shell.jq と tool-skip.jq が include する。

# 語の値。展開を含む語は値が決まらないので null
def lit_unquoted: gsub("\\\\\n"; "") | gsub("\\\\(?<c>[\\s\\S])"; "\(.c)");
def lit_dq: gsub("\\\\\n"; "") | gsub("\\\\(?<c>[$`\"\\\\])"; "\(.c)");
def ansi_c: gsub("\\\\n"; "\n") | gsub("\\\\t"; "\t") | gsub("\\\\'"; "'") | gsub("\\\\\\\\"; "\\");
# 二重引用符の中身を外に開いた部品の並び。dq は二重引用符の中にあったか
def flat_parts: [(.Parts // [])[] | if .Type == "DblQuoted" then ((.Parts // [])[] | {p: ., dq: true}) else {p: ., dq: false} end];
def part_value:
    if .p.Type == "Lit" then (.dq as $dq | .p.Value | if $dq then lit_dq else lit_unquoted end)
    elif .p.Type == "SglQuoted" then (.p.Dollar as $ansi | .p.Value // "" | if $ansi then ansi_c else . end)
    else null end;
def word_value:
    if type == "object" and has("Parts") then ([flat_parts[] | part_value] | if any(.[]; . == null) then null else join("") end)
    else null end;
# 語の文字列。値の決まらない展開は 0 に置き換え、周りの文字だけを読めるようにする(sed "${n}q" は 0q)
def word_text: [flat_parts[] | part_value // "0"] | join("");
# 語の末尾の、展開を含まない部分(source "$(dirname "$0")/lib/x.sh" の /lib/x.sh)
def literal_tail:
    [flat_parts[] | part_value] | reverse | (map(. == null) | index(true)) as $k
    | (if $k == null then . else .[:$k] end) | reverse | join("");
# ../ や ./ を外した、パスの末尾の部分
def path_suffix:
    split("/") | (to_entries | map(select(.value == "" or .value == "." or .value == "..") | .key) | max) as $k
    | (if $k == null then . else .[$k + 1:] end) | join("/");

def call_name: (.Args // [])[0] | word_value;
