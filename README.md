# sse-backend-http

http-protocol client backend for sse-protocol.

Part of [cl-stack](https://github.com/egao1980/cl-stack) agent-wire ([brief](https://github.com/egao1980/cl-stack/blob/main/docs/capabilities/agent-wire.md)).

```lisp
(asdf:load-system "sse-backend-http")

;; any http-protocol client backend; the stack's is http-backend-async × libuv
(asdf:load-system "http-backend-async")
(asdf:load-system "event-backend-libuv")
(setf http-backend-async:*event-backend-maker* #'event-backend-libuv:make-libuv-backend
      http-protocol:*http-backend* (http-backend-async:make-async-backend))
(sse-backend-http:use-http-sse-backend)

(let ((conn (sse-protocol:open-sse "http://127.0.0.1:8080/sse")))
  (unwind-protect (sse-protocol:collect-sse-events conn)
    (sse-protocol:close-sse conn)))

;; Reconnect on EOF / read error (protocol stays framing-only):
(sse-protocol:open-sse url :reconnect t :default-retry 3000 :reconnect-limit 3)
;; or
(sse-backend-http:open-sse-with-reconnect url :default-retry 50 :reconnect-limit 1)
```

On read error or EOF the client waits `(or sse-reader-retry default-ms)` milliseconds and reopens the same URL, with the same headers and `Last-Event-ID`. `sse-protocol` only parses the `retry:` field.

0.2.0 (WHATWG rules):

- The wait is kept within `*sse-reconnect-min-ms*` (100) and `*sse-reconnect-max-ms*` (60000), so `retry: 0` cannot make a tight loop and a huge `retry:` cannot park the reader. It doubles for each reconnect in a row that brought no event. `close-sse` from another thread wakes a waiting reader at once.
- Only `200` with a `text/event-stream` Content-Type is a stream. `204` ends the connection quietly (no reconnect; `open-sse` gives a connection with no events). Anything else signals `sse-error`, on the first open and on a reconnect (which then ends the connection). The response is closed before the error.
  The type check is `mime-protocol:media-type-match-p` (case-insensitive, parameters ignored; an unparsable value is refused) since 0.2.1.
- Error reports show the URL without userinfo, query or fragment.
- A reconnect always goes back to the URL you gave; a redirect to another origin never carries `Authorization` (the HTTP backend drops it).

Live tests (loopback Hunchentoot, client on http-backend-async × libuv) are part of the test suite:

```
cl-repo test
```

CI: canned [`cl-repository`](https://github.com/egao1980/cl-repository) (`test-system.yml` / `setup-client` + `ci`). Deps from `ghcr.io/egao1980/cl-systems`.

## License

MIT
