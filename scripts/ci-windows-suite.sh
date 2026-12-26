#!/usr/bin/env bash
# The suite on a hosted Windows runner, cut off from the step that runs it (.github/workflows/ci.yml).
#
# Windows hands every inheritable handle down to every descendant, whatever it redirects itself: a process a spec
# leaves behind would hold the output of the step open, and the step would never end. So the suite is started through
# the shell (`Start-Process` without redirection), which passes no handle on. It writes into a file and says its exit
# code in another one; the step only reads files, and ends the suite itself after the limit. Whatever was started
# since and is still there is listed, green or not. Every 30 s the free memory and the number of processes are said; a
# suite that leaves less than $SUITE_MIN_FREE_KB (500 MB) free is ended, before the runner stops answering.
#
#   scripts/ci-windows-suite.sh <out-dir> [<limit in seconds>]
#
# <out-dir> gets test-output.log, processes.txt and the files of the run. $SUITE_COMMAND replaces the command line
# (cmd.exe syntax), to try the script itself.

set -u
out=$1
limit=${2:-1200}
min_free=${SUITE_MIN_FREE_KB:-512000}
command_line=${SUITE_COMMAND:-nvim -n -i NONE --headless -u NONE -l TESTS/run.lua}

mkdir -p "$out"
log="$out/test-output.log"
exitfile="$out/exit"
rm -f "$exitfile" "$exitfile.tmp"
: >"$log"

{
  printf '@echo off\r\n'
  printf '%s >"%s" 2>&1 <NUL\r\n' "$command_line" "$(cygpath -w "$log")"
  printf 'echo %%errorlevel%% >"%s"\r\n' "$(cygpath -w "$exitfile.tmp")"
  printf 'move /y "%s" "%s" >NUL\r\n' "$(cygpath -w "$exitfile.tmp")" "$(cygpath -w "$exitfile")"
} >"$out/suite.cmd"

export SUITE_OUT SUITE_CMD_FILE SUITE_CWD
SUITE_OUT=$(cygpath -w "$out")
SUITE_CMD_FILE=$(cygpath -w "$out/suite.cmd")
SUITE_CWD=$(cygpath -w "$PWD")

# shellcheck disable=SC2016 # PowerShell, not this shell
start='
(Get-Date).ToString("o") | Set-Content -Path (Join-Path $env:SUITE_OUT since)
$line = "/d /c call " + [char]34 + $env:SUITE_CMD_FILE + [char]34
$suite = Start-Process -FilePath cmd.exe -ArgumentList $line -WorkingDirectory $env:SUITE_CWD -WindowStyle Hidden -PassThru
# the suite and everything above it: a child that gets one of these pids, or the pid of a parent that is gone, is what a
# tree kill of Neovim reaches the suite through
$all = @{}
foreach ($p in Get-CimInstance Win32_Process) { $all[[int]$p.ProcessId] = $p }
$at = [int]$suite.Id
$chain = @()
while ($all.ContainsKey($at) -and $chain.Count -lt 16) {
  $p = $all[$at]
  $chain += "{0} pid={1} parent={2} since={3:HH:mm:ss}" -f $p.Name, $p.ProcessId, $p.ParentProcessId, $p.CreationDate
  $at = [int]$p.ParentProcessId
}
$chain | Set-Content -Path (Join-Path $env:SUITE_OUT chain.txt)
$suite.Id | Set-Content -Path (Join-Path $env:SUITE_OUT pid)
$suite.WaitForExit()
'
# shellcheck disable=SC2016
list='
$since = [datetime]::Parse((Get-Content (Join-Path $env:SUITE_OUT since)), $null, [Globalization.DateTimeStyles]::RoundtripKind)
$all = Get-CimInstance Win32_Process
$byId = @{}
foreach ($p in $all) { $byId[[int]$p.ProcessId] = $p }
# SUITE_LIST_ALL: everything, not only what is new since the suite started
$all | Where-Object { ($env:SUITE_LIST_ALL -or $_.CreationDate -ge $since) -and $_.ProcessId -ne $PID } | ForEach-Object {
  $parent = $byId[[int]$_.ParentProcessId]
  # a parent younger than its child is another process that got the pid of the real parent
  $mark = if (-not $parent) { " PARENT-GONE" } elseif ($parent.CreationDate -gt $_.CreationDate) { " PARENT-PID-REUSED" } else { "" }
  "{0} pid={1} parent={2} ({3}){4} since={5:HH:mm:ss} mem={6}MB {7}" -f $_.Name, $_.ProcessId, $_.ParentProcessId,
    $parent.Name, $mark, $_.CreationDate, [int]($_.WorkingSetSize / 1MB), $_.CommandLine
}
'

# PowerShell stays as long as the suite runs: a `jobstop` of Neovim on Windows ends every process whose parent pid is
# the stopped one's, and a child Neovim that got the pid of a parent that is gone would take the suite with it.
rm -f "$out/pid"
powershell.exe -NoProfile -NonInteractive -Command "${start//\"/\'}" >"$out/start.log" 2>&1 </dev/null &
starter=$!
pid=
while [ -z "$pid" ] && kill -0 "$starter" 2>/dev/null; do
  sleep 1
  [ -f "$out/pid" ] && pid=$(tr -dc '0-9' <"$out/pid")
done
[ -z "$pid" ] && [ -f "$out/pid" ] && pid=$(tr -dc '0-9' <"$out/pid")
if [ -z "$pid" ]; then
  echo "::error::the suite did not start"
  cat "$out/start.log"
  exit 1
fi

echo "--- the suite and its parents at the start ---"
cat "$out/chain.txt"
echo "---"

shown=0
show() {
  local n
  n=$(wc -l <"$log")
  if [ "$n" -gt "$shown" ]; then
    sed -n "$((shown + 1)),${n}p" "$log"
    shown=$n
  fi
}

# MemFree of /proc/meminfo is the free physical memory of Windows; read with builtins, which needs no new process
free_kb() {
  local key value _
  while read -r key value _; do
    if [ "$key" = "MemFree:" ]; then
      echo "$value"
      return
    fi
  done </proc/meminfo
}

rc=
SECONDS=0
said=0
while [ -z "$rc" ]; do
  show
  if [ -f "$exitfile" ]; then
    rc=$(tr -dc '0-9-' <"$exitfile")
  elif ! kill -0 "$starter" 2>/dev/null && sleep 2 && [ ! -f "$exitfile" ]; then
    echo "::error::the suite ended without saying its exit code"
    rc=1
  elif [ "$SECONDS" -ge "$limit" ]; then
    echo "::error::the suite did not end within $limit s"
    rc=124
  else
    free=$(free_kb)
    if [ "${free:-$min_free}" -lt "$min_free" ]; then
      echo "::error::only $((free / 1024)) MB of memory are free, the suite is ended"
      rc=125
    else
      if [ $((SECONDS - said)) -ge 30 ]; then
        said=$SECONDS
        # its own limit: a count that does not come must not keep the step from its limit and its memory watch
        # (`tasklist` took a minute on a full machine)
        count=$(timeout 15 powershell.exe -NoProfile -NonInteractive -Command '(Get-Process).Count' | tr -dc '0-9')
        echo "[$SECONDS s] free memory $((free / 1024)) MB, ${count:-?} processes"
      fi
      sleep 2
    fi
  fi
done
sed -n "$((shown + 1)),\$p" "$log"

list_processes() {
  echo "--- processes started since the suite that are still there ---"
  # its own limit: on a full machine this query may not come back
  timeout 60 powershell.exe -NoProfile -NonInteractive -Command "$list" | tee "$out/processes.txt"
  echo "--- end of the list ---"
}

# 15 is what a tree kill of Neovim leaves (`jobstop`): list everything then, with its parents
if [ "$rc" = 15 ]; then
  echo "::error::the suite was ended from outside (exit code 15)"
  export SUITE_LIST_ALL=1
fi

# A suite that was ended is listed first, to name what it was doing, and killed even when the list does not come.
list_processes
if [ "$rc" = 124 ] || [ "$rc" = 125 ]; then
  taskkill //PID "$pid" //T //F
fi
exit "${rc:-1}"
