// The supervised app invokes the same fixed launcher as a restricted helper.
// It only prepares an inactive, signed slot. A is still running at this point.
using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

internal static class Transport {
    static volatile bool cancelled;
    static volatile HttpWebRequest request;

    static void Report(string status) {
        Console.Out.WriteLine(status);
        Console.Out.Flush();
    }

    static void CheckCancel() {
        if (cancelled) throw new OperationCanceledException();
    }

    // Neither the manifest nor the ZIP controls a URL. A fork test release
    // can be supplied by its tag; the offline kit carries the exact same bytes.
    static Uri Source(string name) {
#if PORTABLE_TEST
        int port;
        if (Int32.TryParse(Environment.GetEnvironmentVariable("FQ_TEST_PORT"), out port)
            && port > 1024 && port <= 65535)
            return new Uri("http://127.0.0.1:" + port + "/" + name);
#endif
        string tag = Environment.GetEnvironmentVariable("FQ_PORTABLE_TEST_TAG");
        if (String.IsNullOrEmpty(tag)) return null;
        if (!Regex.IsMatch(tag, @"\Aportable-test-[0-9a-z-]{1,48}\z"))
            throw new InvalidDataException("invalid test channel");
        return new Uri("https://github.com/liaman-li/novel-sound/releases/download/" + tag + "/" + name);
    }

    static void Fetch(string root, string name, string dst, long size) {
        long limit = size == 0 ? 65536 : size;
        Uri url = Source(name);
        if (url == null) {
            string path = Path.Combine(root, "feed", name);
            Package.CheckPath(path);
            using (Stream input = File.OpenRead(path))
                Copy(input, dst, size, limit);
            return;
        }
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        for (int hop = 0; hop <= 2; hop++) {
            CheckCancel();
            var get = (HttpWebRequest)WebRequest.Create(url);
            request = get;
            get.Method = "GET";
            get.UserAgent = "Fqapp-Portable-Test";
            get.AllowAutoRedirect = false;
            get.Timeout = 15000;
            get.ReadWriteTimeout = 20000;
            if (url.IsLoopback) get.Proxy = null;
            using (var response = (HttpWebResponse)get.GetResponse()) {
                int status = (int)response.StatusCode;
                if (status == 301 || status == 302 || status == 307 || status == 308) {
                    Uri next;
                    if (url.IsLoopback ||
                        !Uri.TryCreate(response.Headers["Location"], UriKind.Absolute, out next) ||
                        next.Scheme != "https" || !next.IsDefaultPort || next.UserInfo != "" ||
                        next.Host != "release-assets.githubusercontent.com")
                        throw new InvalidDataException("redirect outside release storage");
                    url = next;
                    continue;
                }
                if (status != 200) throw new WebException("unexpected HTTP status");
                if (response.ContentLength > limit ||
                    (size > 0 && response.ContentLength >= 0 && response.ContentLength != size))
                    throw new InvalidDataException("unexpected file length");
                using (Stream input = response.GetResponseStream())
                    Copy(input, dst, size, limit);
                return;
            }
        }
        throw new InvalidDataException("redirect limit");
    }

    static void Copy(Stream input, string dst, long size, long limit) {
        byte[] buffer = new byte[131072];
        var elapsed = Stopwatch.StartNew();
        long count = 0, last = 0;
        using (var output = new FileStream(dst, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
            for (;;) {
                CheckCancel();
                if (elapsed.Elapsed.TotalMinutes > 12) throw new WebException("deadline");
                int n = input.Read(buffer, 0, buffer.Length);
                if (n == 0) break;
                count += n;
                if (count > limit) throw new InvalidDataException("response too large");
                output.Write(buffer, 0, n);
                if (size > 0 && (count == size || count - last >= 524288)) {
                    Report("PROGRESS " + count + " " + size);
                    last = count;
                }
            }
            if (count == 0 || (size > 0 && count != size))
                throw new InvalidDataException("incomplete transfer");
            output.Flush(true);
        }
    }

    static void RemoveWork(string path) {
        Package.CheckPath(path);
        foreach (string entry in Directory.EnumerateFileSystemEntries(path)) {
            Package.CheckPath(entry);
            if (Directory.Exists(entry)) RemoveWork(entry);
            else File.Delete(entry);
        }
        Directory.Delete(path);
    }

    static void ActiveA(string state) {
        string active = Path.Combine(state, "active");
        Package.CheckPath(active);
        if (File.Exists(active) && File.ReadAllText(active).Trim() != "A")
            throw new InvalidOperationException("inactive slot unavailable");
        if (File.Exists(Path.Combine(state, "request")))
            throw new InvalidOperationException("pending restart");
    }

    static int Prepare(string root, string state, string tmp, bool stage) {
        string source = Path.Combine(root, "versions", "A");
        string target = Path.Combine(root, "versions", "B");
        string manifest = Path.Combine(tmp, "feed.signed");
        string zip = Path.Combine(tmp, "B.zip");
        string fresh = Path.Combine(tmp, "verified");
        ActiveA(state);
        Package.CheckPath(source);
        Package.CheckPath(target);
        Fetch(root, "feed.signed", manifest, 0);
        long bytes = Package.VerifyFeed(manifest, source);
        if (bytes <= 0 || bytes > 512L * 1024 * 1024) throw new InvalidDataException("unexpected length");
        CheckCancel();
        Report("AVAILABLE " + bytes);
        if (!stage) return 0;
        string previousFailure = Path.Combine(state, "rollback.txt");
        Package.CheckPath(previousFailure);
        Fetch(root, "B.zip", zip, bytes);
        CheckCancel();
        Report("VERIFY");
        Directory.CreateDirectory(fresh);
        Package.Extract(manifest, source, zip, fresh);
        CheckCancel();
        ActiveA(state);
        // Only retire an inactive directory we previously installed. Move it
        // out first, so a lock or interruption cannot expose a partial slot.
        if (Directory.Exists(target)) {
            string inventory = Path.Combine(target, "slot.signed");
            Package.CheckPath(inventory);
            string installed = Path.Combine(fresh, "slot.signed");
            if (!File.Exists(inventory) || new FileInfo(inventory).Length != new FileInfo(installed).Length ||
                !System.Linq.Enumerable.SequenceEqual(File.ReadAllBytes(inventory), File.ReadAllBytes(installed)))
                throw new InvalidDataException("unknown inactive slot");
            // A failed trial may have lost a DLL. If the manifest is ours
            // but the contents are different, preserve them for inspection.
            bool intact = false;
            try { intact = Package.VerifySlot(target) == "2"; }
            catch (InvalidDataException) { }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
            Directory.Move(target, intact ? Path.Combine(tmp, "retired") :
                Path.Combine(state, "rejected-" + Guid.NewGuid().ToString("N")));
        }
        CheckCancel();
        Directory.Move(fresh, target);
        if (File.Exists(previousFailure)) File.Delete(previousFailure);
        Report("STAGED");
        return 0;
    }

    public static int Run(string root, string[] args) {
        if (args.Length != 1 || (args[0] != "--check" && args[0] != "--stage")) return 2;
        try {
            string state = Path.Combine(root, "state");
            Package.CheckPath(state);
            string lease = Path.Combine(state, "staging.lock");
            Package.CheckPath(lease);
            using (File.Open(lease, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None)) {
                ActiveA(state);
                foreach (string old in Directory.EnumerateDirectories(state, "transfer-*")) {
                    if (Regex.IsMatch(Path.GetFileName(old), @"\Atransfer-[0-9a-f]{32}\z"))
                        RemoveWork(old);
                }
                string tmp = Path.Combine(state, "transfer-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tmp);
                try {
                    ThreadPool.QueueUserWorkItem(delegate {
                        try {
                            if (Console.ReadLine() == "cancel") {
                                cancelled = true;
                                var current = request;
                                if (current != null) current.Abort();
                            }
                        } catch (Exception) { }
                    });
                    return Prepare(root, state, tmp, args[0] == "--stage");
                } finally {
                    try { RemoveWork(tmp); } catch (Exception) { }
                }
            }
        } catch (Exception e) {
            if (cancelled || e is OperationCanceledException) return 20;
            string reason =
                e is WebException ? "NETWORK" :
                e is UnauthorizedAccessException ? "ACCESS" :
                e is InvalidOperationException ? "BUSY" :
                e is IOException && !(e is InvalidDataException) ? "IO" : "VERIFY";
            Report("ERROR " + reason);
            return 21;
        }
    }
}
