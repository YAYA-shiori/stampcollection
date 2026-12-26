<#
.SYNOPSIS
    Runs a "YAYA as PLUGIN" plugin without SSP: checks the dictionaries, sends PLUGIN/2.0 requests, runs scenarios.
.DESCRIPTION
    The plugin folder is copied to a temporary folder first and yaya.dll is loaded from there, so the save data and
    the files of the real plugin are never changed. The copy starts without the save data unless -WithSave is given.
    yaya.dll is a 32-bit dll, so the script starts itself again in the 32-bit Windows PowerShell when needed.

    Without -Eval / -Event / -Scenario it only loads the dictionaries and prints the messages of YAYA.

    Scenario file (JSON, UTF-8). {work} is replaced by the temporary plugin folder (no trailing backslash).
      png    files to create before loading: "path": [width, height, "#rrggbb"]
      files  text files to create before loading: "path": "content" (null removes the file or folder)
      steps  requests, sent in this order to one loaded yaya.dll:
             name, method (GET / NOTIFY), id, sender, ref (array), headers (array of "Key: value"),
             or eval (YAYA code, through the "?? " request);
             expect / reject (arrays of regular expressions for the response), allowLog (messages are not a failure)

    Exit codes: 0 = OK, 1 = load error or failed scenario step, 2 = YAYA logged messages while handling a request.
    Keep this file ASCII-only and compatible with Windows PowerShell 5.1.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools/plugin.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools/plugin.ps1 -Event OnMenuExec -Sender Sakura -WithSave
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools/plugin.ps1 -Eval 'ARRAYSIZE(stamplist)' -WithSave
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools/plugin.ps1 -Scenario tools/scenario.json
#>
[CmdletBinding()]
param(
    [string]$Eval,
    [string]$Event,
    [string]$Sender,
    # Reference0, Reference1, ... separated by commas
    [string]$Reference,
    [switch]$Notify,
    [string]$Scenario,
    # Plugin folder (default: the parent of tools/)
    [string]$PluginDir,
    # Another yaya.dll to test with
    [string]$Dll,
    [ValidateSet('error', 'warning', 'note')]
    [string]$Level = 'warning',
    # Copy yaya_variable.cfg* too
    [switch]$WithSave,
    # Print the response of every scenario step
    [switch]$ShowResponse,
    # Leave the temporary folder and print its path
    [switch]$KeepWork
)
$ErrorActionPreference = 'Stop'

if ([IntPtr]::Size -ne 4) {
    $ps32 = Join-Path $env:windir 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
    $forward = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    foreach ($entry in $PSBoundParameters.GetEnumerator()) {
        if ($entry.Value -is [switch]) {
            if ($entry.Value) { $forward += "-$($entry.Key)" }
        } else {
            $forward += "-$($entry.Key)"
            # Windows PowerShell and older pwsh do not escape double quotes inside arguments of native commands
            if ($PSVersionTable.PSVersion -lt [version]'7.3') { $forward += ([string]$entry.Value) -replace '"', '\"' }
            else { $forward += [string]$entry.Value }
        }
    }
    & $ps32 @forward
    exit $LASTEXITCODE
}
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class PluginHost {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr LoadLibraryW(string path);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr h, string name);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalAlloc(uint flags, UIntPtr size);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalFree(IntPtr h);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int LoadFn(IntPtr h, int len);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int UnloadFn();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate IntPtr RequestFn(IntPtr h, ref int len);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate void SetLogHandlerFn(LogHandler handler);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate void LogHandler([MarshalAs(UnmanagedType.LPWStr)] string str, int mode, int id);

    static IntPtr dll;
    static LogHandler handler; // kept here so that the delegate is not collected while the dll can call it
    static List<string> log = new List<string>();
    static int maxMode;
    static readonly string[] Prefix = { "", "[FATAL] ", "[ERROR] ", "[WARN]  ", "[NOTE]  " };

    static T Export<T>(string name) where T : class {
        IntPtr p = GetProcAddress(dll, name);
        if (p == IntPtr.Zero) throw new Exception("yaya.dll has no export named " + name);
        return (T)(object)Marshal.GetDelegateForFunctionPointer(p, typeof(T));
    }
    static IntPtr ToGlobal(byte[] b) {
        IntPtr h = GlobalAlloc(0, (UIntPtr)(uint)Math.Max(b.Length, 1));
        Marshal.Copy(b, 0, h, b.Length);
        return h;
    }
    // mode: 1 = fatal, 2 = error, 3 = warning, 4 = note
    public static void Load(string path, string dir, int logMode) {
        maxMode = logMode;
        dll = LoadLibraryW(path);
        if (dll == IntPtr.Zero) throw new Exception("could not load " + path + " (error " + Marshal.GetLastWin32Error() + ")");
        handler = delegate(string str, int mode, int id) {
            if (mode >= 1 && mode <= maxMode && str != null) log.Add(Prefix[mode] + str.TrimEnd('\r', '\n'));
        };
        Export<SetLogHandlerFn>("Set_loghandler")(handler);
        byte[] b = Encoding.Default.GetBytes(dir);
        Export<LoadFn>("load")(ToGlobal(b), b.Length);
    }
    public static string Request(string text) {
        byte[] b = Encoding.UTF8.GetBytes(text);
        int len = b.Length;
        IntPtr r = Export<RequestFn>("request")(ToGlobal(b), ref len);
        if (r == IntPtr.Zero) return "";
        byte[] res = new byte[len];
        Marshal.Copy(r, res, 0, len);
        GlobalFree(r);
        return Encoding.UTF8.GetString(res);
    }
    public static string[] TakeLog() { string[] a = log.ToArray(); log.Clear(); return a; }
    public static void Unload() { if (dll == IntPtr.Zero) return; Export<UnloadFn>("unload")(); FreeLibrary(dll); dll = IntPtr.Zero; }
}
'@

function New-PngFile([string]$Path, [int]$Width, [int]$Height, [string]$Color) {
    Add-Type -AssemblyName System.Drawing
    $bitmap = New-Object Drawing.Bitmap($Width, $Height)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.Clear([Drawing.ColorTranslator]::FromHtml($Color))
    $graphics.Dispose()
    $bitmap.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
}

function New-Request([string]$Method, [string]$Id, [string]$From, [object[]]$Refs, [object[]]$Headers) {
    $lines = @("$Method PLUGIN/2.0", 'Charset: UTF-8', "ID: $Id")
    if ($From) { $lines += "Sender: $From" }
    foreach ($header in @($Headers)) { if ($header) { $lines += $header } }
    for ($i = 0; $i -lt @($Refs).Count; $i++) { $lines += "Reference${i}: $($Refs[$i])" }
    return ($lines -join "`r`n") + "`r`n`r`n"
}

# Makes byte values 1 and 2, which separate values, visible
function Format-Text([string]$Text) {
    return $Text.Replace("`r`n", "`n").Trim("`n").Replace([string][char]1, '<1>').Replace([string][char]2, '<2>')
}

if (-not $PluginDir) { $PluginDir = Split-Path -Parent $PSScriptRoot }
$PluginDir = (Resolve-Path -LiteralPath $PluginDir).ProviderPath.TrimEnd('\')
$definition = $null
if ($Scenario) {
    $definition = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Scenario).ProviderPath) | ConvertFrom-Json
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('yaya-plugin-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $work)
$exitCode = 0
try {
    $exclude = @('.git', '.github', 'profile', 'tools', 'ssp_plugin_log.txt')
    foreach ($item in Get-ChildItem -LiteralPath $PluginDir -Force) {
        if ($exclude -contains $item.Name) { continue }
        if (-not $WithSave -and $item.Name -like 'yaya_variable.cfg*') { continue }
        Copy-Item -LiteralPath $item.FullName -Destination $work -Recurse
    }
    if ($Dll) { Copy-Item -LiteralPath $Dll -Destination (Join-Path $work 'yaya.dll') -Force }

    if ($definition) {
        foreach ($kind in 'files', 'png') {
            if (-not $definition.$kind) { continue }
            foreach ($entry in $definition.$kind.PSObject.Properties) {
                $path = Join-Path $work $entry.Name
                if ($null -eq $entry.Value) {
                    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
                    continue
                }
                [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path))
                if ($kind -eq 'png') { New-PngFile $path $entry.Value[0] $entry.Value[1] $entry.Value[2] }
                else { [IO.File]::WriteAllText($path, $entry.Value) }
            }
        }
    }

    $mode = @{ error = 2; warning = 3; note = 4 }[$Level]
    [PluginHost]::Load((Join-Path $work 'yaya.dll'), "$work\", $mode)
    $loadLog = @([PluginHost]::TakeLog() | ForEach-Object { $_.Replace("$work\", '') })
    foreach ($line in $loadLog) { Write-Host $line }
    if ($loadLog -match '^\[(FATAL|ERROR)\]') {
        Write-Host 'plugin: FAILED - the dictionaries have load errors'
        $exitCode = 1
        return
    }
    $version = Format-Text ([PluginHost]::Request("?? GETSETTING('coreinfo.version')`r`n"))
    [void][PluginHost]::TakeLog()
    Write-Host "plugin: dictionaries loaded ($($version -replace '^!! ', ''))"

    $steps = @()
    if ($definition) { $steps = @($definition.steps) }
    elseif ($Eval) { $steps = @([pscustomobject]@{ eval = $Eval }) }
    elseif ($Event) {
        $refs = @()
        if ($Reference) { $refs = $Reference -split ',' }
        $steps = @([pscustomobject]@{ method = $(if ($Notify) { 'NOTIFY' } else { 'GET' }); id = $Event; sender = $Sender; ref = $refs })
    }

    $failed = 0
    foreach ($step in $steps) {
        if ($step.eval) { $text = '?? ' + $step.eval + "`r`n" }
        else {
            $refs = @()
            if ($null -ne $step.ref) { $refs = @($step.ref) }
            $text = New-Request $(if ($step.method) { $step.method } else { 'GET' }) $step.id $step.sender $refs @($step.headers)
        }
        $response = Format-Text ([PluginHost]::Request($text.Replace('{work}', $work)).Replace($work, '{work}'))
        $messages = @([PluginHost]::TakeLog() | ForEach-Object { $_.Replace("$work\", '') })

        if (-not $definition) {
            Write-Host $response
            foreach ($line in $messages) { Write-Host $line }
            if ($messages.Count) { $exitCode = 2 }
            continue
        }

        $problems = @()
        foreach ($pattern in @($step.expect)) { if ($pattern -and $response -notmatch $pattern) { $problems += "not found: $pattern" } }
        foreach ($pattern in @($step.reject)) { if ($pattern -and $response -match $pattern) { $problems += "must not appear: $pattern" } }
        if (-not $step.allowLog) { $problems += $messages }
        if ($problems.Count) {
            $failed++
            Write-Host "NG  $($step.name)"
            foreach ($problem in $problems) { Write-Host "      $problem" }
            Write-Host ('      | ' + $response.Replace("`n", "`n      | "))
        } else {
            Write-Host "ok  $($step.name)"
            if ($ShowResponse) { Write-Host ('      | ' + $response.Replace("`n", "`n      | ")) }
        }
    }
    if ($definition) {
        Write-Host "plugin: $($steps.Count - $failed) of $($steps.Count) steps passed"
        if ($failed) { $exitCode = 1 }
    }
} finally {
    # Always unload: YAYA must not call the log handler while the process is ending
    [PluginHost]::Unload()
    foreach ($line in [PluginHost]::TakeLog()) { Write-Host $line.Replace("$work\", ''); if (-not $exitCode) { $exitCode = 2 } }
    if ($KeepWork) { Write-Host "plugin: work folder: $work" }
    else { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    if ($exitCode) { exit $exitCode }
}
exit $exitCode
