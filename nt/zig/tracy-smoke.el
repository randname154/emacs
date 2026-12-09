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

(defun tracy-test-load-paths ()
  (let* ((dir (make-temp-file "tracy-load-test-" t))
         (load-path (cons dir load-path))
         (source (expand-file-name "tracy-ci-load-source.el" dir))
         (feature (expand-file-name "tracy-ci-require-feature.el" dir)))
    (unwind-protect
        (progn
          (with-temp-file source (insert ";;; -*- lexical-binding: t -*-\nnil\n"))
          (with-temp-file feature
            (insert ";;; -*- lexical-binding: t -*-\n(provide 'tracy-ci-require-feature)\n"))
          (unless (byte-compile-file feature)
            (error "could not create .elc fixture"))
          (load source nil t t)
          (require 'tracy-ci-require-feature)
          ;; These requests are visible without creating another file zone.
          (require 'tracy-ci-require-feature)
          (require 'tracy-ci-require-feature "tracy-ci-unused-argument")
          (when (load "tracy-ci-missing-file" t t)
            (error "missing fixture unexpectedly loaded"))
          ;; Missing suffixes must not open a file.  The first matching
          ;; suffix opens exactly once, with a descriptor stat afterwards.
          (dolist (base '("tracy-openp-detail-fixture" "tracy-openp-summary-fixture"))
            (let ((path (expand-file-name (concat base ".el") dir)))
              (with-temp-file path (insert "nil\n"))
              (with-temp-file (expand-file-name (concat base ".backup.el") dir)
                (insert "nil\n"))
              (unless (equal path (locate-file-internal
                                   base (list dir)
                                   '(".miss1" ".miss2" ".miss3" ".miss4" ".el" ".backup.el")
                                   nil))
                (error "openp did not preserve suffix precedence: %s" path)))))
      (delete-directory dir t))))

(byte-compile 'tracy-test-return)
(byte-compile 'tracy-test-root)

(defun tracy-test-run ()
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
    ;; Give the primary frame set idle frames before the deliberate stall.
    (sleep-for 0.08)
    (unless (eq (funcall (lambda () (tracy-test-return))) 'ok)
      (error "anonymous wrapper changed behavior"))
    (tracy-test-load-paths)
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
    (sleep-for 1.20))
  (princ "Tracy live/inert smoke passed\n"))
;;; tracy-smoke.el ends here
