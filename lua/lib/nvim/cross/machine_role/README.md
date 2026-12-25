# `lib.nvim.cross.machine_role`

Reads the environment variable `NVIM_MACHINE_ROLE`, the one place in lib.nvim
that does. Not part of the `lib.nvim.cross` facade, require it directly.

```lua
local machine_role = require("lib.nvim.cross.machine_role")

machine_role.get()            -- "workstation", "default", ... ; "" when not set
machine_role.is_workstation() -- true on the workstation
```

The value is taken in any case and blanks around it are ignored, as the nvim
config's `machine.lua` reads it. It is read on every call and may be asked in a
fast event.

Used by [`cross.open_default`](../open_default/README.md#nvim_machine_role)
and by [`fs.helper`](../../fs/helper/README.md#the-workstation).
