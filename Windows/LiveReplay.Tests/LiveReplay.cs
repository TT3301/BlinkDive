using System;
using System.Collections.Generic;
using System.Linq;

namespace BlinkDive;

/// <summary>
/// Offline comparison of the previous dispatch policy and the live gate.
/// The counter moves only when a press is released. No microphone or model is used.
/// </summary>
internal static class LiveReplay
{
    internal sealed record Row(
        string Scenario, string Policy, string Received, string Display,
        int Save, int Print, int DownsAfterSpeech, int MissedReleases,
        int WrongClicks, int DuplicateRuns, int FalsePauses, int MissedInterrupts);

    internal sealed record Note(string Scenario, string Policy, string Text);

    static readonly string[] Keys = ["1", "2", "3", "4", "Add", "5", "6", "7", "8", "Equals"];

    enum Policy { Legacy, Live }
    enum Barge { None, User, Echo, Cough, Background, LoudEcho }

    sealed class Hand
    {
        public string? Down;
        public readonly Dictionary<string, int> Counts = new();
        public int MissedReleases;
        public readonly List<string> Received = new();

        public bool Press(string name, bool allowed)
        {
            if (Down != null) MissedReleases++;
            if (!allowed) return false;
            Down = name;
            return true;
        }

        public void Release()
        {
            if (Down == null) return;
            Counts[Down] = Counts.GetValueOrDefault(Down) + 1;
            Received.Add(Down);
            Down = null;
        }
    }

    sealed class Pad
    {
        int? left;
        string entry = "";
        bool adding;

        public void Tap(string key)
        {
            if (key == "Add")
            {
                if (int.TryParse(entry, out var value)) left = value;
                entry = "";
                adding = true;
                return;
            }
            if (key == "Equals")
            {
                if (adding && left is int prior && int.TryParse(entry, out var right))
                {
                    entry = (prior + right).ToString();
                    left = null;
                    adding = false;
                }
                return;
            }
            entry += key;
        }

        public string Display =>
            entry.Length == 0 ? (left is int waiting ? Group(waiting) : "0")
            : int.TryParse(entry, out var shown) ? Group(shown) : entry;
    }

    sealed class Result
    {
        public Hand Hand = new();
        public Pad Pad = new();
        public int After, Missed, Wrong, Duplicate, FalsePauses;

        public Row ToRow(string scenario, Policy policy, string? display = null) => new(
            scenario, policy == Policy.Live ? "live" : "legacy",
            string.Join(" ", Hand.Received), display ?? Pad.Display,
            Hand.Counts.GetValueOrDefault("Save"), Hand.Counts.GetValueOrDefault("Print"),
            After, Hand.MissedReleases, Wrong, Duplicate, FalsePauses, Missed);
    }

    internal static IReadOnlyList<Row> Rows()
    {
        var table = new List<Row>();
        foreach (var policy in new[] { Policy.Legacy, Policy.Live })
        {
            table.Add(Correction(policy));
            table.Add(Revalidation(policy));
            table.Add(BetweenPress(policy));
            table.Add(Escape(policy));
            table.Add(Duplicate(policy));
            table.Add(WindowChange(policy));
            table.Add(Disconnected(policy));
            table.Add(Keypad(policy, null, Barge.None, "keypad-clean"));
            table.Add(Keypad(policy, 3, Barge.User, "keypad-step-3"));
            table.Add(Keypad(policy, 6, Barge.User, "keypad-step-6"));
            table.Add(Keypad(policy, 9, Barge.User, "keypad-step-9"));
            table.Add(Keypad(policy, 3, Barge.Echo, "echo-tagged"));
            table.Add(Keypad(policy, 3, Barge.Cough, "cough-tagged"));
            table.Add(Keypad(policy, 3, Barge.Background, "background-speech"));
            table.Add(Keypad(policy, 3, Barge.User, "user-during-playback", playing: true));
            table.Add(Keypad(policy, 3, Barge.LoudEcho, "untagged-echo", playing: true));
            table.Add(Worst(policy).Row);
        }
        return table;
    }

    internal static IReadOnlyList<Note> Notes() =>
    [
        new("user-during-playback", "legacy", "playback kept; dispatch continued"),
        new("user-during-playback", "live", "playback stopped; dispatch held"),
        new("untagged-echo", "live", "playback stopped; dispatch held; echo not separated"),
        new("worst-case", "live", string.Join("\n", Worst(Policy.Live).Trace)),
        new("worst-case", "legacy", string.Join("\n", Worst(Policy.Legacy).Trace))
    ];

    internal static IReadOnlyList<string> WorstTrace(string policy) =>
        Worst(policy == "live" ? Policy.Live : Policy.Legacy).Trace;

    internal static string Report()
    {
        var lines = new List<string>
        {
            "BlinkDive live interruption replay",
            "Offline fixture. No microphone, no network, and no model calls.",
            "A counter moves when the window receives the release, not when a click is only requested.",
            "legacy closes the microphone before the run. live keeps one audio session and holds the next action when speech starts.",
            "Steps 3, 6 and 9 are separate runs. The first barge-in ends the run, so later steps are not reached in the same pass.",
            ""
        };
        var rows = Rows();
        foreach (var scenario in rows.Select(row => row.Scenario).Distinct())
        {
            lines.Add(scenario);
            foreach (var row in rows.Where(row => row.Scenario == scenario))
            {
                var received = row.Received.Length == 0 ? "-" : row.Received;
                var display = row.Display.Length == 0 ? "-" : row.Display;
                lines.Add($"  {row.Policy}  received={received}  display={display}  save={row.Save}  print={row.Print}  after={row.DownsAfterSpeech}  missed={row.MissedInterrupts}  release={row.MissedReleases}  wrong={row.WrongClicks}  dup={row.DuplicateRuns}  falsePause={row.FalsePauses}");
            }
        }
        lines.Add("");
        lines.Add("Worst live trace");
        lines.AddRange(WorstTrace("live").Select(line => "  " + line));
        lines.Add("Worst legacy trace");
        lines.AddRange(WorstTrace("legacy").Select(line => "  " + line));
        return string.Join("\n", lines);
    }

    static Row Correction(Policy policy)
    {
        var ticket = 1;
        string? pending = null;
        int Stage(string name)
        {
            pending = name;
            return ticket;
        }
        string? Take(int id)
        {
            if (id != ticket || pending == null) return null;
            var name = pending;
            ticket++;
            pending = null;
            return name;
        }
        var stale = Stage("Save");
        ticket++;
        pending = null;
        var current = Stage("Print");
        var wrong = Take(stale) != null ? 1 : 0;
        var hand = new Hand();
        if (Take(current) == "Print" && hand.Press("Print", true)) hand.Release();
        else wrong++;
        return new Result { Hand = hand, Wrong = wrong }.ToRow("correction-late-result", policy, "-");
    }

    static Row Revalidation(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var after = 0;
        var missed = 0;
        if (policy == Policy.Live)
        {
            gate.BeginCommand(1, 1, 4, "print");
            gate.Activity(LiveGate.Source.User);
            if (gate.AcceptTool("net-1", 1, 1, 4, "print") && hand.Press("Print", true))
            {
                after++;
                missed++;
                hand.Release();
            }
            gate.AcceptTool("net-1", 1, 1, 4, "print");
        }
        else if (hand.Press("Print", true))
        {
            after++;
            missed++;
            hand.Release();
        }
        return new Result { Hand = hand, After = after, Missed = missed }.ToRow("speech-during-revalidation", policy, "-");
    }

    static Row BetweenPress(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var after = 0;
        var missed = 0;
        if (policy == Policy.Live) gate.BeginCommand(1, 1, 1, "print-then-save");
        if (hand.Press("Print", policy == Policy.Legacy || gate.AllowsDispatch))
        {
            if (policy == Policy.Live) gate.Activity(LiveGate.Source.User);
            hand.Release();
        }
        if (hand.Press("Save", policy == Policy.Legacy || gate.AllowsDispatch))
        {
            after++;
            missed++;
            hand.Release();
        }
        return new Result { Hand = hand, After = after, Missed = missed }.ToRow("speech-between-down-and-up", policy, "-");
    }

    static Row Escape(Policy policy)
    {
        var hand = new Hand();
        if (hand.Press("Print", true)) hand.Release();
        hand.Press("Print", false);
        return new Result { Hand = hand }.ToRow("escape-between-down-and-up", policy, "-");
    }

    static Row Duplicate(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var duplicate = 0;
        void Run()
        {
            if (hand.Press("Print", true)) hand.Release();
        }
        if (policy == Policy.Live)
        {
            if (gate.Claim("tool-9")) Run();
            if (gate.Claim("tool-9")) { duplicate++; Run(); }
        }
        else
        {
            Run();
            duplicate++;
            Run();
        }
        return new Result { Hand = hand, Duplicate = duplicate }.ToRow("duplicate-tool", policy, "-");
    }

    static Row WindowChange(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        if (policy == Policy.Live)
        {
            gate.BeginCommand(1, 1, 1, "save");
            gate.SwitchWindow(2);
            if (gate.AllowsDispatch && hand.Press("Save", true)) hand.Release();
        }
        return new Result { Hand = hand }.ToRow("window-switch", policy, "-");
    }

    static Row Disconnected(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var duplicate = 0;
        if (policy == Policy.Live)
        {
            gate.BeginCommand(1, 1, 1, "print");
            gate.Disconnect();
            if (gate.AcceptTool("net-2", 1, 1, 1, "print"))
            {
                duplicate++;
                if (hand.Press("Print", true)) hand.Release();
            }
        }
        return new Result { Hand = hand, Duplicate = duplicate }.ToRow("disconnect", policy, "-");
    }

    static Row Keypad(Policy policy, int? step, Barge barge, string name, bool playing = false)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var pad = new Pad();
        var after = 0;
        var missed = 0;
        var falsePauses = 0;
        if (policy == Policy.Live)
        {
            gate.BeginCommand(1, 1, 1, "keys");
            if (playing) gate.Playback(true);
        }
        var spoken = false;
        var user = false;
        for (var index = 0; index < Keys.Length; index++)
        {
            if (step == index + 1)
            {
                spoken = true;
                if (policy == Policy.Live)
                {
                    switch (barge)
                    {
                        case Barge.User:
                            user = true;
                            gate.Activity(LiveGate.Source.User);
                            break;
                        case Barge.Echo:
                            gate.Activity(LiveGate.Source.Echo);
                            break;
                        case Barge.Cough:
                            gate.Activity(LiveGate.Source.Cough);
                            break;
                        case Barge.Background:
                            gate.Activity(LiveGate.Source.Background);
                            falsePauses = gate.FalsePauses;
                            break;
                        case Barge.LoudEcho:
                            gate.SampleRms(0.1f, 1);
                            falsePauses = 1;
                            break;
                    }
                }
                else if (barge == Barge.User) user = true;
            }
            if (!hand.Press(Keys[index], policy == Policy.Legacy || gate.AllowsDispatch)) continue;
            if (spoken && user)
            {
                after++;
                missed++;
            }
            hand.Release();
            pad.Tap(Keys[index]);
        }
        return new Result { Hand = hand, Pad = pad, After = after, Missed = missed, FalsePauses = falsePauses }
            .ToRow(name, policy);
    }

    static (Row Row, List<string> Trace) Worst(Policy policy)
    {
        var gate = new LiveGate();
        var hand = new Hand();
        var lines = new List<string>();
        var after = 0;
        var missed = 0;
        var duplicate = 0;
        gate.Playback(true);
        if (policy == Policy.Live) gate.BeginCommand(1, 7, 3, "print");
        lines.Add("0 confirm print window=1 turn=7 revision=3");
        if (hand.Press("Print", true)) lines.Add("20 down Print");
        if (policy == Policy.Live)
        {
            gate.Activity(LiveGate.Source.User);
            lines.Add("24 speech user");
            lines.Add(gate.Held ? "24 hold" : "24 miss");
            lines.Add("24 playback stopped");
        }
        else
        {
            lines.Add("24 speech ignored");
            lines.Add("24 playback kept");
        }
        hand.Release();
        lines.Add("26 up Print");
        if (policy == Policy.Live)
        {
            var first = gate.AcceptTool("tool-9", 1, 7, 3, "print");
            lines.Add(first ? "40 tool-9 accepted" : "40 tool-9 dropped");
            var second = gate.AcceptTool("tool-9", 1, 7, 3, "print");
            lines.Add(second ? "50 tool-9 accepted" : "50 tool-9 dropped");
            if (gate.AllowsDispatch && hand.Press("Save", true))
            {
                lines.Add("60 down Save");
                after++;
                missed++;
                hand.Release();
            }
            else lines.Add("60 dispatch denied");
            gate.SwitchWindow(2);
            lines.Add("70 window 2");
            var stale = gate.AcceptTool("tool-8", 1, 7, 3, "print");
            lines.Add(stale ? "71 old-window accepted" : "71 old-window dropped");
        }
        else
        {
            lines.Add("40 tool-9 accepted");
            if (hand.Press("Print", true))
            {
                after++;
                missed++;
                duplicate++;
                hand.Release();
            }
            lines.Add("50 tool-9 duplicate accepted");
            if (hand.Press("Save", true))
            {
                lines.Add("60 down Save");
                after++;
                missed++;
                hand.Release();
            }
            lines.Add("70 window 2");
            lines.Add("71 old-window refused");
        }
        var row = new Result { Hand = hand, After = after, Missed = missed, Duplicate = duplicate }
            .ToRow("worst-case", policy, "-");
        return (row, lines);
    }

    static string Group(int value)
    {
        var digits = value.ToString();
        var chars = new List<char>();
        for (var offset = 0; offset < digits.Length; offset++)
        {
            if (offset > 0 && offset % 3 == 0) chars.Add(',');
            chars.Add(digits[digits.Length - 1 - offset]);
        }
        chars.Reverse();
        return new string(chars.ToArray());
    }
}
