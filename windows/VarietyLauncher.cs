// SPDX-License-Identifier: GPL-3.0-only
using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

internal static class VarietyLauncher
{
    [STAThread]
    private static void Main(string[] args)
    {
        try
        {
            string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "variety.ps1");
            if (!File.Exists(script))
                throw new FileNotFoundException("Arquivo variety.ps1 não encontrado.", script);

            string powershell = Path.Combine(Environment.SystemDirectory,
                @"WindowsPowerShell\v1.0\powershell.exe");
            bool autoStart = args.Length == 1 && args[0] == "--autostart";
            var settings = new ProcessStartInfo(powershell,
                "-NoProfile -STA -ExecutionPolicy Bypass -File \"" + script + "\"" +
                (autoStart ? " -AutoStart" : ""))
            {
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using (Process.Start(settings)) { }
        }
        catch (Exception error)
        {
            MessageBox.Show(error.Message, "Variety - Erro", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
