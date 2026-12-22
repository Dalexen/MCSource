using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Rendering;
using ICSharpCode.AvalonEdit.Search;
using MCSource.Core;

namespace MCSource.App;

/// <summary>One open file. Edits are saved automatically; the original text always stays available through Revert.</summary>
sealed class SourceEditor : TabItem
{
    static readonly UTF8Encoding Utf8 = new(false);
    readonly string file;
    readonly DispatcherTimer saveTimer = new() { Interval = TimeSpan.FromMilliseconds(600) };
    readonly JavaColorizer colorizer = new();
    bool dirty, loading;

    public string SourcePath { get; }
    public TextEditor Editor { get; }
    public event Action<SourceEditor>? Saved;
    public event Action<SourceEditor, string>? OpenType;
    public event Action<SourceEditor>? CloseRequested;

    public SourceEditor(string path, string file)
    {
        SourcePath = path;
        this.file = file;
        var dark = IsDark();
        Editor = new TextEditor
        {
            FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 13, ShowLineNumbers = true,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            Background = new SolidColorBrush(dark ? Color.FromRgb(30, 30, 30) : Colors.White),
            Foreground = new SolidColorBrush(dark ? Color.FromRgb(220, 220, 220) : Color.FromRgb(30, 30, 30)),
            LineNumbersForeground = Brushes.Gray, Padding = new Thickness(4, 4, 0, 0),
        };
        Editor.Options.IndentationSize = 3; // Vineflower indents by three spaces
        Editor.Options.ConvertTabsToSpaces = true;
        Editor.Options.EnableHyperlinks = Editor.Options.EnableEmailHyperlinks = false;
        System.Windows.Automation.AutomationProperties.SetName(Editor, "Source code");
        colorizer.Dark = dark;
        Editor.TextArea.TextView.LineTransformers.Add(colorizer);
        SearchPanel.Install(Editor); // Ctrl+F
        Load();
        Editor.TextChanged += (_, _) =>
        {
            colorizer.Update(Editor.Text);
            Editor.TextArea.TextView.Redraw();
            if (loading) return;
            dirty = true;
            saveTimer.Stop();
            saveTimer.Start();
        };
        saveTimer.Tick += (_, _) => Save();
        Editor.TextArea.PreviewMouseLeftButtonDown += (_, e) =>
        {
            if (Keyboard.Modifiers != ModifierKeys.Control || Editor.GetPositionFromPoint(e.GetPosition(Editor)) is not { } position) return;
            var word = WordAt(Editor.Document.GetOffset(position.Location));
            if (word.Length == 0 || !char.IsUpper(word[0])) return;
            e.Handled = true;
            OpenType?.Invoke(this, word);
        };

        var name = path[(path.LastIndexOf('/') + 1)..];
        var close = new Button { Content = "✕", Padding = new Thickness(4, 0, 4, 0), Margin = new Thickness(8, 0, 0, 0), BorderThickness = new Thickness(0), Background = Brushes.Transparent };
        System.Windows.Automation.AutomationProperties.SetName(close, "Close " + name);
        close.Click += (_, _) => CloseRequested?.Invoke(this);
        Header = new StackPanel { Orientation = Orientation.Horizontal, Children = { new TextBlock { Text = name, VerticalAlignment = VerticalAlignment.Center }, close } };
        ToolTip = path;
        Content = Editor;
    }

    static bool IsDark() => Microsoft.Win32.Registry.GetValue(
        @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0;

    string WordAt(int offset)
    {
        var text = Editor.Document;
        bool Part(int index) => index >= 0 && index < text.TextLength && (char.IsLetterOrDigit(text.GetCharAt(index)) || text.GetCharAt(index) is '_');
        int start = offset, end = offset;
        while (Part(start - 1)) start--;
        while (Part(end)) end++;
        return text.GetText(start, end - start);
    }

    public void Load()
    {
        saveTimer.Stop();
        loading = true;
        Editor.Text = File.ReadAllText(file);
        colorizer.Update(Editor.Text);
        loading = dirty = false;
    }

    public void Save()
    {
        saveTimer.Stop();
        if (!dirty) return;
        File.WriteAllText(file, Editor.Text, Utf8);
        dirty = false;
        Saved?.Invoke(this);
    }

    public void Reveal(int line)
    {
        if (line < 1 || line > Editor.Document.LineCount) return;
        var target = Editor.Document.GetLineByNumber(line);
        Editor.Select(target.Offset, target.Length);
        // The editor may only just have been added, so wait for its first layout.
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () => { Editor.ScrollToLine(line); Editor.TextArea.Focus(); });
    }
}

sealed class JavaColorizer : DocumentColorizingTransformer
{
    List<JavaSpan> spans = [];
    public bool Dark { get; set; }

    public void Update(string text) => spans = JavaHighlighter.Spans(text);

    protected override void ColorizeLine(DocumentLine line)
    {
        // Binary search for the first span that ends after the start of this line.
        int low = 0, high = spans.Count;
        while (low < high)
        {
            var middle = (low + high) / 2;
            if (spans[middle].Start + spans[middle].Length <= line.Offset) low = middle + 1; else high = middle;
        }
        for (; low < spans.Count && spans[low].Start < line.EndOffset; low++)
        {
            var span = spans[low];
            var brush = Brush(span.Token);
            ChangeLinePart(Math.Max(span.Start, line.Offset), Math.Min(span.Start + span.Length, line.EndOffset),
                part => part.TextRunProperties.SetForegroundBrush(brush));
        }
    }

    static SolidColorBrush Frozen(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    static readonly Dictionary<JavaToken, (Brush Light, Brush Dark)> Colors = new()
    {
        [JavaToken.Keyword] = (Frozen(173, 20, 87), Frozen(255, 122, 162)),
        [JavaToken.Type] = (Frozen(0, 105, 120), Frozen(94, 206, 214)),
        [JavaToken.String] = (Frozen(170, 40, 20), Frozen(255, 150, 125)),
        [JavaToken.Number] = (Frozen(20, 80, 190), Frozen(130, 175, 255)),
        [JavaToken.Comment] = (Frozen(105, 105, 105), Frozen(150, 150, 150)),
        [JavaToken.Annotation] = (Frozen(150, 85, 0), Frozen(255, 180, 90)),
        [JavaToken.Method] = (Frozen(75, 60, 180), Frozen(175, 160, 255)),
    };

    Brush Brush(JavaToken token) => Dark ? Colors[token].Dark : Colors[token].Light;
}
