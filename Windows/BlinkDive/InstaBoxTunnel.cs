using System.Net;
using System.Net.Sockets;

namespace BlinkDive;

internal static class InstaBoxTunnel
{
    // Only the loopback side may change. Never stop another process to acquire a port.
    internal static int SelectLocalPort(int preferred)
    {
        try { return BindLoopback(preferred); }
        catch (SocketException error) when (error.SocketErrorCode is SocketError.AddressAlreadyInUse or SocketError.AccessDenied)
        {
            return BindLoopback(0);
        }
    }

    private static int BindLoopback(int port)
    {
        using var listener = new TcpListener(IPAddress.Loopback, port) { ExclusiveAddressUse = true };
        listener.Start();
        return ((IPEndPoint)listener.LocalEndpoint).Port;
    }
}
