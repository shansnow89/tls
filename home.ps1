$ErrorActionPreference='Stop';$code=@'
using System;
using System.Net;
using System.Net.Sockets;
using System.Net.Security;
using System.Threading.Tasks;
public class RdpTls
{
 const string Host="aws.tailc79624.ts.net";
 public static void Start()
 {
  var l=new TcpListener(IPAddress.Loopback,13389);
  l.Start();
  while(true)
  {
   var c=l.AcceptTcpClient();
   Task.Run(()=>Handle(c));
  }
 }
 static void Handle(TcpClient c)
 {
  TcpClient r=null;
  try
  {
   r=new TcpClient();
   r.Connect(Host,10000);
   using(var t=new SslStream(r.GetStream(),false))
   {
    t.AuthenticateAsClient(Host);
    var a=c.GetStream().CopyToAsync(t);
    var b=t.CopyToAsync(c.GetStream());
    Task.WaitAny(a,b);
   }
  }
  catch(Exception e){Console.Error.WriteLine(e.Message);}
  finally{c.Close();if(r!=null)r.Close();}
 }
}
'@;Add-Type -TypeDefinition $code -Language CSharp;[RdpTls]::Start()
