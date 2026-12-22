using System.IO;
using System.Windows;

namespace MCSource.App;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
#if NET9_0_OR_GREATER
        ThemeMode = ThemeMode.System; // Windows 11 look, with light and dark mode
#endif
        DispatcherUnhandledException += (_, args) =>
        {
            args.Handled = true;
            MessageBox.Show(args.Exception.Message, "MCSource", MessageBoxButton.OK, MessageBoxImage.Error);
        };
        var window = new MainWindow();
        MainWindow = window;
        window.Show();
        if (e.Args is ["--self-test", var output]) _ = SelfTest.RunAsync(window, Path.GetFullPath(output));
    }
}
