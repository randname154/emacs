;;; tracy-smoke.el --- Exercise Lisp tracing unwind paths -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(defun tracy-test-ok () 'ok)
(defun tracy-test-throw () (throw 'tracy-test-tag 'caught))
(defun tracy-test-error () (error "expected"))
(defun tracy-test-after () 'after)
(defun tracy-test-root ()
  (unless (eq (tracy-test-ok) 'ok) (error "normal call"))
  (unless (eq (catch 'tracy-test-tag (tracy-test-throw)) 'caught)
    (error "non-local throw"))
  (condition-case nil (tracy-test-error) (error nil))
  (unless (eq (tracy-test-after) 'after) (error "call after unwind")))
(defun tracy-test-busy-command ()
  (interactive)
  (let ((end (+ (float-time) 0.15)))
    (while (< (float-time) end)
      ;; Give the OS a chance to schedule the independent heartbeat.
      ;; Do not call sit-for/sleep-for: that would suspend the busy clock.
      (ignore))))
(when (equal (getenv "EMACS_TRACY_TEST_BUSY") "1")
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "<f9>") #'tracy-test-busy-command)
    (let ((overriding-local-map map))
      (execute-kbd-macro (kbd "<f9>"))))
  (princ "Busy command returned\n"))

;; Check only fresh events, after the stress command can wrap the ring.
(require 'bytecomp)
(tracy-test-root)
;; Exercise both byte-code call return paths: closure-to-closure and subr.
(defun tracy-test-bytecode-leaf () 'bytecode-ok)
(defun tracy-test-bytecode ()
  (cons (tracy-test-bytecode-leaf) (emacs-pid)))
(byte-compile 'tracy-test-bytecode-leaf)
(byte-compile 'tracy-test-bytecode)
(unless (eq (car (tracy-test-bytecode)) 'bytecode-ok)
  (error "byte-code call"))
(princ "Lisp tracing smoke test completed\n")
