// مضيف خدمة Windows للسيرفر المركزي (CS8).
//
// يشغّل برنامج السيرفر كعملية فرعية، يعيد تشغيله عند الانهيار (بحد)، ويوقفه
// بأمان عبر ملف طلب إيقاف يراقبه السيرفر (`--stop-file`). لا يحمل أي سر ولا
// يكتب وسائط التشغيل في السجل.
//
//   MilanoServerHost.exe [--console] --exe <server.exe> --stop-file <file>
//                        --log <file> -- <وسائط السيرفر>
//
// --console: تشغيل في الطرفية للاختبار؛ ينتهي عند إغلاق stdin أو سطر منه.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.ServiceProcess;
using System.Text;
using System.Threading;

namespace Milano
{
    internal sealed class HostOptions
    {
        public string Exe;
        public string StopFile;
        public string Log;
        public bool Console;
        public int RestartDelayMs = 5000;
        public int StopTimeoutMs = 30000;
        public List<string> ChildArgs = new List<string>();

        public static HostOptions Parse(string[] args)
        {
            var o = new HostOptions();
            for (var i = 0; i < args.Length; i++)
            {
                if (args[i] == "--")
                {
                    for (var j = i + 1; j < args.Length; j++) o.ChildArgs.Add(args[j]);
                    break;
                }
                if (args[i] == "--console") o.Console = true;
                else if (args[i] == "--exe") o.Exe = args[++i];
                else if (args[i] == "--stop-file") o.StopFile = args[++i];
                else if (args[i] == "--log") o.Log = args[++i];
                else if (args[i] == "--restart-delay-ms") o.RestartDelayMs = int.Parse(args[++i]);
                else if (args[i] == "--stop-timeout-ms") o.StopTimeoutMs = int.Parse(args[++i]);
                else throw new ArgumentException("unknown option");
            }
            if (o.Exe == null || o.StopFile == null || o.Log == null)
                throw new ArgumentException("--exe, --stop-file and --log are required");
            return o;
        }
    }

    internal sealed class Supervisor
    {
        // أكثر من MaxCrashes انهياراً خلال النافذة = توقف نهائي بدل حلقة لا تنتهي.
        private const int MaxCrashes = 5;
        private static readonly TimeSpan CrashWindow = TimeSpan.FromMinutes(10);

        private readonly HostOptions _options;
        private readonly ManualResetEvent _stop = new ManualResetEvent(false);
        private readonly Queue<DateTime> _crashes = new Queue<DateTime>();
        private Thread _thread;

        public Action GaveUp;

        public Supervisor(HostOptions options) { _options = options; }

        public void Start()
        {
            _thread = new Thread(Run) { IsBackground = false };
            _thread.Start();
        }

        public void Stop()
        {
            _stop.Set();
            if (_thread != null) _thread.Join(_options.StopTimeoutMs + 10000);
        }

        private void Run()
        {
            while (!_stop.WaitOne(0))
            {
                if (File.Exists(_options.StopFile)) File.Delete(_options.StopFile);
                Process child = null;
                try
                {
                    child = Process.Start(new ProcessStartInfo
                    {
                        FileName = _options.Exe,
                        Arguments = Join(_options.ChildArgs),
                        UseShellExecute = false,
                        CreateNoWindow = true,
                    });
                    Log("started pid=" + child.Id);
                    while (!child.WaitForExit(200))
                    {
                        if (!_stop.WaitOne(0)) continue;
                        File.WriteAllText(_options.StopFile, "stop");
                        if (!child.WaitForExit(_options.StopTimeoutMs))
                        {
                            Log("stop timeout; killing");
                            child.Kill();
                            child.WaitForExit();
                        }
                        break;
                    }
                    Log("exited code=" + child.ExitCode);
                    // خطأ استخدام (64): إعادة التشغيل لن تصلحه.
                    if (!_stop.WaitOne(0) && child.ExitCode == 64)
                    {
                        GiveUp("usage error");
                        return;
                    }
                }
                catch (Exception error)
                {
                    Log("start failed: " + error.GetType().Name);
                }
                finally
                {
                    if (child != null) child.Dispose();
                }
                if (_stop.WaitOne(0)) break;

                var now = DateTime.UtcNow;
                _crashes.Enqueue(now);
                while (now - _crashes.Peek() > CrashWindow) _crashes.Dequeue();
                if (_crashes.Count > MaxCrashes)
                {
                    GiveUp("too many restarts");
                    return;
                }
                if (_stop.WaitOne(_options.RestartDelayMs)) break;
            }
            if (File.Exists(_options.StopFile)) File.Delete(_options.StopFile);
            Log("stopped");
        }

        private void GiveUp(string reason)
        {
            Log("giving up: " + reason);
            if (GaveUp != null) GaveUp();
        }

        private void Log(string line)
        {
            var stamped = DateTime.UtcNow.ToString("o") + " " + line + Environment.NewLine;
            try { File.AppendAllText(_options.Log, stamped); }
            catch (IOException) { }
        }

        // اقتباس وسائط Windows القياسي.
        private static string Join(IEnumerable<string> args)
        {
            var result = new StringBuilder();
            foreach (var arg in args)
            {
                if (result.Length > 0) result.Append(' ');
                result.Append('"');
                var slashes = 0;
                foreach (var c in arg)
                {
                    if (c == '\\') { slashes++; continue; }
                    result.Append('\\', c == '"' ? slashes * 2 + 1 : slashes);
                    slashes = 0;
                    result.Append(c);
                }
                result.Append('\\', slashes * 2);
                result.Append('"');
            }
            return result.ToString();
        }
    }

    internal sealed class HostService : ServiceBase
    {
        private readonly Supervisor _supervisor;

        public HostService(Supervisor supervisor)
        {
            ServiceName = "MilanoServer";
            CanShutdown = true;
            _supervisor = supervisor;
            // خروج بخطأ حتى تطبق إعدادات الاسترداد في SCM.
            _supervisor.GaveUp = () => Environment.Exit(1);
        }

        protected override void OnStart(string[] args) { _supervisor.Start(); }

        protected override void OnStop()
        {
            RequestAdditionalTime(45000);
            _supervisor.Stop();
        }

        protected override void OnShutdown() { OnStop(); }
    }

    internal static class Program
    {
        private static int Main(string[] args)
        {
            HostOptions options;
            try { options = HostOptions.Parse(args); }
            catch (Exception)
            {
                Console.Error.WriteLine("usage error");
                return 64;
            }
            var supervisor = new Supervisor(options);
            if (!options.Console)
            {
                ServiceBase.Run(new HostService(supervisor));
                return 0;
            }
            var gaveUp = false;
            supervisor.GaveUp = () => gaveUp = true;
            supervisor.Start();
            Console.ReadLine();
            supervisor.Stop();
            return gaveUp ? 1 : 0;
        }
    }
}
