#!/usr/bin/env bash
# レビューガイドの材料(bundle)を 1 つのディレクトリに集める。分析はしない。
#
# 使い方(対象リポジトリの作業ツリーの中で実行する):
#   collect.sh <PR 番号か URL> [<出力ディレクトリ>]
#   collect.sh --base <rev> --head <rev> [<出力ディレクトリ>]   # gh を使わず手元の範囲を集める
#
# 出力(既定は ~/.cache/pr-review-guide/<repo>-<PR 番号か head の短い SHA>/):
#   meta.json     repo・PR 番号・URL・題・本文・base(merge-base)・head・visibility・web(リポジトリのページの URL。
#                 ファイルへのリンクの起点。GitHub と分からない remote では空)
#   diff.patch    base...head の差分(-U3、外部 diff なし)
#   files.tsv     変更ファイルごとの追加行数・削除行数・パス(git diff --numstat)
#   commits.txt   base..head のコミット(短い SHA と題)
#   hotspots.tsv  変更ファイルごとの、base の時点から遡って 180 日のコミット数と fix/revert のコミット数・パス
#   cochange.tsv  足したファイル(.md を除く)ごとに、同じディレクトリの既存ファイルを 2 つ以上名指しして
#                 いるのに、足したファイルは名指ししていない head のファイル(一覧・設定・許可リストへの
#                 載せ忘れの候補)。足したファイル・名指しした兄弟の数・候補のパス。足したファイルごとに上位 5 件
#
# ホットスポットは base の時点で数える。今日から数えると、この PR の後に入った修正が数に混ざる。
set -euo pipefail

die() {
    printf 'collect.sh: %s\n' "$1" >&2
    exit 2
}

pr=
base_rev=
head_rev=
out=
while [[ $# -gt 0 ]]; do
    case $1 in
    --base)
        [[ $# -ge 2 ]] || die '--base には rev を渡す'
        base_rev=$2
        shift 2
        ;;
    --head)
        [[ $# -ge 2 ]] || die '--head には rev を渡す'
        head_rev=$2
        shift 2
        ;;
    -*) die "知らないオプション: $1" ;;
    *)
        if [[ -z "$pr" && -z "$base_rev" ]]; then
            pr=$1
        elif [[ -z "$out" ]]; then
            out=$1
        else
            die "引数が多い: $1"
        fi
        shift
        ;;
    esac
done
if [[ -n "$base_rev" || -n "$head_rev" ]]; then
    [[ -n "$base_rev" && -n "$head_rev" ]] || die '--base と --head は両方渡す'
    # --base の後に来た位置引数は出力ディレクトリ
    if [[ -n "$pr" ]]; then
        [[ -z "$out" ]] || die "引数が多い: $pr"
        out=$pr
        pr=
    fi
elif [[ -z "$pr" ]]; then
    die '使い方: collect.sh <PR 番号か URL> [<出力ディレクトリ>] / collect.sh --base <rev> --head <rev> [<出力ディレクトリ>]'
fi

git rev-parse --git-dir >/dev/null 2>&1 || die 'git リポジトリの中で実行する'

number=null url='' title='' body='' visibility=unknown repo='' web=''
if [[ -n "$pr" ]]; then
    view=$(gh pr view "$pr" --json number,url,title,body,baseRefOid,headRefOid) || die "gh pr view $pr に失敗した"
    number=$(jq -r .number <<<"$view")
    url=$(jq -r .url <<<"$view")
    title=$(jq -r .title <<<"$view")
    body=$(jq -r .body <<<"$view")
    base_rev=$(jq -r .baseRefOid <<<"$view")
    head_rev=$(jq -r .headRefOid <<<"$view")
    repo=$(sed -E 's#^https://[^/]+/([^/]+/[^/]+)/pull/.*#\1#' <<<"$url")
    web=${url%/pull/*}
    # fork の PR や手元に無い base も読めるように、PR の head と base を取ってくる
    git cat-file -e "$head_rev^{commit}" 2>/dev/null ||
        git fetch --quiet origin "refs/pull/$number/head" || die "PR #$number の head を fetch できない"
    git cat-file -e "$base_rev^{commit}" 2>/dev/null ||
        git fetch --quiet origin "$base_rev" || die "base $base_rev を fetch できない"
    visibility=$(gh repo view "$repo" --json visibility -q .visibility 2>/dev/null) || visibility=unknown
else
    remote=$(git remote get-url origin 2>/dev/null) || remote=
    repo=$(sed -E 's#^(git@[^:]+:|https://[^/]+/)##; s#\.git$##' <<<"$remote")
    case $remote in git@github.com:* | https://github.com/*) web="https://github.com/$repo" ;; esac
fi

head=$(git rev-parse --verify "$head_rev^{commit}") || die "head を解決できない: $head_rev"
base=$(git merge-base "$base_rev" "$head") || die "base と head の merge-base が無い: $base_rev"

if [[ -z "$out" ]]; then
    slug=${repo//\//-}
    [[ -n "$slug" ]] || slug=local
    if [[ "$number" != null ]]; then
        out="$HOME/.cache/pr-review-guide/$slug-$number"
    else
        out="$HOME/.cache/pr-review-guide/$slug-${head:0:7}"
    fi
fi
mkdir -p "$out"

# 既定の core.quotePath は日本語などのパスを "\346..." の形で出し、guide.json に書くパスや、cochange の照合に使う
# 兄弟の名前と一致しなくなる。パスを出す git コマンドにはどれも core.quotePath=false を付ける
git -c core.quotePath=false diff --no-ext-diff --no-color -U3 "$base" "$head" >"$out/diff.patch"
git -c core.quotePath=false diff --no-ext-diff --numstat "$base" "$head" >"$out/files.tsv"
git log --no-color --format='%h %s' "$base..$head" >"$out/commits.txt"

since=$(($(git log -1 --format=%ct "$base") - 180 * 86400))
: >"$out/hotspots.tsv"
while IFS=$'\t' read -r _ _ file; do
    # 改名は "d/{a => b}/f" か "a => b" の形で来る。履歴は base にある旧パスで数え、行には guide.json の files と
    # 同じ新しいパスを書く。"d/{a => }/f" は "d//f" になるので "/" を 1 つに詰める
    old=$file
    case $file in *' => '*)
        old=$(sed -E 's#\{([^}]*) => ([^}]*)\}#\1#; s# => .*##; s#//+#/#g' <<<"$file")
        file=$(sed -E 's#\{([^}]*) => ([^}]*)\}#\2#; s#.* => ##; s#//+#/#g' <<<"$file")
        ;;
    esac
    subjects=$(git log --no-color --format=%s --since="@$since" "$base" -- "$old")
    commits=0 fixes=0
    if [[ -n "$subjects" ]]; then
        commits=$(wc -l <<<"$subjects" | tr -d ' ')
        fixes=$(grep -ciE '^(fix|revert)' <<<"$subjects" || true)
    fi
    printf '%s\t%s\t%s\n' "$commits" "$fixes" "$file" >>"$out/hotspots.tsv"
done <"$out/files.tsv"

: >"$out/cochange.tsv"
while IFS= read -r added; do
    case $added in *.md) continue ;; esac
    dir=$(dirname "$added")
    [[ "$dir" != . ]] || dir=''
    siblings=$(git -c core.quotePath=false ls-tree --name-only "$base" -- "${dir:+$dir/}") || continue
    [[ -n "$siblings" ]] || continue
    # 全兄弟を 1 回の grep で探し、「パス:一致した兄弟」の組の重複を除いてパスごとに数える。兄弟ごとに grep すると、
    # 360 ファイルのディレクトリで足したファイル 1 件あたり約 28 秒かかる(1 回にまとめると約 5 秒)
    hits=$(git -c core.quotePath=false grep -o -F -f <(printf '%s\n' "$siblings") "$head" -- 2>/dev/null || true)
    naming_added=$(git -c core.quotePath=false grep -l -F -e "$added" "$head" -- 2>/dev/null || true)
    awk -v prefix="$head:" 'index($0, prefix) == 1 {
            line = substr($0, length(prefix) + 1); n = split(line, f, ":"); m = f[n]
            if (n >= 2) print substr(line, 1, length(line) - length(m) - 1) "\t" m
        }' <<<"$hits" |
        LC_ALL=C sort -u | cut -f1 | uniq -c | LC_ALL=C sort -k1,1nr -k2,2 |
        while read -r count path; do
            [[ "$count" -ge 2 ]] || break
            grep -qxF "$head:$path" <<<"$naming_added" && continue
            printf '%s\t%s\t%s\n' "$added" "$count" "$path"
        done | head -n 5 >>"$out/cochange.tsv" || true
done < <(git -c core.quotePath=false diff --no-ext-diff --name-only --diff-filter=A "$base" "$head")

jq -n --arg repo "$repo" --argjson number "$number" --arg url "$url" --arg title "$title" --arg body "$body" \
    --arg base "$base" --arg head "$head" --arg visibility "$visibility" --arg web "$web" \
    '{repo: $repo, number: $number, url: $url, title: $title, body: $body, base: $base, head: $head, visibility: $visibility, web: $web}' \
    >"$out/meta.json"

printf '%s\n' "$out"
