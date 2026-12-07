using System;
using System.Diagnostics;
using System.IO;
using System.Text;

internal static class SetupLauncher
{
    private static string QuoteArg(string arg)
    {
        if (string.IsNullOrEmpty(arg)) return "\"\"";
        bool needsQuote = false;
        foreach (char c in arg)
        {
            if (char.IsWhiteSpace(c) || c == '"' || c == '&')
            {
                needsQuote = true;
                break;
            }
        }
        if (!needsQuote) return arg;
        var sb = new StringBuilder();
        sb.Append('"');
        int backslashes = 0;
        foreach (char c in arg)
        {
            if (c == '\\')
            {
                backslashes++;
            }
            else if (c == '"')
            {
                sb.Append('\\', backslashes * 2 + 1);
                sb.Append('"');
                backslashes = 0;
            }
            else
            {
                if (backslashes > 0)
                {
                    sb.Append('\\', backslashes);
                    backslashes = 0;
                }
                sb.Append(c);
            }
        }
        if (backslashes > 0) sb.Append('\\', backslashes * 2);
        sb.Append('"');
        return sb.ToString();
    }

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string scriptsDir = Path.Combine(baseDir, "skills", "multi-agent-collab", "scripts");
            string controlCenter = Path.Combine(scriptsDir, "control_center.ps1");
            string cliScript = Path.Combine(scriptsDir, "cli.ps1");

            bool launchGui = (args == null || args.Length == 0);
            string initialTab = null;

            if (!launchGui && args.Length == 1)
            {
                string first = args[0].Trim().ToLowerInvariant();
                if (first == "gui") { launchGui = true; }
                else if (first == "endpoints") { launchGui = true; initialTab = "endpoints"; }
                else if (first == "locks") { launchGui = true; initialTab = "locks"; }
                else if (first == "doctor-gui") { launchGui = true; initialTab = "doctor"; }
            }

            if (launchGui)
            {
                if (!File.Exists(controlCenter)) return 2;
                var sb = new StringBuilder();
                sb.Append("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File ");
                sb.Append(QuoteArg(controlCenter));
                if (!string.IsNullOrEmpty(initialTab))
                {
                    sb.Append(" -InitialTab ");
                    sb.Append(QuoteArg(initialTab));
                }

                var psi = new ProcessStartInfo("powershell.exe", sb.ToString())
                {
                    WorkingDirectory = baseDir,
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                Process.Start(psi);
                return 0;
            }
            else
            {
                if (!File.Exists(cliScript)) return 2;
                var sb = new StringBuilder();
                sb.Append("-NoProfile -ExecutionPolicy Bypass -File ");
                sb.Append(QuoteArg(cliScript));
                foreach (string a in args)
                {
                    sb.Append(' ');
                    sb.Append(QuoteArg(a));
                }

                var psi = new ProcessStartInfo("powershell.exe", sb.ToString())
                {
                    WorkingDirectory = baseDir,
                    UseShellExecute = false,
                    CreateNoWindow = false
                };
                using (Process p = Process.Start(psi))
                {
                    if (p == null) return 1;
                    p.WaitForExit();
                    return p.ExitCode;
                }
            }
        }
        catch
        {
            return 1;
        }
    }
}
