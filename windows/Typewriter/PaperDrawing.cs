using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Typewriter.Core;

namespace Typewriter.Windows;

internal readonly record struct DeskGeometry(double Width, double Height, double TypeSize)
{
    public double Scale => TypeSize / 17;
    public double Axis => Math.Round(Height - Math.Min(Height * 0.22, 148 * Scale));
    public double Leading => TypeSize * 1.46;
    public double LineTop => Math.Round(Axis - 57 * Scale);
    public double Margin => Math.Max(48 * Scale, (Width - 63.5 * TypeSize * 0.6) / 2);
}

internal sealed class PaperDrawing : FrameworkElement
{
    public Preferences Preferences { get; set; } = new();
    public double CursorX { get; set; }
    public double Strike { get; set; }
    public Point? Pointer { get; set; }
    private static readonly Lazy<BitmapSource> Lamp = new(ProjectLamp);

    private static Color Rgb(int rgb, double opacity = 1) =>
        Color.FromArgb((byte)Math.Round(255 * opacity), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    private static LinearGradientBrush Ramp(int[] colors, double[]? stops = null, bool horizontal = false)
    {
        var brush = new LinearGradientBrush { StartPoint = new Point(), EndPoint = horizontal ? new Point(1, 0) : new Point(0, 1) };
        for (int i = 0; i < colors.Length; i++)
            brush.GradientStops.Add(new GradientStop(Rgb(colors[i]), stops?[i] ?? (double)i / (colors.Length - 1)));
        brush.Freeze();
        return brush;
    }

    // Cache the projected beam once. The penumbra widens independently of
    // the falloff so the slit stays bright and narrow at the carriage.
    private static BitmapSource ProjectLamp()
    {
        const int width = 800, height = 400;
        var pixels = new byte[width * height * 4];
        for (int row = 0; row < height; row++) {
            double up = (height - row) * 2 - 1;
            for (int col = 0; col < width; col++) {
                double across = Math.Abs(2 * col - 799);
                double edge = (54 + 2.05 * up - across) / (11 + 0.58 * up);
                double aperture = 0.5 + 0.5 * Math.Tanh(1.12838 * edge + 0.102 * edge * edge * edge);
                double radius = Math.Sqrt(across * across * 1.09 * 1.09 + up * up);
                double core = Math.Exp(-radius / 94);
                double alpha = aperture * Math.Exp(-radius * radius / (354 * 354));
                int i = (row * width + col) * 4;
                pixels[i] = (byte)Math.Round((158 + 60 * core) * alpha);
                pixels[i + 1] = (byte)Math.Round((218 + 23 * core) * alpha);
                pixels[i + 2] = (byte)Math.Round((247 - 8 * core) * alpha);
                pixels[i + 3] = (byte)Math.Round(255 * alpha);
            }
        }
        var image = BitmapSource.Create(width, height, 96, 96, PixelFormats.Pbgra32, null, pixels, width * 4);
        image.Freeze();
        return image;
    }

    protected override void OnRender(DrawingContext dc)
    {
        if (ActualWidth < 2 || ActualHeight < 2) return;
        var g = new DeskGeometry(ActualWidth, ActualHeight, Preferences.FontSize);
        var bounds = new Rect(RenderSize);
        var dark = Preferences.Theme == "midnight";
        var parchment = Preferences.Theme == "parchment";
        var x = CursorX == 0 ? g.Margin : CursorX;
        int[] colors = dark ? [0x333843, 0x24252b, 0x151518] :
            parchment ? [0xb7a28a, 0x9b8d79, 0x817062] : [0x878c9b, 0x7e808a, 0x656469];
        dc.DrawRectangle(Ramp(colors, horizontal: true), null, bounds);
        var reflection = parchment ? 0xffecd0 : 0xe0ebff;
        var center = new Point(g.Width * 0.13, g.Axis * 0.34);
        var wash = new RadialGradientBrush(Rgb(reflection, dark ? 0.09 : 0.7), Rgb(reflection, 0)) {
            MappingMode = BrushMappingMode.Absolute, Center = center, GradientOrigin = center,
            RadiusX = g.Width * 0.80, RadiusY = g.Axis * 0.86
        };
        dc.DrawRectangle(wash, null, bounds);
        var shade = new LinearGradientBrush(Rgb(0x241f26, 0.47), Rgb(0x241f26, 0), 90);
        shade.GradientStops.Add(new GradientStop(Rgb(0x241f26, 0.02), 0.48));
        dc.DrawRectangle(shade, null, new Rect(0, 0, g.Width, g.Axis));
        int apron = parchment ? 0xffddb3 : 0xcddaff;
        dc.DrawRectangle(new LinearGradientBrush(Rgb(apron, 0), Rgb(apron, dark ? 0.07 : 0.23), 90),
            null, new Rect(0, g.Axis, g.Width, g.Height - g.Axis));
        dc.PushOpacity(dark ? 0.28 : 0.95);
        dc.DrawImage(Lamp.Value, new Rect(x - 800*g.Scale, g.Axis - 813*g.Scale, 1600*g.Scale, 800*g.Scale));
        dc.Pop();
        if (Preferences.Flashlight && Pointer is Point position && position.Y < g.Axis) {
            // A second, soft-edged reading light. Paint below the text and
            // above the main beam so it never obscures the type or guide.
            var radius = 135 * g.Scale;
            var light = new RadialGradientBrush {
                GradientStops = new GradientStopCollection {
                    new(Rgb(0xfff5d4, dark ? 0.20 : 0.64), 0),
                    new(Rgb(0xffefc2, dark ? 0.12 : 0.37), 0.45),
                    new(Rgb(0xffe5ae, 0), 1)
                }
            };
            dc.PushClip(new RectangleGeometry(new Rect(0, 0, g.Width, g.Axis)));
            dc.DrawEllipse(light, null, position, radius, radius);
            dc.Pop();
        }

        dc.PushTransform(new TranslateTransform(x, g.Axis));
        dc.PushTransform(new ScaleTransform(g.Scale, g.Scale));
        double left = -x / g.Scale, width = g.Width / g.Scale;
        dc.DrawRectangle(new LinearGradientBrush(Rgb(0x100e19, 0.30), Rgb(0x100e19, 0), 90), null, new Rect(left, 6, width, 9));
        dc.DrawRectangle(Ramp([0x27262d,0x52515a,0x797983,0x47474e,0x2b2b32,0x1d1c22,0x37363c],
            [0,0.13,0.20,0.30,0.59,0.91,1]), null, new Rect(left, -6, width, 12));
        dc.DrawRectangle(new SolidColorBrush(Rgb(0xffffff, 0.2)), null, new Rect(left, -6.5, width, 0.6));
        dc.DrawRectangle(Ramp([0x3b3935,0x8c8980,0x454441], horizontal: true), null, new Rect(-1.2, -31-Strike, 2.4, 21+Strike));
        dc.DrawRoundedRectangle(new SolidColorBrush(Rgb(dark ? 0xe6dabe : 0x393731)), null,
                                new Rect(-8, -33-Strike, 16, 4), 0.7, 0.7);
        for (int i = 0; i <= 5; i++) {
            double r = i * 0.75;
            dc.DrawRoundedRectangle(new SolidColorBrush(Rgb(0x070711, 0.12 - i * 0.02)), null,
                                    new Rect(-40-r, -11.7-r, 80+2*r, 28+2*r), 14+r, 14+r);
        }
        var metal = Ramp(dark ? [0x81818a,0x55545b,0x48484f,0x333338] : [0xd6d5ce,0xb6b6b5,0xa0a0a4,0x818189], [0,0.17,0.72,1]);
        var rim = new Pen(Ramp(dark ? [0x97979d,0x28282f] : [0xf3f0df,0x6f6f79]), 0.8);
        dc.DrawRoundedRectangle(metal, rim, new Rect(-40, -14, 80, 28), 14, 14);
        int[] indicators = [0xfbf5db,0xcac6ba,0x46444a];
        for (int i = 0; i < indicators.Length; i++)
            dc.DrawEllipse(new SolidColorBrush(Rgb(indicators[i])), null, new Point(-27 + i * 6.5, 0), 2.1, 2.1);
        dc.Pop();
        dc.Pop();
    }
}
