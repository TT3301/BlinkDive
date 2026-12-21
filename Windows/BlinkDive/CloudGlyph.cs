using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;

namespace BlinkDive;

/// <summary>
/// Finished in-task cloud: one soft silhouette, readable at desktop size.
/// </summary>
internal static class CloudGlyph
{
    internal const string Outline =
        "M 10,34 C 3,34 1,24 7,20 C 8,13 15,10 20,13 " +
        "C 23,5 34,4 39,11 C 45,8 53,12 54,19 " +
        "C 61,20 64,28 59,33 C 57,38 49,40 44,37 " +
        "C 38,42 22,41 16,36 C 13,36 11,35 10,34 Z";

    internal static System.Windows.Shapes.Path Create(double width = 96, double height = 62)
    {
        var fill = new LinearGradientBrush
        {
            StartPoint = new System.Windows.Point(0.5, 0),
            EndPoint = new System.Windows.Point(0.5, 1)
        };
        fill.GradientStops.Add(new GradientStop(Color.FromRgb(255, 255, 255), 0));
        fill.GradientStops.Add(new GradientStop(Color.FromRgb(240, 240, 242), 0.55));
        fill.GradientStops.Add(new GradientStop(Color.FromRgb(220, 220, 224), 1));
        var cloud = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(Outline),
            Fill = fill,
            Stroke = new SolidColorBrush(Color.FromArgb(48, 16, 16, 16)),
            StrokeThickness = 1.0,
            Width = width,
            Height = height,
            Stretch = Stretch.Fill,
            RenderTransformOrigin = new System.Windows.Point(0.5, 0.5),
            RenderTransform = new TranslateTransform(),
            Effect = new DropShadowEffect
            {
                BlurRadius = 16,
                ShadowDepth = 5,
                Opacity = 0.28,
                Color = Colors.Black
            }
        };
        var floatY = new DoubleAnimation(0, -3.5, TimeSpan.FromMilliseconds(900))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        ((TranslateTransform)cloud.RenderTransform).BeginAnimation(TranslateTransform.YProperty, floatY);
        return cloud;
    }
}
