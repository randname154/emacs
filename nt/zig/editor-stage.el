;;; editor-stage.el --- native Windows build-time Lisp generation -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Based on GNU Emacs build recipes and generators.
;; Copyright (C) 1994-2025 Free Software Foundation, Inc.
(defvar org--inhibit-version-check nil)

(defun emacs-zig--subdirectories (root)
  (cons (directory-file-name root)
        (sort (seq-filter #'file-directory-p
                          (directory-files-recursively root "." t))
              #'string<)))

(defun emacs-zig--bootstrap-load-path (lisp directories)
  ;; CEDET's nested directories have their own qualified library names.
  ;; E.g. cedet/srecode/map.el must not shadow emacs-lisp/map.el.
  (append (seq-remove
           (lambda (path)
             (let ((rel (file-relative-name path lisp)))
               (or (string-prefix-p "cedet/" rel)
                   (string-prefix-p "leim/" rel)
                   (member rel '("term" "obsolete")))))
           directories)
          ;; As in subdirs.el, obsolete libraries remain available last.
          (list (expand-file-name "obsolete" lisp))
          load-path))

(defun emacs-zig--subdirs-files (lisp directories)
  ;; Match build-aux/update-subdirs: CEDET supplies its own startup
  ;; setup; obsolete libraries are searched last.
  (dolist (dir directories)
    (let ((rel (file-relative-name dir lisp)))
      (unless (string-match-p "\\`\\(?:cedet\\|leim\\)\\(?:/\\|\\'\\)" rel)
        (let (normal obsolete)
          (dolist (child (directory-files dir t "^[^.=]"))
            (when (file-directory-p child)
              (let ((name (file-name-nondirectory child)))
                (cond ((equal name "obsolete") (setq obsolete (list name)))
                      ((not (member name '("term" "RCS" "CVS" "Old")))
                       (push name normal))))))
          (when (or normal obsolete)
            (with-temp-file (expand-file-name "subdirs.el" dir)
              (insert ";;; Generated -*- lexical-binding: t -*-\n"
                      (format "(normal-top-level-add-to-load-path '%S)\n"
                              (append normal obsolete))
                      ";; Local Variables:\n;; no-byte-compile: t\n"
                      ";; no-update-autoloads: t\n;; End:\n"))))))))

(defun emacs-zig--compile (file)
  (message "Byte-compiling %s" (file-relative-name file lisp-directory))
  (unless (and (byte-compile-file file)
               (file-exists-p (byte-compile-dest-file file)))
    (error "Failed to byte-compile %s" file)))

(defun emacs-zig--unicode (root stage lisp)
  (let* ((unidata (file-name-as-directory (expand-file-name "admin/unidata" root)))
         (intern (file-name-as-directory (expand-file-name "international" lisp)))
         (intermediate (expand-file-name "src/unidata.txt" stage))
         (data-directory (file-name-as-directory (expand-file-name "etc" root)))
         (coding-system-for-write 'utf-8-unix))
    (with-temp-file intermediate
      (insert-file-contents (expand-file-name "UnicodeData.txt" unidata))
      (goto-char (point-min))
      (while (re-search-forward "^\\([^;\n]+\\);\\(.*\\)$" nil t)
        (replace-match
         (save-match-data
           (concat "(#x" (match-string 1) " "
                   (mapconcat #'prin1-to-string
                              (split-string (match-string 2) ";" nil) " ")
                   ")"))
         t t)))
    (load (expand-file-name "unidata-gen.el" unidata) nil nil t)
    (let ((default-directory unidata))
      (dolist (entry unidata-file-alist)
        (unidata-gen-file (expand-file-name (car entry) intern) unidata intermediate))
      ;; In a bootstrap dump these properties are absent, not merely
      ;; unloaded.  Install the concrete tables first.  Registering the
      ;; lazy tables first can recurse on Windows: opening a Lisp file
      ;; folds its name, which can itself request the special case table.
      (let ((coding-system-for-read 'utf-8-unix))
        (load (expand-file-name "uni-special-lowercase.el" intern) nil t t)
        (dolist (entry unidata-file-alist)
          (unless (equal (car entry) "uni-special-lowercase.el")
            (load (expand-file-name (car entry) intern) nil t t)))
        (let ((properties (expand-file-name "charprop.el" intern)))
          (unidata-gen-charprop properties)
          (load properties nil t t)))
      ;; characters.el could not initialize this cache in the first
      ;; dump.  The regexp engine uses it directly for POSIX classes.
      (setq unicode-category-table (unicode-property-table-internal 'general-category)
            ucs-names nil)
      (unless (and (char-table-p unicode-category-table)
                   (string-match-p "[[:alpha:]]" "A")
                   (eq (char-from-name "LEFT-TO-RIGHT OVERRIDE") #x202d))
        (error "Bootstrap could not read its generated Unicode names"))
      (unidata-gen-scripts (expand-file-name "uni-scripts.el" intern))
      (unidata-gen-confusable (expand-file-name "uni-confusable.el" intern))
      (unidata-gen-idna-mapping (expand-file-name "idna-mapping.el" intern)))
    (require 'emoji)
    (emoji--generate-file (expand-file-name "emoji-labels.el" intern))))

(defun emacs-zig--leim (root lisp)
  (let* ((src (file-name-as-directory (expand-file-name "leim" root)))
         (dest (file-name-as-directory (expand-file-name "leim" lisp)))
         (quail (expand-file-name "quail" dest))
         (ja (expand-file-name "ja-dic" dest))
         (tit (expand-file-name "CXTERM-DIC" src))
         (misc (expand-file-name "MISC-DIC" src)))
    (make-directory quail t)
    (make-directory ja t)
    (load "titdic-cnv")
    (dolist (file (directory-files tit t "\\.tit\\'"))
      (tit-dic-convert file quail))
    (dolist (name '("CTLau.html" "CTLau-b5.html" "pinyin.map" "ziranma.cin"
                    "cangjie-table.b5" "cangjie-table.cns"))
      (tit-miscdic-convert (expand-file-name name misc) quail))
    ;; This upstream batch entry point ends with (kill-emacs 0).
    (let ((command-line-args-left
           (list (expand-file-name "pinyin.map" misc)
                 (expand-file-name "language/pinyin.el" lisp))))
      (cl-letf (((symbol-function 'kill-emacs)
                 (lambda (status)
                   (unless (eq status 0)
                     (error "Pinyin conversion exited with status %S" status)))))
        (tit-pinyin-convert)))
    (require 'quail)
    (quail-update-leim-list-file dest)
    (let ((coding-system-for-write 'utf-8-unix))
      (with-temp-buffer
        (insert-file-contents (expand-file-name "leim-ext.el" src))
        (keep-lines "^\\(?:[^;]\\|;+inc \\)")
        (goto-char (point-min))
        (while (re-search-forward "^\\(;+\\)inc " nil t)
          (replace-match "\\1 "))
        (write-region (point-min) (point-max) (expand-file-name "leim-list.el" dest) t 'silent)))
    (require 'ja-dic-cnv)
    (skkdic-convert (expand-file-name "SKK-DIC/SKK-JISYO.L" src) ja
                    (not (equal (getenv "EMACS_ZIG_SMALL_JA_DIC") "yes")))))

(defun emacs-zig--grammars (root lisp)
  ;; These generators run before master has generated its CL autoloads.
  (require 'cl-extra)
  (require 'semantic/bovine/grammar)
  (require 'semantic/wisent/grammar)
  (require 'semantic/db-file)
  (dolist (rule '(("c.by" "bovine/c-by.el")
                  ("make.by" "bovine/make-by.el")
                  ("scheme.by" "bovine/scm-by.el")
                  ("grammar.wy" "grammar-wy.el")
                  ("java-tags.wy" "wisent/javat-wy.el")
                  ("js.wy" "wisent/js-wy.el")
                  ("python.wy" "wisent/python-wy.el")
                  ("srecode-template.wy" "../srecode/srt-wy.el")))
    (let* ((output (expand-file-name (concat "cedet/semantic/" (cadr rule)) lisp))
           (command-line-args-left
            (list "-o" output
                  (expand-file-name (concat "admin/grammars/" (car rule)) root))))
      (if (string-suffix-p ".by" (car rule))
          (bovine-batch-make-parser)
        (wisent-batch-make-parser))
      ;; The upstream helpers report parser errors but don't re-signal them.
      (unless (file-readable-p output)
        (error "Grammar %s did not produce %s" (car rule) output)))))

(defun emacs-zig-build-lisp ()
  "Generate runtime Lisp and byte code in the isolated Zig staging tree."
  (require 'seq "emacs-lisp/seq")
  (let* ((root (file-name-as-directory (expand-file-name (getenv "EMACS_ZIG_SOURCE"))))
         (stage (file-name-as-directory (expand-file-name (getenv "EMACS_ZIG_STAGE"))))
         (lisp-directory (file-name-as-directory (expand-file-name "lisp" stage)))
         (dirs (emacs-zig--subdirectories lisp-directory))
         (load-path (emacs-zig--bootstrap-load-path lisp-directory dirs))
         (load-prefer-newer t)
         (org--inhibit-version-check t)
         (default-directory lisp-directory)
         (coding-system-for-write 'utf-8-unix))
    (setq backup-inhibited t
          make-backup-files nil
          debug-on-error t
          max-lisp-eval-depth 10000)
    (let ((debug-on-error nil)
          (load-prefer-newer nil))
      (require 'bytecomp))
    (require 'cl-lib)
    (dolist (name '("macroexp" "cconv" "byte-opt" "bytecomp" "loaddefs-gen" "radix-tree"))
      (emacs-zig--compile (expand-file-name (concat "emacs-lisp/" name ".el") lisp-directory)))
    (message "Generating Unicode data")
    (emacs-zig--unicode root stage lisp-directory)
    (message "Generating input methods and Semantic parsers")
    (emacs-zig--leim root lisp-directory)
    (emacs-zig--grammars root lisp-directory)
    (setq dirs (emacs-zig--subdirectories lisp-directory))
    (emacs-zig--subdirs-files lisp-directory dirs)
    (let ((autoload-dirs
           (seq-remove (lambda (p) (member (file-relative-name p lisp-directory)
                                          '("obsolete" "term")))
                       dirs)))
      (require 'loaddefs-gen)
      (let ((command-line-args-left autoload-dirs))
        (loaddefs-generate--emacs-batch))
      (load (expand-file-name "loaddefs.el" lisp-directory) nil nil t))
    (dolist (file '("emacs-lisp/eieio.el" "emacs-lisp/eieio-base.el"
                    "cedet/semantic/db.el" "emacs-lisp/cconv.el"
                    "international/ja-dic-cnv.el" "org/ox.el" "org/ox-texinfo.el"
                    "org/org-macro.el" "org/org-element.el" "org/oc.el" "org/ol.el"
                    "emacs-lisp/cl-lib.el" "loaddefs.el"))
      (emacs-zig--compile (expand-file-name file lisp-directory)))
    (message "Byte-compiling the standard Lisp tree")
    (dolist (dir dirs)
      (dolist (file (directory-files dir t "^[^.].*\\.el\\'"))
        (unless (file-exists-p (byte-compile-dest-file file))
          (unless (with-temp-buffer
                    (insert-file-contents file)
                    (goto-char (point-min))
                    (re-search-forward "^;.*[^[:alpha:]]no-byte-compile: *t" nil t))
            (emacs-zig--compile file))))))
  (message "Finished native Lisp generation and byte compilation."))

(defun emacs-zig-build-metadata ()
  "Generate Custom and Finder data in a fresh bootstrap process."
  ;; cus-dep evaluates declarations and registers their setters without
  ;; initializing the libraries.  Keep that state out of the byte compiler.
  (require 'seq "emacs-lisp/seq")
  (let* ((stage (file-name-as-directory (expand-file-name (getenv "EMACS_ZIG_STAGE"))))
         (lisp-directory (file-name-as-directory (expand-file-name "lisp" stage)))
         (default-directory lisp-directory)
         (coding-system-for-write 'utf-8-unix)
         (dirs (emacs-zig--subdirectories lisp-directory))
         (scan-dirs (seq-remove
                     (lambda (path) (member (file-relative-name path lisp-directory)
                                            '("obsolete" "term")))
                     dirs))
         (load-path (emacs-zig--bootstrap-load-path lisp-directory dirs))
         (debug-on-error t)
         (max-lisp-eval-depth 10000))
    ;; The bootstrap dump predates the generated autoload files.  cl-lib
    ;; can already be provided, so requiring it again would not load its
    ;; new autoloads (including cl-find-class, needed by Finder via EIEIO).
    (load (expand-file-name "loaddefs.el" lisp-directory) nil nil t)
    (load (expand-file-name "emacs-lisp/cl-loaddefs.el" lisp-directory) nil nil t)
    (require 'finder)
    (let ((generated-finder-keywords-file (expand-file-name "finder-inf.el" lisp-directory))
          (finder-dirs (seq-remove
                        (lambda (path) (string-prefix-p "leim" (file-relative-name path lisp-directory)))
                        scan-dirs)))
      (apply #'finder-compile-keywords finder-dirs))
    (require 'cus-dep)
    (let ((generated-custom-dependencies-file (expand-file-name "cus-load.el" lisp-directory))
          (command-line-args-left scan-dirs))
      (custom-make-dependencies))))

;;; editor-stage.el ends here
