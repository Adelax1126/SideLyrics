using System.Globalization;

namespace SideLyrics;

static class TestMain
{
    static int Main(string[] args)
    {
        if (args.Length >= 3 && args[0] == "fetch")
        {
            var track = new Track(args[1], args[2], "", args.Length > 3 ? double.Parse(args[3], CultureInfo.InvariantCulture) : 0,
                                  args.Length > 4 && Enum.TryParse<Player>(args[4], true, out var p) ? p : Player.QQMusic);
            var lyrics = new LyricFetcher().Fetch(track).GetAwaiter().GetResult();
            if (lyrics == null) { Console.WriteLine("no lyrics"); return 1; }
            foreach (var line in lyrics.Lines)
                Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "[{0,7:0.00} +{1,5:0.00}] {2}  ({3} words)",
                                                line.Start, line.Duration, line.Text, line.Words.Count));
            return 0;
        }
        if (args.Length >= 2 && args[0] == "lrc")
        {
            var lyrics = Lyrics.ParseLrc(File.ReadAllText(args[1]));
            Console.WriteLine($"{lyrics?.Lines.Count ?? 0} lines");
            return 0;
        }
        if (args.Length >= 1 && args[0] == "elog") return ElogTests.Run();
        if (args.Length >= 2 && args[0] == "replay") return Replay.Run(args[1], args.Contains("-v"));
        return 2;
    }
}
