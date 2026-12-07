;;; jit-smoke.el --- Compile, load and execute native Lisp on Windows -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(setq debug-on-error t native-comp-jit-compilation nil
      native-comp-enable-subr-trampolines nil)
(message "JIT: loading compiler Lisp")
(require 'comp)
(message "JIT: loaded compiler Lisp; libgccjit version %S" (comp-libgccjit-version))
(unless (native-comp-available-p) (error "Native Lisp compilation unavailable"))
(dolist (pass (append comp-passes
                      '(comp--init-ctxt comp--compile-ctxt-to-file0
                        comp--release-ctxt)))
  (let ((name pass))
    (advice-add name :around
                (lambda (original &rest args)
                  (message "JIT: entering %S" name)
                  (prog1 (apply original args)
                    (message "JIT: finished %S" name))))))
(let* ((temporary-file-directory
        (file-name-as-directory (or (getenv "RUNNER_TEMP")
                                    temporary-file-directory)))
       (work (make-temp-file "zig-eln-probe-" t))
       (src (expand-file-name "zig-eln-probe.el" work))
       (eln (expand-file-name "zig-eln-probe.eln" work))
       (native-comp-enable-subr-trampolines nil)
       (comp-running-batch-compilation
        (equal (getenv "EMACS_TEST_JIT_MODE") "in-process")))
  (unwind-protect
      (progn
        (with-temp-file src
          (insert ";; -*- lexical-binding: t -*-\n"
                  "(defun zig-eln-probe (x) (+ (* 2 x) 8))\n"))
        (message "JIT: compiling %s" src)
        (condition-case err
            (native-compile src eln)
          (error
           (message "JIT failed: %S" err)
           (backtrace)
           (signal (car err) (cdr err))))
        (message "JIT: loading %s" eln)
        (unless (file-readable-p eln) (error "libgccjit did not produce an ELN"))
        (load eln nil t t)
        (unless (and (native-comp-function-p (symbol-function 'zig-eln-probe))
                     (= (zig-eln-probe 17) 42))
          (error "Native Lisp did not load and execute"))
        ;; Windows holds a loaded ELN open until exit.
        (princ "Native Lisp smoke test passed\n"))
    (ignore-errors (delete-directory work t))))
