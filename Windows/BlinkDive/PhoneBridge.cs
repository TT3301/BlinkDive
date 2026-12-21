using System.Net;
using System.Net.NetworkInformation;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;

namespace BlinkDive;

internal enum CommandStatus { Pending, Running, Completed, Cancelled, Failed }

internal sealed class CommandReceipt
{
    public Guid Id { get; } = Guid.NewGuid();
    public volatile CommandStatus Status = CommandStatus.Pending;
}

internal sealed record ScreenFramePayload(
    string ImageBase64,
    int Width,
    int Height,
    string WindowTitle,
    string MachineName);

internal sealed record RemoteTouchCommand(
    string Action,
    double Nx,
    double Ny,
    int DeltaY);

internal sealed class PhoneBridge : IAsyncDisposable
{
    // Only the outcome crosses back to the phone. Keep a bounded history per pairing.
    private readonly Queue<CommandReceipt> receipts = new();
    private readonly WebApplication app;
    private readonly X509Certificate2 certificate;
    private readonly CancellationTokenSource lifetime = new();
    private readonly string token = System.Buffers.Text.Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));
    private readonly IPAddress host;
    public bool Expired => DateTime.UtcNow >= certificate.NotAfter.ToUniversalTime();

    public static bool Private(IPAddress? address) => address?.GetAddressBytes() is
        [10, _, _, _] or [172, >= 16 and <= 31, _, _] or [192, 168, _, _];

    public static IPAddress[] Addresses() => NetworkInterface.GetAllNetworkInterfaces()
        .Where(n => n.OperationalStatus == OperationalStatus.Up)
        .SelectMany(n => n.GetIPProperties().UnicastAddresses)
        .Select(a => a.Address).Where(Private).Distinct().ToArray();

    public string PairingCode => JsonSerializer.Serialize(new
    {
        v = 1, host = host.ToString(), port = new Uri(app.Urls.Single()).Port,
        sha256 = certificate.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant(), token
    });

    public PhoneBridge(IPAddress host, Func<string, Exchange?, CancellationToken, Task<string?>> ask,
                       Func<string, CommandReceipt, CancellationToken, Task<bool>> offer,
                       Func<CancellationToken, Task<ScreenFramePayload?>>? captureScreen = null,
                       Func<RemoteTouchCommand, CancellationToken, Task<string>>? handleTouch = null)
    {
        if (!Private(host)) throw new ArgumentException("Select a private IPv4 address.");
        this.host = host;
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var request = new CertificateRequest("CN=BlinkDive", key, HashAlgorithmName.SHA256);
        var names = new SubjectAlternativeNameBuilder();
        names.AddIpAddress(host);
        request.CertificateExtensions.Add(names.Build());
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
            new OidCollection { new Oid("1.3.6.1.5.5.7.3.1") }, false));
        var now = DateTimeOffset.UtcNow;
        // Windows Schannel needs a key container for a server certificate.
        // Reimport in memory, letting Windows release the key with the certificate.
        using var generated = request.CreateSelfSigned(now.AddMinutes(-5), now.AddDays(1));
        var pfx = generated.Export(X509ContentType.Pkcs12);
        try { certificate = X509CertificateLoader.LoadPkcs12(pfx, null, X509KeyStorageFlags.UserKeySet); }
        finally { CryptographicOperations.ZeroMemory(pfx); }
        var builder = WebApplication.CreateSlimBuilder(new WebApplicationOptions { Args = [] });
        builder.Configuration.Sources.Clear();
        builder.Logging.ClearProviders();
        builder.WebHost.UseKestrel(options =>
        {
            options.Limits.MaxRequestBodySize = 64 * 1024;
            options.Limits.RequestHeadersTimeout = TimeSpan.FromSeconds(10);
            options.Limits.KeepAliveTimeout = TimeSpan.FromSeconds(15);
            options.Listen(host, 0, listener => listener.UseHttps(https =>
            {
                https.ServerCertificate = certificate;
                https.HandshakeTimeout = TimeSpan.FromSeconds(10);
            }));
        });
        app = builder.Build();
        app.Run(async context =>
        {
            var req = context.Request;
            context.Response.Headers.CacheControl = "no-store";
            IResult Error(int status, string message) => Results.Json(new { error = message }, statusCode: status);
            async Task<IResult> Handle()
            {
                if (!req.IsHttps || !Private(context.Connection.RemoteIpAddress) || lifetime.IsCancellationRequested || Expired ||
                    !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes("Bearer " + token),
                        Encoding.UTF8.GetBytes(req.Headers.Authorization.ToString())))
                {
                    if (req.Protocol == "HTTP/1.1") context.Response.Headers.Connection = "close";
                    return Error(401, "Scan the code again.");
                }
                if (!HttpMethods.IsPost(req.Method) || !req.HasJsonContentType())
                    return Error(400, "Expected a JSON POST.");
                using var work = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted, lifetime.Token);
                using var doc = await JsonDocument.ParseAsync(req.Body,
                    new() { MaxDepth = 4, AllowDuplicateProperties = false }, work.Token);
                var body = doc.RootElement;
                switch (req.Path.Value)
                {
                    case "/v1/status":
                        return Results.Json(new { answer = "Ready" });
                    case "/v1/ask":
                        string question = Field(body, "question", 2000);
                        Exchange? previous = null;
                        if (body.TryGetProperty("previous", out var prior) && prior.ValueKind != JsonValueKind.Null)
                            previous = new(Field(prior, "question", 2000), Field(prior, "answer", 4000));
                        var answer = await ask(question, previous, work.Token);
                        if (string.IsNullOrWhiteSpace(answer) || answer.Length > 4000)
                            return Error(503, "Connect Codex in BlinkDive on the computer.");
                        return Results.Json(new { answer });
                    case "/v1/desktop":
                        string command = Field(body, "command", 500);
                        if (command.Any(char.IsControl)) return Error(400, "Enter a single line.");
                        var receipt = new CommandReceipt();
                        if (!await offer(command, receipt, work.Token))
                            return Error(409, "Finish the current request on the computer first.");
                        lock (receipts)
                        {
                            receipts.Enqueue(receipt);
                            if (receipts.Count > 32) receipts.Dequeue();
                        }
                        return Results.Json(new
                        {
                            answer = "Sent to BlinkDive. Preview and confirm on the computer.",
                            receiptId = receipt.Id
                        });
                    case "/v1/desktop/status":
                        if (!Guid.TryParseExact(Field(body, "receiptId", 36), "D", out var id))
                            return Error(400, "Invalid receipt.");
                        CommandReceipt? match;
                        lock (receipts) match = receipts.FirstOrDefault(item => item.Id == id);
                        if (match == null) return Error(404, "Check the result on your computer.");
                        return Results.Json(new { answer = match.Status.ToString().ToLowerInvariant() });
                    case "/v1/screen":
                        if (captureScreen == null)
                            return Error(503, "Remote screen view is unavailable.");
                        var frame = await captureScreen(work.Token);
                        if (frame == null)
                            return Error(503, "Could not capture the desktop screen.");
                        return Results.Json(new
                        {
                            imageBase64 = frame.ImageBase64,
                            width = frame.Width,
                            height = frame.Height,
                            windowTitle = frame.WindowTitle,
                            machineName = frame.MachineName
                        });
                    case "/v1/touch":
                        if (handleTouch == null)
                            return Error(503, "Remote desktop touch is unavailable.");
                        string touchAction = Field(body, "action", 24);
                        if (touchAction is not ("click" or "doubleClick" or "rightClick" or "scroll"))
                            return Error(400, "Unsupported touch action.");
                        double nx = UnitCoordinate(body, "nx");
                        double ny = UnitCoordinate(body, "ny");
                        int deltaY = 0;
                        if (body.TryGetProperty("deltaY", out var dyProp) && dyProp.ValueKind != JsonValueKind.Null)
                        {
                            if (dyProp.ValueKind != JsonValueKind.Number || !dyProp.TryGetInt32(out int parsedDelta))
                                return Error(400, "Invalid scroll delta.");
                            deltaY = Math.Clamp(parsedDelta, -1800, 1800);
                        }
                        string touchAnswer = await handleTouch(new RemoteTouchCommand(touchAction, nx, ny, deltaY), work.Token);
                        return Results.Json(new { answer = string.IsNullOrWhiteSpace(touchAnswer) ? "Done" : touchAnswer });
                    default: return Error(404, "Unknown endpoint.");
                }
            }
            IResult result;
            try { result = await Handle(); }
            catch (Exception e) when (e is JsonException or BadHttpRequestException)
            {
                result = Error(400, "Invalid request.");
            }
            catch (Exception) { result = Error(503, "BlinkDive is busy or unavailable."); }
            if (!context.RequestAborted.IsCancellationRequested && !lifetime.IsCancellationRequested)
                await result.ExecuteAsync(context);
        });
    }

    private static double UnitCoordinate(JsonElement obj, string name)
    {
        if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out var value) ||
            value.ValueKind != JsonValueKind.Number || !value.TryGetDouble(out double num) ||
            double.IsNaN(num) || double.IsInfinity(num) || num < 0.0 || num > 1.0)
            throw new JsonException();
        return num;
    }

    private static string Field(JsonElement obj, string name, int limit)
    {
        if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out var value) ||
            value.ValueKind != JsonValueKind.String || value.GetString() is not { } text ||
            string.IsNullOrWhiteSpace(text) || text.Length > limit) throw new JsonException();
        return text;
    }

    public Task StartAsync() => app.StartAsync(lifetime.Token);

    public async ValueTask DisposeAsync()
    {
        lifetime.Cancel();
        await app.DisposeAsync();
        certificate.Dispose();
    }
}
