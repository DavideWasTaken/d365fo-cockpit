# Windows PowerShell 5.1, offline. The fake program sees only synthetic data.
$ErrorActionPreference = 'Stop'
Add-Type -Path "$PSScriptRoot\..\scripts\TfOAuth.cs"
$folder = Join-Path ([IO.Path]::GetTempPath()) "cockpit tf $([guid]::NewGuid())"
$exe = Join-Path $folder 'Fake TF.exe'
New-Item -ItemType Directory -Path $folder | Out-Null
try {
    Add-Type -OutputAssembly $exe -OutputType ConsoleApplication -TypeDefinition @'
using System;
class FakeTf {
    static int Main(string[] args) {
        if (args.Length != 1 || args[0] != "@") return 11;
        if (Environment.CurrentDirectory != AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\')) return 17;
        var command = Console.ReadLine();
        if (String.IsNullOrEmpty(command) || Console.ReadLine() != null) return 12;
        const string login = " /noprompt /loginType:OAuth /login:.,";
        int pos = command.IndexOf(login, StringComparison.Ordinal);
        if (pos < 0 || pos + login.Length >= command.Length) return 13;
        var marker = command.Substring(pos + login.Length);
        foreach (string value in Environment.GetEnvironmentVariables().Values)
            if (value.Contains(marker)) return 14;
        Console.WriteLine();
        Console.WriteLine("C:\\Work> " + command.Replace("\"", ""));
        if (command.StartsWith("workspaces ")) {
            if (!command.Contains("/collection:http://localhost:49302/tfs/test")) return 15;
            Console.WriteLine("workspace info");
            return 0;
        }
        if (!command.StartsWith("get ") || !command.Contains("\"C:\\Work Space\\Caff\u00e8\"")) return 16;
        Console.WriteLine("Caff\u00e8");
        for (int i = 0; i < 1024; i++) Console.Error.WriteLine(new String('x', 128));
        Console.Error.WriteLine("tf> " + command);
        Console.Error.WriteLine("TF30063: denied " + marker);
        Console.WriteLine("diagnostic " + marker);
        return 100;
    }
}
'@
    $fixture = [guid]::NewGuid().ToString('N') + '.example_-'
    $ok = [TfOAuth]::Run($exe, @('workspaces', '/collection:http://localhost:49302/tfs/test'), $fixture, $folder)
    if ($ok.ExitCode -ne 0 -or $ok.Lines.Count -ne 1 -or $ok.Lines[0] -ne 'workspace info') {
        throw "Unexpected workspace result (exit $($ok.ExitCode))."
    }
    $name = 'Caff' + [char]0xe8
    $failure = [TfOAuth]::Run($exe, @('get', "C:\Work Space\$name", '/recursive'), $fixture, $folder)
    if ($failure.ExitCode -ne 100 -or $failure.Lines -notcontains $name -or $failure.Lines.Count -lt 1026) {
        throw "The command, path or output was lost (exit $($failure.ExitCode))."
    }
    $text = $failure.Lines -join ' '
    if ($text.Contains($fixture) -or $text -match 'tf>|/login|Work Space') { throw 'Command or private data escaped.' }
    if ($text -notmatch 'TF30063: denied' -or $text -notmatch 'diagnostic') { throw 'Missing safe diagnostics.' }

    foreach ($bad in @('bad"quote', ('extra' + [char]10 + 'get'), '/LOGIN:other', '-loginType:Basic',
        '@other', 'item /login:other', 'item /collection:https://example.invalid')) {
        try { [void][TfOAuth]::Run($exe, @('status', $bad), $fixture, $folder); throw 'Unsafe argument accepted.' }
        catch [ArgumentException] { }
    }
    $collection = '/collection:http://localhost:49302/tfs/test'
    try { [void][TfOAuth]::Run($exe, @('workspaces', $collection, $collection), $fixture, $folder); throw 'Second collection accepted.' }
    catch [ArgumentException] { }
    foreach ($bad in @('', 'extra value', ('value' + [char]13), 'bad"quote')) {
        try { [void][TfOAuth]::Run($exe, @('status'), $bad, $folder); throw 'Unsafe input accepted.' }
        catch [ArgumentException] { }
    }
    Write-Host 'TF OAuth transport tests passed.'
} finally {
    [IO.File]::Delete($exe)
    [IO.Directory]::Delete($folder)
}
