using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

public sealed class TfResult
{
    public int ExitCode;
    public string[] Lines;
}

public static class TfOAuth
{
    // TF reads a script from stdin when the only command-line argument is @.
    // Build one command, with the authentication options owned by this helper.
    private static string Command(string[] args, string token)
    {
        if (String.IsNullOrEmpty(token) || !Regex.IsMatch(token, @"\A[A-Za-z0-9._~+/-]+=*\z"))
            throw new ArgumentException("Invalid OAuth credential.");
        if (args == null || args.Length == 0 || !Regex.IsMatch(args[0] ?? "", @"\A[A-Za-z]+\z"))
            throw new ArgumentException("Expected a TFVC verb.");
        var command = new StringBuilder(args[0]);
        const RegexOptions options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
        bool collection = false;
        for (int i = 1; i < args.Length; i++)
        {
            string arg = args[i];
            if (String.IsNullOrWhiteSpace(arg) || arg != arg.Trim() || Regex.IsMatch(arg, "[\"\\p{Cc}\\p{Zl}\\p{Zp}]") ||
                Regex.IsMatch(arg, @"^@|(?:^|\s)[-/]+(?:login|noprompt)", options))
                throw new ArgumentException("Invalid TFVC argument.");
            if (Regex.IsMatch(arg, @"(?:^|\s)[-/]+collection", options))
            {
                if (collection || !Regex.IsMatch(arg, @"^/collection:https?://\S+$", options))
                    throw new ArgumentException("Invalid TFVC collection.");
                collection = true;
            }
            command.Append(' ');
            if (Regex.IsMatch(arg, @"\s")) command.Append('"').Append(arg).Append('"');
            else command.Append(arg);
        }
        return command.Append(" /noprompt /loginType:OAuth /login:.,").Append(token).ToString();
    }

    private static void Collect(List<string> lines, string output, string token)
    {
        using (var reader = new StringReader(output))
        {
            string line;
            while ((line = reader.ReadLine()) != null)
            {
                // TF echoes the command after a blank line, with quotes removed.
                if (line.IndexOf("/loginType:OAuth", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.IndexOf("/login:.,", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                if (lines.Count == 0 && line.Length == 0) continue;
                lines.Add(line.Replace(token, "[redacted]"));
            }
        }
    }

    public static TfResult Run(string executable, string[] arguments, string accessToken, string workingDirectory)
    {
        var encoding = Console.InputEncoding;
        string command = Command(arguments, accessToken) + "\r\n";
        var bytes = encoding.GetBytes(command);
        if (encoding.GetString(bytes) != command)
            throw new ArgumentException("TFVC cannot represent this path in the console encoding.");
        var start = new ProcessStartInfo(executable, "@") {
            WorkingDirectory = workingDirectory, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = encoding, StandardErrorEncoding = encoding
        };
        using (var process = Process.Start(start))
        {
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            using (var input = process.StandardInput) input.BaseStream.Write(bytes, 0, bytes.Length);
            process.WaitForExit();
            var lines = new List<string>();
            Collect(lines, stdout.GetAwaiter().GetResult(), accessToken);
            Collect(lines, stderr.GetAwaiter().GetResult(), accessToken);
            return new TfResult { ExitCode = process.ExitCode, Lines = lines.ToArray() };
        }
    }
}
