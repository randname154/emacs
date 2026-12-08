;;; tracy-smoke.el --- Verify live Tracy instrumentation -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'bytecomp)

(defun tracy-test-return () 'ok)
(defun tracy-test-throw () (throw 'tracy-test-tag 'caught))
(defun tracy-test-error () (error "expected"))
(defun tracy-test-busy-command ()
  (interactive)
  (let ((end (+ (float-time) 0.16)))
    (while (< (float-time) end))))

(defun tracy-test-root ()
  (unless (eq (tracy-test-return) 'ok) (error "normal call"))
  (unless (eq (catch 'tracy-test-tag (tracy-test-throw)) 'caught)
    (error "non-local throw"))
  (condition-case nil (tracy-test-error) (error nil))
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "<f9>") #'tracy-test-busy-command)
    (let ((overriding-local-map map))
      (execute-kbd-macro (kbd "<f9>")))))

(byte-compile 'tracy-test-return)
(byte-compile 'tracy-test-root)

(if (not (equal (getenv "EMACS_TRACY") "1"))
    (progn
      (unless (and (fboundp 'tracy-zone-begin) (fboundp 'tracy-zone-end)
                   (not (tracy-zone-begin "disabled"))
                   (not (tracy-zone-end nil)))
        (error "Tracy must be inert without the opt-in")))
  ;; The batch process is started before the official Tracy capture client.
  (let ((deadline (+ (float-time) 20))
        token)
    (while (and (not (setq token (tracy-zone-begin "connection-ready")))
                (< (float-time) deadline))
      (sleep-for 0.03))
    (unless (and token (tracy-zone-end token))
      (error "tracy-zone-begin never observed a live connection")))
  (let ((outer (tracy-zone-begin "ci-manual"))
        (inner (tracy-zone-begin "ci-manual")))
    (unless (and outer inner (not (eq outer inner))
                 (not (tracy-zone-end -1)))
      (error "nested manual ranges or bad token handling"))
    (unwind-protect
        (tracy-test-root)
      (unless (and (tracy-zone-end inner) (tracy-zone-end outer)
                   (not (tracy-zone-end inner)))
        (error "manual range close failed"))))
  (let ((abandoned
         (catch 'manual-escape
           (let ((token (tracy-zone-begin 'ci-abandoned)))
             (unless token (error "failed to start unwind test"))
             (throw 'manual-escape token)))))
    (when (tracy-zone-end abandoned)
      (error "unwinding failed to close the abandoned range")))
  (unless (tracy-zone-begin 'ci-close-at-exit)
    (error "could not open exit cleanup range"))
  (sleep-for 0.20))
(princ "Tracy live/inert smoke passed\n")
;;; tracy-smoke.el ends here
