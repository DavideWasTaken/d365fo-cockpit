# D365FO Cockpit

Scripts that let one Windows PC work on several Dynamics 365 F&O clients. This folder manages clients. X++ work happens in each client's own folder, `C:\D365\clients\<name>`, with Claude Code opened there.

## A change for a client

When the user asks for X++ work and names a client, for example "I need a credit limit check for Contoso":

1. Match the name with a folder in `C:\D365\clients`. If it is missing or unclear, ask.
2. Run `open-client.ps1 -Client <name> -Request "<the request, in the user's words>"`. It opens a new window in that client's folder, with its own MCP server, and the work starts there.
3. Tell the user to go on in that window. Do not read or change the client's source from here: this session has no MCP server, and it could mix two clients.

If the script says the client is not ready, run `check-setup.ps1`, tell the user what is missing, and fix it with the commands it prints.

## Set up a PC

Run `check-setup.ps1`, fix one missing item, run it again. Before each installation say what it is, its source and its license, and wait for a yes. Say it before Windows asks for administrator rights.

| Missing | How to fix it |
|---|---|
| Git, Claude Code, Python, .NET SDK, MSBuild | `winget install --exact --id` with `Git.Git`, `Anthropic.ClaudeCode`, `Python.Python.3.13`, `Microsoft.DotNet.SDK.8`, `Microsoft.VisualStudio.2022.BuildTools`. Open a new terminal afterwards. MSBuild comes with the MSBuild Tools workload |
| TF.exe | Only for real clients: Visual Studio Team Explorer 2022, `https://aka.ms/vs/17/release/vs_TeamExplorer.exe` |
| Node.js and MCP server | `install-tools.ps1` |
| SQL Server and ODBC driver, test runner setting | `install-sql.ps1 -AcceptLicenses`, only after the user has read and accepted the licenses |
| A Dynamics version | The user downloads the files listed in [docs/setup.md](docs/setup.md), step 2, from LCS. Then `add-version.ps1` with that folder |
| IIS Express, sign-in settings | Only if the user wants Dynamics in the browser: IIS Express 10 from the [Microsoft Download Center](https://www.microsoft.com/en-us/download/details.aspx?id=48264), then the section "Dynamics in the browser" of [docs/setup.md](docs/setup.md). The items of that group are optional |

Then create DemoA as in step 3 of [docs/setup.md](docs/setup.md). The setup is proven when `prepare-client.ps1` reports all its tests as passed.

`add-version.ps1` and the first `prepare-client.ps1` of a client take several minutes: run them in the background and tell the user. If a step fails, show the error and its cause. Never work around a license check, a sign-in or a security setting.

## Requests and scripts

Run the scripts in `scripts` with the Bash tool and `powershell -NoProfile -ExecutionPolicy Bypass -File`. The first lines of each script explain its options.

| Request | Script |
|---|---|
| Work on a client | `open-client.ps1`, see above |
| What is missing on this PC | `check-setup.ps1` |
| Set up a new PC | See above |
| Open Dynamics in the browser | `start-dynamics.ps1`, and again after a build. `-Stop` closes it |
| Add a Dynamics version | `add-version.ps1`, with the folder of the files the user downloaded from LCS |
| Add a client | `new-client.ps1`, then `get-latest.ps1` with `-Collection` and `-Branch`, then `prepare-client.ps1` |
| Get the latest source | `get-latest.ps1`, with `-Preview` first, then `prepare-client.ps1` |

When adding a client, ask for what is missing: exact version, packages in dependency order, which ones are third-party (`-ReadOnly`), and confirmation that the client allows its source on this PC and its use with an AI assistant. If the version is not in `C:\D365\versions`, tell the user which files to download, as listed in [docs/setup.md](docs/setup.md). When everything is ready, tell the user to open Claude Code in the client's folder.

## Rules

- One session works on one client. To work on two clients, open two sessions.
- Never ask for, print or store a password or token. The user runs `get-latest.ps1 -SignIn` in their own terminal.
- Never check in from here. It happens in the client's window, after the user's yes. Never merge on a client's server.
- Never put client names, client code or Microsoft files in this repository. Examples use fictitious clients.
- `clients\<name>\PackagesLocalDirectory` contains junctions to shared files. Remove them one by one with `cmd /c rmdir`, never with a recursive delete.
- Keep the repository in English.
