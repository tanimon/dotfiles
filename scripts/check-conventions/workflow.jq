# check-conventions.sh の GitHub Actions の規約を、workflow.yq が取り出した事実で判定する。
# 入力: YAML 1 本の事実(入力ファイルの名前 <n>.json の n が、$meta の n 番目のファイルを指す)。
# $meta: NUL 区切りの「パス, 種類(workflow か action)」の並び。
# 出力: 違反 1 件につき `<file>:<line>: [<規約>] <壊れ方> — <代わりに書くもの>` の 1 行。
# 行ではなく YAML の構造で見るのは、コメントアウトした行・flow 形式・引用符付きのキー・別の job・
# inputs の中の同じ名前のキーを、GitHub Actions が読むとおりに区別するため

def msg($path; $line; $rule; $text): "\($path):\($line): [\($rule)] \($text)";
def action_name: (.uses // "") | tostring | sub("@.*$"; "");
def jobs: .jobs[]? | select(has("name"));
def steps: (jobs | .steps[]?), .steps[]? | select(has("line"));

# --- scheduled-workflow-alert
# 定期実行の workflow は、失敗しても誰も見ていない。失敗を issue にする step が無いと黙って壊れ続ける。
# job ごとに見る: 通知の step は同じ job の失敗しか拾わず、step の既定の if は success() なので if: failure() が要る。
# issue を作れるかは、その job の実効の permissions(job に無ければ workflow のもの)で決まる
def check_scheduled_workflow_alert($path; $doc):
    $doc | jobs | . as $job
    | any(.steps[]? | select(has("line"));
        action_name == "./.github/actions/harness-issue-alert" and ((.if // "") | tostring | contains("failure()"))) as $alert
    | (if $job.permissions == null then $doc.permissions else $job.permissions end) as $perm
    | (if $alert then empty
       else msg($path; $job.line; "scheduled-workflow-alert"; "定期実行の失敗を知らせる step が無い(job \($job.name)) — job の最後の step に if: failure() で ./.github/actions/harness-issue-alert を呼ぶ")
       end),
      (if $perm == "write-all" or (($perm | type) == "object" and $perm.issues == "write") then empty
       else msg($path; $job.line; "scheduled-workflow-alert"; "issues: write が無い(job \($job.name) の失敗を issue にできない) — job か workflow の permissions に issues: write を足す")
       end);

# --- node-pnpm-version-pin
# node と pnpm の版は .node-version と package.json の packageManager が正本。CI に直接書くと手元とずれる。
# node-version-file の無い actions/setup-node は runner の既定の node を使い、やはり手元とずれる
def check_node_pnpm_version_pin($path; $doc):
    $doc | steps
    | if action_name == "actions/setup-node" then
        ([.with[]? | select(.key == "node-version")] | first) as $pin
        | if $pin != null then
            msg($path; $pin.line; "node-pnpm-version-pin"; "node の版を CI に書いている — node-version-file: '.node-version' にする")
          elif any(.with[]?; .key == "node-version-file") then empty
          else msg($path; .uses_line; "node-pnpm-version-pin"; "actions/setup-node に node-version-file が無い(runner の既定の node になる) — node-version-file: '.node-version' を書く")
          end
      elif action_name == "pnpm/action-setup" then
        .with[]? | select(.key == "version")
        | msg($path; .line; "node-pnpm-version-pin"; "pnpm の版を CI に書いている — version を消し、package.json の packageManager から読ませる")
      else empty end;

($meta | split("\u0000")) as $m
| inputs as $doc
| (input_filename | capture("(?<n>[0-9]+)\\.json$").n | tonumber) as $n
| $m[2 * $n] as $path
| (if $m[2 * $n + 1] == "workflow" and $doc.schedule == true then check_scheduled_workflow_alert($path; $doc) else empty end),
  check_node_pnpm_version_pin($path; $doc)
