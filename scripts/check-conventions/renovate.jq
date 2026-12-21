# check-conventions.sh の renovate-adjacency の判定。1 回の呼び出しで chezmoi の external のファイル 1 本を見る(-n)。
# $path: external のファイルのパス。$text: その原文。$renovate[0]: renovate.json。
# $data[0]: 原文を yq で JSON にしたもの(テンプレートで読めないときは null)。
# 出力: 違反 1 件につき `<file>:<line>: [renovate-adjacency] <壊れ方> — <代わりに書くもの>` の 1 行。
#
# Renovate は external のファイルを構造ではなく原文で読み、regex manager の matchStrings が当たった範囲の url だけを
# 更新する。url と `# renovate:` のコメントの隣接が崩れたり、Renovate が読まない場所や書き方で url を書いたりすると、
# 黙って更新されなくなる。regex は renovate.json から読み、ここに写さない。
# url は TOML として読んで(インラインテーブル・引用符付きのキー・urls も)、原文の出現ごとに matchStrings の範囲の内側かを見る。
# 値の有無だけで見ると、同じ url の 2 つ目のエントリの隣接が崩れても通ってしまう

def msg($line; $text): "\($path):\($line): [renovate-adjacency] \($text)";

# managerFilePatterns の 1 つ。/…/ は正規表現(フラグは i だけを読む)、それ以外は glob(**/ は 0 個以上のディレクトリ)
def glob_regex:
    gsub("(?<c>[.+^${}()|\\[\\]\\\\])"; "\\\(.c)")
    | gsub("\\*\\*/"; "\u0001") | gsub("\\*\\*"; "\u0002") | gsub("\\*"; "[^/]*") | gsub("\\?"; "[^/]")
    | gsub("\u0001"; "(?:.*/)?") | gsub("\u0002"; ".*")
    | "^" + . + "$";
def pattern_matches($p):
    if test("^/.*/[a-z]*$") then
        capture("^/(?<re>.*)/(?<flags>[a-z]*)$") as $c
        | if ($c.flags | contains("i")) then ($p | test($c.re; "i")) else ($p | test($c.re)) end
    else glob_regex as $re | ($p | test($re)) end;

# 原文の中の $s の出現の位置(文字単位)
def occurrences($s):
    ($s | length) as $n
    | split($s) | .[:-1]
    | reduce .[] as $chunk ({at: 0, found: []}; .found += [.at + ($chunk | length)] | .at += ($chunk | length) + $n)
    | .found[];
def line_of($offset): $text[:$offset] | split("\n") | length;

[($renovate[0].customManagers // [])[]
    | select(.customType == "regex" and any(.managerFilePatterns[]?; pattern_matches($path)))] as $managers
| if ($managers | length) == 0 then
    msg(1; "Renovate が読まない(renovate.json の regex manager の managerFilePatterns に当たらない)ので url が更新されない — url はリポジトリの .chezmoiexternal.toml に書く")
  elif $data[0] == null then
    msg(1; "テンプレートの external は url を検査できない — テンプレートにしない .chezmoiexternal.toml に書く")
  else
    [$managers[].matchStrings[]? as $re | $text | match($re; "g") | [.offset, .offset + .length]] as $ranges
    | [$data[0] | .. | objects | select(has("url") or has("urls"))
        | (.url | strings), (.urls | arrays | .[] | strings) | select(. != "")]
    | group_by(.)[]
    | .[0] as $url
    | length as $entries
    | [$text | occurrences($url)] as $offsets
    | [$offsets[] | . as $o | select(any($ranges[]; .[0] <= $o and $o + ($url | length) <= .[1]))] as $covered
    | [$offsets[] | . as $o | select(any($covered[]; . == $o) | not)] as $uncovered
    | ($entries - ($covered | length)) as $missing
    | select($missing > 0)
    | ([$uncovered[:$missing][] | line_of(.)] | if length < $missing then . + [range(length; $missing) | 1] else . end)[]
    | msg(.; "url が renovate.json の matchStrings に当たらない(Renovate が更新しなくなる) — url を https://github.com/<owner>/<repo>/archive/<40 桁の SHA>.tar.gz にし、直後の行に # renovate: branch=<branch> を置く")
  end
