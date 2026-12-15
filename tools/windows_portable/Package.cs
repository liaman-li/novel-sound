// .NET Framework 4.8. The launcher compiles in this build's public key.
// A slot is an immutable program directory. Never point this at the user profile.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

internal static class Package
{
    internal const string Index = "slot.signed";
    internal const string SlotHeader = "fqapp-slot-v1 windows-x64 test";
    internal const string FeedHeader = "fqapp-feed-v1 windows-x64 test";
    internal const string Archive = "B.zip";
    internal static readonly Encoding Utf8 = new UTF8Encoding(false, true);
    private const int MaxEntries = 8192;
    private const long MaxFile = 512L << 20;
    private const long MaxTotal = 1024L << 20;
    private static readonly Regex Digest = new Regex(@"\A[0-9a-f]{64}\z");
    private static readonly Regex Device = new Regex(
        @"\A(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);

    private static void Require(bool ok, string message)
    {
        if (!ok) throw new InvalidDataException(message);
    }

    // Only local absolute paths. A missing leaf is allowed when creating a file.
    public static void CheckPath(string path)
    {
        Require(path.Length >= 3 && path[1] == ':' && path[2] == '\\' &&
                path.IndexOf(':', 2) < 0 && Path.GetFullPath(path) == path,
                "Expected an absolute local path");
        for (string p = path; p != null; p = Path.GetDirectoryName(p))
        {
            FileAttributes attr;
            try { attr = File.GetAttributes(p); }
            catch (FileNotFoundException) { if (p == path) continue; throw; }
            catch (DirectoryNotFoundException) { if (p == path) continue; throw; }
            Require((attr & FileAttributes.ReparsePoint) == 0, "Refusing a linked path");
        }
    }

    private static void CheckName(string name)
    {
        Require(name.Length <= 240 && name.IndexOf('\\') < 0, "Invalid package path");
        foreach (string part in name.Split('/'))
            Require(part.Length != 0 && part != "." && part != ".." &&
                    !part.EndsWith(" ", StringComparison.Ordinal) &&
                    !part.EndsWith(".", StringComparison.Ordinal) &&
                    part.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 &&
                    !Device.IsMatch(part), "Unsafe Windows package name");
    }

    internal static IEnumerable<string> Files(string dir, string prefix)
    {
        foreach (var path in Directory.EnumerateFileSystemEntries(dir))
        {
            var attributes = File.GetAttributes(path);
            Require((attributes & FileAttributes.ReparsePoint) == 0, "Linked slot entry");
            string name = prefix + Path.GetFileName(path);
            CheckName(name);
            if ((attributes & FileAttributes.Directory) == 0)
                yield return name;
            else
                foreach (var child in Files(path, name + "/")) yield return child;
        }
    }

    private static string Hex(byte[] data)
    {
        return BitConverter.ToString(data).Replace("-", "").ToLowerInvariant();
    }

    private static string Hash(Stream stream)
    {
        using (var sha = SHA256.Create()) return Hex(sha.ComputeHash(stream));
    }

    internal static string FileHash(string file)
    {
        using (var input = File.OpenRead(file)) return Hash(input);
    }

    internal static RSACryptoServiceProvider Key()
    {
        var rsa = new RSACryptoServiceProvider(3072,
            new CspParameters(24) { Flags = CspProviderFlags.CreateEphemeralKey });
        rsa.PersistKeyInCsp = false;
        return rsa;
    }

    // Signature line followed by the exact UTF-8 payload (LF, no BOM).
    // Verify the bytes before interpreting any untrusted path or length.
    private static string[] Signed(string file, int limit, out string identity)
    {
        CheckPath(file);
        byte[] envelope;
        using (var stream = File.OpenRead(file))
        using (var reader = new BinaryReader(stream))
        {
            Require(stream.Length > 513 && stream.Length <= limit, "Invalid metadata size");
            envelope = reader.ReadBytes((int)stream.Length);
        }
        Require(envelope[512] == 10, "Invalid signature line");
        var signature = Convert.FromBase64String(Utf8.GetString(envelope, 0, 512));
        using (var rsa = Key())
        using (var sha = SHA256.Create())
        {
            rsa.FromXmlString(Trust.PublicKey);
            var hash = sha.ComputeHash(envelope, 513, envelope.Length - 513);
            Require(signature.Length == 384 && rsa.VerifyHash(hash,
                    CryptoConfig.MapNameToOID("SHA256"), signature), "Invalid test signature");
            identity = Hex(sha.ComputeHash(envelope));
        }
        return Utf8.GetString(envelope, 513, envelope.Length - 513).Split('\n');
    }

    private static long Size(string value)
    {
        long length;
        Require(long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture,
                              out length) && length <= MaxFile, "Invalid file length");
        return length;
    }

    private static void VerifyMachine(string path)
    {
        using (var stream = File.OpenRead(path))
        using (var reader = new BinaryReader(stream))
        {
            Require(stream.Length >= 64 && reader.ReadUInt16() == 0x5a4d, "Missing MZ header");
            stream.Position = 60;
            uint offset = reader.ReadUInt32();
            Require(offset >= 64 && offset <= stream.Length - 26, "Invalid PE offset");
            stream.Position = offset;
            Require(reader.ReadUInt32() == 0x4550 && reader.ReadUInt16() == 0x8664,
                    "Expected Windows x64");
            stream.Position = offset + 24;
            Require(reader.ReadUInt16() == 0x20b, "Expected PE32+ image");
        }
    }

    private static string Slot(string dir, out string id, out string previous)
    {
        CheckPath(dir);
        string[] lines = Signed(Path.Combine(dir, Index), 4 << 20, out id);
        Require(lines.Length >= 4 && lines.Length - 3 < MaxEntries && lines[0] == SlotHeader,
                "Invalid slot manifest");
        previous = lines[2];
        Require((lines[1] == "1" && previous == "-") ||
                (lines[1] == "2" && Digest.IsMatch(previous)), "Invalid build pair");
        var expected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        for (int i = 3; i < lines.Length; ++i)
        {
            var fields = lines[i].Split(new[] {' '}, 3);
            Require(fields.Length == 3 && Digest.IsMatch(fields[0]), "Invalid slot entry");
            string name = fields[2];
            CheckName(name);
            Require(expected.Add(name) && !name.Equals(Index, StringComparison.OrdinalIgnoreCase),
                    "Duplicate slot entry");
            long size = Size(fields[1]);
            total += size;
            string path = Path.Combine(dir, name.Replace('/', '\\'));
            CheckPath(path);
            using (var input = File.OpenRead(path))
                Require(total <= MaxTotal && input.Length == size && Hash(input) == fields[0],
                        "Slot file mismatch: " + name);
        }
        foreach (var file in new[] { "fqapp.exe", "flutter_windows.dll", "fqapi_core.dll",
                                    "fq_plugin_host.dll", "libmpv-2.dll" })
        {
            Require(expected.Contains(file), "Missing Windows binary: " + file);
            VerifyMachine(Path.Combine(dir, file));
        }
        Require(expected.Contains("data/app.so") &&
                new FileInfo(Path.Combine(dir, "data", "app.so")).Length > 0, "Missing Flutter AOT");
        foreach (string file in Files(dir, ""))
        {
            if (file == Index || expected.Remove(file)) continue;
            var leaf = Path.GetFileName(file);
            Require(leaf.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) ||
                    leaf.Equals("Thumbs.db", StringComparison.OrdinalIgnoreCase),
                    "Unsigned slot file: " + file);
        }
        Require(expected.Count == 0, "Incomplete slot contents");
        return lines[1];
    }

    public static string VerifySlot(string directory)
    {
        string id, previous;
        return Slot(directory, out id, out previous);
    }

    private static string[] Feed(string file, string source)
    {
        string ignored, sourceId;
        var lines = Signed(file, 8192, out ignored);
        Require(lines.Length == 8 && lines[0] == FeedHeader && lines[1] == "1" &&
                lines[3] == "2" && lines[5] == Archive && Digest.IsMatch(lines[4]) &&
                Digest.IsMatch(lines[6]) && Size(lines[7]) > 0, "Invalid test update");
        Require(Slot(source, out sourceId, out ignored) == "1" && lines[2] == sourceId,
                "Update not approved for this exact build");
        return lines;
    }

    public static long VerifyFeed(string feedFile, string sourceSlot)
    {
        return Size(Feed(feedFile, sourceSlot)[7]);
    }

    private static void Unpack(ZipArchive zip, string root)
    {
        Require(zip.Entries.Count > 0 && zip.Entries.Count <= MaxEntries, "Invalid ZIP entry count");
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        foreach (var entry in zip.Entries)
        {
            CheckName(entry.FullName);
            int unixType = (entry.ExternalAttributes >> 16) & 0xf000;
            Require((unixType == 0 || unixType == 0x8000) &&
                    (entry.ExternalAttributes & (int)(FileAttributes.Directory |
                        FileAttributes.Device | FileAttributes.ReparsePoint)) == 0,
                    "Unsupported ZIP entry type");
            Require(entry.Length >= 0 && entry.Length <= MaxFile &&
                    (total += entry.Length) <= MaxTotal && names.Add(entry.FullName),
                    "Oversized or duplicate ZIP entry");
        }
        var buffer = new byte[81920];
        foreach (var entry in zip.Entries)
        {
            string path = root;
            var parts = entry.FullName.Split('/');
            for (int i = 0; i < parts.Length; ++i)
            {
                path = Path.Combine(path, parts[i]);
                CheckPath(path);
                if (i + 1 < parts.Length) Directory.CreateDirectory(path);
            }
            using (var input = entry.Open())
            using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                long remaining = entry.Length;
                int count;
                while ((count = input.Read(buffer, 0, buffer.Length)) != 0)
                {
                    Require((remaining -= count) >= 0, "Excess ZIP data");
                    output.Write(buffer, 0, count);
                }
                Require(remaining == 0, "Truncated ZIP entry");
                output.Flush(true);
            }
        }
    }

    public static void Extract(string feedFile, string sourceSlot, string archive, string destination)
    {
        var feed = Feed(feedFile, sourceSlot);
        CheckPath(archive);
        CheckPath(destination);
        using (var input = File.OpenRead(archive))
        {
            Require(input.Length == Size(feed[7]) && Hash(input) == feed[6],
                    "ZIP digest or length mismatch");
            input.Position = 0;
            Directory.CreateDirectory(destination);
            Require(Directory.GetFileSystemEntries(destination).Length == 0,
                    "Only extract into an empty slot");
            using (var zip = new ZipArchive(input, ZipArchiveMode.Read, false, Utf8))
                Unpack(zip, destination);
        }
        string id, previous;
        Require(Slot(destination, out id, out previous) == "2" &&
                id == feed[4] && previous == feed[2], "Unverified target or migration");
    }
}
