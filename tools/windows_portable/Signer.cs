// Build only. A single ephemeral RSA key signs one test transition.
// The executable receives only Trust.PublicKey, never the private parameters.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;

internal static class Trust
{
    internal static string PublicKey;
}

internal static class Signer
{
    internal static string Sign(RSACryptoServiceProvider key, string path, string text)
    {
        var bytes = Package.Utf8.GetBytes(text);
        var signature = Convert.ToBase64String(key.SignData(bytes, "SHA256"));
        File.WriteAllText(path, signature + "\n" + text, Package.Utf8);
        return Package.FileHash(path);
    }

    private static string Length(string path)
    {
        return new FileInfo(path).Length.ToString(CultureInfo.InvariantCulture);
    }

    private static string Prepare(RSACryptoServiceProvider key, string from, string to,
                                  string build, string previous)
    {
        Package.CheckPath(from);
        Directory.CreateDirectory(to);
        var lines = new List<string> { Package.SlotHeader, build, previous };
        foreach (string name in Package.Files(from, ""))
        {
            if (name.Equals(Package.Index, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Input is already signed");
            var path = Path.Combine(to, name);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.Copy(Path.Combine(from, name), path);
            lines.Add(Package.FileHash(path) + " " + Length(path) + " " + name);
        }
        string id = Sign(key, Path.Combine(to, Package.Index), String.Join("\n", lines));
        if (Package.VerifySlot(to) != build) throw new InvalidDataException("Slot failed verification");
        return id;
    }

    internal static void MakeFeed(RSACryptoServiceProvider key, string dir, string a, string b)
    {
        string zip = Path.Combine(dir, Package.Archive);
        Sign(key, Path.Combine(dir, "feed.signed"), String.Join("\n", new[] {
            Package.FeedHeader, "1", a, "2", b, Package.Archive, Package.FileHash(zip), Length(zip)
        }));
    }

    public static void Main(string[] args)
    {
        var output = args[2];
        var scratch = args[3];
        var source = Path.Combine(output, "versions", "A");
        var target = Path.Combine(scratch, "target");
        var feed = Path.Combine(output, "feed");
        Directory.CreateDirectory(feed);
        using (var key = Package.Key())
        {
            Trust.PublicKey = key.ToXmlString(false);
            File.WriteAllText(Path.Combine(scratch, "Trust.cs"),
                "internal static class Trust { public const string PublicKey = \"" +
                Trust.PublicKey + "\"; }", Package.Utf8);
            string a = Prepare(key, args[0], source, "1", "-");
            string b = Prepare(key, args[1], target, "2", a);
            if (Package.FileHash(Path.Combine(source, "data", "app.so")) ==
                Package.FileHash(Path.Combine(target, "data", "app.so")))
                throw new InvalidDataException("Expected two distinct Dart AOT builds");

            string zip = Path.Combine(feed, Package.Archive);
            using (var stream = new FileStream(zip, FileMode.CreateNew, FileAccess.Write))
            using (var archive = new ZipArchive(stream, ZipArchiveMode.Create, false, Package.Utf8))
            {
                foreach (var name in Package.Files(target, ""))
                    archive.CreateEntryFromFile(Path.Combine(target, name), name, CompressionLevel.Optimal);
            }
            MakeFeed(key, feed, a, b);
            Package.Extract(Path.Combine(feed, "feed.signed"), source, zip,
                            Path.Combine(scratch, "roundtrip"));
            Console.WriteLine("Verified source {0}\nVerified target {1}\nSigned B.zip {2}", a, b,
                              Package.FileHash(zip));
        }
    }
}
