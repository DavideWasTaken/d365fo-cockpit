// File contents matter even when TFVC or an editor preserves timestamps and file sizes.
// The same ordinal paths, separators and uppercase digest strings are used in mcp/build-state.mjs.
using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Cockpit {
    public static class SourceDigest {
        static string Hex(byte[] data) { return BitConverter.ToString(data).Replace("-", ""); }
        public static string Text(string value) {
            using (var sha = SHA256.Create()) return Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(value)));
        }
        static void Walk(DirectoryInfo dir, string prefix, SortedDictionary<string,string> files, SHA256 sha) {
            if ((dir.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException("Unexpected link: " + dir.FullName);
            foreach (var item in dir.EnumerateFileSystemInfos()) {
                var folder = item as DirectoryInfo;
                if (folder != null && (item.Name.Equals("XppMetadata", StringComparison.OrdinalIgnoreCase)
                    || item.Name.Equals("$tf", StringComparison.OrdinalIgnoreCase))) continue;
                if (folder == null && item.Name.IndexOf(".backup-", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                if ((item.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException("Unexpected link: " + item.FullName);
                if (folder != null) Walk(folder, prefix + item.Name + "/", files, sha);
                else using (var file = File.OpenRead(item.FullName)) files.Add(prefix + item.Name, Hex(sha.ComputeHash(file)));
            }
        }
        public static SortedDictionary<string,string> Files(string path) {
            var files = new SortedDictionary<string,string>(StringComparer.Ordinal);
            using (var sha = SHA256.Create()) Walk(new DirectoryInfo(path), "", files, sha);
            return files;
        }
        public static Dictionary<string,string> Inputs(string path) {
            var result = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            var root = new DirectoryInfo(path);
            if ((root.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException("Unexpected link: " + path);
            using (var sha = SHA256.Create()) {
                foreach (var package in root.EnumerateDirectories()) {
                    if (package.Name.Equals("$tf", StringComparison.OrdinalIgnoreCase)
                        || package.Name.Equals("XppMetadata", StringComparison.OrdinalIgnoreCase)) continue;
                    var files = new SortedDictionary<string,string>(StringComparer.Ordinal);
                    Walk(package, "", files, sha);
                    var rows = new StringBuilder();
                    foreach (var file in files) rows.Append(file.Key).Append('\0').Append(file.Value).Append('\n');
                    result.Add(package.Name, Text(rows.ToString()));
                }
            }
            return result;
        }
    }
}
