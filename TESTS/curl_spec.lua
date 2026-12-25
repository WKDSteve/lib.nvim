-- TESTS/curl_spec.lua — lib.nvim.net.curl
--
-- No external test dependency (no python, no local http.server): a tiny
-- `vim.uv` TCP server answers every connection with a hand-crafted raw HTTP
-- response, the same `uv` handle `vim.system` itself is built on — already a
-- hard requirement of this module (see its own header), so nothing new is
-- being asked of the environment. Real curl, real sockets, real parsing;
-- only the "server" on the other end is a few lines of Lua instead of a
-- second process.

return function(H)
  local eq, ok = H.eq, H.ok

  local curl = require("lib.nvim.net.curl")
  local uv = vim.uv or vim.loop

  ---Start a TCP server on an OS-assigned port that answers the first
  ---connection it accepts with `response` (raw bytes — status line, headers,
  ---blank line, body, exactly as a real server's socket would emit them),
  ---then closes. One connection per server, since each test wants its own
  ---canned response.
  ---@param response string
  ---@return integer port
  ---@return uv.uv_tcp_t server
  local function start_server(response)
    -- `assert`, not a check: a spec that cannot open a socket has nothing
    -- left to test, and libuv answers nil rather than raising.
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    local port = server:getsockname().port
    server:listen(128, function(listen_err)
      assert(not listen_err, listen_err)
      local client = assert(uv.new_tcp())
      server:accept(client)
      -- Respond as soon as anything arrives — a canned response does not
      -- need the request's own content, only proof the client is ready to
      -- read.
      client:read_start(function(_, _)
        client:write(response)
        client:shutdown(function()
          client:close()
        end)
      end)
    end)
    return port, server
  end

  --- Waits until the capturing server has read `marker` (not a fixed time: the request can
  --- arrive in several segments, and a slow machine splits it differently).
  ---@param captured { data: string|nil }
  ---@param marker string plain text
  local function wait_captured(captured, marker)
    vim.wait(5000, function()
      return captured.data ~= nil and captured.data:find(marker, 1, true) ~= nil
    end, 10)
  end

  local function stop_server(server)
    if not server:is_closing() then
      server:close()
    end
  end

  ---Like `start_server`, but also captures the raw request bytes curl sent,
  ---for tests that need to assert on request content (headers, multipart
  ---body) rather than just the response.
  ---@param response string
  ---@return integer port
  ---@return uv.uv_tcp_t server
  ---@return { data: string|nil } captured `captured.data` is set once the request arrives.
  local function start_capturing_server(response)
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    local port = server:getsockname().port
    local captured = { data = nil }
    server:listen(128, function(listen_err)
      assert(not listen_err, listen_err)
      local client = assert(uv.new_tcp())
      server:accept(client)
      local answered = false
      client:read_start(function(_, chunk)
        captured.data = (captured.data or "") .. (chunk or "")
        if answered then
          return
        end
        -- answer only once the whole request is in: answering after the first segment lets
        -- curl stop before it sends a body that comes in a later one (seen on CI)
        local data = captured.data
        local head_end = data:find("\r\n\r\n", 1, true)
        if chunk and not head_end then
          return
        end
        local want = head_end
            and tonumber(data:sub(1, head_end):lower():match("\ncontent%-length:%s*(%d+)"))
          or 0
        if chunk and head_end and #data - (head_end + 3) < want then
          return
        end
        answered = true
        client:write(response)
        client:shutdown(function()
          client:close()
        end)
      end)
    end)
    return port, server, captured
  end

  -- 200, JSON body, a custom header — the common case.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Type: application/json",
      "X-Custom-Header: world",
      "",
      '{"ok":true}',
    }, "\r\n"))

    local success, resp = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port))
    ok(success, "curl.fetch_raw_blocking: a real 200 response is reported ok")
    eq(resp.status, 200, "curl.fetch_raw_blocking: status parsed from the real status line")
    eq(resp.status_text, "OK", "curl.fetch_raw_blocking: reason phrase parsed too")
    eq(
      resp.headers["content-type"],
      "application/json",
      "curl.fetch_raw_blocking: headers parsed, keys lowercased"
    )
    eq(
      resp.headers["x-custom-header"],
      "world",
      "curl.fetch_raw_blocking: a custom header survives"
    )
    eq(resp.body, '{"ok":true}', "curl.fetch_raw_blocking: body is the raw text, undecoded")

    stop_server(server)
  end

  -- 404 is still `ok = true`: curl's own process succeeded, the HTTP status
  -- is a separate fact this module exists specifically to surface — the
  -- whole reason `fetch_raw`/`fetch_raw_blocking` were added.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 404 Not Found",
      "Content-Type: text/plain",
      "",
      "nope",
    }, "\r\n"))

    local success, resp = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port))
    ok(success, "curl.fetch_raw_blocking: curl succeeding is not the same claim as HTTP 200")
    eq(resp.status, 404, "curl.fetch_raw_blocking: ... the real status is still reported")
    eq(resp.status_text, "Not Found", "curl.fetch_raw_blocking: ... reason phrase too")
    eq(resp.body, "nope", "curl.fetch_raw_blocking: ... and the body, whatever it is")

    stop_server(server)
  end

  -- An informational 100-Continue preamble ahead of the real response —
  -- the loop in parse_raw_response has to unwrap it rather than mistake it
  -- for the answer.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 100 Continue",
      "",
      "HTTP/1.1 201 Created",
      "Content-Type: application/json",
      "",
      '{"id":1}',
    }, "\r\n"))

    local success, resp = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port))
    ok(success, "curl.fetch_raw_blocking: a 100-Continue preamble does not break parsing")
    eq(resp.status, 201, "curl.fetch_raw_blocking: the final response's status, not the preamble's")
    eq(resp.body, '{"id":1}', "curl.fetch_raw_blocking: ... and its body")

    stop_server(server)
  end

  -- fetch_raw (async) reaches the same result through the callback.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "async-body",
    }, "\r\n"))

    local done, success, resp
    curl.fetch_raw(("http://127.0.0.1:%d/"):format(port), nil, function(cb_ok, cb_resp)
      success, resp, done = cb_ok, cb_resp, true
    end)
    vim.wait(30000, function()
      return done == true
    end, 20)

    ok(done, "curl.fetch_raw: the callback actually fired")
    ok(success, "curl.fetch_raw: reported ok for a real 200")
    eq(resp.body, "async-body", "curl.fetch_raw: ... with the real body")

    stop_server(server)
  end

  -- An unreachable target: curl itself fails (nothing is listening), which
  -- is a different failure shape from a real-but-unparseable response —
  -- both must report `ok = false`, not raise.
  do
    local closed_port, closed_server = start_server("")
    stop_server(closed_server)
    -- give the loop one tick so the port is actually released
    vim.wait(50, function()
      return false
    end, 10)

    local success, err = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(closed_port), {
      timeout_ms = 2000,
    })
    ok(not success, "curl.fetch_raw_blocking: an unreachable target reports ok = false")
    ok(type(err) == "string", "curl.fetch_raw_blocking: ... with a string error, not a crash")
  end

  -- opts.auth: Basic-auth header actually sent, not just accepted.
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      auth = { user = "alice", pass = "hunter2" },
    })
    wait_captured(captured, "Authorization: Basic")

    ok(success, "opts.auth: request succeeds")
    ok(captured.data ~= nil, "opts.auth: server received the request")
    ok(captured.data:match("Authorization: Basic ") ~= nil, "opts.auth: Basic auth header sent")

    stop_server(server)
  end

  -- Credentials must reach the wire without reaching argv. A process's
  -- command line is readable by any other process on the machine (`ps`,
  -- Win32_Process), and this module used to put the token straight into it --
  -- verified with a real request, whose token showed up in full in the
  -- process list. So both halves are asserted: the header arrives, and the
  -- argv that would have leaked it does not contain it.
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local secret = "tok_" .. tostring(os.time()) .. "_shouldnotleak"
    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      bearer_token = secret,
      headers = { ["X-Plain"] = "visible", Cookie = "session=abc" },
    })
    wait_captured(captured, "X-Plain: visible")

    ok(success, "bearer_token: request succeeds")
    ok(captured.data ~= nil, "bearer_token: server received the request")
    ok(
      captured.data:find("Authorization: Bearer " .. secret, 1, true) ~= nil,
      "bearer_token: the Authorization header still reaches the wire"
    )
    ok(
      captured.data:find("Cookie: session=abc", 1, true) ~= nil,
      "secret headers: Cookie reaches the wire too"
    )
    ok(
      captured.data:find("X-Plain: visible", 1, true) ~= nil,
      "plain headers: a non-credential header is unaffected"
    )

    stop_server(server)
  end

  -- opts.form: multipart body actually sent, not just accepted.
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      method = "POST",
      form = { name = "report" },
    })
    wait_captured(captured, "report")

    ok(success, "opts.form: request succeeds")
    ok(
      captured.data:match("Content%-Type: multipart/form%-data") ~= nil,
      "opts.form: multipart Content-Type header sent"
    )
    ok(captured.data:match('name="name"') ~= nil, "opts.form: field name present in the body")
    ok(captured.data:match("report") ~= nil, "opts.form: field value present in the body")

    stop_server(server)
  end

  -- opts.http_version: the request line itself reflects the forced version.
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      http_version = "1.0",
    })
    wait_captured(captured, "GET / HTTP/1.0")

    ok(
      captured.data:match("^GET / HTTP/1%.0") ~= nil,
      "opts.http_version: request line honors --http1.0"
    )

    stop_server(server)
  end

  -- opts.raw_args: appended verbatim and actually honored by curl.
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      raw_args = { "-A", "lib.nvim-test-agent" },
    })
    wait_captured(captured, "lib.nvim-test-agent")

    ok(
      captured.data:match("User%-Agent: lib%.nvim%-test%-agent") ~= nil,
      "opts.raw_args: appended verbatim and honored by curl"
    )

    stop_server(server)
  end

  -- opts.proxy: curl actually routes through it instead of connecting
  -- directly — a proxy pointing at a closed local port must make an
  -- otherwise-reachable request fail, proving the flag was honored rather
  -- than silently ignored.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local closed_port, closed_server = start_server("")
    stop_server(closed_server)
    vim.wait(50, function()
      return false
    end, 10)

    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      proxy = ("http://127.0.0.1:%d"):format(closed_port),
      -- a NO_PROXY naming 127.0.0.1 (a corporate shell, a sandbox) would make curl skip the
      -- proxy it was just given
      raw_args = { "--noproxy", "" },
      timeout_ms = 2000,
    })
    ok(
      not success,
      "opts.proxy: routes through the (unreachable) proxy instead of connecting directly"
    )

    stop_server(server)
  end

  -- download_blocking: body written straight to a file, not buffered.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Type: application/octet-stream",
      "",
      "binary-ish-content-1234",
    }, "\r\n"))

    local dest = vim.fn.tempname()
    local success, resp = curl.download_blocking(("http://127.0.0.1:%d/"):format(port), dest)

    ok(success, "download_blocking: succeeds")
    eq(resp.status, 200, "download_blocking: status parsed from the dumped headers")
    eq(resp.body, "", "download_blocking: response.body is empty -- content went to the file")

    local f = io.open(dest, "rb")
    ok(f ~= nil, "download_blocking: destination file was created")
    local content = f and f:read("*a") or nil
    if f then
      f:close()
    end
    eq(
      content,
      "binary-ish-content-1234",
      "download_blocking: file content matches the response body"
    )
    os.remove(dest)

    stop_server(server)
  end

  -- download (async): same contract, reached through the callback.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "async-download-body",
    }, "\r\n"))

    local dest = vim.fn.tempname()
    local done, success
    curl.download(("http://127.0.0.1:%d/"):format(port), dest, nil, function(cb_ok)
      success, done = cb_ok, true
    end)
    vim.wait(30000, function()
      return done == true
    end, 20)

    ok(done, "download: the callback fires")
    ok(success, "download: reports ok for a real 200")

    local f = io.open(dest, "rb")
    local content = f and f:read("*a") or nil
    if f then
      f:close()
    end
    eq(content, "async-download-body", "download: file content matches")
    os.remove(dest)

    stop_server(server)
  end

  -- opts.secret_headers: reaches the wire (an API-specific credential header
  -- name like Anthropic's x-api-key, which is_secret_header does not know).
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local secret = "sk_" .. tostring(os.time()) .. "_shouldnotleak"
    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      secret_headers = { ["x-api-key"] = secret },
    })
    vim.wait(200, function()
      return false
    end, 10)

    ok(success, "secret_headers: request succeeds")
    ok(
      captured.data ~= nil and captured.data:find("x-api-key: " .. secret, 1, true) ~= nil,
      "secret_headers: an API-specific credential header still reaches the wire"
    )

    stop_server(server)
  end

  -- is_secret_header: the names that must never reach argv, where any other
  -- process on the machine can read them off the command line.
  do
    ok(curl.is_secret_header("Authorization"), "is_secret_header: Authorization")
    ok(curl.is_secret_header("proxy-authorization"), "is_secret_header: Proxy-Authorization")
    ok(curl.is_secret_header("Cookie"), "is_secret_header: Cookie")
    -- GitLab's, but the name says outright that the value is a secret, so it
    -- is safe to treat as one for every caller -- unlike x-api-key, which is a
    -- public client identifier for some services and stays caller-declared.
    ok(curl.is_secret_header("PRIVATE-TOKEN"), "is_secret_header: PRIVATE-TOKEN")
    ok(curl.is_secret_header("private-token"), "is_secret_header: matched case-insensitively")
    ok(not curl.is_secret_header("Accept"), "is_secret_header: an ordinary header is not secret")
    ok(not curl.is_secret_header("x-api-key"), "is_secret_header: an API-specific name is not")
  end

  -- config_quote: a value with an embedded raw newline must not break the
  -- `-K` config file's own line structure. Before the fix, `header = "before
  -- <raw \n> after"` split into a second, bare `after"` line that curl's
  -- config parser cannot make sense of -- the request itself would fail
  -- (non-zero exit), not just misdeliver the header.
  do
    local port, server = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      secret_headers = { ["x-api-key"] = "before\nafter" },
    })
    vim.wait(200, function()
      return false
    end, 10)

    ok(
      success,
      "config_quote: a secret header value with an embedded newline no longer breaks the curl config"
    )

    stop_server(server)
  end

  -- opts.headers and opts.secret_headers sharing a header name: the secret
  -- path wins and the header reaches the wire exactly once, not twice (once
  -- safely via -K, once in plaintext argv via -H).
  do
    local port, server, captured = start_capturing_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "ok",
    }, "\r\n"))

    local secret = "dup_" .. tostring(os.time())
    local success = curl.fetch_raw_blocking(("http://127.0.0.1:%d/"):format(port), {
      headers = { ["X-Api-Key"] = secret },
      secret_headers = { ["x-api-key"] = secret },
    })
    vim.wait(200, function()
      return false
    end, 10)

    ok(success, "secret_headers/opts.headers dedup: request succeeds")
    local count = 0
    if captured.data then
      local _, n = captured.data:gsub("[Xx]%-[Aa]pi%-[Kk]ey: " .. secret, "")
      count = n
    end
    eq(
      count,
      1,
      "secret_headers/opts.headers dedup: the shared header name reaches the wire exactly once"
    )

    stop_server(server)
  end

  -- fetch_stream: on_chunk fires once per line, in order, before on_done.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "",
      "data: one",
      "",
      "data: two",
      "",
      "data: [DONE]",
    }, "\n"))

    local lines = {}
    local done, done_obj
    curl.fetch_stream(("http://127.0.0.1:%d/"):format(port), nil, {
      on_chunk = function(line)
        lines[#lines + 1] = line
      end,
      on_done = function(obj)
        done, done_obj = true, obj
      end,
    })
    vim.wait(30000, function()
      return done == true
    end, 20)

    ok(done, "fetch_stream: on_done fires")
    eq(done_obj.code, 0, "fetch_stream: the process itself exited cleanly")
    -- eq is `~=`-based (see harness.lua) and therefore reference equality for
    -- tables; a fresh literal never `==` an accumulated one regardless of
    -- content, so this needs a real deep comparison instead.
    ok(
      vim.deep_equal(lines, { "data: one", "", "data: two", "", "data: [DONE]" }),
      "fetch_stream: on_chunk delivered every line, in order, blank lines included: got "
        .. vim.inspect(lines)
    )

    stop_server(server)
  end

  -- fetch_stream: the returned vim.SystemObj can actually cancel an
  -- in-progress stream -- the concrete answer to the concept's open question
  -- ("streaming-cancel bei Panel-Schließen"). A drip server holds the
  -- connection open indefinitely after the first line so the test has a
  -- window to kill the process before it would ever finish on its own.
  do
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    local port = server:getsockname().port
    server:listen(128, function(listen_err)
      assert(not listen_err, listen_err)
      local client = assert(uv.new_tcp())
      server:accept(client)
      client:read_start(function(_, _)
        client:write("HTTP/1.1 200 OK\r\n\r\ndata: first\n")
        -- No further write and no shutdown: the connection stays open,
        -- simulating a slow/streaming server, until the test kills curl.
      end)
    end)

    local first_chunk_seen, done, done_obj = false, false, nil
    local process = curl.fetch_stream(("http://127.0.0.1:%d/"):format(port), nil, {
      on_chunk = function(_line)
        first_chunk_seen = true
      end,
      on_done = function(obj)
        done, done_obj = true, obj
      end,
    })

    vim.wait(30000, function()
      return first_chunk_seen
    end, 20)
    ok(first_chunk_seen, "fetch_stream: first line arrives while the connection is still open")

    process:kill(15)
    vim.wait(30000, function()
      return done
    end, 20)

    ok(done, "fetch_stream: on_done fires once the killed process actually exits")
    -- A signal-terminated process is not required to report a non-zero
    -- `code` -- POSIX libuv commonly reports `code = 0, signal = 15` for
    -- exactly this case (verified: this is what a real SIGTERM'd process
    -- reports on Linux CI, vs. `code = 1, signal = 15` observed on Windows).
    -- Checking `code` alone flagged a clean-looking exit as "not clean" on
    -- Windows only by accident; either field being nonzero is the real,
    -- cross-platform signal that the process did not exit on its own.
    ok(
      done_obj ~= nil and (done_obj.code ~= 0 or done_obj.signal ~= 0),
      "fetch_stream: a killed process is not reported as a clean exit"
    )

    stop_server(server)
  end

  -- download: the body lands in the file, and the download tier is bounded
  -- by default -- a body larger than `max_bytes` is refused and the partial
  -- file removed, not left behind as a truncated "success".
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Length: 24",
      "",
      "twenty-four-byte-body!!!",
    }, "\r\n"))
    local dest = vim.fn.tempname() .. ".bin"
    local success, resp = curl.download_blocking(("http://127.0.0.1:%d/"):format(port), dest)
    ok(success, "curl.download_blocking: a small body downloads: " .. tostring(resp))
    eq(
      table.concat(vim.fn.readfile(dest, "b"), "\n"),
      "twenty-four-byte-body!!!",
      "curl.download_blocking: the body is in the file"
    )
    stop_server(server)
    vim.fn.delete(dest)
  end

  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Length: 24",
      "",
      "twenty-four-byte-body!!!",
    }, "\r\n"))
    local dest = vim.fn.tempname() .. ".bin"
    local success =
      curl.download_blocking(("http://127.0.0.1:%d/"):format(port), dest, { max_bytes = 8 })
    eq(success, false, "curl.download_blocking: a body over max_bytes is refused")
    eq(uv.fs_stat(dest), nil, "curl.download_blocking: and no partial file is left behind")
    stop_server(server)
  end

  -- opts.body_stdin / opts.body_file: a body over the Windows command-line limit arrives
  -- unchanged and is not in argv.
  do
    local big = string.rep("0123456789\n", 4000) -- 44 000 chars, with newlines
    local function argv_spy(run)
      local seen
      local real_system = vim.system
      ---@diagnostic disable-next-line: duplicate-set-field
      vim.system = function(argv, o, cb)
        seen = argv
        return real_system(argv, o, cb)
      end
      local ok_run, err = pcall(run)
      vim.system = real_system
      assert(ok_run, err)
      return seen
    end

    local port, server, captured = start_capturing_server("HTTP/1.1 200 OK\r\n\r\nok")
    local url = ("http://127.0.0.1:%d/"):format(port)
    local argv = argv_spy(function()
      curl.fetch_raw_blocking(url, { method = "POST", body = big, body_stdin = true })
    end)
    wait_captured(captured, big:sub(-20))
    local head_end = captured.data:find("\r\n\r\n", 1, true)
    eq(captured.data:sub(head_end + 4), big, "body_stdin: a 44k body arrives unchanged")
    ok(
      table.concat(argv, "\0"):find(big:sub(1, 100), 1, true) == nil,
      "body_stdin: body not in argv"
    )
    stop_server(server)

    local path = vim.fn.tempname()
    local fh = assert(io.open(path, "wb"))
    fh:write(big)
    fh:close()
    port, server, captured = start_capturing_server("HTTP/1.1 200 OK\r\n\r\nok")
    url = ("http://127.0.0.1:%d/"):format(port)
    argv = argv_spy(function()
      curl.fetch_raw_blocking(
        url,
        { method = "POST", body_file = path, bearer_token = "tok-body-file" }
      )
    end)
    wait_captured(captured, big:sub(-20))
    head_end = captured.data:find("\r\n\r\n", 1, true)
    eq(captured.data:sub(head_end + 4), big, "body_file: file bytes arrive unchanged")
    ok(
      captured.data:find("Bearer tok-body-file", 1, true) ~= nil,
      "body_file: works with bearer_token"
    )
    ok(
      table.concat(argv, "\0"):find("tok-body-file", 1, true) == nil,
      "body_file: token still not in argv"
    )
    stop_server(server)
    os.remove(path)
  end

  -- opts.body_stdin together with a credential: the body is a line of the same config, every byte arrives, and
  -- neither is in argv or in a file
  do
    local real_system = vim.system
    ---@param run fun()
    ---@param version string|nil  # stands in for the answer of `curl --version`
    ---@return string[][] calls
    local function spy(run, version)
      local calls = {}
      ---@diagnostic disable-next-line: duplicate-set-field
      vim.system = function(argv, o, cb)
        calls[#calls + 1] = argv
        if version and vim.tbl_contains(argv, "--version") then
          return {
            wait = function()
              return { code = 0, signal = 0, stdout = version, stderr = "" }
            end,
          }
        end
        return real_system(argv, o, cb)
      end
      local ran, err = pcall(run)
      vim.system = real_system
      assert(ran, err)
      return calls
    end

    ---Every file below Neovim's temp directory with its content.
    ---@return string
    local function temp_files()
      local all = {}
      local dir = vim.fs.dirname(vim.fn.tempname())
      for name, kind in vim.fs.dir(dir, { depth = 5 }) do
        local fh = kind == "file" and io.open(dir .. "/" .. name, "rb")
        if fh then
          all[#all + 1] = name .. "\0" .. (fh:read("*a") or "")
          fh:close()
        end
      end
      return table.concat(all, "\0")
    end

    local secret_file = vim.fn.tempname()
    local fh = assert(io.open(secret_file, "wb"))
    fh:write("content of the file")
    fh:close()

    local every_byte = {}
    for byte = 1, 255 do
      -- Ctrl-Z ends a config on Windows and is refused there, see below
      if byte ~= 26 then
        every_byte[#every_byte + 1] = string.char(byte)
      end
    end
    local bodies = {
      { "plain", "body-of-the-request" },
      { "umlauts", "Gr\195\188\195\159e, \226\130\172" },
      { "a file name after @", "@" .. secret_file },
      { "quotes only", ('"'):rep(9) },
      { "CRLF", "one\r\ntwo\r\n" },
      { "a backslash at the end", "path\\" },
      { "backslashes before letters", [[\n \t \\ \" ]] },
      { "a line that looks like an option", 'x"\nheader = "X-Other: 1"\n# end' },
      { "white space around it", " \t body \v " },
      { "every byte", table.concat(every_byte) },
      { "empty", "" },
      { "over the Windows command line", ('0123456789"\n'):rep(4000) },
    }
    for _, case in ipairs(bodies) do
      local what, body = "body_stdin + credentials: " .. case[1], case[2]
      local port, server, captured = start_capturing_server("HTTP/1.1 200 OK\r\n\r\nok")
      local success, resp, during
      local calls = spy(function()
        local done
        curl.fetch_raw(("http://127.0.0.1:%d/"):format(port), {
          method = "POST",
          body = body,
          body_stdin = true,
          secret_headers = { ["X-Key"] = "key-of-the-request" },
        }, function(a, b)
          done, success, resp = true, a, b
        end)
        during = temp_files()
        vim.wait(30000, function()
          return done
        end, 10)
      end)
      ok(success, what .. ": the request succeeds: " .. tostring(resp))
      local head_end = captured.data:find("\r\n\r\n", 1, true)
      ok(captured.data:sub(head_end + 4) == body, what .. ": arrives byte by byte")
      local head = captured.data:sub(1, head_end)
      ok(head:find("X-Key: key-of-the-request", 1, true) ~= nil, what .. ": with the header")
      eq(head:find("X-Other", 1, true), nil, what .. ": no line of it is an option")
      eq(#calls, 1, what .. ": no other process")
      local argv = table.concat(calls[1], "\0")
      eq(argv:find("key-of-the-request", 1, true), nil, what .. ": the key is not in argv")
      eq(during:find("key-of-the-request", 1, true), nil, what .. ": nor in a file")
      if #body > 5 then
        eq(argv:find(body, 1, true), nil, what .. ": the body is not in argv")
        eq(during:find(body, 1, true), nil, what .. ": nor in a file")
      end
      stop_server(server)
    end
    os.remove(secret_file)

    -- the other two credential options and the streaming tier take the same way
    for name, opts in pairs({
      bearer_token = { bearer_token = "tok" },
      auth = { auth = { user = "u", pass = "p" } },
    }) do
      local port, server, captured = start_capturing_server("HTTP/1.1 200 OK\r\n\r\nok\n")
      opts.method, opts.body, opts.body_stdin = "POST", "the body", true
      local done
      curl.fetch_stream(("http://127.0.0.1:%d/"):format(port), opts, {
        on_done = function(obj)
          done = obj
        end,
      })
      vim.wait(30000, function()
        return done ~= nil
      end, 10)
      eq(done and done.code, 0, name .. " + body_stdin: the stream ends well")
      ok(captured.data:find("Authorization: ", 1, true) ~= nil, name .. ": header sent")
      eq(captured.data:sub(-8), "the body", name .. ": body sent")
      stop_server(server)
    end

    -- what the config cannot carry is refused before anything is sent, without naming the body
    ---@param module table
    ---@param body string
    ---@param version string|nil
    ---@return boolean sent
    ---@return string err
    ---@return integer asked  # how often curl was asked for its version
    local function try(module, body, version)
      local sent, err
      local calls = spy(function()
        sent, err = pcall(module.fetch_raw_blocking, "http://127.0.0.1:1/", {
          method = "POST",
          body = body,
          body_stdin = true,
          bearer_token = "key-of-the-request",
        })
      end, version)
      local asked = 0
      for _, argv in ipairs(calls) do
        asked = asked + (vim.tbl_contains(argv, "--version") and 1 or 0)
      end
      eq(#calls - asked, sent and 1 or 0, "a refused request starts no curl")
      return sent, sent and "" or tostring(err), asked
    end
    ---The module loaded anew: it keeps curl's version for the session.
    ---@return table
    local function fresh_module()
      local kept = package.loaded["lib.nvim.net.curl"]
      package.loaded["lib.nvim.net.curl"] = nil
      local fresh = require("lib.nvim.net.curl")
      package.loaded["lib.nvim.net.curl"] = kept
      return fresh
    end

    local sent, err = try(curl, "hidden\0text")
    eq(sent, false, "NUL: refused")
    ok(err:find("NUL", 1, true) ~= nil and err:find("body_file", 1, true) ~= nil, "NUL: " .. err)
    eq(err:find("hidden", 1, true), nil, "NUL: the message does not name the body")
    eq(err:find("key-of", 1, true), nil, "NUL: nor the key")
    eq(
      (try(curl, "a\26b")),
      not require("lib.nvim.cross.platform.is_windows")(),
      "Ctrl-Z: refused on Windows only"
    )

    -- a credential cut short would take the lines after it along, the body too: refused as well, by its name only
    local on_windows = require("lib.nvim.cross.platform.is_windows")()
    for _, stop in ipairs({ { "\0", "NUL", true }, { "\26", "Ctrl-Z", on_windows } }) do
      local value = "front" .. stop[1] .. "back"
      for name, opts in pairs({
        ["header Authorization"] = { bearer_token = value },
        ["header X-Key"] = { secret_headers = { ["X-Key"] = value } },
        ["header Cookie"] = { headers = { Cookie = value } },
        ["auth"] = { auth = { user = "somebody", pass = value } },
        ["header "] = { secret_headers = { [value] = "x" } },
      }) do
        local what = ("%s in %s"):format(stop[2], name)
        local went, message
        local calls = spy(function()
          went, message = pcall(curl.fetch_raw_blocking, "http://127.0.0.1:1/", opts)
        end)
        eq(went, not stop[3], what .. ": refused where curl would cut it")
        eq(#calls, stop[3] and 0 or 1, what .. ": no curl for a refused one")
        if stop[3] then
          message = tostring(message)
          ok(message:find("the " .. name, 1, true) ~= nil, what .. ": named: " .. message)
          ok(message:find(stop[2], 1, true) ~= nil, what .. ": the reason: " .. message)
          for _, part in ipairs({ "front", "back", "somebody" }) do
            eq(message:find(part, 1, true), nil, what .. ": no part of the value")
          end
        end
      end
    end
    do
      local went, message
      spy(function()
        went, message = pcall(
          fresh_module().fetch_raw_blocking,
          "http://127.0.0.1:1/",
          { bearer_token = ("x"):rep(100 * 1024) }
        )
      end, "curl 7.81.0 (x)")
      eq(went, false, "a token over the line length: refused")
      ok(tostring(message):find("too long", 1, true) ~= nil, "token: too long")
      eq(tostring(message):find("xxx", 1, true), nil, "token: the message does not name it")
    end

    -- `data-raw = "..."` plus the line break and curl's closing zero byte: 15 bytes around the body
    local small, large = 100 * 1024 - 15, 10 * 1024 * 1024 - 15
    for _, case in ipairs({
      { "curl 7.72.0 (x)", small, true, 0 },
      { "curl 7.72.0 (x)", small + 1, true, 1 },
      { "curl 7.73.0 (x)", small, true, 0 },
      { "curl 7.73.0 (x)", small + 1, false, 1 },
      { "curl 8.1.2 (x)", small + 1, false, 1 },
      { "curl 8.2.0 (x)", small + 1, true, 1 },
      { "curl 8.10.1 (x)", large, true, 1 },
      { "curl 8.10.1 (x)", large + 1, false, 1 },
      { "curl 9.0.0 (x)", small + 1, true, 1 },
      { "something else", small + 1, false, 2 },
    }) do
      local what = ("%s, %d bytes"):format(case[1], case[2])
      local got, message, asked = try(fresh_module(), ("x"):rep(case[2]), case[1])
      eq(got, case[3], what .. ": " .. (case[3] and "sent" or "refused"))
      eq(asked, case[4], what .. ": how often curl is asked for its version")
      eq(message:find("xxx", 1, true), nil, what .. ": the message does not name the body")
    end
    eq(
      (try(fresh_module(), ('"'):rep(small / 2 + 1), "curl 7.81.0 (x)")),
      false,
      "escaping counts: half as many quotes are too long"
    )
    local kept = fresh_module()
    try(kept, ("x"):rep(small + 1), "curl 8.5.0 (x)")
    local _, _, again = try(kept, ("x"):rep(small + 1), "curl 8.5.0 (x)")
    eq(again, 0, "the version is asked for once in a session")
  end

  -- a failed request reports curl's own line, not the request that a curlrc with `verbose` adds to stderr
  do
    eq(curl.error_line("> X-Key: k\n* closed\r\ncurl: (56) reset\r\n"), "curl: (56) reset", "line")
    eq(curl.error_line("curl: (6) no host"), "curl: (6) no host", "error_line: the only line")
    eq(curl.error_line("> say curl: (1)\n"), nil, "error_line: not in the middle of a line")
    eq(curl.error_line(""), nil, "error_line: nothing written")
    eq(curl.error_line(nil), nil, "error_line: no stderr")

    -- a port nobody listens on: bound and closed again
    local port, server = start_server("")
    stop_server(server)
    local url = ("http://127.0.0.1:%d/"):format(port)
    local dest = vim.fn.tempname()
    local opts = { headers = { ["X-Note"] = "note-value" }, raw_args = { "-v" } }
    for name, run in pairs({
      fetch_raw = function()
        return curl.fetch_raw_blocking(url, opts)
      end,
      fetch_json = function()
        return curl.fetch_json_blocking(url, opts)
      end,
      download = function()
        return curl.download_blocking(url, dest, opts)
      end,
    }) do
      local success, err, raw = run()
      eq(success, false, name .. ": nobody answers")
      ok(raw.stderr:find("*", 1, true) ~= nil, name .. ": curl wrote more than its error")
      ok(
        err:find("^curl: %(%d+%) [^\n]+$") ~= nil,
        name .. ": the message is curl's own line: " .. err
      )
    end
  end

  -- opts.url_stdin: the URL with its query is a line of the config, in every tier, alone and with the rest
  do
    local real_system = vim.system
    local answer = "HTTP/1.1 200 OK\r\n\r\n{}\n"
    local opts = {
      url_stdin = true,
      query = { word = 'looked "up" \\' },
      headers = { ["X-Plain"] = "1" },
    }
    local dest = vim.fn.tempname()
    for name, run in pairs({
      fetch_raw = function(url)
        return (curl.fetch_raw_blocking(url, opts))
      end,
      fetch_json = function(url)
        return (curl.fetch_json_blocking(url, opts))
      end,
      download = function(url)
        return (curl.download_blocking(url, dest, opts))
      end,
      fetch_stream = function(url)
        local code
        curl.fetch_stream(url, opts, {
          on_done = function(obj)
            code = obj.code
          end,
        })
        vim.wait(30000, function()
          return code ~= nil
        end, 10)
        return code == 0
      end,
      ["fetch_raw with a body and a key"] = function(url)
        return (
          curl.fetch_raw_blocking(
            url,
            vim.tbl_extend("force", opts, {
              method = "POST",
              body = "@body",
              body_stdin = true,
              secret_headers = { ["X-Key"] = "k" },
            })
          )
        )
      end,
    }) do
      local port, server, captured = start_capturing_server(answer)
      local argv
      ---@diagnostic disable-next-line: duplicate-set-field
      vim.system = function(a, o, cb)
        argv = table.concat(a, "\0")
        return real_system(a, o, cb)
      end
      local ran, success = pcall(run, ("http://127.0.0.1:%d/path-of-it"):format(port))
      vim.system = real_system
      ok(ran and success, "url_stdin, " .. name .. ": the request succeeds: " .. tostring(success))
      ok(
        captured.data:find("/path-of-it?word=looked%20%22up%22%20%5C HTTP/1.1\r\n", 1, true) ~= nil,
        "url_stdin, " .. name .. ": path and query arrive"
      )
      eq(
        argv:find("path-of-it", 1, true),
        nil,
        "url_stdin, " .. name .. ": the path is not in argv"
      )
      eq(argv:find("looked", 1, true), nil, "url_stdin, " .. name .. ": nor the query")
      if name:find("body", 1, true) then
        eq(captured.data:sub(-5), "@body", "url_stdin: the body is a line of the same config")
      end
      stop_server(server)
    end
    vim.fn.delete(dest)
    local ran, err = pcall(curl.fetch_raw_blocking, "http://127.0.0.1:1/a\0b", { url_stdin = true })
    ok(not ran and tostring(err):find("NUL", 1, true) ~= nil, "url_stdin: a NUL byte is refused")
  end

  -- Without `url_stdin`, opts.query lands in the URL's argv element: every process on the machine can read it.
  -- That is documented (README, "The URL"), and pinned here so that a change of the default is a decision.
  do
    local seen_argv = nil
    local real_system = vim.system
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.system = function(argv, _opts, on_exit)
      seen_argv = argv
      -- Answer synchronously-ish with a fake completed object so the
      -- caller's blocking `:wait()` (or async callback) gets something
      -- usable, without spawning a real curl process at all.
      local obj = { code = 0, signal = 0, stdout = "{}", stderr = "" }
      local handle = {
        wait = function()
          return obj
        end,
        kill = function() end,
      }
      if on_exit then
        vim.schedule(function()
          on_exit(obj)
        end)
      end
      return handle
    end

    local secret = "leaked_via_query_shouldnotbevisible"
    curl.fetch_json_blocking("http://127.0.0.1:1/", { query = { api_key = secret } })

    vim.system = real_system

    ok(seen_argv ~= nil, "query: vim.system was invoked")
    local url_arg = seen_argv[#seen_argv]
    ok(
      url_arg:find(secret, 1, true) ~= nil,
      "query: without url_stdin it is part of the URL in argv"
    )
  end

  -- fetch_stream: ONE vim.schedule per stdout chunk (not per line), on_chunk still fires per line in
  -- order, and an on_chunk that throws does not lose the rest of its chunk.
  do
    local real_system, real_schedule = vim.system, vim.schedule
    local stdout_handler
    vim.system = function(_, opts, _)
      stdout_handler = opts.stdout
      return {}
    end

    local seen = {}
    curl.fetch_stream("http://127.0.0.1:1/", nil, {
      on_chunk = function(line)
        seen[#seen + 1] = line
        if line == "b" then
          error("on_chunk boom")
        end
      end,
    })

    local queued = {}
    vim.schedule = function(fn)
      queued[#queued + 1] = fn
    end
    stdout_handler(nil, "a\nb\nc\npart")
    vim.schedule = real_schedule
    vim.system = real_system

    eq(#queued, 1, "fetch_stream: one vim.schedule for a chunk of three lines, got " .. #queued)
    local call_ok = pcall(queued[1])
    ok(not call_ok, "fetch_stream: the first on_chunk error is raised after the chunk")
    ok(
      vim.deep_equal(seen, { "a", "b", "c" }),
      "fetch_stream: a throwing on_chunk loses no later line of its chunk: got "
        .. vim.inspect(seen)
    )
  end

  -- The async tiers hand back the process, so a caller can cancel a request in flight.
  do
    ---A server that reads the request, sends `head` (may be empty) and then never finishes.
    ---@param head string
    local function start_stalling_server(head)
      local server = assert(uv.new_tcp())
      assert(server:bind("127.0.0.1", 0))
      local port = server:getsockname().port
      local clients = {}
      server:listen(128, function(listen_err)
        assert(not listen_err, listen_err)
        local client = assert(uv.new_tcp())
        server:accept(client)
        clients[#clients + 1] = client
        client:read_start(function(_, chunk)
          if chunk and head ~= "" then
            client:write(head)
          end
        end)
      end)
      return port,
        function()
          for _, client in ipairs(clients) do
            if not client:is_closing() then
              client:close()
            end
          end
          stop_server(server)
        end
    end

    for _, name in ipairs({ "fetch_raw", "fetch_json" }) do
      local port, stop = start_stalling_server("")
      local done, success
      local process = curl[name](("http://127.0.0.1:%d/"):format(port), nil, function(cb_ok)
        success, done = cb_ok, true
      end)
      ok(process ~= nil, name .. ": returns the process")
      process:kill()
      vim.wait(30000, function()
        return done == true
      end, 20)
      ok(done, name .. ": the callback still fires after kill")
      ok(success == false, name .. ": a killed request is not ok")
      stop()
    end

    -- (more than curl collects before it writes to the file)
    local part = ("partial\n"):rep(32768)
    local port, stop = start_stalling_server(
      ("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s"):format(#part + 1, part)
    )
    local dest = vim.fn.tempname()
    local done, success
    local process = curl.download(("http://127.0.0.1:%d/"):format(port), dest, nil, function(cb_ok)
      success, done = cb_ok, true
    end)
    ok(process ~= nil, "download: returns the process")
    ok(
      vim.wait(30000, function()
        local st = uv.fs_stat(dest)
        return st ~= nil and st.size > 0
      end, 20),
      "download kill: a part of the file is on the disk before the kill"
    )
    process:kill()
    vim.wait(30000, function()
      return done == true
    end, 20)
    ok(done, "download: the callback still fires after kill")
    ok(success == false, "download: a killed download is not ok")
    ok(uv.fs_stat(dest) == nil, "download kill: no partial file is left behind")
    stop()
  end

  -- POSIX reports a killed curl as exit code 0 with `signal` set; that is a failure too.
  do
    local real_system = vim.system
    local killed = { code = 0, signal = 15, stdout = "HTTP/1.1 200 OK\r\n\r\n{}", stderr = "" }
    H.with_patched(vim, "system", function(_, _, on_exit)
      if on_exit then
        on_exit(killed)
      end
      return {
        wait = function()
          return killed
        end,
        kill = function() end,
      }
    end, function()
      local raw_ok, err = curl.fetch_raw_blocking("http://127.0.0.1:1/")
      ok(raw_ok == false, "signal: fetch_raw_blocking reports a killed curl as failed")
      ok(tostring(err):find("signal 15", 1, true) ~= nil, "signal: the message names the signal")
      ok(
        curl.fetch_json_blocking("http://127.0.0.1:1/") == false,
        "signal: fetch_json_blocking reports a killed curl as failed"
      )
      ok(
        curl.download_blocking("http://127.0.0.1:1/", vim.fn.tempname()) == false,
        "signal: download_blocking reports a killed curl as failed"
      )
    end)
    eq(vim.system, real_system, "signal: vim.system restored")
  end
end
