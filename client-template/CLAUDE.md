# Dynamics 365 F&O client: {{client}}

This folder belongs to one client. Never read, copy or compare code from another folder in `clients`.

- Version: {{version}}
- Packages you may change: {{writable}}
- Read-only packages, usually third-party: {{readOnly}}. Extend them from a writable package instead.
- Source: `src/Metadata`. `PackagesLocalDirectory` is a set of links to it and to the shared Microsoft files. Never delete it recursively.

## Rules

- For any X++ change, use the `xpp-change` skill. It covers the whole loop: change, build, fix, repeat.
- Look names up with the `d365fo` MCP server before you write them. Never guess a table, field, method or label.
- Extend Microsoft code. Never change it.
- Never check in, merge, or run `tf` commands that write to the server. A person does that.

## Commands

Always run them with the Bash tool, one per call, with `powershell -NoProfile -ExecutionPolicy Bypass -File ` before the script. The permission rules of the user match that form.

| Task | Command |
|---|---|
| Build what changed | `{{scripts}}/build.ps1 -Client {{client}} -Changed` |
| Remove MCP leftovers | `{{scripts}}/clean-source.ps1 -Client {{client}}` |
| Preview the latest source | `{{scripts}}/get-latest.ps1 -Client {{client}} -Preview` |
| Get the latest source | `{{scripts}}/get-latest.ps1 -Client {{client}}`, only when the user asks |
| Refresh the MCP index | `{{scripts}}/prepare-mcp.ps1 -Client {{client}}`, after getting the latest source. Ask the user to restart Claude Code first, because the server keeps the index open |
