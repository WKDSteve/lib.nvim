# `lib.nvim.net.curl`

Async (and blocking) HTTP-via-curl helper — the shared core behind every
plugin that hand-rolls curl-argv-building plus `vim.system`. Three tiers:
`fetch_json`/`fetch_json_blocking` decode the response body as JSON for you;
`fetch_raw`/`fetch_raw_blocking` return the response verbatim — status,
headers and body, undecoded — for a caller that needs to *show* the
response, or one whose content type is not JSON at all; `download`/
`download_blocking` write the body straight to a file instead of buffering
it in memory.

Builds a curl argv from `opts` (method, headers, bearer token, query string,
body, multipart form fields, basic auth, proxy, HTTP version, raw
passthrough args), spawns it through `vim.system` (Neovim 0.10+ required —
no `jobstart` fallback).

## Usage

```lua
local curl = require("lib.nvim.net.curl")

-- JSON tier, async
curl.fetch_json("https://api.example.com/items", {
  method = "GET",
  query = { limit = "10" },
  bearer_token = "abc123",
}, function(ok, data, raw)
  if ok then
    vim.print(data)
  else
    vim.notify("fetch failed: " .. data, vim.log.levels.ERROR)
  end
end)

-- JSON tier, blocking
local ok, data, raw = curl.fetch_json_blocking("https://api.example.com/items", {
  timeout_ms = 5000,
})

-- Raw tier, blocking — status/headers/body, no JSON assumed
local ok2, resp = curl.fetch_raw_blocking("https://api.example.com/items")
if ok2 then
  print(resp.status, resp.status_text)   -- 200  OK
  print(resp.headers["content-type"])
  print(resp.body)                       -- exactly as received
end

-- Download tier, blocking — body written straight to a file
local ok3, resp3 = curl.download_blocking("https://example.com/big.zip", "/tmp/big.zip")
if ok3 then
  print(resp3.status)   -- resp3.body is "" -- the body went to /tmp/big.zip
end

-- Basic auth, multipart form, proxy, forced HTTP/2, raw passthrough
curl.fetch_json_blocking("https://api.example.com/upload", {
  method = "POST",
  auth = { user = "alice", pass = "hunter2" },
  form = { name = "report", file = "@/tmp/report.pdf" },
  proxy = "http://proxy.local:8080",
  http_version = "2",
  raw_args = { "--compressed" },
})
```

## Why curl's own exit code is not the HTTP status

curl exits `0` for a *successful request*, regardless of what the server
answered — a `404` is still exit `0`, because the request itself worked.
`fetch_raw`/`fetch_raw_blocking` parse the status out of the response's own
status line instead; `resp.status` is the only reliable source for it.
`ok = false` from either function means curl itself failed (unreachable
host, timeout, a malformed response) — a materially different failure from
"the server answered 404," which is `ok = true` with `resp.status == 404`.

## Returns

### `fetch_json` / `fetch_json_blocking`

| # | Type                     | Meaning                                                        |
|---|--------------------------|-----------------------------------------------------------------|
| 1 | `boolean`                | `true` if curl exited 0 and the body decoded as JSON            |
| 2 | `any`                    | Decoded JSON on success; an error string on failure              |
| 3 | `vim.SystemCompleted`    | The raw `vim.system` result (`code`, `stdout`, `stderr`, ...)    |

### `fetch_raw` / `fetch_raw_blocking`

| # | Type                              | Meaning                                                    |
|---|-----------------------------------|-------------------------------------------------------------|
| 1 | `boolean`                         | `true` if curl exited 0 and a status line could be parsed  |
| 2 | `Lib.Net.Curl.RawResponse\|string` | `{status, status_text, headers, body}` on success; an error string on failure |
| 3 | `vim.SystemCompleted`             | The raw `vim.system` result                                |

### `download` / `download_blocking`

Same shape as `fetch_raw`/`fetch_raw_blocking` — `response.body` is always
`""`, since the body was written to `dest_path` instead of stdout.

The download tier is bounded by default: `timeout_ms` defaults to 5 minutes
and `max_bytes` (curl's `--max-filesize`) to 512 MiB, and a download that
fails or is cut off has its partial file removed. Without both limits a
hostile or merely broken endpoint could fill the disk before that cleanup ever
runs — it only runs once curl has exited. Pass `false` for either to lift it
deliberately. The fetch tiers keep both opt-in, since they buffer in memory
and a default would cut off a legitimately long streaming response.

Each pair delivers these values to `cb` for the async form, or returns them
directly for the blocking form.

### Cancelling a request

The async `fetch_json`, `fetch_raw` and `download` (like `fetch_stream`) return the `vim.SystemObj` of the
running curl. `process:kill(15)` ends it: `cb` is still called, with `ok = false`, and a `download` removes its
partial file.

```lua
local process = curl.download(url, dest, nil, function(ok, resp_or_err) end)
process:kill(15)
```

Redirects are not followed and an HTTP error status is not a failure (see above). A download that needs both
passes `raw_args = { "--location", "--fail" }`: a 404 then ends with `ok = false` and leaves no file.

### `download_cached` / `download_cached_blocking`

Downloads into `stdpath("cache")/lib.nvim/net/download` (or `opts.cache_dir`) under the hash of the URL and
returns the path; a fresh entry is served without a request (`ttl_s`, `refresh`). The directory can be bounded:

| option            | effect                                                                                |
| ----------------- | ------------------------------------------------------------------------------------- |
| `max_age_s`       | after a download, entries not used for this many seconds are removed                  |
| `max_total_bytes` | after a download, the least recently used entries are removed until the cache entries (64-hex files; `.part` and foreign files are not counted) total at most this |

"Used" is the later of the download time and the last hit: a hit renews the file's **atime** only, never its
mtime, because `ttl_s` counts from the download. Only files named like an entry (the 64 hex digits of the hash,
optionally `.ext`) are ever removed — never a `.part` file of a running download, never anything else in the
directory — and the file just stored is kept. Neither option set: nothing is removed. Both must be numbers >= 0 (anything else raises; `0` keeps only the file
just stored). Order is by last use at sub-second precision where the file system has it, then by name. A prune error
never fails the download; it is reported once as a warning.

## Credentials never go in argv

A process's command line is readable by any other process on the machine —
`ps` on Unix, `Win32_Process` on Windows. Anything passed as a curl argument
is therefore public for the lifetime of the request, which is exactly the
wrong place for a token.

So `bearer_token`, `auth`, `secret_headers`, and any `headers` entry named `Authorization`,
`Proxy-Authorization`, `Cookie` or `Private-Token` are written into a curl config fed to the
process on stdin (`-K -`), which never appears in the process list. Everything
else stays in argv where it is easier to debug.

This is not theoretical: it was verified against a real request, whose token
showed up in full in the process list. `TESTS/curl_spec.lua` asserts both
halves — the header still reaches the wire, and the value is not in argv.

**Large or private bodies:** a plain `body` is `-d <body>` in argv, which is
limited to about 32k characters on Windows and visible in the process list. Set
`body_stdin = true` to send it on stdin (`--data-binary @-`), or `body_file = <path>`
to send a file's bytes (`--data-binary @path`). Both work for `fetch_json`,
`fetch_raw`, `fetch_stream` and the download tier. A plain `body` is still
argv: do not put a credential in it.

stdin is also where the `-K -` credential config goes. With `bearer_token`,
`secret_headers` or `auth`, `body_stdin` therefore makes the body a line of that
config (`data-raw`, so a leading `@` is text). The bytes arrive unchanged, but
the config cannot carry every body. These raise an error, and nothing is sent:

- a body with a NUL byte (on Windows also one with a Ctrl-Z byte)
- a body whose line is longer than the installed curl takes. Escaping counts:
  `\`, `"`, tab and line breaks take two bytes each.

| curl            | longest line |
|-----------------|--------------|
| up to 7.72      | no limit     |
| 7.73.0 to 8.1.x | 100 KiB      |
| from 8.2.0      | 10 MiB       |

(`MAX_CONFIG_LINE_LENGTH` in curl's `src/tool_parsecfg.c`.) `curl --version` is
asked once per session, and only for a line over 100 KiB. Use `body_file` for a
body like that.

The same holds for the credentials themselves (`bearer_token`, `secret_headers`,
`auth`, a credential name in `headers`): one with such a byte, or too long,
raises an error that names the option or header and the size, never the value.
Without that, curl would send the value cut short and drop every line after it,
the body too, with exit code 0 (checked on Windows with curl 8.18 and 8.23: `a<Ctrl-Z>b`
arrives as `a`).

**The URL** is a plain argv element, `query` included. `url_stdin = true` makes
it a line of the config on stdin instead (`url = "..."`), for a URL that says
something about the user, such as a looked-up word. It works with every other
option and in all tiers. A credential still belongs in a header
(`bearer_token`, `secret_headers`, or a name `is_secret_header` knows), even if
the API also accepts it as `?api_key=...`: servers and proxies log URLs.

`is_secret_header(name)` and `config_quote(value)` — the "which header goes
via stdin" check and the config-file quoting rule — are exposed publicly so
a caller building its own curl argv (rather than going through
`fetch_*`/`download*`) can reuse this same logic instead of a second copy.

**Error messages:** the `err` of a failed request is curl's own error line
(`curl: (6) ...`), or `curl exited <code>` when there is none. The rest of
stderr can hold the whole request (a curlrc with `verbose` or `trace-ascii`),
so it is only in `raw_obj.stderr`: do not show that. `error_line(stderr)`
gives a caller that runs curl itself the same line.

## `opts` fields (all tiers)

| Field          | Sent as                              | Notes                                                    |
|-----------------|----------------------------------------|-------------------------------------------------------------|
| `method`        | `-X <method>`                          | Default `"GET"`                                              |
| `headers`       | `-H "k: v"` per entry                  | `Authorization`, `Proxy-Authorization`, `Cookie` and `Private-Token` go via stdin — see below |
| `bearer_token`  | `header = "Authorization: Bearer …"` on stdin | Never in argv — see below                              |
| `query`         | `?k=v&...` appended to the URL         | URL-encoded                                                   |
| `url_stdin`     | `url = "..."` on stdin                | The URL with its query, not in argv                           |
| `body`          | `-d <body>`                            | Raw request body                                              |
| `body_stdin`    | `--data-binary @-`, `body` on stdin    | For bodies over ~32k or private ones; with credential options a `data-raw` line of their config, see above |
| `body_file`     | `--data-binary @<path>`                | Body from a file; works with credential options                |
| `auth`          | `user = "user:pass"` on stdin          | `{ user, pass }`; never in argv — see below                   |
| `form`          | `-F "k=v"` per entry                   | A value starting with `@` is curl's own file-upload syntax   |
| `raw_args`      | appended verbatim                      | Escape hatch for anything not otherwise covered              |
| `http_version`  | `--http1.0` / `--http1.1` / `--http2`  | `"1.0"`, `"1.1"`, or `"2"`                                    |
| `proxy`         | `-x <proxy>`                           |                                                                |
| `insecure`      | `-k`                                   | Skip TLS certificate verification                             |
| `timeout_ms`    | `vim.system`'s `timeout`/`wait(timeout)` | `download*` default 5 min, `false` lifts it; fetch tiers: none |
| `max_bytes`     | `--max-filesize <n>`                   | `download*` default 512 MiB, `false` lifts it; fetch tiers: none |
