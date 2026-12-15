using System;
using System.Collections.Generic;

namespace BlinkDive;

/// <summary>
/// Decides whether the next desktop action may be sent.
/// A full-duplex voice session does not cancel backend work when the caller speaks.
/// This gate is the application cancelling that work itself.
/// Quiet time never resumes a held action.
/// </summary>
internal sealed class LiveGate
{
    internal enum Source { User, Echo, Cough, Background }
    internal enum Sample { Ignore, Onset }

    internal bool Armed, Held, Stopped, Frozen, Confirmed, Settled, Playing;
    internal int FalsePauses;
    internal long Window;
    internal int Turn, Revision;
    internal string Request = "";
    bool voiced;
    readonly HashSet<string> tools = new();

    internal bool AllowsDispatch =>
        !Stopped && !Frozen && !Held && (!Armed || Confirmed);

    internal void Reset()
    {
        Armed = Held = Stopped = Frozen = Confirmed = Settled = Playing = voiced = false;
        FalsePauses = 0;
        Window = 0;
        Turn = Revision = 0;
        Request = "";
        tools.Clear();
    }

    internal void BeginCommand(long window, int turn, int revision, string request)
    {
        Armed = true;
        Held = Stopped = Frozen = voiced = Settled = false;
        Confirmed = true;
        Window = window;
        Turn = turn;
        Revision = revision;
        Request = request;
    }

    internal void Suspend()
    {
        Confirmed = Held = Stopped = Frozen = voiced = false;
    }

    internal void Playback(bool on) => Playing = on;

    internal Sample SampleRms(float rms, double time)
    {
        if (!Armed || !float.IsFinite(rms) || rms < 0 || !double.IsFinite(time)) return Sample.Ignore;
        var decibels = 20 * Math.Log10(Math.Max(rms, 0.00001));
        if (decibels > -28) return Engage(Source.User);
        if (!Settled)
        {
            if (decibels < -45) Settled = true;
            return Sample.Ignore;
        }
        if (decibels > -40) return Engage(Playing ? Source.Background : Source.User);
        voiced = false;
        return Sample.Ignore;
    }

    /// <summary>System.Speech reports 0–100. Clear speech pauses immediately.</summary>
    internal Sample SamplePercent(int level)
    {
        if (!Armed) return Sample.Ignore;
        if (level >= 45) return Engage(Source.User);
        if (!Settled)
        {
            if (level <= 5) Settled = true;
            return Sample.Ignore;
        }
        if (level >= 18) return Engage(Playing ? Source.Background : Source.User);
        voiced = false;
        return Sample.Ignore;
    }

    internal Sample Activity(Source source) => source switch
    {
        Source.Echo or Source.Cough => Sample.Ignore,
        _ => Engage(source)
    };

    internal void Stop()
    {
        Stopped = true;
        Held = true;
        Confirmed = false;
    }

    internal void Disconnect()
    {
        Frozen = true;
        Confirmed = false;
    }

    internal void SwitchWindow(long id)
    {
        if (id != Window)
        {
            Confirmed = false;
            Held = true;
        }
        Window = id;
    }

    internal bool Claim(string id) => tools.Add(id);
    internal void Forget(string id) => tools.Remove(id);
    internal bool Seen(string id) => tools.Contains(id);

    internal bool AcceptTool(string id, long window, int turn, int revision, string request)
    {
        if (!Armed || !Confirmed || Held || Stopped || Frozen) return false;
        if (window != Window || turn != Turn || revision != Revision || request != Request) return false;
        return Claim(id);
    }

    Sample Engage(Source source)
    {
        if (Held) return Sample.Ignore;
        if (source == Source.Background) FalsePauses++;
        Held = true;
        Confirmed = false;
        voiced = true;
        return Sample.Onset;
    }
}
