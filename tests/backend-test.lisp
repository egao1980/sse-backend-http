(in-package #:sse-backend-http/tests)

(defun ev (&rest args)
  (apply #'sse-protocol:make-sse-event args))

(defun %free-port ()
  (let* ((sock (usocket:socket-listen "127.0.0.1" 0 :reuseaddress t))
         (port (usocket:get-local-port sock)))
    (usocket:socket-close sock)
    port))

(defun %bind ()
  (http-server-backend-hunchentoot:use-hunchentoot-backend)
  ;; Synchronous SEND on http-backend-async runs a loop of its own per call.
  (setf http-backend-async:*event-backend-maker*
        (lambda () (event-backend-libuv:make-libuv-backend))
        http-protocol:*http-backend*
        (http-backend-async:make-async-backend))
  (sse-backend-http:use-http-sse-backend))

(defun %sse-app (handler)
  (lambda (env)
    (let* ((headers (getf env :headers))
           (last (and headers (gethash "last-event-id" headers)))
           (events (funcall handler last)))
      (list 200
            '(:content-type "text/event-stream; charset=utf-8"
              :cache-control "no-cache")
            (mapcar #'sse-protocol:encode-sse-event events)))))

(deftest backend-class
  (ok (typep (sse-backend-http:make-http-sse-backend)
             'sse-backend-http:http-sse-backend)))

(deftest serve-sse-rejected
  (let ((sse-protocol:*sse-backend* (sse-backend-http:make-http-sse-backend)))
    (ok (signals (sse-protocol:serve-sse (lambda (env) (declare (ignore env)) nil))
                 'sse-protocol:sse-error))))

(deftest open-sse-requires-http-backend
  (let ((http-protocol:*http-backend* nil)
        (sse-protocol:*sse-backend* (sse-backend-http:make-http-sse-backend)))
    (ok (signals (sse-protocol:open-sse "http://127.0.0.1/sse")
                 'sse-protocol:sse-error))))

(deftest live-open-sse
  (%bind)
  (let* ((port (%free-port))
         (app (%sse-app (lambda (last)
                          (declare (ignore last))
                          (list (ev :id "1" :data "hello")
                                (ev :event "ping" :data "ok"))))))
    (http-server-protocol:with-server (s app :host "127.0.0.1" :port port)
      (sleep 0.2)
      (let* ((conn (sse-protocol:open-sse
                    (format nil "http://127.0.0.1:~a/" port)))
             (evs (unwind-protect
                       (sse-protocol:collect-sse-events conn)
                    (sse-protocol:close-sse conn))))
        (ok (= 2 (length evs)))
        (ok (equal "hello" (sse-protocol:sse-event-data (first evs))))
        (ok (equal "ok" (sse-protocol:sse-event-data (second evs))))
        (ok (equal "1" (sse-protocol:sse-event-id (second evs))))))))

(deftest live-open-sse-last-event-id
  (%bind)
  (let* ((port (%free-port))
         (app (%sse-app (lambda (last)
                          (if (equal last "1")
                              (list (ev :id "2" :data "resume"))
                              (list (ev :id "1" :data "first")))))))
    (http-server-protocol:with-server (s app :host "127.0.0.1" :port port)
      (sleep 0.2)
      (let* ((url (format nil "http://127.0.0.1:~a/" port))
             (a (sse-protocol:open-sse url))
             (evs1 (unwind-protect (sse-protocol:collect-sse-events a)
                     (sse-protocol:close-sse a)))
             (b (sse-protocol:open-sse url :last-event-id "1"))
             (evs2 (unwind-protect (sse-protocol:collect-sse-events b)
                     (sse-protocol:close-sse b))))
        (ok (equal "first" (sse-protocol:sse-event-data (first evs1))))
        (ok (equal "resume" (sse-protocol:sse-event-data (first evs2))))))))

(deftest live-http-error
  (%bind)
  (let ((port (%free-port)))
    (http-server-protocol:with-server
        (s (lambda (env)
             (declare (ignore env))
             '(404 (:content-type "text/plain") ("no")))
           :host "127.0.0.1" :port port)
      (sleep 0.2)
      (ok (signals (sse-protocol:open-sse (format nil "http://127.0.0.1:~a/" port))
                   'sse-protocol:sse-error)))))

(deftest live-reconnect-last-event-id
  (%bind)
  (let* ((port (%free-port))
         (app (%sse-app (lambda (last)
                          (if (equal last "1")
                              (list (ev :id "2" :data "resume"))
                              (list (ev :id "1" :data "first")))))))
    (http-server-protocol:with-server (s app :host "127.0.0.1" :port port)
      (sleep 0.2)
      (let* ((url (format nil "http://127.0.0.1:~a/" port))
             (conn (sse-protocol:open-sse url
                                          :reconnect t
                                          :default-retry 20
                                          :reconnect-limit 1))
             (evs (unwind-protect (sse-protocol:collect-sse-events conn)
                    (sse-protocol:close-sse conn))))
        (ok (typep conn 'sse-backend-http:reconnecting-sse-connection))
        (ok (= 2 (length evs)))
        (ok (equal "first" (sse-protocol:sse-event-data (first evs))))
        (ok (equal "resume" (sse-protocol:sse-event-data (second evs))))
        (ok (equal "2" (sse-protocol:sse-connection-last-event-id conn)))))))

(deftest live-open-sse-with-reconnect
  (%bind)
  (let* ((port (%free-port))
         (app (%sse-app (lambda (last)
                          (if (equal last "1")
                              (list (ev :id "2" :data "again"))
                              (list (ev :retry 40 :id "1" :data "once")))))))
    (http-server-protocol:with-server (s app :host "127.0.0.1" :port port)
      (sleep 0.2)
      (let* ((url (format nil "http://127.0.0.1:~a/" port))
             (started (get-internal-real-time))
             (conn (sse-backend-http:open-sse-with-reconnect
                    url :default-retry 5000 :reconnect-limit 1))
             (evs (unwind-protect (sse-protocol:collect-sse-events conn)
                    (sse-protocol:close-sse conn)))
             (elapsed (/ (float (- (get-internal-real-time) started))
                         internal-time-units-per-second)))
        (ok (= 2 (length evs)))
        (ok (equal "once" (sse-protocol:sse-event-data (first evs))))
        (ok (equal "again" (sse-protocol:sse-event-data (second evs))))
        (ok (= 40 (sse-protocol:sse-reader-retry
                   (sse-protocol:sse-connection-reader conn))))
        (ok (>= elapsed 0.03))))))

(deftest close-sse-stops-reconnect
  (%bind)
  (let* ((port (%free-port))
         (hits (list 0))
         (app (%sse-app (lambda (last)
                          (declare (ignore last))
                          (incf (first hits))
                          (list (ev :id "1" :data "x"))))))
    (http-server-protocol:with-server (s app :host "127.0.0.1" :port port)
      (sleep 0.2)
      (let ((conn (sse-protocol:open-sse
                   (format nil "http://127.0.0.1:~a/" port)
                   :reconnect t :default-retry 10 :reconnect-limit 5)))
        (ok (equal "x" (sse-protocol:sse-event-data
                        (sse-protocol:read-sse-event conn))))
        (sse-protocol:close-sse conn)
        (ok (null (sse-protocol:read-sse-event conn)))
        (ok (= 1 (first hits)))))))

;;; A fake http-protocol backend: canned answers, bodies that record CLOSE.

(defclass %tracked-body (trivial-gray-streams:fundamental-binary-input-stream)
  ((octets :initarg :octets :reader %body-octets)
   (pos :initform 0 :accessor %body-pos)
   (closed :initform nil :accessor %body-closed-p)))

(defmethod stream-element-type ((s %tracked-body))
  '(unsigned-byte 8))

(defmethod trivial-gray-streams:stream-read-byte ((s %tracked-body))
  (if (< (%body-pos s) (length (%body-octets s)))
      (prog1 (aref (%body-octets s) (%body-pos s))
        (incf (%body-pos s)))
      :eof))

(defmethod close ((s %tracked-body) &key abort)
  (declare (ignore abort))
  (setf (%body-closed-p s) t)
  (call-next-method))

(defclass %fake-http (http-protocol:http-backend)
  ((answers :initarg :answers :accessor %fake-answers
            :documentation "List of (status content-type body-string); the last repeats.")
   (bodies :initform '() :accessor %fake-bodies)
   (requests :initform '() :accessor %fake-requests)))

(defmethod http-protocol:send ((backend %fake-http) client request &key)
  (declare (ignore client))
  (push request (%fake-requests backend))
  (destructuring-bind (status content-type body)
      (if (rest (%fake-answers backend))
          (pop (%fake-answers backend))
          (first (%fake-answers backend)))
    (let ((headers (make-hash-table :test 'equal))
          (stream (make-instance '%tracked-body
                                 :octets (encoding-protocol:encode-to-octets
                                          body :encoding :utf-8))))
      (when content-type
        (setf (gethash "content-type" headers) content-type))
      (push stream (%fake-bodies backend))
      (make-instance 'http-protocol:http-response
                     :status status :headers headers :body stream))))

(defmacro with-fake-http ((var &rest answers) &body body)
  `(let* ((,var (make-instance '%fake-http :answers (list ,@answers)))
          (http-protocol:*http-backend* ,var)
          (sse-protocol:*sse-backend* (sse-backend-http:make-http-sse-backend)))
     ,@body))

(defparameter +sse+ "text/event-stream")

(defun %elapsed (start)
  (/ (float (- (get-internal-real-time) start)) internal-time-units-per-second))

;;; #13: a refused answer is closed before the error.

(deftest-parametrize refused-answer-closed
    ((status content-type)
     :ids ("503" "404" "200-html" "200-no-type" "200-unparsable" "200-text-wildcard" "201")
     (503 "text/plain")
     (404 "text/plain")
     (200 "text/html")
     (200 nil)
     (200 "garbage")
     (200 "text/*")
     (201 "text/event-stream"))
  (with-fake-http (http (list status content-type (format nil "data: x~%~%")))
    (ok (signals (sse-protocol:open-sse "http://127.0.0.1:9/sse") 'sse-protocol:sse-error))
    (ok (= 1 (length (%fake-bodies http))))
    (ok (every #'%body-closed-p (%fake-bodies http)) "body closed")))

(deftest event-stream-type-accepted
  (with-fake-http (http (list 200 "Text/Event-Stream; charset=utf-8" (format nil "data: x~%~%")))
    (let ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse")))
      (ok (equal "x" (sse-protocol:sse-event-data (sse-protocol:read-sse-event conn))))
      (sse-protocol:close-sse conn)
      (ok (%body-closed-p (first (%fake-bodies http)))))))

(deftest no-content-ends-quietly
  (with-fake-http (http (list 204 nil ""))
    (let ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t)))
      (ok (null (sse-protocol:read-sse-event conn)))
      (ok (= 1 (length (%fake-requests http))) "no reconnect after 204")
      (ok (every #'%body-closed-p (%fake-bodies http))))))

(deftest error-report-hides-credentials
  (with-fake-http (http (list 503 "text/plain" ""))
    (let ((c (handler-case (sse-protocol:open-sse "http://user:hunter2@127.0.0.1:9/sse?token=abc123")
               (sse-protocol:sse-error (c) c))))
      (ok c)
      (ok (search "503" (princ-to-string c)))
      (ok (not (search "hunter2" (princ-to-string c))))
      (ok (not (search "abc123" (princ-to-string c)))))))

;;; #12: the reconnect delay has a floor and a ceiling, backs off, and wakes on close.

(deftest retry-zero-has-a-floor
  (with-fake-http (http (list 200 +sse+ (format nil "retry: 0~%data: x~%~%")))
    (let* ((start (get-internal-real-time))
           (conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t :reconnect-limit 5))
           (evs (unwind-protect (sse-protocol:collect-sse-events conn)
                  (sse-protocol:close-sse conn)))
           (elapsed (%elapsed start)))
      (ok (= 6 (length evs)))
      (ok (= 6 (length (%fake-requests http))))
      (ok (>= elapsed (* 5 (/ sse-backend-http:*sse-reconnect-min-ms* 1000.0) 0.9))
          (format nil "5 reconnects took ~,2fs" elapsed))
      (ok (every #'%body-closed-p (%fake-bodies http))))))

(deftest huge-retry-has-a-ceiling
  (let ((sse-backend-http:*sse-reconnect-max-ms* 150))
    (with-fake-http (http (list 200 +sse+ (format nil "retry: 99999999999999~%data: x~%~%")))
      (let* ((start (get-internal-real-time))
             (conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t :reconnect-limit 1))
             (evs (unwind-protect (sse-protocol:collect-sse-events conn)
                    (sse-protocol:close-sse conn))))
        (ok (= 2 (length evs)))
        (ok (< (%elapsed start) 2))))))

(deftest backoff-when-reconnects-bring-nothing
  ;; Each empty answer doubles the wait: 100 + 200 + 400 ms at least.
  (with-fake-http (http (list 200 +sse+ (format nil "data: x~%~%"))
                        (list 200 +sse+ ""))
    (let* ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t
                                                                 :default-retry 100
                                                                 :reconnect-limit 3))
           (first (sse-protocol:read-sse-event conn))
           (start (get-internal-real-time))
           (rest (sse-protocol:read-sse-event conn))
           (elapsed (%elapsed start)))
      (sse-protocol:close-sse conn)
      (ok (equal "x" (sse-protocol:sse-event-data first)))
      (ok (null rest))
      (ok (>= elapsed 0.6) (format nil "3 empty reconnects took ~,2fs" elapsed)))))

(deftest close-wakes-a-waiting-reader
  (with-fake-http (http (list 200 +sse+ (format nil "retry: 50000~%data: x~%~%")))
    (let* ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t))
           (first (sse-protocol:read-sse-event conn))
           (result :pending)
           (reader (bt:make-thread (lambda ()
                                     (setf result (sse-protocol:read-sse-event conn))))))
      (ok (equal "x" (sse-protocol:sse-event-data first)))
      (sleep 0.2)
      (let ((start (get-internal-real-time)))
        (sse-protocol:close-sse conn)
        (bt:join-thread reader)
        (ok (< (%elapsed start) 2) "woken by close"))
      (ok (null result)))))

(deftest reconnect-refused-fails-the-connection
  (with-fake-http (http (list 200 +sse+ (format nil "data: x~%~%"))
                        (list 503 "text/plain" "busy"))
    (let ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t
                                                                :default-retry 1)))
      (ok (equal "x" (sse-protocol:sse-event-data (sse-protocol:read-sse-event conn))))
      (ok (signals (sse-protocol:read-sse-event conn) 'sse-protocol:sse-error))
      (ok (null (sse-protocol:read-sse-event conn)) "failed for good")
      (ok (= 2 (length (%fake-requests http))))
      (ok (every #'%body-closed-p (%fake-bodies http))))))

(deftest reconnect-no-content-ends
  (with-fake-http (http (list 200 +sse+ (format nil "data: x~%~%"))
                        (list 204 nil ""))
    (let ((conn (sse-protocol:open-sse "http://127.0.0.1:9/sse" :reconnect t
                                                                :default-retry 1)))
      (ok (equal "x" (sse-protocol:sse-event-data (sse-protocol:read-sse-event conn))))
      (ok (null (sse-protocol:read-sse-event conn)))
      (ok (= 2 (length (%fake-requests http)))))))

;;; The reconnect goes back to the URL the caller gave, with the caller's
;;; headers; a cross-origin redirect never carries Authorization.

(deftest live-reconnect-keeps-credentials-on-origin
  (%bind)
  (let* ((port-a (%free-port))
         (port-b (%free-port))
         (hits-a '())
         (hits-b '())
         (app-a (lambda (env)
                  (push (gethash "authorization" (getf env :headers)) hits-a)
                  (if (= 1 (length hits-a))
                      (list 302 (list :location (format nil "http://127.0.0.1:~a/" port-b)) '(""))
                      (list 200 '(:content-type "text/event-stream")
                            (list (sse-protocol:encode-sse-event (ev :id "2" :data "from-a")))))))
         (app-b (lambda (env)
                  (push (or (gethash "authorization" (getf env :headers)) :none) hits-b)
                  (list 200 '(:content-type "text/event-stream")
                        (list (sse-protocol:encode-sse-event (ev :id "1" :data "from-b")))))))
    (http-server-protocol:with-server (sa app-a :host "127.0.0.1" :port port-a)
      (http-server-protocol:with-server (sb app-b :host "127.0.0.1" :port port-b)
        (sleep 0.2)
        (let* ((conn (sse-protocol:open-sse (format nil "http://127.0.0.1:~a/" port-a)
                                            :headers '(("authorization" . "Bearer s3cret"))
                                            :reconnect t :default-retry 10 :reconnect-limit 1))
               (evs (unwind-protect (sse-protocol:collect-sse-events conn)
                      (sse-protocol:close-sse conn))))
          (ok (equal '("from-b" "from-a") (mapcar #'sse-protocol:sse-event-data evs)))
          (ok (equal '(:none) hits-b) "the other origin got no Authorization")
          (ok (equal '("Bearer s3cret" "Bearer s3cret") hits-a)
              "the reconnect went back to the first origin"))))))

;;; sse-backend-http#14 and rule public-api-only.

(defun %double-colon-lines (dir)
  (let ((hits '())
        (marker (coerce '(#\: #\:) 'string)))
    (dolist (file (directory (merge-pathnames
                              (make-pathname :name :wild :type "lisp")
                              (asdf:system-relative-pathname "sse-backend-http" dir))))
      (with-open-file (in file)
        (loop for line = (read-line in nil) while line
              for n from 1
              for code = (subseq line 0 (or (position #\; line) (length line)))
              when (search marker code)
                do (push (format nil "~a:~d" (file-namestring file) n) hits))))
    hits))

(deftest sources-use-no-internals
  (ok (plusp (length (directory (merge-pathnames
                                 (make-pathname :name :wild :type "lisp")
                                 (asdf:system-relative-pathname "sse-backend-http" "src/"))))))
  (let ((hits (append (%double-colon-lines "src/") (%double-colon-lines "tests/"))))
    (ok (null hits) (format nil "double-colon references: ~{~a~^, ~}" hits))))

