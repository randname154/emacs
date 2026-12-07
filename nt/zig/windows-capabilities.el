;;; windows-capabilities.el --- comparable Windows build capabilities -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'subr-x)
(require 'image)
(require 'treesit)

(defun emacs-zig-capability (name predicate)
  (princ (format "%s=%s\n" name
                 (if (condition-case nil (funcall predicate) (error nil))
                     "yes" "no"))))

(unless (eq system-type 'windows-nt)
  (error "This probe requires native Windows Emacs"))
(princ (format "version=%s\nfeatures=%s\n" emacs-version
               (string-join (sort (split-string system-configuration-features)
                                  #'string<)
                            " ")))
(dolist (entry '((gnutls . gnutls-available-p)
                 (libxml2 . libxml-available-p)
                 (lcms2 . lcms2-available-p)
                 (sqlite . sqlite-available-p)
                 (treesit . treesit-available-p)
                 (zlib . zlib-available-p)
                 (native-lisp . native-comp-available-p)
                 (directwrite . w32-dwrite-available)))
  (emacs-zig-capability (car entry) (cdr entry)))
(emacs-zig-capability 'sqlite-extension-api (lambda () (fboundp 'sqlite-load-extension)))
(emacs-zig-capability 'modules (lambda () (equal module-file-suffix ".dll")))
(emacs-zig-capability 'threads (lambda () (eq (thread-join (make-thread (lambda () 'ok))) 'ok)))
(emacs-zig-capability 'ime-api (lambda () (and (fboundp 'w32-get-ime-open-status)
                                              (fboundp 'w32-set-ime-open-status))))
(emacs-zig-capability 'file-watch
 (lambda ()
   (require 'filenotify)
   (let* ((directory (make-temp-file "emacs-file-watch-" t))
          (watch nil))
     (unwind-protect
         (progn
           (setq watch (file-notify-add-watch directory '(change) #'ignore))
           (file-notify-valid-p watch))
       (when watch (file-notify-rm-watch watch))
       (delete-directory directory)))))
(emacs-zig-capability 'file-acl
 (lambda ()
   (let ((file (make-temp-file "emacs-file-acl-")))
     (unwind-protect
         (let ((acl (file-acl file)))
           (and (stringp acl) (not (string-empty-p acl))
                (set-file-acl file acl)
                (equal (file-acl file) acl)))
       (delete-file file)))))
;; Do not let GDI+ mask a missing optional image DLL.
(let ((w32-use-native-image-API nil))
  (dolist (type '(gif jpeg png svg tiff webp xpm))
    (emacs-zig-capability (format "image-%s" type)
                          (lambda () (image-type-available-p type)))))
