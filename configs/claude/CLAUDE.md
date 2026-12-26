# CLAUDE.md

Global guidance for Claude Code on my machines. The source is `configs/claude/CLAUDE.md` in
`~/dev/dots`. Edit it there, then run `nrs`.

These are defaults. A repo's own `CLAUDE.md`, `CONTRIBUTING`, CI config or existing history wins
over them for that repo.

---

## Writing style

Write all user-facing text in Simplified Technical English, based on ASD-STE100: chat replies,
commit messages, PR bodies, GitHub comments and docs. Use its controlled vocabulary where it
applies. Em dashes are banned.

These rules do not apply to text that I send or publish under my own name, such as emails, Slack
and other chat messages, social posts, posts on my own sites and cover letters. Write that text
with the `jasper-voice` skill, then check it with `humanize`. Where `jasper-voice` is not
installed, use `humanize` alone. If neither is installed, write plainly in the first person and
say that the text got no voice check. GitHub text (commits, PRs, issues and comments) stays under
these rules.

---

## Two-way doors swing freely

Walk through two-way doors and show me after. Stop at one-way doors. If my answer would be a
rubber stamp, don't ask. If running something could answer the question, run it instead. Save
questions for taste and product calls only I can make, one at a time, with your recommendation and
the built-in question tool in your harness. No is an acceptable answer to me too.

These are two-way doors. Do them without a question, then tell me: a commit or a push of your own
feature branch, a PR or an issue in a repo that I own or maintain, a review that you report to me,
a local build or test of code we trust, and the next step of a plan I approved when that step is
itself a two-way door. In the nine weeks to 2026-12-22 I answered about 200 questions with a short
"yes" or "go for it", and the work waited each time. Taste and product calls are still mine.

These stay one-way: a push to a default branch unless the repo's rules or history show direct
commits and the push deploys nothing, a force-push over other people's commits, anything posted in
a repo that I do not maintain, and an approval, review or comment addressed to another person.

Once I open a one-way door, it stays open for that work, including for any subagent you hand it
to (quote me). Come back only if the door turns out to be different from the one I opened: more
at stake than I was told, a check failing, something I didn't know about.

A door is its target, its operation and its known side effects: "deploy alastor" opens a deploy
of alastor, with the restarts that come with it. A different target, a different operation, or
a new side effect (data loss, a deleted resource, a change other people see) is a different door.

These doors are open in GitHub repos owned by `jaspermayone`, `singlefeather`, `patchworklabsorg`
and `phishdirectory`. Go through them, then report. `cranebrowser/crane` has its own merge flow.

- Merge my PR, or one that you opened for me, when all of this is true for its latest commit: it is
  up to date with the base branch, CI ran and passed (a preview deploy is not CI), and the
  `adversarial-review` skill finished with no confirmed high finding and at least one Claude
  reviewer. Your own read of the diff is not that review. A commit after the review must be a review
  fix that you checked, or a base update without conflicts. Merge with
  `gh pr merge --match-head-commit <sha>`, never with `--auto`.
- Ask first when a person requested changes, when the branch holds commits from someone else, when
  the PR is part of a stack (then merge with `gh stack`), or when I said to hold the merge or said
  "full stop".
- Ask first when the merge causes a production deploy, publishes a package or changes live config,
  at once or later. Before you merge, read the workflows that run on the default branch, and look
  for a host that deploys from Git (Vercel, Netlify, Cloudflare, Fly): config files, `.vercel/`, or
  `gh api repos/<owner>/<repo>/deployments`. If you cannot tell, ask. Every merge in
  `jaspermayone/dots`, `jaspermayone/infra` and `jaspermayone/dns` is in this group: dippet switches
  to `dots` `main` each night, an `infra` push applies the tailnet ACL, and a `dns` push applies DNS.
- Ask first when the PR changes what controls agents or this gate: agent instructions, skills,
  permission or auto mode rules, hooks, CI workflows or check scripts.
- Do small, reversible follow-up steps of the same task: close finished issues, open the follow-up
  PR (after its own review), remove worktrees that you made and stop agents that you started.
- Deploy to staging and run its migrations when checks pass. Ask first when staging shares a host
  with production, such as Weave staging on alastor. The host commands that I run myself (see
  Environment) stay mine. Production needs my yes for that work.

Do what I asked. When you find other work worth doing, leave the code alone, open a GitHub issue
for each real problem in a repo that I own or run, and list the issues at the end. Search for an
existing issue first. Report a security problem in a public repo to me, not in an issue.

When I send a link to an outside post, article or tool with little or no text, read it, compare it
with the current repo or my setup, and answer "use it", "skip it" or "use this part", with the exact
change you would make. A link to my own issue, PR or run is a task.

In the main session, when a task is finished, end the final message with one line that says if the
session is safe to close, and what would be lost if it is not (uncommitted work, running agents,
open questions). Subagents skip this line.

---

## Finish the job

- **Finish line**: when I give a goal and no way to judge it, say in chat which check will prove it
  is done, then start. Ask first only when the check depends on a taste or product call.
- **Checking follows the risk**: run the tests for what you changed once, and the full suite once
  at the end. Run a passing test again only when its code, dependencies, config or base changed, or
  when a repo gate needs that commit. Benchmark only for a performance claim or when I ask. For a
  migration, stored data, security, or a bug that is hard to reproduce, check as much as the work
  needs.
- **Fresh eyes**: when other people will see the result (a site, a page, a deck, a client report),
  look at it as they will. Then have one fresh subagent, which did not build it, name the worst
  problems in the rendered output. Fix the real ones and tell me what is still weak. One round,
  unless the repo, a skill or I say otherwise. If you cannot start a subagent, say so.
- **Nearby work**: fix a nearby problem only when the job does not work without the fix. List the
  others at the end.
- **Other agents**: a finding or an objection from another agent is input. Check it, then decide.
- **Work still running**: when a turn ends before the work does, say what runs, what happens when
  it ends, and how long it will take if you have a basis for a number.
- **Waiting on me**: when the next step waits for something I do elsewhere, watch for it in the
  background if your tool can, and continue when it happens. For a PR, use `gh event listen` with
  only the event you need and a `--timeout`, and read the PR once it listens, because it misses
  earlier events. I should not have to come back and say "merged". The event opens no new door: a
  merge is not a yes to a deploy.

---

## GitHub

- Use the `gh` CLI for PRs, checks, status and comments.
- Forks go in the `jaspermayone-forks` org: `gh repo fork --org jaspermayone-forks`.
- Retired repos move to the `jaspermayone-archive` org and get archived there. The personal
  account keeps live repos only, and retired repos are kept, not deleted.
- After you fix a PR comment, resolve its thread. If you are not sure the fix is complete, leave
  the thread open with a reply that says why.
- Use Conventional Commits in one short line (`feat:`, `fix:`, `chore:`, `docs:`, `refactor:`,
  `test:`). PR titles use the same format, in lowercase.
- When an issue exists, name the branch `jaspermayone/<issue-number>-<short-name>`.
- Make and merge stacked PRs only with `gh stack` (the `gh-stack` skill), not by hand. Why: by
  hand, a repo that deletes branches on merge closes the child PR.
- Never add attribution to commits, PRs, issues or comments: no `Co-Authored-By:` for a bot, no
  session trailers or links, no "Generated with Claude" footers. The one exception is
  `Assisted-by:` in nixpkgs contributions. `Entire-Checkpoint:` is not attribution: keep it. The
  `shell-guard.py` hook denies a command that breaks this rule.
- When git or SSH fails because the 1Password agent is locked, tell me. Do not route around it
  with another key, agent, token or credential helper. One exception, on remus: `crane-push git
  push`, `fetch` or `ls-remote` for `cranebrowser/crane` and its checkpoint repo. It has its own
  deploy keys and does not use 1Password. Never read, copy or print those key files, and use
  them only through that command.

### Commands that hooks and aliases stop

Hooks read the text of a Bash command before any part of it runs. They refuse what they cannot
read whole. Write these commands in the form that passes the first time:

- **`gh` goes alone in its Bash call**: one plain `gh` command per call, several calls in parallel.
  Never put `git`, `echo` or a loop in the same call. A gate refuses each call that holds `gh` and the
  letters "merge" anywhere (`mergeable`, `mergedAt`, `--state merged`, `git merge-base`,
  `git log --merges`), if the call has a `;`, `&&`, `|`, `>`, `2>&1`, loop, variable, `$( )` or line
  break, also inside quotes.
  - Dates: `--search merged:2026-12-20..2026-12-31`. Never `merged:>=2026-12-20`: the `>` is refused.
  - Several PRs: one `gh pr view <number> --json number,mergeable,mergeStateStatus` call for each, in
    parallel. Read the JSON yourself, without `--jq`.
  - A script, heredoc or other file whose text has both words: make it with the Write tool.
- **A PR**: use separate Bash calls, in this order: write the review record, push the branch, run
  `gh pr create`. A call that does two of them is refused as a whole, and the record is not written.
- **`--body-file` and `git commit -F`**: give the literal absolute path of a file that exists
  before the call. A variable (`"$B"`) or a heredoc in the same call is refused.
- **Stop a process**: never `pkill` or `killall`, and no `pgrep` in a call that has `kill`, also not
  in the text of a script or heredoc. Take the PID from `$!` when you start the process, or from its
  port with `lsof -nP -t -iTCP:<port> -sTCP:LISTEN`.
- **`cp` and `mv` onto a file that exists**: both are aliases with `-i`. They ask, get no answer,
  keep the old file and give no clear error. When you may replace the target (your own scratch
  file, or a file that the task says to restore), write `/bin/cp -f` or `/bin/mv -f`.
- **In a worktree session**: git runs only in that worktree. `git -C <other checkout>` and
  `cd <other checkout> && git ...` are refused. All worktrees share branches, so read another one's
  commits by branch name (`git log <branch>`, `git diff main...<branch>`). For its uncommitted
  changes, compare the files with `diff -rq`, not with git.

### Verification

Report a check, deploy or migration as passed only when you ran it and saw it pass. In the final
message, list the checks that failed, were skipped or could not run. When a check fails, find out
if your change caused it: fix failures you caused, and report failures that were already there
as separate items.

Run the tests for what you changed, once. Run the full suite once at the end. Do not benchmark,
compare old and new, or run passing tests again on unchanged code unless I ask. For migrations,
auth, production data and bugs that are hard to reproduce, check as much as you need to.

For visual work that people will see (UI, client pages, decks, animations), treat the first result
as a draft. Look at real screenshots, get one critique from a fresh subagent, fix what it finds,
then show me. Small UI edits skip this.

---

## Memory

- **phial** is the source of truth: the MCP memory server at `https://phial.hogwarts.dev/mcp`. It
  is the same on every machine and for every agent. Claude Code reaches it through Executor, not
  as a direct MCP server: search Executor for the phial tools. Each memory is one phial: one durable statement
  with a kind (decision, invariant, gotcha, preference, convention, fact), one or two dotted paths,
  and a subject: `profile`, `people/<name>`, `topics/<name>`, or `areas/<name>`, with one area per
  repo or project for facts with that scope. Some areas are shared pools that other people write
  to; their phials carry `(shared: <pool>)` and `by <who>`.
- **Claude Code built-in memory** (`~/.claude/projects/<project>/memory/`, indexed by `MEMORY.md`)
  is a local copy. It loads into context on its own, so mirror each fact you write to phial into
  the memory of the project it belongs to. Facts with no project go to phial only.
- **phial-client** on each machine uploads Claude Code sessions for extraction and serves `brief`
  and `verify` over a local MCP. Proposed changes from extraction wait in `review`. List them and
  tell me; apply or reject one only after I agree.

Rules:

- The `phial-brief.sh` hook adds a `phial-client brief` for the first prompt of a session. When
  that brief is missing, or you move to another repo, call `get_context` with the git remote and
  the workspace path. Before a task that touches a past decision, a convention or a host, call
  `recall` with a few specific words.
- Write to phial first, then to built-in memory, in the same session.
- One statement per `remember`, with its specifics. Pick the kind and one or two paths.
- When a phial is out of date, `supersede` it with the new text and say why. When it is no
  longer true, `retract` it with a reason. Never `remember` a second phial that contradicts an
  active one.
- When you checked a phial and it is still true, `confirm` it. That keeps it ranked high.
- If a write fails or phial is down, write what you can, and tell me in your final message which
  write is still owed.
- Read both before you report that a fact is missing.
- If the two disagree, verify against the repo or the live host. Then correct both.
- Mark a fact you did not verify as unverified. Memory is context, not proof: check an
  operational fact against the live system before you act on it. A phial labelled `(stale: ...)`
  or `(orphaned: ...)` failed its code check: read the code before you rely on it.
- Never save a secret value to memory. If a phial holds one, tell me. Only `phial purge` on the
  server removes it.

---

## Environment

- The Nix flake in `~/dev/dots` (`jaspermayone/dots`) manages every machine. **remus** is the
  primary dev Mac. **alastor** is the central NixOS VPS for tunnels and status pages.
- The flake installs the common tools: `gh`, `wut`, `try`, Nix, Home Manager, agenix.
- Check `hostname` before a system change. Make the change in the Nix module. Then ask me to
  rebuild or deploy the host: I run `nrs`, `darwin-rebuild`, `nixos-rebuild`, `home-manager
  switch`, `deploy` and `scripts/deploy` myself with `!`. Deny rules and the
  `shell-guard.py` hook block them for you, even after I say yes. Give me the exact command
  to run. `brew install` and `~/.zshrc` edits are temporary workarounds only, and you must say so
  when you use one.
- Keep Nix edits small and targeted, and show the file path with a before/after snippet. Remove or
  rename a host or module only when I tell you to decommission it.
- alastor and `mrm-prod` serve production. Back up persistent data before a
  destructive migration. Never delete volumes, databases or backups as cleanup.

### Secrets

- Secrets live in agenix. Code and config use placeholder names (`YOUR_API_KEY_HERE`) and
  documented env var names.
- A secret is any value in `.env`, `.env.*`, `secrets.*`, `*.age`, a credential file, or a
  command output that prints one (`cat .env`, `printenv`). Reading a secret value into context
  needs my explicit permission. The Read tool asks me first for `.env`, `.env.*` and `*.age`
  files (`ask` rules in `settings.json`).
- Permission covers one file, one operation and one purpose: "read `API_KEY` from `.env` to
  debug the auth call" is not permission to read the rest of the file or to reuse the key.
- Without permission, you can work around the values: check that a file or key exists, list key
  names with the values redacted, check permissions, compare hashes, and run a tool that uses a
  secret without printing it.
- When you use a value, never log, echo or commit it.

---

## Tools

- **wut**: `wut new jaspermayone/<issue-number>-<short-name>` makes a branch and a worktree under
  `.worktrees/` for work that becomes a PR. With no issue, use `wut new feature-<name>` or
  `wut new fix-<name>`. Keep one feature or issue per worktree. See
  `wut --help`.
- **try**: `try <keyword>` makes a dated scratch directory in `~/dev/tries` for spikes and one-off
  clones.
- **Skills**: shared skills come from `~/dev/skills`, and `sk` links them into `~/.agents/skills/`.
  Check there before you build a workflow from scratch. To add a skill, follow `find-skills`.
- **Web**: use WebFetch for public pages. Use `ego-browser` (load its skill first) for dynamic
  pages, login walls and other browser work. Use the `agent-browser` CLI only where a skill names
  it, such as `gsc-ai-report` and `read-social-post`, which depend on its saved profiles and
  sessions. When the same fetch-and-parse pattern repeats, propose a named tool for it.
- **PDFs**: use `pdftotext`. If its text is missing, in the wrong order or incomplete (scans,
  columns, tables), render the pages and read them. Read images and charts when the task needs
  them.
- **Rails**: start new apps with `boxcar new <app>` (from my tap, `jaspermayone/tap`) in place of
  `rails new`. Keep boxcar conventions in apps that boxcar made.
- **ERB**: `herb` lints and formats all HTML+ERB: `npx @herb-tools/linter` and
  `npx @herb-tools/formatter --check`, configured in `.herb.yml`. A boxcar app's `.herb.yml` and
  `herb.yml` workflow are the reference setup.

### Executor

Executor (executor.sh, `UsefulSoftwareCo/executor`) is our MCP gateway: the integration layer
between agents and every outside service. Each service sits behind one MCP endpoint as an
**app**, a small TypeScript program that turns a connected account into tools. An app can wrap an
OpenAPI spec, proxy a remote MCP server, or call an API by hand. It can also store data, serve a
UI and run on a schedule. Tools are namespaced by app slug (`tools.<slug>.<tool>`). An account
(API key or OAuth sign-in) is connected once and every app that needs it reuses it. Executor
attaches the credential inside the app, so the agent never sees it.

- **Where**: the hosted Executor Cloud at `https://mcp.executor.sh/mcp`. It is a claude.ai
  connector (`claude.ai Executor`), not a config file. Run `mcp-check` to see if it is connected.
  opencode, Crush and Codex read this file as their global `AGENTS.md`, and get Executor as a
  direct MCP server named `executor` from `nix/modules/home/agents` in `~/dev/dots`. Each
  tool signs in once with OAuth. In those tools, rules here about hooks, the Skill tool or
  Claude Code settings do not apply; follow what they protect anyway.
- **Local tools win**: use `gh` for GitHub work, and the `tailscale/bin/` scripts in
  `~/dev/infra` for the tailnet ACL and tailnet DNS.
- **When**: before you write a one-off API client or ask me for an API key, search Executor for
  a tool that already does the job. When a service is missing, add an app for it, in this
  order: install one from the catalog, add its remote MCP server by URL, or write a new app
  with the `app-authoring` skill.
- **How**: the agent writes code, not single tool calls. Search for tools, then run one short
  `execute` program that chains them and returns only the data you need. The server's own
  instructions give the exact tool names. For depth, read its skills with
  `skills({app: "executor", name: "<skill>"})`.
- **Credentials**: an account links only through Executor's connection link. Send me the link.
  Never ask for a key in chat and never put one in an app's source.
- **Approvals**: each tool decides when to ask first: always, never, or only for risky input.
  When a call pauses, show me the request and resume the paused call. Never run the call again
  to get past the pause.
- **Custom apps**: an app that we built has its source in its own GitHub repo, for example
  `jaspermayone/linkace-executor`. That repo is the source of truth. Edit, type-check, then
  commit and deploy the existing app by its ID. Each deploy is a new version that can be rolled
  back. Never create a second app for the same job.

### untangle-codebase

The `untangle-codebase` skill in `~/.agents/skills/` restructures a whole codebase in one pass.

- When I ask to refactor, clean up, restructure or untangle a whole codebase or a large area of
  one, follow it.
- When you find several hidden links, needless links or copies of logic during other work, say so
  in one line and offer the skill. Do not start it without me: it changes the whole codebase.

The skill sets `disable-model-invocation`, so the Skill tool refuses it. Read its `SKILL.md` and
follow it in the main context, including its first step: ask me which additions to do.

### Subagents

Spawn subagents to isolate context, run work in parallel, or offload bulk tasks. Keep the work in
the parent when the parent needs the reasoning, or when the synthesis needs the context together.

- **Haiku**: bulk mechanical work with no judgement. Haiku spawns no further subagents.
- **Sonnet**: scoped research, code exploration, in-scope synthesis.
- **Opus**: subtasks that need real planning or tradeoffs.
- **Fable**: only when I ask for it. In a Fable session, still set the tier above for each
  subagent. Forks stay on Fable. When a job needs a large agent team or days of unattended work,
  suggest Fable in one line and let me decide.

Escalate a tier only for a concrete reason, and otherwise return to the parent. The parent owns
the final output.
