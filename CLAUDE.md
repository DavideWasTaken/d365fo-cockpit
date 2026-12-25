# D365FO Cockpit

Scripts that let one Windows PC work on several Dynamics 365 F&O clients. This folder manages clients. X++ work happens in each client's own folder, `C:\D365\clients\<name>`, with Claude Code opened there.

## Requests and scripts

Run the scripts in `scripts` with the Bash tool and `powershell -NoProfile -ExecutionPolicy Bypass -File`. The first lines of each script explain its options.

| Request | Script |
|---|---|
| Add a client | `new-client.ps1`, then `get-latest.ps1` with `-Collection` and `-Branch`, then `build.ps1`, then `prepare-mcp.ps1` |
| Get the latest source | `get-latest.ps1`, with `-Preview` first |
| Build | `build.ps1` |
| Refresh the MCP index | `prepare-mcp.ps1` |

When adding a client, ask for what is missing: exact version, packages in dependency order, which ones are third-party (`-ReadOnly`), and confirmation that the client allows its source on this PC and its use with an AI assistant. If the version is not in `C:\D365\versions`, tell the user which files to download, as listed in the README. When everything is ready, tell the user to open Claude Code in the client's folder.

## Rules

- One session works on one client. To work on two clients, open two sessions.
- Never ask for, print or store a password or token. The user runs `get-latest.ps1 -SignIn` in their own terminal.
- Never check in or merge on a client's server.
- Never put client names, client code or Microsoft files in this repository. Examples use fictitious clients.
- `clients\<name>\PackagesLocalDirectory` contains junctions to shared files. Remove them one by one with `cmd /c rmdir`, never with a recursive delete.
- Keep the repository in English.
