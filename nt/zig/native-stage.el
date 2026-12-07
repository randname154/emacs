;;; native-stage.el --- build the Windows native Lisp tree -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(defconst emacs-zig--native-initial-load-history (copy-sequence load-history))

(require 'cl-lib)
(require 'seq)
(require 'comp)

;; Match BYTE_COMPILE_FLAGS in lisp/Makefile.in without eagerly loading Org.
;; Declare it special before binding: compiling a dependency may load org-macs.
(defvar org--inhibit-version-check nil)

(defconst emacs-zig--native-stage
  (file-name-as-directory (or (getenv "EMACS_ZIG_STAGE")
                              (error "EMACS_ZIG_STAGE is not set"))))
(defconst emacs-zig--native-lisp
  (expand-file-name "lisp/" emacs-zig--native-stage))
(defconst emacs-zig--eln-root
  (expand-file-name "native-lisp/" emacs-zig--native-stage))

;; src/Makefile.in's extra ELN list, in addition to the active dump's Lisp.
(defconst emacs-zig--native-compiler-files
  '("emacs-lisp/byte-opt.el" "emacs-lisp/bytecomp.el" "emacs-lisp/cconv.el"
    "international/charscript.el" "emacs-lisp/comp.el" "emacs-lisp/comp-cstr.el"
    "emacs-lisp/comp-common.el" "emacs-lisp/comp-run.el" "international/emoji-zwj.el"))

(defun emacs-zig--native-eligible-p (file)
  ;; As in lisp/Makefile.in's compile-eln-aot, require bytecode and honor
  ;; explicit opt-outs in the source. Do not silently ignore compiler errors.
  (and (file-regular-p file)
       (file-regular-p (concat file "c"))
       (with-temp-buffer
         (insert-file-contents file)
         (goto-char (point-min))
         (let ((case-fold-search nil))
           (not (re-search-forward
                 "^;.*[^a-zA-Z]no-\\(?:byte\\|native\\)-compile: *t\\_>" nil t))))))

(defun emacs-zig--native-path (source preloaded)
  (let ((comp-file-preloaded-p preloaded))
    (comp-el-to-eln-filename source emacs-zig--eln-root)))

(defun emacs-zig--native-read-history ()
  (let (files)
    (dolist (entry emacs-zig--native-initial-load-history)
      (when-let* ((loaded (car entry))
                  ((stringp loaded))
                  ((string-match "\\.elc?\\'" loaded))
                  (source (expand-file-name
                           (concat (substring loaded 0 (match-beginning 0)) ".el")
                           emacs-zig--native-lisp))
                  ((file-in-directory-p source emacs-zig--native-lisp))
                  ((emacs-zig--native-eligible-p source)))
        (push source files)))
    (sort (delete-dups files) #'string<)))

(defun emacs-zig--native-worker ()
  (let* ((kind (pop command-line-args-left))
         (file (pop command-line-args-left))
         (native-comp-jit-compilation nil)
         (native-comp-enable-subr-trampolines nil)
         (load-no-native t)
         (load-prefer-newer t)
         (org--inhibit-version-check t)
         (vc-handled-backends nil)
         (comp-running-batch-compilation t)
         (comp-file-preloaded-p (equal kind "preloaded"))
         (native-compile-target-directory emacs-zig--eln-root)
         (expected (emacs-zig--native-path file comp-file-preloaded-p)))
    (unless (and (member kind '("preloaded" "ordinary")) file
                 (file-in-directory-p file emacs-zig--native-lisp))
      (error "Unexpected native compilation input: %S %S" kind file))
    (byte-compile-refresh-preloaded)
    (let ((actual (native-compile file)))
      (unless (and (stringp actual) (file-regular-p expected)
                   (file-equal-p actual expected))
        (error "Native compiler did not produce %s (returned %S)" expected actual)))))

(defun emacs-zig--native-plan (jobs label)
  (unless (native-comp-available-p)
    (error "The selected Windows GCC/libgccjit toolchain is not available at build time"))
  (let ((coding-system-for-write 'utf-8-unix))
    (with-temp-file (expand-file-name "native-plan.txt" emacs-zig--native-stage)
      (dolist (job jobs)
        (insert (cdr job) "\t" (car job) "\n"))))
  (message "%s: planned %d Lisp files" label (length jobs)))

(defun emacs-zig-native-preload ()
  "Compile the actual preliminary dump's preloads and bootstrap compiler Lisp."
  (let* ((preloaded (emacs-zig--native-read-history))
         (jobs (mapcar (lambda (file) (cons file "preloaded")) preloaded)))
    (unless (member (expand-file-name "simple.el" emacs-zig--native-lisp) preloaded)
      (error "Preliminary dump inventory did not include simple.el"))
    (dolist (rel emacs-zig--native-compiler-files)
      (let ((file (expand-file-name rel emacs-zig--native-lisp)))
        (unless (emacs-zig--native-eligible-p file)
          (error "Missing native compiler input: %s" file))
        (unless (member file preloaded) (push (cons file "ordinary") jobs))))
    (emacs-zig--native-plan (nreverse jobs) "Preloaded native Lisp")))

(defun emacs-zig-native-verify-preload ()
  "Check that the second dump really reloaded a native preloaded function."
  (unless (native-comp-function-p (symbol-function 'back-to-indentation))
    (error "Final dump did not load precompiled simple.el"))
  (message "Final dump restored preloaded native Lisp"))

(defun emacs-zig-native-aot ()
  "Compile all eligible Lisp files not already supplied by the preload phase."
  (let (jobs)
    (dolist (file (directory-files-recursively emacs-zig--native-lisp "\\.el\\'"))
      (when (and (emacs-zig--native-eligible-p file)
                 (not (file-exists-p (emacs-zig--native-path file t)))
                 (not (file-exists-p (emacs-zig--native-path file nil))))
        (push (cons file "ordinary") jobs)))
    (emacs-zig--native-plan (nreverse jobs) "AOT native Lisp")))
