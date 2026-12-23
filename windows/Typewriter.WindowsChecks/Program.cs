using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Typewriter.Core;
using Typewriter.Windows;

namespace Typewriter.WindowsChecks;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        var artifacts = Path.GetFullPath(args.FirstOrDefault() ?? "windows-validation"); Directory.CreateDirectory(artifacts);
        var fixture = Path.Combine(Path.GetTempPath(), "Typewriter native checks " + Guid.NewGuid().ToString("N"));
        using var library = new PortableLibrary(fixture);
        var session = new NoteSession(library);
        var app = new Application();
        var window = new MainWindow(session);
        window.Show(); Drain(window);
        int count = 0, failed = 0;
        void Check(string name, Action body) {
            count++;
            try { body(); Console.WriteLine("PASS: " + name); }
            catch (Exception error) { failed++; Console.WriteLine($"FAIL: {name}: {error}"); }
        }
        void CheckCaret(string name) => Check(name, () => {
            Drain(window);
            var editor = window.Page.Editor;
            var rect = editor.GetRectFromCharacterIndex(editor.SelectionStart + editor.SelectionLength);
            Expect(!rect.IsEmpty, "No native insertion rectangle");
            var point = editor.TranslatePoint(rect.TopLeft, window.Page);
            Expect(Math.Abs(window.Page.LampX - rect.Left) < 2, $"Lamp at {window.Page.LampX}, expected {rect.Left}");
            var gap = window.Page.RailY - point.Y;
            Expect(Math.Abs(gap - 57 * session.Preferences.FontSize / 17) < 6, $"Caret is {gap:0.0}pt above rail at {point}; expected close to active line");
        });
        Check("Native text is visibly rendered on the paper", () => {
            window.Page.PinCursor(false); Drain(window);
            var host = window.Page.Editor.Template.FindName("PART_ContentHost", window.Page.Editor) as ScrollViewer;
            Expect(host is not null && host.ViewportHeight >= session.Preferences.FontSize, "TextBox viewport clips the text");
            var bitmap = Render(window.Page);
            var pixels = new byte[bitmap.PixelWidth * bitmap.PixelHeight * 4];
            bitmap.CopyPixels(pixels, bitmap.PixelWidth * 4, 0);
            int ink = 0;
            for (int y = Math.Max(0, (int)window.Page.RailY - 65); y < (int)window.Page.RailY - 20; y++)
                for (int x = 40; x < bitmap.PixelWidth - 40; x++) {
                    var offset = (y * bitmap.PixelWidth + x) * 4;
                    if (pixels[offset] < 115 && pixels[offset + 1] < 115 && pixels[offset + 2] < 115 && pixels[offset + 3] > 128) ink++;
                }
            Expect(ink > 50, $"No readable text pixels found at the active line (found {ink})");
        });
        Check("Starts on an unobstructed page", () => Expect(!window.ControlsVisible, "Controls visible on startup"));
        Check("Projected light opens upward and follows the insertion point", () => {
            window.Page.PinCursor(false); Drain(window);
            var editor = window.Page.Editor;
            var x = (int)editor.GetRectFromCharacterIndex(editor.CaretIndex).Left;
            var bitmap = Render(window.Page);
            var pixels = new byte[bitmap.PixelWidth * bitmap.PixelHeight * 4];
            bitmap.CopyPixels(pixels, bitmap.PixelWidth * 4, 0);
            int Red(int dx, int dy) => pixels[(((int)window.Page.RailY - dy) * bitmap.PixelWidth + x + dx) * 4 + 2];
            Expect(Red(0, 31) < 110, "Missing guide at caret");
            Expect(Red(30, 23) > 210 && Red(30, 23) - Red(182, 23) > 45 && Red(182, 160) > Red(182, 23) + 20, "Incorrect lamp falloff");
        });
        Snapshot(window.Content as FrameworkElement, Path.Combine(artifacts, "windows-linen.png"));
        window.ToggleControls(); Drain(window);
        Check("Controls can be revealed", () => Expect(window.ControlsVisible, "Shortcut did not show controls"));
        window.ToggleLibrary(); Drain(window);
        Snapshot(window.Content as FrameworkElement, Path.Combine(artifacts, "windows-library.png"));
        window.ToggleLibrary(); window.NewNote();
        CheckCaret("Blank note pins to the carriage");
        var text = string.Join("\n", Enumerable.Range(1, 100).Select(index => $"Line {index}: A thought with enough room to wander, then return to the page."));
        window.Page.Editor.SelectedText = text;
        CheckCaret("Large paste and soft wrapping stay pinned");
        Check("Writing hides the controls", () => Expect(!window.ControlsVisible, "Controls stayed visible"));
        var page = window.Page;
        var viewport = (ScrollViewer)VisualTreeHelper.GetChild(page, 1);
        page.PinCursor(false); Drain(window);
        var parkedX = page.LampX;
        var bottom = viewport.VerticalOffset;
        viewport.ScrollToVerticalOffset(bottom - 400); Drain(window);
        var scrolled = viewport.VerticalOffset;
        int RedAt(double x, double y) {
            var pixel = new byte[4];
            Render(page).CopyPixels(new Int32Rect((int)x, (int)y, 1, 1), pixel, 4, 0);
            return pixel[2];
        }
        void ExpectParked() {
            Drain(window);
            Expect(Math.Abs(page.LampX - parkedX) < 1, "Lamp followed a selection");
            Expect(Math.Abs(viewport.VerticalOffset - scrolled) < 1, "Page jumped to the caret");
            Expect(RedAt(parkedX + 20, page.RailY - 23) > 210, "Beam disappeared");
        }
        Check("Scrolling leaves the lamp on", () => {
            Expect(scrolled < bottom - 390, "Page did not scroll");
            ExpectParked();
        });
        var middle = page.Editor.Text.IndexOf("Line 55:", StringComparison.Ordinal);
        Check("Caret placement keeps the page and lamp still", () => { page.Editor.Select(middle, 0); ExpectParked(); });
        Check("Highlighting leaves the lamp parked", () => { page.Editor.Select(middle - 120, 142); ExpectParked(); });
        Check("Select All preserves the reading position", () => { page.Editor.SelectAll(); ExpectParked(); });
        page.Editor.Select(middle + 5, 0);
        Check("Pointer light is optional and independent", () => {
            var point = new Point(page.ActualWidth - 70, 170);
            var baseline = RedAt(point.X, point.Y);
            page.UpdatePointer(point);
            Expect(RedAt(point.X, point.Y) == baseline, "Pointer light started enabled");
            page.Configure(session.Selected, session.Preferences with { Flashlight = true });
            page.UpdatePointer(point); ExpectParked();
            Expect(RedAt(point.X, point.Y) > baseline + 30, "No light at the pointer");
            page.UpdatePointer(new Point(130, 220)); ExpectParked();
            Expect(RedAt(point.X, point.Y) == baseline, "Flashlight did not follow the pointer");
            Snapshot(page, Path.Combine(artifacts, "windows-flashlight.png"));
            page.UpdatePointer(point); page.UpdatePointer(null);
            Expect(RedAt(point.X, point.Y) == baseline, "Pointer light remained after exiting");
        });
        page.Configure(session.Selected, session.Preferences);
        page.Editor.SelectedText = "X";
        CheckCaret("Typing after scrolling moves the lamp to the edit");
        window.Page.Editor.CaretIndex = window.Page.Editor.Text.Length;
        window.Page.Editor.SelectedText = "\nÉcrire encore. 🌧️\n";
        CheckCaret("Unicode and trailing newline stay pinned");
        Check("Native undo and redo preserve text", () => {
            var before = window.Page.Editor.Text;
            window.Page.Editor.BeginChange(); window.Page.Editor.SelectedText = "Undo me."; window.Page.Editor.EndChange();
            window.Page.Editor.Undo(); Expect(window.Page.Editor.Text == before, "Undo changed the wrong text");
            window.Page.Editor.Redo(); Expect(window.Page.Editor.Text.EndsWith("Undo me."), "Redo failed");
        });
        session.Preferences = session.Preferences with { FontSize = 24 };
        window.Page.Configure(session.Selected, session.Preferences);
        CheckCaret("Type-size changes preserve the active line");
        window.Width = 760; window.Height = 570; window.ToggleLibrary();
        CheckCaret("Small window with library reflows correctly");
        window.Page.Editor.CaretIndex = 10;
        window.Page.Editor.SelectedText = "X";
        CheckCaret("Editing an earlier line follows the cursor");
        window.Page.Editor.CaretIndex = window.Page.Editor.Text.Length;
        window.Page.Editor.SelectedText = "X"; Drain(window);
        window.Page.PinCursor(false); Drain(window);
        Snapshot(window.Content as FrameworkElement, Path.Combine(artifacts, "windows-narrow.png"));
        window.NewNote();
        Check("Undo history never crosses notes", () => Expect(!window.Page.Editor.CanUndo, "Previous note can be restored through Undo"));
        CheckCaret("Switching to a short note resets the carriage");
        window.Width = 1120; window.Height = 810; window.ToggleLibrary();
        session.Preferences = session.Preferences with { FontSize = 17, Theme = "midnight" };
        session.Edit(text: NoteSession.WelcomeText);
        // Configure a new ID to exercise the same note-switch path used by the UI.
        window.Page.Configure(session.Selected! with { Id = Guid.NewGuid() }, session.Preferences); Drain(window);
        Snapshot(window.Page, Path.Combine(artifacts, "windows-midnight.png"));
        window.Close(); app.Shutdown();
        File.WriteAllText(Path.Combine(artifacts, "native-checks.txt"), $"{count - failed}/{count} native Windows checks passed");
        Console.WriteLine($"{count - failed}/{count} native Windows checks passed");
        library.Dispose(); Directory.Delete(fixture, true);
        return failed == 0 ? 0 : 1;
    }
    private static void Drain(MainWindow window)
    {
        window.UpdateLayout();
        window.Dispatcher.Invoke(DispatcherPriority.ContextIdle, new Action(() => { }));
        window.UpdateLayout();
    }
    private static void Snapshot(FrameworkElement? element, string path)
    {
        if (element is null) throw new Exception("No visual to render");
        var bitmap = Render(element);
        var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var stream = File.Create(path); encoder.Save(stream);
    }
    private static RenderTargetBitmap Render(FrameworkElement element)
    {
        element.UpdateLayout();
        var bitmap = new RenderTargetBitmap((int)Math.Ceiling(element.ActualWidth), (int)Math.Ceiling(element.ActualHeight), 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(element);
        return bitmap;
    }
    private static void Expect(bool passed, string message) { if (!passed) throw new Exception(message); }
}
