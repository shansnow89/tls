$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$src = @'
using System;
using System.Net;
using System.Net.Sockets;
using System.Net.Security;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Concurrent;

public static class RdpRelay
{
    private static readonly object sync = new object();
    private static readonly ConcurrentDictionary<TcpClient, byte> clients =
        new ConcurrentDictionary<TcpClient, byte>();

    private static TcpListener listener;
    private static volatile bool running;

    private const string Host = "aws.tailc79624.ts.net";
    private const int RemotePort = 10000;
    private const int LocalPort = 13389;

    public static bool Running { get { return running; } }

    public static void Start()
    {
        lock (sync)
        {
            if (running) return;

            TcpListener l = new TcpListener(IPAddress.Loopback, LocalPort);
            l.Start();

            listener = l;
            running = true;

            try
            {
                Thread t = new Thread(() => AcceptLoop(l));
                t.IsBackground = true;
                t.Start();
            }
            catch
            {
                running = false;
                listener = null;
                l.Stop();
                throw;
            }
        }
    }

    private static void AcceptLoop(TcpListener current)
    {
        while (running)
        {
            TcpClient client = null;

            try
            {
                client = current.AcceptTcpClient();

                if (!running)
                {
                    client.Close();
                    break;
                }

                clients.TryAdd(client, 0);

                if (!ThreadPool.QueueUserWorkItem(
                    state => Handle((TcpClient)state), client))
                    Close(client);
            }
            catch
            {
                if (client != null) Close(client);
                if (running) Stop();
                break;
            }
        }
    }

    private static void Handle(TcpClient client)
    {
        TcpClient remote = new TcpClient();
        Task up = null;
        Task down = null;

        try
        {
            if (!running) return;

            clients.TryAdd(remote, 0);
            remote.Connect(Host, RemotePort);

            using (SslStream tls = new SslStream(remote.GetStream(), false))
            {
                tls.AuthenticateAsClient(Host);

                NetworkStream local = client.GetStream();

                up = Task.Run(() => local.CopyTo(tls));
                down = Task.Run(() => tls.CopyTo(local));

                Task.WaitAny(up, down);
            }
        }
        catch { }
        finally
        {
            Close(client);
            Close(remote);

            if (up != null && down != null)
            {
                try { Task.WaitAll(up, down); }
                catch { }
            }
        }
    }

    private static void Close(TcpClient client)
    {
        if (client == null) return;

        clients.TryRemove(client, out byte ignored);

        try { client.Close(); }
        catch { }
    }

    public static void Stop()
    {
        lock (sync)
        {
            if (!running) return;

            running = false;

            TcpListener current = listener;
            listener = null;

            try { if (current != null) current.Stop(); }
            catch { }

            foreach (TcpClient client in clients.Keys)
                Close(client);
        }
    }
}
'@

if (-not ('RdpRelay' -as [type])) {
    Add-Type -TypeDefinition $src -Language CSharp
}

function New-Icon([Drawing.Color]$Color) {
    $bmp = New-Object Drawing.Bitmap(16,16)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $b = New-Object Drawing.SolidBrush($Color)
    $h = [IntPtr]::Zero

    try {
        $g.SmoothingMode = 'AntiAlias'
        $g.FillEllipse($b,1,1,14,14)
        $h = $bmp.GetHicon()
        return [Drawing.Icon]::FromHandle($h).Clone()
    }
    finally {
        if ($h -ne [IntPtr]::Zero) {
            [void][RdpTrayNative]::DestroyIcon($h)
        }
        $b.Dispose()
        $g.Dispose()
        $bmp.Dispose()
    }
}

if (-not ('RdpTrayNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RdpTrayNative
{
    [DllImport("user32.dll")]
    public static extern bool DestroyIcon(IntPtr handle);
}
'@
}

$green = New-Icon ([Drawing.Color]::ForestGreen)
$red = New-Icon ([Drawing.Color]::Firebrick)

$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = $red
$tray.Text = 'Stopped'

$menu = New-Object Windows.Forms.ContextMenuStrip
$start = $menu.Items.Add('START')
$stop = $menu.Items.Add('STOP')
[void]$menu.Items.Add('-')
$exit = $menu.Items.Add('EXIT')

$tray.ContextMenuStrip = $menu

function Update-State {
    $active = [RdpRelay]::Running

    $tray.Icon = if ($active) { $green } else { $red }
    $tray.Text = if ($active) { 'Running' } else { 'Stopped' }

    $start.Enabled = -not $active
    $stop.Enabled = $active
}

function Start-Relay {
    try {
        [RdpRelay]::Start()
    }
    catch {
        [RdpRelay]::Stop()
    }
    Update-State
}

function Stop-Relay {
    [RdpRelay]::Stop()
    Update-State
}

$start.Add_Click({ Start-Relay })
$stop.Add_Click({ Stop-Relay })

$tray.Add_MouseClick({
    if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) {
        if ([RdpRelay]::Running) {
            Stop-Relay
        }
        else {
            Start-Relay
        }
    }
})

$exit.Add_Click({
    [RdpRelay]::Stop()
    [Windows.Forms.Application]::Exit()
})

try {
    Update-State
    $tray.Visible = $true
    [Windows.Forms.Application]::Run()
}
finally {
    [RdpRelay]::Stop()
    $tray.Visible = $false
    $tray.Dispose()
    $menu.Dispose()
    $green.Dispose()
    $red.Dispose()
}
