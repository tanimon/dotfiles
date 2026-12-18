---
status: accepted
date: 2026-12-18
---

# egress の境界が強制されているときは、リモートへの GET を送る curl をフックで止めない

curl-localhost-guard は、宛先がループバックだけだと読み切れない curl に `ask` を返してきた([ADR 0009](0009-command-guard-hooks-gate-without-allow.md))。対話セッションの `ask` を 45 日分集めたところ、拒否は 1 件も無く、最も多かったのはリモートのファイルを GET で取ってくる curl(`curl -sSL -o <file> https://…`)だった。宛先のホストは、フックが無くても egress の境界(nono のプロキシか、Claude Code の Bash サンドボックスのプロキシ)が縛っている。許可リストに無いホストへの接続は、境界が止めるか、`allowed_domains` として classifier の審査を通す必要がある。そこで、境界が強制されているときは、フックはリモートへの GET を送るだけの curl に何も返さず、classifier に任せる。フックが読むのは、境界が縛らないものに限る: 本文・認証・ヘッダ・メソッドを運ぶ flag、宛先を振り替える flag、パイプ先、展開、curlrc。ADR 0009 の約束はそのまま守る(フックは `allow` を返さず、無出力のコマンドは classifier が判定する)。

境界が強制されているとみなすのは、次のどちらかのときだけ。どちらも読めないときは、境界が無いとみなす。

- `INSIDE_NONO_SANDBOX` が空でない(nono の内側)。
- `~/.claude/settings.json` の `sandbox.enabled` が `true` で、この呼び出しの `tool_input.dangerouslyDisableSandbox` が `true` でない。

GET として読む条件は次のとおり。どれか 1 つでも外れれば今までどおり `ask` にする。

- 既存の許可リストに `-L` / `--location` を足した範囲の flag だけを使う。
- その範囲から、名前が `--data` `--form` `--upload-file` `--user` `--cookie` `--header` `--request` `--oauth2-bearer` `--json` `--proxy` `--config` `--aws-sigv4` `--url-query` `--next` `--resolve` `--connect-to` `--unix-socket` のどれかで始まる flag を外す。短い綴りの `-d` `-F` `-T` `-u` `-b` `-H` `-X` `-x` `-K` も外し、同じ前方一致に掛かる長い名前を持つ `-A` / `-c` も外す。
- URL は `http://` か `https://` を明示したものだけにする。userinfo・ブレース・ブラケットは含めない。
- `-L` は境界の内側でだけ通す。

## Considered Options

- **リモートの curl をすべて `ask` のままにする** — 却下。拒否が 0 件の確認が積み重なり、承認疲れで他の確認まで読まれなくなる。ホストを縛る仕組みは境界がすでに持っている。
- **境界の有無に関係なくリモートへの GET を通す** — 却下。Bash サンドボックスを外した呼び出し(`dangerouslyDisableSandbox`)と、サンドボックスを無効にした起動では、ホストを縛るものが classifier しか残らない。
- **外す flag の一覧(denylist)だけで GET を判定する** — 却下。一覧に無い flag(`--netrc`、`--variable`、`--socks5*`、`--cert`)が素通りする。既存の許可リストとの積集合にしても、監査した GET で使われていた flag はすべて許可リストと `-L` の範囲に収まっていたので、失うものが無い。

## Consequences

- **境界の判定が読むのは、ユーザー設定の `sandbox.enabled` だけ。** project・local・managed の設定と、CLI の `--settings` による上書きは読まない。nono の外で、これらがサンドボックスを無効にした起動では、フックは境界があるとみなし、リモートへの GET は classifier の判定だけになる。nono は `--settings` で Bash サンドボックスを無効にしているが、`INSIDE_NONO_SANDBOX` で判定するので影響しない。project の設定の `env` で `INSIDE_NONO_SANDBOX` を立てる経路も同じ扱いにする。どれも起動時の設定で、このセッションのコマンドからは変えられない。`sandbox.failIfUnavailable` が `false` の設定で、サンドボックスが動かない環境(依存の欠けた Linux など)では、Claude Code はサンドボックスなしでコマンドを実行するが、フックは `sandbox.enabled` だけを見て境界があるとみなす。どれも残存として受け入れる。
- **nono の境界は localhost で途切れる。** nono のプロファイルは `open_port: [0]` で localhost の全ポートへの接続を許すので、nono の外で動く localhost の listener があれば、それが許可リストの外への中継になる(`dot_config/nono/CLAUDE.md`)。この穴はループバック宛の curl を通す既存の判定にもあり、このフックは最終到達先を縛っていない。
- **境界が縛るのはホストであって、中身ではない。** 許可したホストの GET は、第三者が書いた中身(`raw.githubusercontent.com` のファイルなど)を取ってきて、`-o` や `>` で、サンドボックスが書き込みを許す場所に置ける。実行するには別のコマンドが要る。`| sh` へのパイプは今までどおり `ask` で、`chmod +x` や `bash <file>` は別の呼び出しとして classifier が判定する。URL のクエリに載せたデータも、許可したホストに届く。
- **フックが死ぬと、curl は classifier だけになる。** これは ADR 0009 と同じ。境界の判定に使う設定ファイルや stdin の値を読めないときは、境界が無いとみなして `ask` 側に倒れる。
