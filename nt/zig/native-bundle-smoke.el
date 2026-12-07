;;; native-bundle-smoke.el --- Verify relocated distributed .eln files -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Test with no GCC in PATH; native execution, unlike JIT compilation,
;; must work in a freshly extracted editor ZIP.
(setq native-comp-jit-compilation nil
      native-comp-enable-subr-trampolines nil)
(unless (and (featurep 'native-compile)
             (native-comp-function-p (symbol-function 'back-to-indentation)))
  (error "The relocated dump did not restore native simple.el"))
(with-temp-buffer
  (insert "  native")
  (back-to-indentation)
  (unless (eq (char-after) ?n) (error "Native simple.el function returned the wrong result")))
(let* ((root (expand-file-name "../native-lisp/" invocation-directory))
       (version-dir (expand-file-name comp-native-version-dir root))
       (simple (expand-file-name "simple.el" lisp-directory))
       (preloaded (expand-file-name
                   (comp-el-to-eln-rel-filename simple)
                   (expand-file-name "preloaded/" version-dir))))
  (unless (file-readable-p preloaded)
    (error "Relocated source hash did not locate the packaged preloaded file: %s" preloaded))
  (unless (member (getenv "EMACS_ZIG_TEST_NATIVE_MODE") '("preload" "aot"))
    (error "Set EMACS_ZIG_TEST_NATIVE_MODE to preload or aot"))
  (let* ((aot (equal (getenv "EMACS_ZIG_TEST_NATIVE_MODE") "aot"))
         (project (expand-file-name "progmodes/project.el" lisp-directory))
         (project-eln (expand-file-name (comp-el-to-eln-rel-filename project) version-dir))
         (count (length (directory-files-recursively version-dir "\\.eln\\'"))))
    (unless (eq (file-readable-p project-eln) aot)
      (error "Unexpected project.el native cache for %s: %s" aot project-eln))
    (require 'project)
    (unless (eq (native-comp-function-p (symbol-function 'project-current)) aot)
      (error "Normal require did not select the expected project.el representation"))
    (when (and aot (< count 1000))
      (error "Only %d bundled .eln files; expected the full AOT tree" count))
    (princ (format "Relocated %s native Lisp verified (%d .eln files)\n"
                   (getenv "EMACS_ZIG_TEST_NATIVE_MODE") count))))
