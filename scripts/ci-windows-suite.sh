#!/usr/bin/env bash
# The suite on a hosted Windows runner, cut off from the step that runs it (.github/workflows/ci.yml).
#
# Windows hands every inheritable handle down to every descendant, whatever it redirects itself: a process a spec
# leaves behind would hold the output of the step open, and the step would never end. So the suite is started through
# the shell (`Start-Process` without redirection), which passes no handle on. It writes into a file and says its exit
# code in another one; the step only reads files, and ends the suite itself after the limit. Whatever was started
# since and is still there is listed, green or not.
#
#   scripts/ci-windows-suite.sh <out-dir> [<limit in seconds>]
#
# <out-dir> gets test-output.log, processes.txt and the files of the run. $SUITE_COMMAND replaces the command line
# (cmd.exe syntax), to try the script itself.

set -u
out=$1
limit=${2:-1200}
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
(Start-Process -FilePath cmd.exe -ArgumentList $line -WorkingDirectory $env:SUITE_CWD -WindowStyle Hidden -PassThru).Id
'
# shellcheck disable=SC2016
list='
$since = [datetime]::Parse((Get-Content (Join-Path $env:SUITE_OUT since)), $null, [Globalization.DateTimeStyles]::RoundtripKind)
$all = Get-CimInstance Win32_Process
$names = @{}
foreach ($p in $all) { $names[[int]$p.ProcessId] = $p.Name }
$all | Where-Object { $_.CreationDate -ge $since -and $_.ProcessId -ne $PID } | ForEach-Object {
  "{0} pid={1} parent={2} ({3}) since={4:HH:mm:ss} {5}" -f $_.Name, $_.ProcessId, $_.ParentProcessId,
    $names[[int]$_.ParentProcessId], $_.CreationDate, $_.CommandLine
}
'

pid=$(powershell.exe -NoProfile -NonInteractive -Command "${start//\"/\'}" | tr -dc '0-9')
if [ -z "$pid" ]; then
  echo "::error::the suite did not start"
  exit 1
fi

shown=0
show() {
  local n
  n=$(wc -l <"$log")
  if [ "$n" -gt "$shown" ]; then
    sed -n "$((shown + 1)),${n}p" "$log"
    shown=$n
  fi
}

rc=
SECONDS=0
while [ -z "$rc" ]; do
  show
  if [ -f "$exitfile" ]; then
    rc=$(tr -dc '0-9-' <"$exitfile")
  elif [ "$SECONDS" -ge "$limit" ]; then
    echo "::error::the suite did not end within $limit s"
    rc=124
  else
    sleep 2
  fi
done
sed -n "$((shown + 1)),\$p" "$log"

echo "--- processes started since the suite that are still there ---"
powershell.exe -NoProfile -NonInteractive -Command "$list" | tee "$out/processes.txt"
echo "--- end of the list ---"
if [ "$rc" = 124 ]; then
  taskkill //PID "$pid" //T //F
fi
exit "${rc:-1}"
