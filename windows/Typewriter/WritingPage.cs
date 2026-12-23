using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Typewriter.Core;

namespace Typewriter.Windows;

public sealed class WritingPage : Grid
{
    public TextBox Editor { get; } = new();
    private readonly PaperDrawing paper = new();
    private readonly ScrollViewer viewport = new() {
        VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        CanContentScroll = false, Focusable = false
    };
    private readonly StackPanel document = new();
    private readonly Border leadingPaper = new();
    private readonly Border trailingPaper = new();
    private readonly DispatcherTimer motion = new() { Interval = TimeSpan.FromMilliseconds(16) };
    private Preferences preferences = new();
    private bool changing;
    private bool pinQueued;
    private bool pinning;
    private bool selecting;
    private double targetX;
    private Guid? noteId;
    public event Action<string>? TextEdited;
    private DeskGeometry Desk => new(ActualWidth, ActualHeight, preferences.FontSize);
    public double RailY => Desk.Axis;
    private double pinnedOffset;
    private long struckAt = -1000;
    private long lastFrame;

    public WritingPage()
    {
        ClipToBounds = true;
        Children.Add(paper);
        Editor.AcceptsReturn = true; Editor.AcceptsTab = true;
        Editor.TextWrapping = TextWrapping.Wrap;
        Editor.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Editor.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Editor.FontFamily = new FontFamily("Courier New");
        Editor.Background = Brushes.Transparent; Editor.BorderThickness = new Thickness(0);
        Editor.FocusVisualStyle = null;
        Editor.VerticalContentAlignment = VerticalAlignment.Top;
        Editor.IsUndoEnabled = true; Editor.UndoLimit = 500;
        Editor.Template = EditorTemplate();
        AutomationProperties.SetName(Editor, "Note text");
        Editor.TextChanged += (_, _) => { if (!changing) { struckAt = Environment.TickCount64; TextEdited?.Invoke(Editor.Text); QueuePin(); } };
        Editor.SelectionChanged += (_, _) => { if (!changing) QueuePin(); };
        // Moving the paper during native mouse tracking changes which
        // character is under a stationary pointer. Wait for the final range.
        Editor.PreviewMouseLeftButtonDown += (_, _) => selecting = true;
        Editor.AddHandler(MouseLeftButtonUpEvent, new MouseButtonEventHandler((_, _) => FinishSelection()), true);
        Editor.LostMouseCapture += (_, _) => FinishSelection();
        Editor.AddHandler(RequestBringIntoViewEvent, new RequestBringIntoViewEventHandler((_, e) => { e.Handled = true; QueuePin(); }));
        Editor.PreviewTextInput += (_, _) => { if (preferences.KeySounds) KeySound.Play(false, preferences.Volume); };
        Editor.PreviewKeyDown += (_, e) => {
            if (preferences.KeySounds && Keyboard.Modifiers == ModifierKeys.None && e.Key is Key.Enter or Key.Back or Key.Delete)
                KeySound.Play(e.Key == Key.Enter, preferences.Volume);
        };
        // Padding on a TextBox shrinks its internal viewport; it is not document
        // space. Put the page margins inside an outer scrolling document so the
        // first and last lines can reach the carriage without clipping glyphs.
        document.Children.Add(leadingPaper);
        document.Children.Add(Editor);
        document.Children.Add(trailingPaper);
        viewport.Content = document;
        Children.Add(viewport);
        viewport.ScrollChanged += (_, _) => {
            var away = Math.Abs(viewport.VerticalOffset - pinnedOffset) > 2;
            if (paper.Reading == away) return;
            paper.Reading = away;
            Editor.CaretBrush = away ? Editor.Foreground : Brushes.Transparent;
            paper.InvalidateVisual();
        };
        SizeChanged += (_, _) => { LayoutEditor(); QueuePin(); };
        MouseDown += (_, _) => Editor.Focus();
        motion.Tick += (_, _) => {
            var now = Environment.TickCount64;
            var age = now - struckAt;
            paper.Strike = age < 80 ? 3.5 * Math.Sin(Math.PI * age / 80) : 0;
            paper.CursorX += (targetX - paper.CursorX) * (1 - Math.Exp(-(now - lastFrame) / 27.0));
            lastFrame = now;
            if (Math.Abs(targetX - paper.CursorX) < 0.2 && paper.Strike == 0) { paper.CursorX = targetX; motion.Stop(); }
            paper.InvalidateVisual();
        };
        Unloaded += (_, _) => { selecting = false; motion.Stop(); };
    }

    public void Configure(Note? note, Preferences settings)
    {
        var switched = noteId != note?.Id;
        var restyle = preferences.FontSize != settings.FontSize || preferences.Theme != settings.Theme;
        preferences = settings;
        changing = true;
        if (switched) {
            noteId = note?.Id;
            Editor.IsUndoEnabled = false; Editor.Text = note?.Text ?? "";
            Editor.IsUndoEnabled = true; Editor.CaretIndex = Editor.Text.Length;
        }
        Editor.IsReadOnly = note is null || note.DeletedAt is not null;
        var theme = PaperTheme.For(settings.Theme);
        Editor.FontSize = settings.FontSize;
        TextBlock.SetLineHeight(Editor, Desk.Leading);
        Editor.Foreground = settings.Theme == "midnight" ? theme.InkBrush() : new SolidColorBrush(Color.FromArgb(230, 22, 20, 23));
        Editor.CaretBrush = paper.Reading ? Editor.Foreground : Brushes.Transparent;
        Editor.SelectionBrush = theme.InkBrush(0.2);
        paper.Preferences = settings;
        paper.InvalidateVisual();
        changing = false;
        if (switched || restyle) { LayoutEditor(); QueuePin(); }
        if (switched) Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => { Editor.Focus(); PinCursor(false); }));
    }

    private void LayoutEditor()
    {
        if (ActualHeight <= 0 || ActualWidth <= 0) return;
        viewport.Margin = new Thickness(0, 0, 0, Math.Max(0, ActualHeight - RailY + 32 * Desk.Scale));
        var margin = Desk.Margin;
        Editor.Padding = new Thickness(margin, 0, margin, 0);
        Editor.MinHeight = Desk.Leading;
        leadingPaper.Height = Math.Max(0, Desk.LineTop);
        trailingPaper.Height = Math.Max(0, RailY - Desk.LineTop - 32 * Desk.Scale - Desk.Leading);
    }
    private void FinishSelection()
    {
        selecting = false;
        QueuePin();
    }
    private void QueuePin()
    {
        if (pinQueued || changing || selecting) return;
        pinQueued = true;
        Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle, new Action(() => { pinQueued = false; PinCursor(); }));
    }
    public void PinCursor(bool animate = true)
    {
        if (pinning || selecting || ActualWidth <= 0 || ActualHeight <= 0) return;
        pinning = true;
        try {
            UpdateLayout();
            var end = Editor.SelectionStart + Editor.SelectionLength;
            var rect = Editor.GetRectFromCharacterIndex(end);
            if (rect.IsEmpty) return;
            pinnedOffset = Math.Clamp(rect.Top, 0, viewport.ScrollableHeight);
            viewport.ScrollToVerticalOffset(pinnedOffset);
            UpdateLayout();
            rect = Editor.GetRectFromCharacterIndex(end);
            if (rect.IsEmpty) return;
            targetX = Math.Clamp(rect.Left, 20, Math.Max(20, ActualWidth - 20));
            if (!animate || paper.CursorX == 0 || !SystemParameters.ClientAreaAnimation) {
                motion.Stop(); paper.Strike = 0; paper.CursorX = targetX; paper.InvalidateVisual();
            } else if (!motion.IsEnabled) { lastFrame = Environment.TickCount64; motion.Start(); }
        } finally { pinning = false; }
    }
    private static ControlTemplate EditorTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.BackgroundProperty, Brushes.Transparent);
        var content = new FrameworkElementFactory(typeof(ScrollViewer), "PART_ContentHost");
        border.AppendChild(content);
        return new ControlTemplate(typeof(TextBox)) { VisualTree = border };
    }
}
