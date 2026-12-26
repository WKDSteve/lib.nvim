# lock.ps1 -- who holds a file, through the Windows Restart Manager (P/Invoke, compiled per call by Add-Type).
# Run by `lib.nvim.cross.fs.lock` with `-File` and without an execution policy switch. It is a file of the plugin:
# nothing is written anywhere and started from there.
param([Parameter(Mandatory=$true)][string]$Path)
# Says that the script runs at all: a refusal of the execution policy never gets here.
Write-Output 'LIB_PS_STARTED'
# A failed lookup ends the script with a non-zero exit: left running, it would go on to answer "nobody".
$ErrorActionPreference = 'Stop'

Add-Type -ErrorAction Stop @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class RmLock {
  [StructLayout(LayoutKind.Sequential)]
  struct RM_UNIQUE_PROCESS { public int dwProcessId; public System.Runtime.InteropServices.ComTypes.FILETIME ProcessStartTime; }

  const int CCH_RM_MAX_APP_NAME = 255;
  const int CCH_RM_MAX_SVC_NAME = 63;

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct RM_PROCESS_INFO {
    public RM_UNIQUE_PROCESS Process;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCH_RM_MAX_APP_NAME + 1)] public string strAppName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCH_RM_MAX_SVC_NAME + 1)] public string strServiceShortName;
    public int ApplicationType;
    public uint AppStatus;
    public uint TSSessionId;
    [MarshalAs(UnmanagedType.Bool)] public bool bRestartable;
  }

  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
  static extern int RmStartSession(out uint pSessionHandle, int dwSessionFlags, string strSessionKey);
  [DllImport("rstrtmgr.dll")]
  static extern int RmEndSession(uint pSessionHandle);
  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
  static extern int RmRegisterResources(uint pSessionHandle, uint nFiles, string[] rgsFilenames,
    uint nApplications, [In] RM_UNIQUE_PROCESS[] rgApplications, uint nServices, string[] rgsServiceNames);
  [DllImport("rstrtmgr.dll")]
  static extern int RmGetList(uint dwSessionHandle, out uint pnProcInfoNeeded, ref uint pnProcInfo,
    [In, Out] RM_PROCESS_INFO[] rgAffectedApps, ref uint lpdwRebootReasons);

  public static List<string> Who(string path) {
    var result = new List<string>();
    uint handle; uint res;
    if (RmStartSession(out handle, 0, Guid.NewGuid().ToString()) != 0) throw new Exception("RmStartSession failed");
    try {
      if (RmRegisterResources(handle, 1, new string[] { path }, 0, null, 0, null) != 0)
        throw new Exception("RmRegisterResources failed");
      uint pnProcInfo = 0, pnProcInfoNeeded = 0, rebootReasons = 0;
      res = (uint)RmGetList(handle, out pnProcInfoNeeded, ref pnProcInfo, null, ref rebootReasons);
      if (res == 234 /* ERROR_MORE_DATA */) {
        var info = new RM_PROCESS_INFO[pnProcInfoNeeded];
        pnProcInfo = pnProcInfoNeeded;
        int filled = RmGetList(handle, out pnProcInfoNeeded, ref pnProcInfo, info, ref rebootReasons);
        if (filled != 0) throw new Exception("RmGetList failed with " + filled);
        for (int i = 0; i < pnProcInfo; i++) {
          int pid = info[i].Process.dwProcessId;
          string name = info[i].strAppName;
          try { name = System.Diagnostics.Process.GetProcessById(pid).ProcessName; } catch {}
          result.Add(pid + "\t" + name + "\t" + info[i].strAppName);
        }
      } else if (res != 0) throw new Exception("RmGetList failed with " + res);
    } finally { RmEndSession(handle); }
    return result;
  }
}
'@

$holders = [RmLock]::Who($Path)
if ($holders.Count -eq 0) { "NO_HOLDER" } else { $holders }
