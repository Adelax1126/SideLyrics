using System.Globalization;
using System.Windows;
using System.Windows.Media;

namespace SideLyrics;

/// Draws the lyrics with a karaoke fill on the current line, in one of three layouts:
/// a single line, two staggered lines, or a scrolling multi-line column ("竖屏").
sealed class LyricView : FrameworkElement
{
    Lyrics? lyrics;
    string placeholder = "";
    DisplayMode mode = DisplayMode.Vertical;
    double fontSize = 24;

    public Lyrics? Lyrics { get => lyrics; set { lyrics = value; ResetLayout(); } }
    public string Placeholder { get => placeholder; set { placeholder = value; ResetLayout(); } }
    public DisplayMode Mode { get => mode; set { mode = value; ResetLayout(); } }
    public double LyricFontSize { get => fontSize; set { fontSize = value; ResetLayout(); } }
    public Color HighlightColor { get; set; } = Color.FromRgb(0xF0, 0x4B, 0x5A);
    public Color TextColor { get; set; } = Colors.White;
    /// When set, glyphs get a crisp outline in this colour, which keeps them readable on
    /// backdrops of any brightness (a soft shadow alone only works against its opposite).
    public Color? OutlineColor { get; set; }
    public Func<double> Position { get; set; } = () => 0;
    public Func<bool> IsPlaying { get; set; } = () => false;

    /// One laid-out row: its glyph outline and where each UTF-16 index of the row sits.
    sealed record Row(Geometry Geometry, int Start, int Length, double Width, double Height, double[] Offsets);

    readonly Dictionary<(int Index, bool Bold, double Wrap), Row[]> layouts = new();
    (double Wrap, double[] Tops, double[] Heights)? columnMetrics;
    double? scrollY;
    bool scrolling;
    int drawnIndex = -1;
    TimeSpan lastFrame;
    double frameDelta;

    static readonly FontFamily Family = new("Microsoft YaHei UI, Microsoft YaHei, Segoe UI");
    static readonly Typeface Regular = new(Family, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
    static readonly Typeface Bold = new(Family, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

    const double HorizontalPadding = 16;
    double RowHeight => Math.Ceiling(fontSize * 1.32);
    double WrappedRowGap => Math.Round(fontSize * 0.12);
    double LineGap => Math.Round(fontSize * 0.95);
    double DoubleRowGap => Math.Round(fontSize * 0.3);

    /// Height the view needs in the single / double line layouts.
    public double HorizontalContentHeight(DisplayMode m) => (m == DisplayMode.Double ? RowHeight * 2 + DoubleRowGap : RowHeight) + 12;

    public LyricView()
    {
        IsHitTestVisible = false;
        Loaded += (_, _) => CompositionTarget.Rendering += OnFrame;
        Unloaded += (_, _) => CompositionTarget.Rendering -= OnFrame;
    }

    void OnFrame(object? sender, EventArgs e)
    {
        var time = ((RenderingEventArgs)e).RenderingTime;
        if (time == lastFrame) return;
        frameDelta = Math.Min((time - lastFrame).TotalSeconds, 0.1);
        lastFrame = time;
        if (!IsVisible || lyrics == null || lyrics.Lines.Count == 0) return;
        if (IsPlaying() || scrolling || lyrics.CurrentIndex(Position()) != drawnIndex) InvalidateVisual();
    }

    public void Redraw() => InvalidateVisual();

    void ResetLayout()
    {
        layouts.Clear();
        columnMetrics = null;
        scrollY = null;
        InvalidateVisual();
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo info)
    {
        base.OnRenderSizeChanged(info);
        InvalidateVisual();
    }

    // MARK: Text layout

    double PixelsPerDip => VisualTreeHelper.GetDpi(this).PixelsPerDip;

    FormattedText Formatted(string text, bool bold) =>
        new(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, bold ? Bold : Regular, fontSize, Brushes.Black, PixelsPerDip);

    /// X offset of every UTF-16 index of `text` (and of its end).
    static double[] Offsets(FormattedText formatted, string text)
    {
        var offsets = new double[text.Length + 1];
        for (int i = 0; i < text.Length; i++)
        {
            var bounds = formatted.BuildHighlightGeometry(new Point(0, 0), i, 1)?.Bounds;
            offsets[i] = bounds is Rect r && !r.IsEmpty ? r.Left : i > 0 ? offsets[i - 1] : 0;
        }
        offsets[text.Length] = formatted.WidthIncludingTrailingWhitespace;
        for (int i = 1; i <= text.Length; i++) offsets[i] = Math.Max(offsets[i], offsets[i - 1]);
        return offsets;
    }

    /// Rows of a line, wrapped to `wrap` when it is above zero. `index` is -1 for the placeholder.
    Row[] Rows(string text, int index, bool bold, double wrap)
    {
        var key = (index, bold, wrap);
        if (layouts.TryGetValue(key, out var cached)) return cached;
        var ranges = new List<(int Start, int Length)>();
        if (wrap > 0 && text.Length > 0)
        {
            // Breaks are always computed with the bold face so that a line keeps its rows
            // (and the column its geometry) when it becomes the current line.
            var offsets = Offsets(Formatted(text, true), text);
            int start = 0;
            while (start < text.Length)
            {
                int end = start + 1;
                while (end < text.Length && offsets[end + 1] - offsets[start] <= wrap) end++;
                if (end < text.Length && IsWordChar(text[end - 1]) && IsWordChar(text[end]))
                {
                    // Do not split a Latin word when the row has a space to break at.
                    int space = text.LastIndexOf(' ', end - 1, end - start);
                    if (space > start) end = space + 1;
                }
                if (end < text.Length && char.IsHighSurrogate(text[end - 1])) end++;
                ranges.Add((start, end - start));
                start = end;
            }
        }
        else
        {
            ranges.Add((0, text.Length));
        }
        var rows = ranges.Select(range =>
        {
            var piece = text.Substring(range.Start, range.Length);
            var formatted = Formatted(piece, bold);
            var geometry = formatted.BuildGeometry(new Point(0, 0));
            geometry.Freeze();
            return new Row(geometry, range.Start, range.Length, formatted.Width, formatted.Height, Offsets(formatted, piece));
        }).ToArray();
        layouts[key] = rows;
        return rows;
    }

    static bool IsWordChar(char c) => c < 0x2E80 && char.IsLetterOrDigit(c);

    /// X offset inside `row` up to which the karaoke fill reaches for a line-level fill index.
    static double FillX(Row row, double fill)
    {
        double local = fill - row.Start;
        if (local <= 0) return 0;
        if (local >= row.Length) return row.Width;
        int index = (int)local;
        double x0 = row.Offsets[index], x1 = index + 1 >= row.Length ? row.Width : row.Offsets[index + 1];
        return Math.Min(x0 + (x1 - x0) * (local - index), row.Width);
    }

    // MARK: Drawing

    protected override void OnRender(DrawingContext dc)
    {
        double dt = frameDelta;
        frameDelta = 0;
        var content = new Rect(HorizontalPadding, 0, Math.Max(ActualWidth - HorizontalPadding * 2, 0), ActualHeight);
        if (content.Width <= 20) return;
        if (lyrics == null || lyrics.Lines.Count == 0)
        {
            DrawPlaceholder(dc, content);
            return;
        }
        double time = Position();
        int current = lyrics.CurrentIndex(time);
        double fill = lyrics.Lines[current].FillIndex(time);
        drawnIndex = current;
        switch (mode)
        {
            case DisplayMode.Single:
                var slot = new Rect(content.X, ActualHeight / 2 - RowHeight / 2, content.Width, RowHeight);
                DrawSingleRow(dc, lyrics.Lines[current].Text, current, slot, Align.Center, fill, TextColor);
                break;
            case DisplayMode.Double:
                var slots = DoubleSlots(content);
                int next = current + 1;
                DrawSingleRow(dc, lyrics.Lines[current].Text, current, slots[current % 2],
                              current % 2 == 0 ? Align.Left : Align.Right, fill, TextColor);
                if (next < lyrics.Lines.Count)
                    DrawSingleRow(dc, lyrics.Lines[next].Text, next, slots[next % 2], next % 2 == 0 ? Align.Left : Align.Right,
                                  null, WithAlpha(TextColor, 0.72));
                break;
            default:
                DrawColumn(dc, lyrics, current, fill, content, dt);
                break;
        }
    }

    enum Align { Left, Center, Right }

    Rect[] DoubleSlots(Rect content)
    {
        double gap = DoubleRowGap, mid = ActualHeight / 2;
        return new[] { new Rect(content.X, mid - gap / 2 - RowHeight, content.Width, RowHeight),
                       new Rect(content.X, mid + gap / 2, content.Width, RowHeight) };
    }

    void DrawPlaceholder(DrawingContext dc, Rect content)
    {
        if (placeholder.Length == 0) return;
        var color = WithAlpha(TextColor, 0.85);
        switch (mode)
        {
            case DisplayMode.Single:
                DrawSingleRow(dc, placeholder, -1, new Rect(content.X, ActualHeight / 2 - RowHeight / 2, content.Width, RowHeight),
                              Align.Center, null, color);
                break;
            case DisplayMode.Double:
                DrawSingleRow(dc, placeholder, -1, DoubleSlots(content)[0], Align.Left, null, color);
                break;
            default:
                double top = ActualHeight * 0.38 - RowHeight / 2;
                foreach (var row in Rows(placeholder, -1, true, content.Width))
                {
                    DrawRow(dc, row, content.X, top, 0, color, null);
                    top += RowHeight + WrappedRowGap;
                }
                break;
        }
    }

    /// One unwrapped row; when it is wider than the slot it scrolls to keep the fill in view.
    void DrawSingleRow(DrawingContext dc, string text, int index, Rect slot, Align align, double? fill, Color color)
    {
        var row = Rows(text, index, true, 0).FirstOrDefault();
        if (row == null) return;
        double filled = fill is double f ? FillX(row, f) : 0;
        double x;
        if (row.Width <= slot.Width)
            x = align switch { Align.Left => slot.Left, Align.Center => slot.Left + (slot.Width - row.Width) / 2, _ => slot.Right - row.Width };
        else
            x = slot.Left - Math.Min(Math.Max(filled - slot.Width * 0.45, 0), row.Width - slot.Width);
        var clip = slot;
        clip.Inflate(8, 12);
        dc.PushClip(new RectangleGeometry(clip));
        DrawRow(dc, row, x, slot.Top, filled, color, fill == null ? null : HighlightColor);
        dc.Pop();
    }

    void DrawColumn(DrawingContext dc, Lyrics lyrics, int current, double fill, Rect content, double dt)
    {
        double wrap = content.Width;
        if (columnMetrics?.Wrap != wrap)
        {
            var tops = new double[lyrics.Lines.Count];
            var heights = new double[lyrics.Lines.Count];
            double y = 0;
            for (int i = 0; i < lyrics.Lines.Count; i++)
            {
                int count = Rows(lyrics.Lines[i].Text, i, true, wrap).Length;
                heights[i] = count * RowHeight + (count - 1) * WrappedRowGap;
                tops[i] = y;
                y += heights[i] + LineGap;
            }
            columnMetrics = (wrap, tops, heights);
            scrollY = null;
        }
        var metrics = columnMetrics.Value;

        // Ease the column so the current line sits a bit above the middle.
        double target = metrics.Tops[current] + metrics.Heights[current] / 2;
        double scroll = scrollY ?? target;
        scroll += (target - scroll) * (1 - Math.Exp(-dt * 7));
        scrolling = Math.Abs(target - scroll) > 0.3;
        if (!scrolling) scroll = target;
        scrollY = scroll;

        double anchor = ActualHeight * 0.38;
        double fadeZone = Math.Min(ActualHeight * 0.2, RowHeight * 3);
        for (int i = 0; i < lyrics.Lines.Count; i++)
        {
            double top = metrics.Tops[i] - scroll + anchor;
            if (top + metrics.Heights[i] <= -RowHeight || top >= ActualHeight + RowHeight) continue;
            bool isCurrent = i == current;
            int distance = Math.Abs(i - current);
            double dim = isCurrent ? 1 : distance == 1 ? 0.8 : distance == 2 ? 0.68 : 0.56;
            var rows = Rows(lyrics.Lines[i].Text, i, isCurrent, wrap);
            for (int r = 0; r < rows.Length; r++)
            {
                double rowTop = top + r * (RowHeight + WrappedRowGap);
                double center = rowTop + RowHeight / 2;
                double edge = isCurrent ? 1 : Math.Clamp(Math.Min(center, ActualHeight - center) / fadeZone, 0, 1);
                if (edge <= 0.02) continue;
                DrawRow(dc, rows[r], content.X, rowTop, isCurrent ? FillX(rows[r], fill) : 0,
                        WithAlpha(TextColor, dim * edge), isCurrent ? HighlightColor : null);
            }
        }
    }

    /// Draws `row` in the slot whose top is `slotTop`, its first `fill` DIPs in the highlight
    /// colour and the rest in `baseColor`.
    void DrawRow(DrawingContext dc, Row row, double x, double slotTop, double fill, Color baseColor, Color? highlight)
    {
        const double pad = 12;
        double y = Math.Round(slotTop + (RowHeight - row.Height) / 2);
        dc.PushTransform(new TranslateTransform(Math.Round(x), y));
        double alpha = baseColor.A / 255.0;
        if (OutlineColor is Color outline)
        {
            // Stroked first; the fills below cover its inner half.
            var pen = new Pen(new SolidColorBrush(WithAlpha(outline, outline.A / 255.0 * alpha)), Math.Max(2, fontSize * 0.13))
            {
                LineJoin = PenLineJoin.Round,
            };
            dc.DrawGeometry(null, pen, row.Geometry);
        }
        bool none = highlight == null || fill <= 0.01;
        bool full = !none && fill >= row.Width - 0.01;
        double split = Math.Clamp(fill, 0, row.Width);
        double height = row.Height + pad * 2;
        if (!full)
        {
            double from = none ? -pad : split;
            dc.PushClip(new RectangleGeometry(new Rect(from, -pad, row.Width + pad - from, height)));
            dc.DrawGeometry(new SolidColorBrush(baseColor), null, row.Geometry);
            dc.Pop();
        }
        if (!none && highlight is Color h)
        {
            double to = full ? row.Width + pad : split;
            dc.PushClip(new RectangleGeometry(new Rect(-pad, -pad, to + pad, height)));
            dc.DrawGeometry(new SolidColorBrush(h), null, row.Geometry);
            dc.Pop();
        }
        dc.Pop();
    }

    static Color WithAlpha(Color c, double alpha) => Color.FromArgb((byte)Math.Round(Math.Clamp(alpha, 0, 1) * 255), c.R, c.G, c.B);
}
