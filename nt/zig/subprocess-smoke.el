;;; subprocess-smoke.el --- Verify synchronous Win32 process dispatch -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(with-temp-buffer
  (let ((exe (expand-file-name invocation-name invocation-directory)))
    (message "Calling %s --version" exe)
    (let ((status (call-process exe nil t nil "--version")))
      (princ (list status (buffer-string)))
      (unless (and (equal status 0)
                   (string-match-p "GNU Emacs" (buffer-string)))
        (kill-emacs 2)))))
