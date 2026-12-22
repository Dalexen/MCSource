using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Media;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Navigation;
using MCSource.Core;
using Microsoft.Win32;

namespace MCSource.App;

public partial class MainWindow : Window
{
    public static readonly RoutedCommand SaveCommand = new(), ExportCommand = new(), CloseFileCommand = new(),
        CompileEditsCommand = new(), CompileAllCommand = new();

    /// <summary>One version and side. Tabs are kept, so switching versions loses nothing.</summary>
    internal sealed class Project(string id, GameSide side, Workspace workspace)
    {
        public string Id => id;
        public GameSide Side => side;
        public Workspace Workspace => workspace;
        public HashSet<string> Paths = [];
        public SortedSet<string> Edited = new(StringComparer.Ordinal);
        public List<FileNode>? Tree;
        public List<SourceEditor> Editors = [];
        public SourceEditor? Active;
        public string? Jar;
    }

    readonly Storage storage = new();
    readonly Dictionary<(string, GameSide), Project> projects = [];
    readonly Dictionary<(string, GameSide), string> failures = [];
    List<GameVersion> versions = [];
    HashSet<string> ready = [];
    Project? project;
    GameVersion? selected;
    (string Id, GameSide Side)? job; // one download at a time: decompiling needs several gigabytes of memory
    CancellationTokenSource? jobCancel, buildCancel, searchCancel;
    bool switching;

    internal Project? Current => project;
    internal Task? Loading { get; private set; }
    internal Storage Storage => storage;
    GameSide Side => SideBox.SelectedIndex == 1 ? GameSide.Server : GameSide.Client;
    string EulaMarker => Path.Combine(storage.Root, "eula-accepted");

    public MainWindow()
    {
        InitializeComponent();
        Bind(SaveCommand, SaveAll, () => true);
        Bind(ExportCommand, ExportSource, () => project is not null);
        Bind(CloseFileCommand, () => CloseEditor(project!.Active!), () => project?.Active is not null);
        Bind(CompileEditsCommand, () => _ = BuildAsync(BuildMode.Changes), () => project is not null && buildCancel is null);
        Bind(CompileAllCommand, () => _ = BuildAsync(BuildMode.Everything), () => project is not null && buildCancel is null);
        EulaBox.IsChecked = File.Exists(EulaMarker);
        Loaded += (_, _) => Loading = LoadVersionsAsync();
        Closing += OnClosing;
    }

    void Bind(ICommand command, Action run, Func<bool> can) =>
        CommandBindings.Add(new CommandBinding(command, (_, _) => run(), (_, e) => e.CanExecute = can()));

    void OnClosing(object? sender, CancelEventArgs e)
    {
        SaveAll();
        jobCancel?.Cancel();
        buildCancel?.Cancel();
    }

    void SaveAll()
    {
        foreach (var editor in projects.Values.SelectMany(item => item.Editors)) editor.Save();
    }

    // Versions

    async Task LoadVersionsAsync()
    {
        try
        {
            versions = await VersionCatalog.LoadAsync(storage);
            ListStatus.Visibility = Visibility.Collapsed;
        }
        catch (Exception error)
        {
            ListStatus.Text = "The version list could not be loaded. " + error.Message;
        }
        RefreshVersions();
        if (VersionList.SelectedItem is null)
            VersionList.SelectedItem = VersionList.Items.Cast<VersionRow>().FirstOrDefault(row => row.IsReady) ?? VersionList.Items.Cast<VersionRow>().FirstOrDefault();
    }

    internal void RefreshVersions()
    {
        if (VersionList is null) return; // still loading the window
        ready = storage.ReadyVersions(Side);
        var query = VersionQuery.Text.Trim();
        var rows = versions.Where(version => FilterBox.SelectedIndex switch
        {
            0 => version.IsRelease,
            1 => version.IsSnapshot,
            3 => ready.Contains(version.Id),
            _ => true,
        } && version.Id.Contains(query, StringComparison.OrdinalIgnoreCase)).Select(version => new VersionRow(version, ready.Contains(version.Id))).ToList();
        switching = true; // a filtered-out selection stays open
        VersionList.ItemsSource = rows;
        VersionList.SelectedItem = rows.FirstOrDefault(row => row.Version.Id == selected?.Id);
        switching = false;
    }

    void FilterChanged(object sender, RoutedEventArgs e) => RefreshVersions();

    void SideChanged(object sender, SelectionChangedEventArgs e)
    {
        if (VersionList is null) return;
        RefreshVersions();
        _ = ShowSelectionAsync();
    }

    void VersionSelected(object sender, SelectionChangedEventArgs e)
    {
        if (switching || VersionList.SelectedItem is not VersionRow row) return;
        selected = row.Version;
        _ = ShowSelectionAsync();
    }

    async Task ShowSelectionAsync()
    {
        SaveAll();
        if (selected is null) return;
        Title = $"Minecraft {selected.Id} - MCSource";
        if (ready.Contains(selected.Id)) await OpenProjectAsync(selected.Id, Side);
        else { project = null; ShowOverview(); }
    }

    void VersionMenuOpened(object sender, RoutedEventArgs e) => ExportItem.IsEnabled = DeleteItem.IsEnabled = project is not null;

    void DeleteClicked(object sender, RoutedEventArgs e)
    {
        if (project is not { } target) return;
        var answer = MessageBox.Show(this, "Your edits and compiled jars for this version are deleted too. This cannot be undone.",
            $"Delete the source of {target.Id}?", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel);
        if (answer != MessageBoxResult.OK) return;
        if (buildCancel is not null) { Tell("Stop compiling before deleting this version."); return; }
        target.Workspace.Remove();
        projects.Remove((target.Id, target.Side));
        RefreshVersions();
        _ = ShowSelectionAsync();
    }

    // Downloading

    void ShowOverview()
    {
        ProjectPanel.Visibility = Visibility.Collapsed;
        Overview.Visibility = Visibility.Visible;
        OverviewTitle.Text = $"Minecraft {selected!.Id}";
        var working = job == (selected.Id, Side);
        StartPanel.Visibility = working ? Visibility.Collapsed : Visibility.Visible;
        ProgressPanel.Visibility = working ? Visibility.Visible : Visibility.Collapsed;
        FailureText.Text = failures.GetValueOrDefault((selected.Id, Side));
        FailureText.Visibility = string.IsNullOrEmpty(FailureText.Text) ? Visibility.Collapsed : Visibility.Visible;
        WaitText.Text = job is { } other ? $"Available once {other.Id} is finished." : "";
        DownloadButton.IsEnabled = EulaBox.IsChecked == true && job is null;
    }

    void EulaClicked(object sender, RoutedEventArgs e)
    {
        Directory.CreateDirectory(storage.Root);
        if (EulaBox.IsChecked == true) File.WriteAllText(EulaMarker, ""); else File.Delete(EulaMarker);
        ShowOverview();
    }

    async void DownloadClicked(object sender, RoutedEventArgs e)
    {
        if (selected is not { } version || job is not null) return;
        var key = (version.Id, Side);
        failures.Remove(key);
        job = key;
        jobCancel = new CancellationTokenSource();
        ShowOverview();
        var progress = new Progress<PrepareProgress>(ShowProgress);
        var last = new PrepareProgress(PrepareStage.Metadata, null);
        void Report(PrepareProgress value)
        {
            // Thousands of updates arrive; only visible steps are passed to the window.
            if (value.Stage == last.Stage && value.Fraction - last.Fraction < 0.005) return;
            last = value;
            ((IProgress<PrepareProgress>)progress).Report(value);
        }
        try { await Task.Run(() => new SourcePreparer(storage).PrepareAsync(version, key.Side, Report, jobCancel.Token)); }
        catch (OperationCanceledException) { }
        catch (Exception error) { failures[key] = error.Message; }
        job = null;
        jobCancel = null;
        RefreshVersions();
        if (project is null) await ShowSelectionAsync();
    }

    void ShowProgress(PrepareProgress value)
    {
        ProgressText.Text = value.Stage switch
        {
            PrepareStage.Metadata => "Reading version details",
            PrepareStage.Game => "Downloading the game",
            PrepareStage.Libraries => "Collecting libraries",
            PrepareStage.Remap => "Applying Mojang's names",
            _ => "Decompiling to Java",
        } + (value.Fraction is { } fraction ? $" ({fraction:P0})" : "");
        Progress.IsIndeterminate = value.Fraction is null;
        Progress.Value = value.Fraction ?? 0;
    }

    void CancelDownloadClicked(object sender, RoutedEventArgs e) => jobCancel?.Cancel();

    void OpenLink(object sender, RequestNavigateEventArgs e) => Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true });

    // Project

    internal async Task OpenProjectAsync(string id, GameSide side)
    {
        if (!projects.TryGetValue((id, side), out var target))
            projects[(id, side)] = target = new Project(id, side, storage.Workspace(id, side));
        project = target;
        Overview.Visibility = Visibility.Collapsed;
        ProjectPanel.Visibility = Visibility.Visible;
        ProjectTitle.Text = $"Minecraft {id} {(side == GameSide.Client ? "client" : "server")}";
        var active = target.Active;
        Editors.Items.Clear();
        foreach (var editor in target.Editors) Editors.Items.Add(editor);
        Editors.SelectedItem = active;
        FileTree.ItemsSource = target.Tree;
        FileQuery.Clear();
        TextQuery.Clear();
        if (buildCancel is null) BuildRow.Height = new GridLength(0);
        ShowEditorState();
        // Read again each time, which also picks up edits made in other programs.
        var (paths, tree, changes) = await Task.Run(() =>
        {
            var list = target.Workspace.SourcePaths();
            return (list, FileNode.Tree(list), target.Workspace.FindChanges());
        });
        target.Paths = [.. paths];
        target.Tree = tree;
        target.Edited = new(changes.Modified.Concat(changes.Deleted), StringComparer.Ordinal);
        if (project != target) return;
        FileTree.ItemsSource = tree;
        ShowEditorState();
        CommandManager.InvalidateRequerySuggested();
    }

    void ShowEditorState()
    {
        EditedTab.Header = $"Edited ({project!.Edited.Count})";
        EditedList.ItemsSource = project.Edited.Select(PathRow.File).ToList();
        var active = project.Active;
        EditorPanel.Visibility = active is null ? Visibility.Collapsed : Visibility.Visible;
        EmptyText.Visibility = active is null ? Visibility.Visible : Visibility.Collapsed;
        PathText.Text = active?.SourcePath;
        RevertButton.Visibility = active is not null && project.Edited.Contains(active.SourcePath) ? Visibility.Visible : Visibility.Collapsed;
    }

    internal SourceEditor? OpenFile(string path, int line = 0)
    {
        if (project is not { } owner || !File.Exists(owner.Workspace.SourceFile(path))) return null;
        var editor = owner.Editors.Find(item => item.SourcePath == path);
        if (editor is null)
        {
            editor = new SourceEditor(path, owner.Workspace.SourceFile(path));
            editor.Saved += item =>
            {
                if (owner.Workspace.IsChanged(item.SourcePath)) owner.Edited.Add(item.SourcePath); else owner.Edited.Remove(item.SourcePath);
                if (project == owner) ShowEditorState();
            };
            editor.CloseRequested += CloseEditor;
            editor.OpenType += (item, type) =>
            {
                if (JavaNavigation.FindFile(type, item.SourcePath, item.Editor.Text, owner.Paths) is { } target) OpenFile(target);
                else SystemSounds.Beep.Play(); // a Java or library class: there is no source to show
            };
            owner.Editors.Add(editor);
            Editors.Items.Add(editor);
        }
        Editors.SelectedItem = editor;
        if (line > 0) editor.Reveal(line);
        return editor;
    }

    void CloseEditor(SourceEditor editor)
    {
        editor.Save();
        project?.Editors.Remove(editor);
        Editors.Items.Remove(editor);
    }

    void EditorSelected(object sender, SelectionChangedEventArgs e)
    {
        if (e.OriginalSource != Editors || project is null) return;
        // Clearing the tabs while switching versions also lands here; only a real choice counts.
        if (Editors.SelectedItem is SourceEditor editor) project.Active = editor;
        else if (project.Editors.Count == 0) project.Active = null;
        ShowEditorState();
    }

    internal void RevertActive()
    {
        if (project?.Active is not { } editor) return;
        project.Workspace.Revert(editor.SourcePath);
        editor.Load();
        project.Edited.Remove(editor.SourcePath);
        ShowEditorState();
    }

    void RevertClicked(object sender, RoutedEventArgs e) => RevertActive();

    void TreeSelected(object sender, RoutedPropertyChangedEventArgs<object> e)
    {
        if (e.NewValue is FileNode { Path: { } path }) OpenFile(path);
    }

    void PathSelected(object sender, SelectionChangedEventArgs e)
    {
        if (((ListBox)sender).SelectedItem is PathRow row) OpenFile(row.Path, row.Line);
    }

    void FileQueryChanged(object sender, TextChangedEventArgs e)
    {
        var query = FileQuery.Text.Trim();
        FileTree.Visibility = query.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        FileMatches.Visibility = query.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (query.Length == 0 || project is null) return;
        FileMatches.ItemsSource = project.Paths.Where(path => path.Contains(query, StringComparison.OrdinalIgnoreCase)).Select(PathRow.File)
            .OrderBy(row => row.Name.Equals(query, StringComparison.OrdinalIgnoreCase) ? 0
                : row.Name.StartsWith(query, StringComparison.OrdinalIgnoreCase) ? 1
                : row.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ? 2 : 3)
            .ThenBy(row => row.Path, StringComparer.Ordinal).Take(300).ToList();
    }

    async void TextQueryChanged(object sender, TextChangedEventArgs e)
    {
        searchCancel?.Cancel();
        var query = TextQuery.Text;
        if (query.Length < 2 || project is not { } owner)
        {
            SearchHits.ItemsSource = null;
            SearchStatus.Text = "Type at least two characters";
            return;
        }
        var cancel = (searchCancel = new CancellationTokenSource()).Token;
        SearchStatus.Text = "Searching…";
        try
        {
            await Task.Delay(250, cancel);
            SaveAll();
            var paths = owner.Paths.Order(StringComparer.Ordinal).ToList();
            var hits = await Task.Run(() => SourceSearch.Find(query, owner.Workspace, paths, cancel), cancel);
            if (cancel.IsCancellationRequested) return;
            SearchHits.ItemsSource = hits.Select(PathRow.Hit).ToList();
            SearchStatus.Text = hits.Count >= SourceSearch.Limit ? $"First {hits.Count} matching lines" : hits.Count == 1 ? "1 matching line" : $"{hits.Count} matching lines";
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { SearchStatus.Text = "Search failed. " + error.Message; }
    }

    // Saving and showing

    void ExportSource()
    {
        if (project is not { } owner) return;
        var dialog = new OpenFolderDialog { Title = $"Choose where to save the source of Minecraft {owner.Id}. A new folder is created there." };
        if (dialog.ShowDialog(this) == true) _ = ExportAsync(owner, dialog.FolderName);
    }

    async Task ExportAsync(Project owner, string parent)
    {
        SaveAll();
        try
        {
            var name = $"Minecraft {owner.Id} {(owner.Side == GameSide.Client ? "client" : "server")} source";
            ShowInExplorer(await Task.Run(() => owner.Workspace.Export(parent, name)));
        }
        catch (Exception error) { Tell("The source could not be saved. " + error.Message); }
    }

    static void ShowInExplorer(string path) => Process.Start("explorer.exe", $"/select,\"{path}\"");
    void ShowSourcesClicked(object sender, RoutedEventArgs e) { if (project is not null) ShowInExplorer(project.Workspace.Sources); }
    void ShowJarClicked(object sender, RoutedEventArgs e) { if (project?.Jar is { } jar) ShowInExplorer(jar); }
    void Tell(string message) => MessageBox.Show(this, message, "MCSource", MessageBoxButton.OK, MessageBoxImage.Information);

    // Compiling

    internal async Task<BuildReport?> BuildAsync(BuildMode mode)
    {
        if (project is not { } owner || buildCancel is not null) return null;
        SaveAll();
        buildCancel = new CancellationTokenSource();
        if (BuildRow.Height.Value < 1) BuildRow.Height = new GridLength(190);
        BuildLog.Clear();
        BuildLog.Visibility = Visibility.Visible;
        Diagnostics.Visibility = ShowJarButton.Visibility = Visibility.Collapsed;
        StopButton.Visibility = Visibility.Visible;
        BuildStatus.Text = $"Compiling {owner.Id}…";
        IProgress<string> log = new Progress<string>(line => { BuildLog.AppendText(line + Environment.NewLine); BuildLog.ScrollToEnd(); });
        var watch = Stopwatch.StartNew();
        BuildReport? report = null;
        try
        {
            report = await Task.Run(() => new SourceCompiler(owner.Workspace).BuildAsync(mode, log.Report, buildCancel.Token));
            owner.Jar = report.Jar ?? owner.Jar;
            var time = watch.Elapsed.TotalMinutes >= 1 ? $"{(int)watch.Elapsed.TotalMinutes} min {watch.Elapsed.Seconds} s" : $"{watch.Elapsed.Seconds} s";
            BuildStatus.Text = report.Jar is null ? report.Diagnostics.Count == 1 ? "Build failed with 1 error" : $"Build failed with {report.Diagnostics.Count} errors"
                : $"Built {owner.Id} in {time}: {report.CompiledFiles} files compiled"
                    + (report.OriginalFiles.Count > 0 ? $", {report.OriginalFiles.Count} kept as original classes" : "");
            if (report.Diagnostics.Count > 0 && project == owner)
            {
                Diagnostics.ItemsSource = report.Diagnostics.Select(PathRow.Error).ToList();
                Diagnostics.Visibility = Visibility.Visible;
                BuildLog.Visibility = Visibility.Collapsed;
            }
            if (report.Jar is not null && project == owner) ShowJarButton.Visibility = Visibility.Visible;
        }
        catch (OperationCanceledException) { BuildStatus.Text = "Build cancelled"; }
        catch (Exception error) { BuildStatus.Text = error.Message; }
        buildCancel = null;
        StopButton.Visibility = Visibility.Collapsed;
        CommandManager.InvalidateRequerySuggested();
        return report;
    }

    void StopBuildClicked(object sender, RoutedEventArgs e) => buildCancel?.Cancel();
    void CloseBuildPanelClicked(object sender, RoutedEventArgs e) => BuildRow.Height = new GridLength(0);
}
