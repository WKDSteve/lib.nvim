# `lib.nvim.cross.stop_job`

Stop a running job without ending unrelated processes.

```lua
local stop_job = require("lib.nvim.cross.stop_job")

stop_job(job)        -- ask it to end
stop_job(job, 2000)  -- and wait for it, at most 2 s
```

On Windows Neovim's `jobstop` ends every process whose parent pid equals the job's, without comparing start times, so
it can take a stranger along whose dead parent had that pid before. There only the job's own process is killed; what
runs on a terminal job's console ends with the console. Elsewhere this is `jobstop`.

Wait (`wait_ms`) before deleting a terminal job's buffer or leaving Neovim: both stop a still open job the `jobstop` way.
