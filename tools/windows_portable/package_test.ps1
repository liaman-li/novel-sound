# Exercise signature, exact source/target binding and Windows ZIP path rules.
# Each bad ZIP is re-signed so the path tests reach the extraction checks.
$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$scratch = Join-Path $temp ('fq-package-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -Path $scratch -ItemType Directory | Out-Null
try {
    $source = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;

internal static class PackageTests
{
    static RSACryptoServiceProvider key;
    static string root, a, b, zip, source, target, feed;
    static int count;

    static void Reject(string test, Action body)
    {
        try { body(); }
        catch (InvalidDataException e)
        {
            Console.WriteLine("PASS reject " + test + " (" + e.Message + ")");
            ++count;
            return;
        }
        throw new Exception("Unexpectedly accepted " + test);
    }

    static string Slot(string dir, string build, string previous)
    {
        var lines = new List<string>{Package.SlotHeader, build, previous};
        foreach (string name in Package.Files(dir, ""))
        {
            if (name == Package.Index) continue;
            string file = Path.Combine(dir, name);
            lines.Add(Package.FileHash(file) + " " + new FileInfo(file).Length + " " + name);
        }
        return Signer.Sign(key, Path.Combine(dir, Package.Index), String.Join("\n", lines));
    }

    static void MakeZip(Action<ZipArchive> mutate)
    {
        using (var output = File.Create(zip))
        using (var archive = new ZipArchive(output, ZipArchiveMode.Create, false, Package.Utf8))
        {
            foreach (string name in Package.Files(b, ""))
                archive.CreateEntryFromFile(Path.Combine(b, name), name);
            if (mutate != null) mutate(archive);
        }
        Signer.MakeFeed(key, root, source, target);
    }

    static void Extract()
    {
        var dest = Path.Combine(root, Guid.NewGuid().ToString("N"));
        Package.Extract(feed, a, zip, dest);
        if (Package.VerifySlot(dest) != "2") throw new Exception("Missing target");
    }

    static void Run()
    {
        a = Path.Combine(root, "source");
        b = Path.Combine(root, "target");
        zip = Path.Combine(root, Package.Archive);
        feed = Path.Combine(root, "feed.signed");
        foreach (string dir in new[] { a, b })
        {
            Directory.CreateDirectory(Path.Combine(dir, "data"));
            foreach (string name in new[] { "fqapp.exe", "flutter_windows.dll", "fqapi_core.dll",
                                             "fq_plugin_host.dll", "libmpv-2.dll" })
                File.Copy(Assembly.GetExecutingAssembly().Location, Path.Combine(dir, name));
            File.WriteAllText(Path.Combine(dir, "data", "app.so"), dir);
            File.WriteAllText(Path.Combine(dir, "data", "test # % 书.txt"), "ok");
        }
        source = Slot(a, "1", "-");
        target = Slot(b, "2", source);
        MakeZip(null);
        if (Package.VerifyFeed(feed, a) != new FileInfo(zip).Length)
            throw new Exception("Unexpected transfer size");
        Extract();
        Console.WriteLine("PASS signed 1 -> 2 round-trip");
        Reject("replay", () => Package.VerifyFeed(feed, b));
        using (var foreign = Package.Key())
        {
            Trust.PublicKey = foreign.ToXmlString(false);
            Reject("foreign signer", () => Package.VerifyFeed(feed, a));
            Trust.PublicKey = key.ToXmlString(false);
        }
        Reject("nonempty destination", () => Package.Extract(feed, a, zip, b));
        File.AppendAllText(feed, "x");
        Reject("tampered feed", Extract);
        Signer.MakeFeed(key, root, new String('0',64), target);
        Reject("different signed source", Extract);
        Signer.MakeFeed(key, root, source, new String('0',64));
        Reject("different signed target", Extract);
        Signer.MakeFeed(key, root, source, target);
        byte[] bytes = File.ReadAllBytes(zip);
        bytes[0] ^= 1;
        File.WriteAllBytes(zip, bytes);
        Reject("tampered ZIP of same length", Extract);
        File.WriteAllBytes(zip, new byte[1]);
        Reject("truncated ZIP", Extract);
        foreach (var name in new[] { "../outside", "/absolute", @"\\server\share",
            @"data\..\outside", "d:/abs", "data/file:stream", "CON.txt", "Lpt1",
            "data/aux .dat", "name.", "name ", "data//bad", "./other", "DATA/App.so",
            "data/app.so", "extra.dll" })
        {
            MakeZip(z => z.CreateEntry(name));
            Reject(name, Extract);
        }
        if (File.Exists(Path.Combine(root, "outside"))) throw new Exception("Escaped temporary slot");
        MakeZip(z => z.CreateEntry("junction").ExternalAttributes = (int)FileAttributes.ReparsePoint);
        Reject("reparse entry", Extract);
        MakeZip(z => z.CreateEntry("symlink").ExternalAttributes = unchecked((int)0xa1ff0000));
        Reject("Unix link", Extract);
        MakeZip(z => { for (int i=0; i<8192; ++i) z.CreateEntry("f" + i); });
        Reject("excess entries", Extract);
        File.AppendAllText(Path.Combine(b, "data", "app.so"), "!");
        MakeZip(null);
        Reject("modified AOT in re-signed ZIP", Extract);
        target = Slot(b, "2", new String('0', 64));
        MakeZip(null);
        Reject("unapproved migration", Extract);
        string pe = Path.Combine(b, "fqapp.exe");
        bytes = File.ReadAllBytes(pe);
        int machine = BitConverter.ToInt32(bytes, 60) + 4;
        bytes[machine] = 0x4c;
        bytes[machine + 1] = 0x01;
        File.WriteAllBytes(pe, bytes);
        target = Slot(b, "2", source);
        MakeZip(null);
        Reject("signed x86 image", Extract);
        File.AppendAllText(Path.Combine(a, Package.Index), "x");
        Reject("tampered inner signature", Extract);
        Console.WriteLine("PASS " + count + " negative checks");
    }

    public static int Main(string[] args)
    {
        try
        {
            root = args[0];
            using (key = Package.Key())
            {
                Trust.PublicKey = key.ToXmlString(false);
                Run();
            }
            return 0;
        }
        catch (Exception e) { Console.Error.WriteLine(e); return 1; }
    }
}
'@
    $source | Set-Content -LiteralPath "$scratch\Test.cs" -Encoding UTF8
    & $compiler /nologo /codepage:65001 /platform:x64 /main:PackageTests /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll "/out:$scratch\Test.exe" "$PSScriptRoot\Package.cs" "$PSScriptRoot\Signer.cs" "$scratch\Test.cs"
    if ($LASTEXITCODE) { throw "Package test compilation failed" }
    & "$scratch\Test.exe" $scratch
    if ($LASTEXITCODE) { throw "Package checks failed" }
} finally {
    $item = Get-Item -LiteralPath $scratch
    if ($item.FullName -eq $scratch -and $item.Parent.FullName -eq $temp.TrimEnd('\') -and
        $item.Name -match '^fq-package-test-[a-f0-9]{32}$' -and !$item.LinkType) {
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}
