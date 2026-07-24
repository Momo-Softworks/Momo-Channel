;;; media-collection.scm — media-collection.el with yt-dlp baked in.

(define-module (momo packages media-collection)
  #:use-module (guix packages)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module (guix build-system emacs)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (gnu packages video)           ;yt-dlp
  #:export (emacs-media-collection))

(define emacs-media-collection
  (let ((commit "87b6c60bd7c7da556b294687ee82d489789e9d69")
        (revision "0"))
    (package
      (name "emacs-media-collection")
      (version (git-version "0.1.0" revision commit))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://github.com/chubbymomo/media-collection.el")
               (commit commit)))
         (file-name (git-file-name name version))
         (sha256
          (base32 "12rbilgsjq5ridga5zy24pbwyq9nzqxnb3x3x9vgblcm5afbjmas"))))
      (build-system emacs-build-system)
      (arguments
       (list
        #:phases
        #~(modify-phases %standard-phases
            ;; Refer to yt-dlp by absolute store path so the package works
            ;; with nothing on PATH.  It stays a defcustom, so a user can
            ;; still point it elsewhere.
            (add-after 'unpack 'embed-tool-paths
              (lambda* (#:key inputs #:allow-other-keys)
                (substitute* "media-collection.el"
                  (("\\(defcustom media-collection-program \"yt-dlp\"")
                   (string-append
                    "(defcustom media-collection-program \""
                    (search-input-file inputs "/bin/yt-dlp") "\""))))))))
      (inputs (list yt-dlp))
      (home-page "https://github.com/chubbymomo/media-collection.el")
      (synopsis "Save media to a local collection with yt-dlp")
      (description "media-collection.el saves media (Instagram, YouTube,
anything yt-dlp understands) into a local collection, asynchronously, while
browsing.  Under EXWM it can grab the page URL from the browser window
itself; elsewhere it prompts with a clipboard URL as default.  Files are
organized per site, and browser cookies are auto-detected from the default
LibreWolf/Firefox profile for login-gated sites.")
      (license license:gpl3+))))
