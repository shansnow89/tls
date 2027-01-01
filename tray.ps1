$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$HostName = 'aws.tailc79624.ts.net'
$RemotePort = 10000
$LocalPort = 13389

if (-not ('RelayNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RelayNative {
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool DestroyIcon(IntPtr h);
}
'@
}

if (-not ('LocalTlsRelay' -as [type])) {
    Add-Type -ReferencedAssemblies System.dll -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Net.Security;
using System.Threading;
using System.Threading.Tasks;

public sealed class LocalTlsRelay : IDisposable {
    private readonly object gate = new object();
    private readonly ConcurrentDictionary<TcpClient, byte> clients =
        new ConcurrentDictionary<TcpClient, byte>();

    private TcpListener listener;
    private CancellationTokenSource cancel;
    private int running;
    private readonly string host;
    private readonly int remotePort;
    private readonly int localPort;

    public LocalTlsRelay(string h, int rp, int lp) {
        host = h; remotePort = rp; localPort = lp;
    }

    public bool IsRunning { get { return Volatile.Read(ref running) == 1; } }

    public void Start() {
        lock (gate) {
            if (running == 1) return;
            TcpListener l = new TcpListener(IPAddress.Loopback, localPort);
            l.Start();
            listener = l;
            cancel = new CancellationTokenSource();
            Volatile.Write(ref running, 1);
            CancellationToken token = cancel.Token;
            Task.Run(() => AcceptLoop(l, token));
        }
    }

    private void AcceptLoop(TcpListener l, CancellationToken token) {
        while (!token.IsCancellationRequested) {
            TcpClient c = null;
            try {
                c = l.AcceptTcpClient();
                lock (gate) {
                    if (running != 1 || token.IsCancellationRequested) {
                        c.Close(); break;
                    }
                    clients.TryAdd(c, 0);
                }
                TcpClient accepted = c;
                Task.Run(() => HandleClient(accepted, token));
            }
            catch (SocketException) {
                if (c != null) c.Close();
                if (token.IsCancellationRequested) break;
                Thread.Sleep(100);
            }
            catch (ObjectDisposedException) { break; }
            catch {
                if (c != null) c.Close();
                if (token.IsCancellationRequested) break;
            }
        }
    }

    private void HandleClient(TcpClient local, CancellationToken token) {
        TcpClient remote = null;
        SslStream tls = null;
        try {
            if (token.IsCancellationRequested) return;
            remote = new TcpClient();
            lock (gate) {
                if (running != 1 || token.IsCancellationRequested) return;
                clients.TryAdd(remote, 0);
            }

            remote.Connect(host, remotePort);
            if (token.IsCancellationRequested) return;

            tls = new SslStream(remote.GetStream(), false);
            tls.AuthenticateAsClient(host);

            NetworkStream input = local.GetStream();
            Task a = input.CopyToAsync(tls);
            Task b = tls.CopyToAsync(input);
            Task.WaitAny(a, b);
        }
        catch { }
        finally {
            try { if (tls != null) tls.Dispose(); } catch { }
            try { if (remote != null) remote.Close(); } catch { }
            try { local.Close(); } catch { }

            byte removed;
            if (remote != null) clients.TryRemove(remote, out removed);
            clients.TryRemove(local, out removed);
        }
    }

    public void Stop() {
        lock (gate) {
            Volatile.Write(ref running, 0);
            try { if (cancel != null) cancel.Cancel(); } catch { }
            try { if (listener != null) listener.Stop(); } catch { }

            foreach (TcpClient c in clients.Keys) {
                try { c.Close(); } catch { }
            }
            clients.Clear();
            listener = null;

            if (cancel != null) {
                try { cancel.Dispose(); } catch { }
                cancel = null;
            }
        }
    }

    public void Dispose() { Stop(); }
}
'@
}

$relay = New-Object LocalTlsRelay -ArgumentList $HostName, $RemotePort, $LocalPort

function New-DotIcon([Drawing.Color]$Color) {
    $bmp = New-Object Drawing.Bitmap 16,16
    $g = [Drawing.Graphics]::FromImage($bmp)
    $b = New-Object Drawing.SolidBrush $Color
    $h = [IntPtr]::Zero
    try {
        $g.SmoothingMode = 'AntiAlias'
        $g.Clear([Drawing.Color]::Transparent)
        $g.FillEllipse($b,1,1,14,14)
        $h = $bmp.GetHicon()
        return [Drawing.Icon]::FromHandle($h).Clone()
    }
    finally {
        if ($h -ne [IntPtr]::Zero) { [void][RelayNative]::DestroyIcon($h) }
        $b.Dispose(); $g.Dispose(); $bmp.Dispose()
    }
}

$green = New-DotIcon ([Drawing.Color]::ForestGreen)
$red = New-DotIcon ([Drawing.Color]::Firebrick)

$tray = New-Object Windows.Forms.NotifyIcon
$menu = New-Object Windows.Forms.ContextMenuStrip
$start = $menu.Items.Add('Start')
$stop = $menu.Items.Add('Stop')
[void]$menu.Items.Add('-')
$exit = $menu.Items.Add('Exit')
$tray.ContextMenuStrip = $menu

function Sync-Tray {
    $on = $relay.IsRunning
    $tray.Icon = if ($on) { $green } else { $red }
    $tray.Text = if ($on) { "Relay Running :$LocalPort" } else { "Relay Stopped :$LocalPort" }
    $start.Enabled = -not $on
    $stop.Enabled = $on
}

function Start-Relay {
    try {
        $relay.Start()
        Sync-Tray
    }
    catch {
        $relay.Stop()
        Sync-Tray
        $msg = $_.Exception.Message
        if ($msg.Length -gt 200) { $msg = $msg.Substring(0,200) }
        $tray.ShowBalloonTip(4000,'Relay error',$msg,[Windows.Forms.ToolTipIcon]::Error)
    }
}

function Stop-Relay {
    try { $relay.Stop() }
    catch { Write-Warning $_.Exception.Message }
    Sync-Tray
}

function Toggle-Relay {
    if ($relay.IsRunning) { Stop-Relay } else { Start-Relay }
}

$start.Add_Click({ Start-Relay })
$stop.Add_Click({ Stop-Relay })
$tray.Add_MouseClick({
    if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { Toggle-Relay }
})
$exit.Add_Click({
    Stop-Relay
    $tray.Visible = $false
    [Windows.Forms.Application]::ExitThread()
})

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Sync-Tray })

try {
    Sync-Tray
    $tray.Visible = $true
    $timer.Start()
    [Windows.Forms.Application]::Run()
}
finally {
    $timer.Stop()
    $timer.Dispose()
    $relay.Dispose()
    $tray.Visible = $false
    $tray.Dispose()
    $menu.Dispose()
    $green.Dispose()
    $red.Dispose()
}
