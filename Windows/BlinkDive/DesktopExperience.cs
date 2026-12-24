using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace BlinkDive;

// Advisory-only local task experience. No raw goals, screenshots, UI labels,
// coordinates, credentials, or model responses are persisted.
internal sealed class DesktopExperience
{
    internal sealed record Candidate(int Id, string Text, string Role, bool? Checked);
    internal sealed record Observation(Guid Generation, IReadOnlyDictionary<int,string> Keys, IReadOnlyDictionary<int,string> RuleKeys, string Layout)
    {
        internal string? Identity(int id) => Keys.GetValueOrDefault(id);
    }
    internal enum Outcome { Verified, Transition, Unchanged }
    private sealed record Entry(int Verified, int Transitions, int Unchanged, DateTimeOffset Updated);
    private sealed record Rule(string[] Positive, string[] Negative, DateTimeOffset Updated)
    {
        internal bool Transferable => Positive.Length >= 2 && Negative.Length == 0;
    }
    private sealed record State(byte[] Secret, Dictionary<string,Entry> Entries, Dictionary<string,Rule>? Rules = null);
    internal static DesktopExperience Shared { get; } = new(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BlinkDive", "experience-v1.json"));
    private readonly string path;
    private readonly object gate = new();
    private State state;
    private Guid generation = Guid.NewGuid();
    private bool enabled = true;
    internal bool Enabled
    {
        get { lock (gate) return enabled; }
        set { lock (gate) { if (enabled != value) { enabled = value; generation = Guid.NewGuid(); } } }
    }
    private static State NewState() => new(RandomNumberGenerator.GetBytes(32), []);
    internal DesktopExperience(string path)
    {
        this.path = path;
        state = NewState();
        try
        {
            if (File.Exists(path) && new FileInfo(path).Length < 512000 &&
                JsonSerializer.Deserialize<State>(File.ReadAllBytes(path)) is { Secret.Length: 32 } data &&
                Valid(data))
                state = data;
        }
        catch { /* Corrupt or inaccessible experience never blocks execution. */ }
    }
    internal const int ArchiveMaxBytes = 800_000;
    private static readonly JsonSerializerOptions ArchiveJson = new(JsonSerializerDefaults.Web);
    private sealed record Archive(string Format, int Version, string Platform, byte[] Payload, string Sha256);
    private static string Digest(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));
    private static bool Fingerprint(string key) => key != null && key.Length == 64 &&
        key.All(c=>c is >= '0' and <= '9' or >= 'A' and <= 'F');
    private static bool Valid(State data)
    {
        var latest=DateTimeOffset.UtcNow.AddMinutes(5);
        return data.Secret is { Length:32 } && data.Entries is { Count:<=256 } && (data.Rules?.Count ?? 0)<=128 &&
            data.Entries.All(kv=>Fingerprint(kv.Key) && kv.Value is {Verified:>=0 and <=20,Transitions:>=0 and <=20,Unchanged:>=0 and <=20} e && e.Updated<=latest) &&
            (data.Rules?.All(kv=>Fingerprint(kv.Key) && kv.Value is {Positive:{Length:<=8},Negative:{Length:<=8}} rule &&
                rule.Updated<=latest && rule.Positive.All(Fingerprint) && rule.Negative.All(Fingerprint) &&
                rule.Positive.Distinct().Count()==rule.Positive.Length && rule.Negative.Distinct().Count()==rule.Negative.Length &&
                !rule.Positive.Intersect(rule.Negative).Any()) ?? true);
    }
    internal byte[] Export()
    {
        lock(gate) {
            if(!Valid(state))throw new InvalidDataException("Invalid experience state.");
            byte[] payload=JsonSerializer.SerializeToUtf8Bytes(state);
            byte[] bytes=JsonSerializer.SerializeToUtf8Bytes(new Archive("BlinkDiveExperience",1,"Windows",payload,Digest(payload)),ArchiveJson);
            if(bytes.Length>ArchiveMaxBytes)throw new InvalidDataException("Experience archive too large.");
            return bytes;
        }
    }
    private static State DecodeArchive(byte[] data)
    {
        if(data.Length is 0 or >ArchiveMaxBytes)throw new InvalidDataException("Invalid archive size.");
        var archive=JsonSerializer.Deserialize<Archive>(data,ArchiveJson);
        if(archive==null || archive.Format!="BlinkDiveExperience" || archive.Version!=1 || archive.Platform!="Windows" ||
           archive.Payload is not {Length:<=512000} || archive.Sha256!=Digest(archive.Payload))
            throw new InvalidDataException("Invalid, incompatible or damaged experience archive.");
        var candidate=JsonSerializer.Deserialize<State>(archive.Payload);
        if(candidate==null || !Valid(candidate))throw new InvalidDataException("Invalid experience records.");
        return candidate;
    }
    internal static int Inspect(byte[] archive)=>DecodeArchive(archive).Entries.Count;
    internal void Import(byte[] archive)
    {
        var candidate=DecodeArchive(archive);
        lock(gate) {
            var cutoff=DateTimeOffset.UtcNow.AddDays(-30);
            candidate=candidate with {Entries=candidate.Entries.Where(x=>x.Value.Updated>=cutoff).ToDictionary(),
                Rules=candidate.Rules?.Where(x=>x.Value.Updated>=cutoff).ToDictionary()};
            // Save before replacing memory; a failed write leaves current experience intact.
            string tmp=path+"."+Guid.NewGuid().ToString("N")+".tmp";
            try {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllBytes(tmp,JsonSerializer.SerializeToUtf8Bytes(candidate));
                File.Move(tmp,path,overwrite:true);
            } finally { if(File.Exists(tmp))File.Delete(tmp); }
            state=candidate;generation=Guid.NewGuid();
        }
    }

    internal void Clear()
    {
        lock (gate)
        {
            File.Delete(path);
            state = NewState();
            generation = Guid.NewGuid();
        }
    }
    private static string Canonical(string s) =>
        Regex.Replace(s.Normalize(NormalizationForm.FormKC).ToLowerInvariant(), @"\s+", " ").Trim(' ', '.', '!', '?', ',', '。', '！', '？');
    private static bool Eligible(string s) =>
        !string.IsNullOrEmpty(s) && Encoding.UTF8.GetByteCount(s) <= 400 &&
        !s.Any(char.IsControl) && !ActionReview.Required(s) &&
        !Regex.IsMatch(s, @"(?i)password|passcode|secret|token|api[ _-]?key|credential|login|sign[ -]?in|https?://|@|\d{5,}|密码|密碼|验证码|驗證碼|登录|登入|付款|支付|转账|轉帳");
    private string Key(IEnumerable<string> fields) => Convert.ToHexString(HMACSHA256.HashData(state.Secret,
        Encoding.UTF8.GetBytes(string.Concat(fields.Select(f => $"{Encoding.UTF8.GetByteCount(f)}:{f}")))));
    private static string Signature(Candidate c) => string.Concat(
        new[] { Canonical(c.Text), c.Role.ToLowerInvariant(), c.Checked?.ToString() ?? "?" }
            .Select(f => $"{Encoding.UTF8.GetByteCount(f)}:{f}"));
    internal Observation? Observe(string goal, string app, IReadOnlyList<Candidate> candidates, string scene = "")
    {
        lock (gate)
        {
            if (!enabled || string.IsNullOrWhiteSpace(app) || !Eligible(goal) || candidates.Count is 0 or > 160) return null;
            try
            {
                string goalKey = Key(["goal", Canonical(goal), app.ToLowerInvariant()]);
                string layout = Key(new[] { "layout", goalKey }.Concat(candidates.Select(Signature).OrderBy(x => x, StringComparer.Ordinal)));
                string context = Key(["context", layout, scene]);
                string[] roles = ["button","checkbox","radiobutton","menuitem","hyperlink","tabitem","treeitem","listitem","splitbutton"];
                var keys = new Dictionary<int,string>();
                var ruleKeys = new Dictionary<int,string>();
                foreach (var g in candidates.GroupBy(Signature).Where(g => g.Count() == 1))
                {
                    var c = g.Single();
                    if (!roles.Contains(c.Role.ToLowerInvariant().Replace("controltype.", "")) || !Eligible(c.Text) || c.Checked == true) continue;
                    keys[c.Id] = Key(["candidate", context, g.Key]);
                    ruleKeys[c.Id] = Key(["rule", goalKey, g.Key]);
                }
                return new(generation, keys, ruleKeys, layout);
            }
            catch (ArgumentException) { return null; }
        }
    }
    internal string? Hint(Observation? observation)
    {
        lock (gate)
        {
            if (!enabled || observation == null || observation.Generation != generation) return null;
            List<string> hints = [];
            foreach (var (id, key) in observation.Keys.OrderBy(k => k.Key))
            {
                var cutoff = DateTimeOffset.UtcNow.AddDays(-30);
                var e = state.Entries.GetValueOrDefault(key);
                if (e?.Updated < cutoff) e = null;
                var rule = observation.RuleKeys.TryGetValue(id, out var rk) ? state.Rules?.GetValueOrDefault(rk) : null;
                if (rule?.Updated < cutoff) rule = null;
                if (e != null && e.Unchanged >= 2 && e.Unchanged >= e.Verified + e.Transitions)
                    hints.Add($"#{id} previously produced no observed change; reconsider.");
                else if (e != null && e.Verified > e.Unchanged)
                    hints.Add($"#{id} was part of a previously verified task.");
                else if (rule?.Transferable == true && !rule.Positive.Contains(observation.Layout))
                    hints.Add($"#{id} matches a verified rule from multiple different layouts; recheck current state.");
                else if (rule is { Negative.Length: > 0, Positive.Length: >= 2 })
                    hints.Add($"#{id} has conflicting prior outcomes; do not assume the rule transfers.");
                else if (e is { Transitions: >= 2, Unchanged: 0 })
                    hints.Add($"#{id} previously changed the UI; outcome unverified.");
            }
            return hints.Count == 0 ? null : "Local experience (advisory only; use current screen and safety checks): " + string.Join(" ", hints.Take(4));
        }
    }
    internal IReadOnlyDictionary<int,int> Priorities(Observation? observation)
    {
        lock (gate)
        {
            var result = new Dictionary<int,int>();
            if (!enabled || observation == null || observation.Generation != generation) return result;
            var cutoff = DateTimeOffset.UtcNow.AddDays(-30);
            foreach (var (id,key) in observation.Keys)
            {
                var e = state.Entries.GetValueOrDefault(key);
                if (e?.Updated < cutoff) e = null;
                var rule = observation.RuleKeys.TryGetValue(id,out var rk) ? state.Rules?.GetValueOrDefault(rk) : null;
                if (rule?.Updated < cutoff) rule = null;
                if (e != null && e.Unchanged >= 2 && e.Unchanged >= e.Verified + e.Transitions) result[id] = -1;
                else if (e != null && e.Verified > e.Unchanged) result[id] = 2;
                else if (rule?.Transferable == true) result[id] = 1;
            }
            return result;
        }
    }
    internal void Record(Observation? observation, int id, Outcome outcome)
    {
        lock (gate)
        {
            if (!enabled || observation == null || observation.Generation != generation || !observation.Keys.TryGetValue(id, out var key)) return;
            var e = state.Entries.GetValueOrDefault(key, new Entry(0,0,0,DateTimeOffset.UtcNow));
            e = outcome switch
            {
                Outcome.Verified => e with { Verified = Math.Min(20, e.Verified + 1) },
                Outcome.Transition => e with { Transitions = Math.Min(20, e.Transitions + 1) },
                _ => e with { Unchanged = Math.Min(20, e.Unchanged + 1) }
            };
            state.Entries[key] = e with { Updated = DateTimeOffset.UtcNow };
            if (observation.RuleKeys.TryGetValue(id, out var ruleKey))
            {
                var rules = state.Rules ?? new Dictionary<string,Rule>();
                var r = rules.GetValueOrDefault(ruleKey, new Rule([],[],DateTimeOffset.UtcNow));
                if (outcome == Outcome.Verified)
                    r = r with { Positive = r.Positive.Append(observation.Layout).Distinct().TakeLast(8).ToArray(),
                                 Negative = r.Negative.Where(x => x != observation.Layout).ToArray() };
                else if (outcome == Outcome.Unchanged && e.Unchanged >= 2)
                    r = r with { Negative = r.Negative.Append(observation.Layout).Distinct().TakeLast(8).ToArray(),
                                 Positive = r.Positive.Where(x => x != observation.Layout).ToArray() };
                rules[ruleKey] = r with { Updated = DateTimeOffset.UtcNow };
                state = state with { Rules = rules.Where(x => x.Value.Updated >= DateTimeOffset.UtcNow.AddDays(-30))
                    .OrderByDescending(x => x.Value.Updated).Take(128).ToDictionary() };
            }
            state = state with { Entries = state.Entries.Where(x => x.Value.Updated >= DateTimeOffset.UtcNow.AddDays(-30))
                .OrderByDescending(x => x.Value.Updated).Take(256).ToDictionary() };
            Save();
        }
    }
    // Only an explicit final, named UI receipt adds a new verification obligation.
    internal static string? FinalEvidence(string goal)
    {
        var m = Regex.Match(goal, """(?i)(?:\b(?:then|and)\s+verify\s+|[,;]\s*verify\s+|然后(?:验证|确认)\s*|然後(?:驗證|確認)\s*)(?:"([^"\r\n]+)"|“([^”\r\n]+)”|([^,;\r\n]+))\s*[.!?。！？]?$""");
        if (!m.Success) return null;
        string label = m.Groups.Cast<Group>().Skip(1).First(g=>g.Success).Value.Trim().TrimEnd('.','!','?','。','！','？');
        return label.Length is >= 2 and <= 100 ? label : null;
    }
    private void Save()
    {
        string tmp = path + ".tmp";
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(state));
            File.Move(tmp, path, overwrite: true);
        }
        catch { try { File.Delete(tmp); } catch { } }
    }
}
