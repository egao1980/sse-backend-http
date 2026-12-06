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

On read error or EOF the client sleeps `(or sse-reader-retry default-ms)` milliseconds and reopens with `Last-Event-ID`. `close-sse` stops further reconnects. `sse-protocol` only parses the `retry:` field.

Live tests (loopback Hunchentoot, client on http-backend-async × libuv) are part of the test suite:

```
cl-repo test
```

CI: canned [`cl-repository`](https://github.com/egao1980/cl-repository) (`test-system.yml` / `setup-client` + `ci`). Deps from `ghcr.io/egao1980/cl-systems`.

## License

MIT
