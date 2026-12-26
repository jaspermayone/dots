// opencode 1 plugin: run the same Bash PreToolUse hooks as Crush and Codex.
//
// In opencode 1 an approval saved with "Always" comes after the config rules,
// and the last rule wins. "Always" on `git checkout main` saves
// `git checkout *`, and then `git checkout .` runs with no prompt. A hook that
// throws stops the call no matter what the rules say.
//
// @hooks@ is the JSON list of { command, timeout } from default.nix.
import { spawnSync } from "node:child_process"

const hooks = @hooks@

export const InfraGuard = async ({ directory }) => ({
  "tool.execute.before": async (input, output) => {
    if (input.tool !== "bash") return
    const payload = JSON.stringify({
      hook_event_name: "PreToolUse",
      tool_name: "Bash",
      tool_input: { command: output.args.command },
      cwd: output.args.workdir ?? directory,
    })
    for (const { command, timeout } of hooks) {
      const run = spawnSync("sh", ["-c", command], {
        input: payload,
        encoding: "utf8",
        timeout: timeout * 1000,
      })
      // Exit 2 is a deny, as in Claude Code. Any other failure lets the call
      // through, and the permission rules still apply.
      if (run.status === 2) throw new Error(run.stderr || "Blocked by a hook")
      let decision
      try {
        decision = JSON.parse(run.stdout).hookSpecificOutput
      } catch {
        continue
      }
      if (decision?.permissionDecision === "deny") {
        throw new Error(decision.permissionDecisionReason)
      }
    }
  },
})
