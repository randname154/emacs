;;; sdk-smoke.el --- Exercise an external Windows SDK -*- lexical-binding: t -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'gnutls)
(unless (and (gnutls-available-p)
             (equal (gnutls-hash-digest 'SHA256 "abc")
                    (secure-hash 'sha256 "abc" nil nil t)))
  (error "GnuTLS did not load or compute SHA256"))
(require 'dom)
(with-temp-buffer
  (insert "<p>Windows Zig</p>")
  (let ((tree (libxml-parse-html-region (point-min) (point-max))))
    (unless (and (eq (car tree) 'html)
                 (equal (caddar (dom-by-tag tree 'p)) "Windows Zig"))
      (error "libxml2 did not parse the HTML: %S" tree))))
(unless (and (lcms2-available-p)
             (zerop (lcms-cie-de2000 '(50.0 0.0 0.0) '(50.0 0.0 0.0))))
  (error "Little CMS did not load or calculate a color difference"))
(dolist (format '(png jpeg gif tiff webp xpm svg))
  (unless (init-image-library format)
    (error "The %s codec did not load" format)))
(when (member (getenv "EMACS_TEST_SDK_PROFILE") '("gmp" "all"))
  (unless (member "GMP" (split-string system-configuration-features))
    (error "This package was not actually built against the selected GMP")))
(unless (= (* (expt 2 128) (+ 1 (expt 2 128)))
           (+ (expt 2 256) (expt 2 128)))
  (error "GMP bignum arithmetic failed"))

(princ "Windows SDK smoke tests passed\n")
