---@module 'lib.nvim.cross.executable.plain'
---The text of a failed start without the unreachable path `cross.executable.argv0` puts before a program it does not
---find: a user reads the program's name. Its own module, so that a caller works with a stand-in of
---`cross.executable` as well.

---@param message any
---@return string
return function(message)
  return (tostring(message):gsub("%a:\\<not on PATH>\\", ""))
end
