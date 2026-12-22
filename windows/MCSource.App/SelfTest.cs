using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using MCSource.Core;

namespace MCSource.App;

/// <summary>
/// Used by CI: "MCSource.exe --self-test folder" drives the real window with a downloaded version
/// (prepared beforehand), saves pictures of it and exits with 0 when every step worked.
/// </summary>
static class SelfTest
{
    public static async Task RunAsync(MainWindow window, string output)
    {
        Directory.CreateDirectory(output);
        var log = new List<string>();
        void Check(bool passed, string step)
        {
            log.Add((passed ? "ok    " : "FAIL  ") + step);
            if (!passed) throw new InvalidOperationException(step);
        }
        var code = 1;
        try
        {
            while (window.Loading is null) await Task.Delay(50);
            await window.Loading;
            await Picture(window, output, "start");
            window.FilterBox.SelectedIndex = 1;
            Check(window.VersionList.Items.Count > 400, "snapshots are listed");
            window.FilterBox.SelectedIndex = 3;
            Check(window.VersionList.Items.Count == 1, "the downloaded version is listed");
            window.VersionList.SelectedIndex = 0;
            while (window.Current?.Tree is null) await Task.Delay(100);
            var project = window.Current;
            Check(project.Paths.Count > 0, "source files are listed");

            var editor = window.OpenFile(project.Paths.Order().First())!;
            editor.Editor.Document.Insert(0, "broken ");
            var failed = await window.BuildAsync(BuildMode.Changes);
            Check(failed is { Jar: null, Diagnostics.Count: > 0 }, "a broken edit is reported");
            Check(project.Edited.Count == 1, "the edit is listed");
            await Picture(window, output, "error");

            editor.Editor.Document.Replace(0, "broken ".Length, "/* edited */ ");
            var built = await window.BuildAsync(BuildMode.Changes);
            Check(built?.Jar is not null, "the fixed edit compiles");
            window.RevertActive();
            Check(project.Edited.Count == 0, "revert restores the file");
            var full = await window.BuildAsync(BuildMode.Everything);
            Check(full?.Jar is not null && full.CompiledFiles > 0, "everything compiles");
            Check(Directory.GetFiles(project.Workspace.Export(output, "export"), "*.java", SearchOption.AllDirectories).Length == project.Paths.Count, "the source is saved to a folder");
            code = 0;
        }
        catch (Exception error) { log.Add(error.ToString()); }
        File.WriteAllLines(Path.Combine(output, "result.txt"), log);
        Application.Current.Shutdown(code);
    }

    static async Task Picture(Window window, string folder, string name)
    {
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        var content = (FrameworkElement)window.Content;
        var bitmap = new RenderTargetBitmap((int)content.ActualWidth, (int)content.ActualHeight, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(content);
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(bitmap) } };
        using var stream = File.Create(Path.Combine(folder, name + ".png"));
        encoder.Save(stream);
    }
}
