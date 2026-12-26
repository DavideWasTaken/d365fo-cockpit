# D365FO Cockpit

A plugin for Claude Code and Codex, and a set of scripts that let one Windows PC work on several Dynamics 365 F&O clients.

- To set up a PC, a Dynamics version or a client, follow [skills/d365-setup/SKILL.md](skills/d365-setup/SKILL.md).
- To change X++ code of a client, follow [skills/xpp-change/SKILL.md](skills/xpp-change/SKILL.md).
- To move changes between branches, follow [skills/merge-branches/SKILL.md](skills/merge-branches/SKILL.md).

All three use the `dynamics-365` MCP server, which comes with the plugin. Another agent can register `C:\D365\tools\node24\node.exe <this folder>\mcp\server.mjs` as a stdio server, one process for each conversation, but then nothing checks its direct file edits.

## Working on this repository

| Folder | Content |
|---|---|
| `mcp` | `server.mjs` has the tools, `jobs.mjs` runs the scripts, `run.ps1` passes the values to them, `node.cmd` starts Node.js for Codex |
| `scripts` | One PowerShell script per operation. The first lines explain its options, and each one also works by hand |
| `hooks`, `skills` | Shared by both agents. Only the list of hooks is separate: `hooks.json` for Claude Code, `codex-hooks.json` for Codex |
| `.claude-plugin`, `.codex-plugin` | What each agent reads to load the plugin. Codex also uses the marketplace file of Claude Code |
| `examples` | Fictitious clients |

- Try a change with `claude --plugin-dir <this folder>`, and check it with `claude plugin validate .` For Codex: `codex plugin marketplace add <this folder>`, then `codex plugin add d365fo-cockpit@d365fo-cockpit`
- Never put client names, client code, Microsoft files or personal identifiers in this repository. Examples use fictitious clients.
- Never ask for, print or store a password or token. `sign-in.ps1` opens Microsoft's own sign-in window, and Windows keeps the result.
- `clients\<name>\PackagesLocalDirectory` and `run\packages` contain junctions to shared files. Remove them one by one with `cmd /c rmdir`, never with a recursive delete.
- Keep the repository in English.
