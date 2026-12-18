// Stream Deck Lights Out - minimal Windows service wrapper.
//
// Compiled at install time by install-service.ps1 using the .NET Framework
// C# compiler that ships with every Windows 10/11 machine (csc.exe in
// %WINDIR%\Microsoft.NET\Framework64\v4.0.30319) - nothing is downloaded and
// there are no third-party binaries. Source must stay C# 5 compatible.
//
// Responsibilities:
//   * run the node daemon from BOOT (deck bright even before anyone logs in)
//   * restart the daemon if it dies (30 s watchdog)
//   * on service stop / system shutdown: kill the resident daemon, then run
//     "node streamdeck-lights-out.mjs --darken-once" so the deck goes dark
//     (LCD black + backlight 0) before power-off, within SCM's wait-to-kill
//     window. CanShutdown must be true or SCM never delivers
//     SERVICE_CONTROL_SHUTDOWN.
//
// Test interactively without installing anything:
//   StreamDeckLightsOutService.exe --console C:\path\to\streamdeck-lights-out
//   (Ctrl+C darkens the deck and exits)
//
// Logs and the install-dir pointer live in C:\ProgramData\streamdeck-lights-out
// because the service runs as SYSTEM, whose profile directory is off-limits.
// The daemon itself is stateless: it only writes brightness values.

using System;
using System.Diagnostics;
using System.IO;
using System.ServiceProcess;
using System.Threading;

public sealed class StreamDeckLightsOutService : ServiceBase
{
	private static readonly string DataDir = Path.Combine(
		Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
		"streamdeck-lights-out");
	private static readonly string LogFile = Path.Combine(DataDir, "service.log");
	private static readonly string ConfigFile = Path.Combine(DataDir, "install-dir.txt");

	private Timer watchdog;
	private Process daemon;
	private string installDir;
	private volatile bool shuttingDown;

	public StreamDeckLightsOutService()
	{
		this.ServiceName = "StreamDeckLightsOut";
		this.CanStop = true;
		this.CanShutdown = true; // receive SERVICE_CONTROL_SHUTDOWN - critical
	}

	public static int Main(string[] argv)
	{
		try { Directory.CreateDirectory(DataDir); } catch { }
		if (argv.Length > 0 && argv[0] == "--console")
		{
			StreamDeckLightsOutService svc = new StreamDeckLightsOutService();
			svc.RunConsole(argv.Length > 1 ? argv[1] : null);
			return 0;
		}
		ServiceBase.Run(new StreamDeckLightsOutService());
		return 0;
	}

	protected override void OnStart(string[] args)
	{
		installDir = ResolveInstallDir(args);
		StartDaemon();
		watchdog = new Timer(WatchdogTick, null, TimeSpan.FromSeconds(30), TimeSpan.FromSeconds(30));
		Log("service started; install dir: " + installDir);
	}

	protected override void OnStop()
	{
		DarkenAndStop("OnStop");
	}

	protected override void OnShutdown()
	{
		DarkenAndStop("OnShutdown");
		base.OnShutdown();
	}

	private void WatchdogTick(object state)
	{
		if (shuttingDown) return;
		try
		{
			if (daemon == null || daemon.HasExited)
			{
				Log("daemon is not running - restarting");
				StartDaemon();
			}
		}
		catch (Exception ex) { Log("watchdog error: " + ex.Message); }
	}

	private static string ResolveInstallDir(string[] args)
	{
		if (args != null && args.Length > 0 && Directory.Exists(args[0])) return args[0];
		if (File.Exists(ConfigFile)) return File.ReadAllText(ConfigFile).Trim();
		throw new InvalidOperationException(
			"install directory unknown - run install-service.ps1 from the repo, or pass it as an argument");
	}

	private static string FindNode()
	{
		string fromEnv = Environment.GetEnvironmentVariable("STREAMDECK_NODE");
		if (!string.IsNullOrEmpty(fromEnv) && File.Exists(fromEnv)) return fromEnv;
		string standard = Path.Combine(
			Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "node.exe");
		if (File.Exists(standard)) return standard;
		string pathVar = Environment.GetEnvironmentVariable("PATH") ?? "";
		string[] dirs = pathVar.Split(';');
		for (int i = 0; i < dirs.Length; i++)
		{
			try
			{
				string dir = dirs[i].Trim();
				if (dir.Length == 0) continue;
				string candidate = Path.Combine(dir, "node.exe");
				if (File.Exists(candidate)) return candidate;
			}
			catch { }
		}
		throw new InvalidOperationException("node.exe not found - install Node.js LTS first");
	}

	private ProcessStartInfo NewNodeInvocation(string nodeArgs)
	{
		string script = Path.Combine(installDir, "streamdeck-lights-out.mjs");
		ProcessStartInfo psi = new ProcessStartInfo(FindNode(), "\"" + script + "\" " + nodeArgs);
		psi.UseShellExecute = false;
		psi.RedirectStandardOutput = true;
		psi.RedirectStandardError = true;
		psi.CreateNoWindow = true;
		return psi;
	}

	private void StartDaemon()
	{
		try
		{
			daemon = Process.Start(NewNodeInvocation(""));
			PumpOnThread(daemon.StandardOutput, "daemon-out");
			PumpOnThread(daemon.StandardError, "daemon-err");
			Log("daemon started (pid " + daemon.Id + ")");
		}
		catch (Exception ex)
		{
			daemon = null;
			Log("failed to start daemon: " + ex.Message);
		}
	}

	private void DarkenAndStop(string reason)
	{
		shuttingDown = true;
		try
		{
			if (watchdog != null)
			{
				watchdog.Change(Timeout.Infinite, Timeout.Infinite);
				watchdog.Dispose();
			}
		}
		catch { }
		try
		{
			if (daemon != null)
			{
				try
				{
					if (!daemon.HasExited)
					{
						Log(reason + ": stopping resident daemon");
						daemon.Kill();
						daemon.WaitForExit(1000);
					}
				}
				catch (Exception ex) { Log("kill failed: " + ex.Message); }
			}
			Log(reason + ": running --darken-once");
			Process p = Process.Start(NewNodeInvocation("--darken-once"));
			using (p)
			{
				if (!p.WaitForExit(3000))
				{
					try { p.Kill(); } catch { }
					Log("darken-once did not finish in time (deck off or unplugged?)");
				}
				else Log("darken-once exited with code " + p.ExitCode);
			}
		}
		catch (Exception ex) { Log(reason + " failed: " + ex.Message); }
		finally { daemon = null; }
	}

	private static void PumpOnThread(StreamReader reader, string tag)
	{
		Thread t = new Thread(delegate()
		{
			try
			{
				string line;
				while ((line = reader.ReadLine()) != null) Log(tag + ": " + line);
			}
			catch { }
		});
		t.IsBackground = true;
		t.Start();
	}

	private static void Log(string message)
	{
		string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + message;
		try { File.AppendAllText(LogFile, line + Environment.NewLine); } catch { }
		try { Console.Error.WriteLine(line); } catch { }
	}

	private void RunConsole(string dirOverride)
	{
		installDir = ResolveInstallDir(dirOverride != null ? new string[] { dirOverride } : null);
		Console.CancelKeyPress += delegate(object sender, ConsoleCancelEventArgs e)
		{
			DarkenAndStop("Ctrl+C");
			Environment.Exit(0);
		};
		OnStart(new string[0]);
		Log("console mode - press Ctrl+C to darken the deck and exit");
		Thread.Sleep(Timeout.Infinite);
	}
}