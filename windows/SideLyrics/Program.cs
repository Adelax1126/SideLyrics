using System.Globalization;
using System.Windows;

namespace SideLyrics;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args.Length >= 1 && args[0] == "--status")
        {
            Cli.Attach();
            return StatusCommand.Run(args);
        }
        if (args.Length >= 3 && args[0] == "--fetch")
        {
            // Developer check: SideLyrics --fetch <title> <artist> [seconds] [QQMusic | Netease]
            Cli.Attach();
            var track = new Track(args[1], args[2], "", args.Length > 3 ? double.Parse(args[3], CultureInfo.InvariantCulture) : 0,
                                  args.Length > 4 && Enum.TryParse<Player>(args[4], true, out var p) ? p : Player.QQMusic);
            var lyrics = new LyricFetcher().Fetch(track).GetAwaiter().GetResult();
            if (lyrics == null) Console.WriteLine("no lyrics");
            else foreach (var line in lyrics.Lines)
                Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "[{0,7:0.00} +{1,5:0.00}] {2}  ({3} words)",
                                                line.Start, line.Duration, line.Text, line.Words.Count));
            return 0;
        }
        if (args.Length >= 1 && args[0] == "--elog")
        {
            Cli.Attach();
            return ElogCommand.Run(args);
        }
        if (args.Length >= 2 && args[0] == "--snapshot")
        {
            Cli.Attach();
            return SnapshotCommand.Run(args);
        }

        int report = Array.IndexOf(args, "--report");
        if (report >= 0 && report + 1 < args.Length) Log.ReportTo(args[report + 1]);

        // One overlay per user session.
        using var single = new Mutex(true, @"Local\SideLyrics.Overlay", out bool first);
        if (!first) return 0;
        System.Windows.Forms.Application.EnableVisualStyles();
        // Exceptions in the tray / settings menus (WinForms) are logged, not shown as a dialog.
        System.Windows.Forms.Application.SetUnhandledExceptionMode(System.Windows.Forms.UnhandledExceptionMode.CatchException);
        System.Windows.Forms.Application.ThreadException += (_, e) => Log.Write($"menu exception: {e.Exception}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write($"fatal: {e.ExceptionObject}");
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Write($"task exception: {e.Exception}"); e.SetObserved(); };
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        AppController? controller = null;
        app.Startup += (_, _) => controller = new AppController();
        app.Exit += (_, _) => controller?.Dispose();
        app.DispatcherUnhandledException += (_, e) => { Log.Write($"unhandled: {e.Exception}"); e.Handled = true; };
        return app.Run();
    }
}
