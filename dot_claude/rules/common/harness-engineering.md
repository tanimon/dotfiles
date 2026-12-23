---
date: 2026-03-28
trigger: "Agent made a repeatable mistake without creating a preventive rule"
---

# Harness Engineering

## Core Principle

CLAUDE.md とルールは**エージェントの振る舞いのバグトラッカー**として扱う。繰り返してはいけない失敗を見つけたら記録する。今作業中のリポに閉じた学びなら理由を添えてその修正と同じ PR に載せる。セッション横断の学びや別リポ向けの学びは `/harness-reflect` で queue に入れ、`/harness-review` が選別する。このリポジトリへの反映は review の PR で行い、別リポ向けは handoff としてそのリポに引き渡す。どちらの経路でも人間の PR レビューを通す。

## Failure-to-Rule Pipeline

When an agent produces a bad outcome:
1. Identify the root cause (wrong assumption, missing context, bad pattern)
2. Determine scope: 今のリポに閉じるか、セッション・リポを横断するか。記録先と経路は上の Core Principle に従う
3. Write a concise, actionable rule that prevents recurrence
4. Include the "why" — rules without rationale get ignored or misapplied

## Rule Writing Guidelines

Good rules are:
- **Specific**: "Use `fmt.Errorf` with `%w` for error wrapping" not "Handle errors properly"
- **Actionable**: Tell the agent what TO DO, not just what to avoid
- **Contextual**: Include when the rule applies and when it doesn't
- **Grounded**: Reference existing code patterns or files when possible

Bad rules:
- Vague platitudes ("write clean code")
- Duplicates of what the codebase already shows
- Rules that conflict with other rules without priority guidance

## Harness Maintenance

- Review rules periodically — remove rules that models no longer need
- Test rules by observing agent behavior — if a rule isn't changing behavior, rewrite or remove it
- Keep CLAUDE.md focused on project-specific pitfalls, not general coding advice
- Use `~/.claude/rules/` for cross-project patterns, `.claude/rules/` for project-specific ones

## Anti-Patterns

- Adding rules without verifying the agent actually reads and follows them
- Writing rules so long the agent deprioritizes them in context
- Duplicating rules across CLAUDE.md and `~/.claude/rules/` — pick one location
- Adding defensive rules for problems that only happened once in unusual circumstances
