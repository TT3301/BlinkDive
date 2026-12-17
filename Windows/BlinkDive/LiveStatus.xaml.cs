using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace BlinkDive;

public partial class LiveStatus : UserControl
{
    private readonly double[] samples = new double[5];
    private bool animated;

    public LiveStatus() => InitializeComponent();

    public void Start(string message, bool microphone, bool animate)
    {
        Reset();
        Label.Text = message;
        Meter.Visibility = microphone && animate ? Visibility.Visible : Visibility.Collapsed;
        animated = animate;
        if (!animate) return;
        var pulse = new DoubleAnimation(0.94, 1.04, TimeSpan.FromMilliseconds(980))
        {
            AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        var scale = (ScaleTransform)Mark.RenderTransform;
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, pulse);
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, pulse);
    }

    public void Sample(int level)
    {
        if (!animated || Meter.Visibility != Visibility.Visible) return;
        Array.Copy(samples, 1, samples, 0, samples.Length - 1);
        samples[^1] = Math.Clamp(level / 50.0, 0, 1);
        for (int index = 0; index < samples.Length; index++)
            ((Border)Meter.Children[index]).Height = 4 + 16 * samples[index];
    }

    public void Reset()
    {
        var scale = (ScaleTransform)Mark.RenderTransform;
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
        Array.Clear(samples);
        animated = false;
        foreach (Border bar in Meter.Children) bar.Height = 4;
    }
}
