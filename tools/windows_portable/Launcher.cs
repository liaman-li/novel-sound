// Fixed Windows ZIP entry. No dependency on either slot's Flutter engine.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

static class Launcher
{
    static readonly string Root = Path.GetDirectoryName(typeof(Launcher).Assembly.Location);
    static readonly string State = Path.Combine(Root, "state");
    static readonly int Supervisor = Process.GetCurrentProcess().Id;
    static readonly string Active = Path.Combine(State, "active");
    static readonly string Request = Path.Combine(State, "request");
    static readonly string Profile = Path.Combine(Root, "profile");

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool MoveFileEx(string from, string to, int flags);

    [DllImport("kernel32.dll")]
    static extern uint SetErrorMode(uint mode);

    static string EnsureDirectory(string path)
    {
        Package.CheckPath(path);
        Directory.CreateDirectory(path);
        Package.CheckPath(path);
        return path;
    }

    static FileStream Exclusive(string file, FileShare share)
    {
        string path = Path.Combine(State, file);
        Package.CheckPath(path);
        return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, share);
    }

    static string Read(string path)
    {
        Package.CheckPath(path);
        if (!File.Exists(path)) return null;
        if (new FileInfo(path).Length > 64) return "";
        return File.ReadAllText(path).Trim();
    }

    // Write and flush a new file before publishing it within the same directory.
    // Nothing treats a .tmp file as authoritative after a power interruption.
    static void Publish(string path, string value)
    {
        Package.CheckPath(path);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        using (var output = new FileStream(temp, FileMode.CreateNew, FileAccess.Write,
                                          FileShare.None, 4096, FileOptions.WriteThrough))
        {
            byte[] data = Encoding.ASCII.GetBytes(value);
            output.Write(data, 0, data.Length);
            output.Flush(true);
        }
        const int replace = 1, writeThrough = 8;
        if (!MoveFileEx(temp, path, replace | writeThrough))
        {
            int error = Marshal.GetLastWin32Error();
            File.Delete(temp);
            throw new Win32Exception(error);
        }
    }

    static void Log(string message)
    {
        try
        {
            string file = Path.Combine(State, "events.log");
            Package.CheckPath(file);
            File.AppendAllText(file, Supervisor + " " + message + Environment.NewLine);
        }
        catch (Exception) { /* Diagnostics must never interrupt recovery. */ }
    }

    static void Checkpoint(string message)
    {
        Log(message);
#if PORTABLE_TEST
        if (Directory.Exists(Path.Combine(Root, "probe")) &&
            Read(Path.Combine(Root, "probe", "fault")) == message)
        {
            // Synchronize fault injection separately from best-effort logging.
            Publish(Path.Combine(Root, "probe", "paused"), Supervisor + " " + message);
            Thread.Sleep(60000);
        }
#endif
    }

    static Process Start(string slot, string receipt)
    {
        string directory = Path.Combine(Root, "versions", slot);
        Package.CheckPath(directory);
        if (Package.VerifySlot(directory) != (slot == "A" ? "1" : "2"))
            throw new InvalidDataException("Unexpected Windows build in slot " + slot);
        var start = new ProcessStartInfo(Path.Combine(directory, "fqapp.exe")) {
            UseShellExecute = false, WorkingDirectory = directory
        };
        var env = start.EnvironmentVariables;
        env["FQ_PORTABLE_ROOT"] = Root;
        env["FQ_PORTABLE_SLOT"] = slot;
        env["FQ_PORTABLE_READY"] = receipt;
        EnsureDirectory(Profile);
        env["TEMP"] = env["TMP"] = EnsureDirectory(Path.Combine(Profile, "temp"));
        env["APPDATA"] = EnsureDirectory(Path.Combine(Profile, "roaming"));
        env["LOCALAPPDATA"] = EnsureDirectory(Path.Combine(Profile, "local"));
        env["USERPROFILE"] = EnsureDirectory(Path.Combine(Profile, "user"));
        return Process.Start(start);
    }

    static bool WaitUntilReady(Process child, string slot, string receipt, string id)
    {
#if PORTABLE_FIXTURE
        const int deadlineMs = 1800;
#else
        const int deadlineMs = 90000;
#endif
        Stopwatch elapsed = Stopwatch.StartNew();
        while (!child.WaitForExit(40))
        {
            try
            {
                if (Read(receipt) == id && !child.HasExited)
                {
                    Log("ready " + slot + " " + id);
                    return true;
                }
            }
            catch (IOException) { /* The writer may still hold the receipt. */ }
            if (elapsed.ElapsedMilliseconds >= deadlineMs)
            {
                Log("timeout " + slot);
                // Ask a hung trial to close normally. Never start a second
                // writer just because the first one has exceeded its budget.
                if (slot == "B" && !child.HasExited) child.CloseMainWindow();
                return false;
            }
        }
        return false;
    }

    // The PID of A can authorize an update only after normal exit. Once B has
    // been committed, a later session crash is not a failed installation.
    static string Run(string slot, bool trial)
    {
        var receipt = Path.Combine(State, Guid.NewGuid().ToString("N") + ".ready");
        Process child;
        try { child = Start(slot, receipt); }
        catch (Exception e)
        {
            Log("start-error " + slot + " " + e.Message);
            return null;
        }
        using (child)
        {
            string id = child.Id.ToString(CultureInfo.InvariantCulture);
            bool healthy = false;
            Log("child " + slot + " " + id);
            try
            {
                if (trial) Checkpoint("after-spawn");
                healthy = WaitUntilReady(child, slot, receipt, id);
                if (trial && healthy)
                {
                    Checkpoint("before-commit");
                    healthy = !child.WaitForExit(300);
                    if (healthy)
                    {
                        Publish(Active, "B");
                        Checkpoint("committed B");
                    }
                }
            }
            catch (Exception e)
            {
                healthy = false;
                Log("health-error " + slot + " " + e.Message);
            }
            // An error waiting for the exact process is fatal to this launch,
            // never permission to start the fallback while it may still run.
            child.WaitForExit();
            Log("exit " + slot + " " + child.ExitCode);
            try { File.Delete(receipt); }
            catch (Exception) { /* A later launch always uses a new nonce. */ }
            return healthy && (slot == "B" || child.ExitCode == 0) ? id : null;
        }
    }

    static void Rollback(string reason)
    {
        Checkpoint("rollback");
        Log("reason " + reason);
        try { Package.CheckPath(Request); File.Delete(Request); }
        catch (Exception e) { Log("request-error " + e.Message); }
        try { Publish(Path.Combine(State, "rollback.txt"), reason); }
        catch (Exception e) { Log("warning " + e.Message); }
        try { Publish(Active, "A"); }
        catch (Exception e) { Log("state-error " + e.Message); }
    }

    static int Supervise()
    {
        // Never consume a request left by a previous supervisor, even if
        // Windows has reused the old PID. Only a live A session can update.
        string active;
        bool stale;
        try
        {
            active = Read(Active);
            Package.CheckPath(Request);
            stale = File.Exists(Request);
            if (stale) File.Delete(Request);
        }
        catch (Exception e)
        {
            // If the journal is locked, allow a verified A to start but
            // don't consume a request or change the version this session.
            Log("state-error " + e.Message);
            return Run("A", false) != null ? 0 : 14;
        }
        if (active == "B")
        {
            if (Run("B", false) != null) return 0;
            Rollback("failed");
        }
        else if (stale || (active != null && active != "A"))
            Rollback("interrupted");

        string id = Run("A", false);
        if (id == null) return 14;
        if (Read(Request) != id) return 0;
        try
        {
            // Exclude an in-flight extraction before publishing the trial.
            // The transport refuses to stage while active is trial or B.
            using (Exclusive("staging.lock", FileShare.None))
            {
                Publish(Active, "trial");
                File.Delete(Request);
                Checkpoint("trial B");
            }
        }
        catch (Exception e)
        {
            Log("trial-error " + e.Message);
            Rollback("blocked");
            return Run("A", false) != null ? 0 : 14;
        }
        if (Run("B", true) != null) return 0;
        Rollback("failed");
        return Run("A", false) != null ? 0 : 14;
    }

    [STAThread]
    public static int Main(string[] args)
    {
        SetErrorMode(0x8003); // Avoid Windows loader error dialogs on bad DLLs.
        try
        {
            if (args.Length != 0) return Transport.Run(Root, args);
            EnsureDirectory(State);
            FileStream lease;
            // .NET Framework CreateProcess with UseShellExecute=false passes
            // the inheritable exclusive handle to Flutter. If this supervisor
            // is interrupted, the child still prevents a concurrent writer.
            try { lease = Exclusive("exclusive", FileShare.Inheritable); }
            catch (IOException e)
            {
                if ((e.HResult & 0xffff) != 32) throw;
                Log("busy");
                return 13;
            }
            using (lease) return Supervise();
        }
        catch (Exception e)
        {
            Log("error " + e.Message);
            return 16;
        }
    }
}
