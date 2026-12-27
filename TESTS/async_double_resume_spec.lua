-- TESTS/async_double_resume_spec.lua — a `resume` that is called twice answers one await.

return function(H)
  local eq = H.eq
  local async = require("lib.nvim.async")

  local first, second
  local got, failed = {}, {}
  async.run(
    function()
      got[#got + 1] = async.await(function(resume)
        first = resume
      end)
      got[#got + 1] = async.await(function(resume)
        second = resume
      end)
    end,
    nil,
    {
      on_error = function(err)
        failed[#failed + 1] = err
      end,
    }
  )

  first("one")
  first("one again")
  eq(#got, 1, "the second call does not answer the next await")
  second("two")
  second("two again")
  eq(table.concat(got, ","), "one,two", "each await has its own answer")
  eq(#failed, 0, "a call after the end is no error")
end
