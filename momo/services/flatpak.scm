;;; flatpak.scm — declarative user flatpaks as a Guix Home service.
;;;
;;; Flatpak installs live outside the store, so this cannot be a real Guix
;;; build system; instead the service *reconciles* the flatpak user
;;; installation against the declared remotes/apps at home activation:
;;;
;;;   * missing remotes are added (--if-not-exists);
;;;   * apps with a pinned `commit' are converged to EXACTLY that OSTree
;;;     commit (install --commit / update --commit, which also downgrades);
;;;     once at the pin, no network access happens on reconfigure.  Discover
;;;     commits with:  flatpak remote-info flathub <app-id>  (latest)
;;;                    flatpak info --user -c <app-id>       (deployed)
;;;   * apps WITHOUT a pin are installed if missing and otherwise updated to
;;;     the remote's latest on every activation ("just pull latest");
;;;   * with prune? #t, user apps absent from the declaration are uninstalled
;;;     (runtimes are left to `flatpak uninstall --unused');
;;;   * install failures WARN instead of aborting activation, so an offline
;;;     reconfigure still succeeds — the next online reconfigure converges.
;;;
;;; The flatpak package itself is added to the Home profile via a
;;; home-profile-service-type extension.

(define-module (momo services flatpak)
  #:use-module (gnu home services)
  #:use-module (gnu packages)
  #:use-module (gnu services)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:use-module (srfi srfi-1)
  #:export (flatpak-remote
            flatpak-remote?
            flatpak-remote-name
            flatpak-remote-url
            flatpak-app
            flatpak-app?
            flatpak-app-id
            flatpak-app-remote
            flatpak-app-branch
            flatpak-app-commit
            home-flatpak-configuration
            home-flatpak-configuration?
            home-flatpak-service-type
            %flathub-remote))

(define-record-type* <flatpak-remote>
  flatpak-remote make-flatpak-remote
  flatpak-remote?
  (name flatpak-remote-name)                     ;string, e.g. "flathub"
  (url  flatpak-remote-url))                     ;string, .flatpakrepo URL

(define %flathub-remote
  (flatpak-remote
   (name "flathub")
   (url "https://flathub.org/repo/flathub.flatpakrepo")))

(define-record-type* <flatpak-app>
  flatpak-app make-flatpak-app
  flatpak-app?
  (id     flatpak-app-id)                        ;string, application ID
  (remote flatpak-app-remote (default "flathub"))
  (branch flatpak-app-branch (default #f))       ;string or #f (remote default)
  (commit flatpak-app-commit (default #f)))      ;OSTree commit or #f (latest)

(define-record-type* <home-flatpak-configuration>
  home-flatpak-configuration make-home-flatpak-configuration
  home-flatpak-configuration?
  (flatpak home-flatpak-configuration-flatpak
           (default (specification->package "flatpak")))
  (remotes home-flatpak-configuration-remotes
           (default (list %flathub-remote)))
  (apps    home-flatpak-configuration-apps
           (default '()))
  ;; When #t, uninstall user apps that are not declared above.
  (prune?  home-flatpak-configuration-prune?
           (default #f)))

(define (home-flatpak-profile config)
  (list (home-flatpak-configuration-flatpak config)))

(define (home-flatpak-activation config)
  (let ((fp (file-append (home-flatpak-configuration-flatpak config)
                         "/bin/flatpak"))
        (remotes (map (lambda (r)
                        (list (flatpak-remote-name r) (flatpak-remote-url r)))
                      (home-flatpak-configuration-remotes config)))
        (apps (map (lambda (a)
                     (list (flatpak-app-id a)
                           (flatpak-app-remote a)
                           (flatpak-app-branch a)
                           (flatpak-app-commit a)))
                   (home-flatpak-configuration-apps config)))
        (prune? (home-flatpak-configuration-prune? config)))
    #~(begin
        (use-modules (ice-9 popen) (ice-9 rdelim) (srfi srfi-1))
        (define (run-lines . cmd)
          ;; stdout lines of CMD, or '() if it cannot run (e.g. no flatpak
          ;; user installation yet).
          (catch #t
            (lambda ()
              (let ((port (apply open-pipe* OPEN_READ cmd)))
                (let loop ((acc '()))
                  (let ((line (read-line port)))
                    (if (eof-object? line)
                        (begin (close-pipe port) (reverse acc))
                        (loop (cons line acc)))))))
            (lambda _ '())))
        (define (try . cmd)
          (unless (zero? (apply system* cmd))
            (format (current-error-port)
                    "flatpak service: WARNING: command failed: ~a~%"
                    (string-join cmd " "))))
        (let ((installed (run-lines #$fp "list" "--user" "--app"
                                    "--columns=application"))
              (present-remotes (run-lines #$fp "remotes" "--user"
                                          "--columns=name")))
          (for-each (lambda (r)
                      (unless (member (car r) present-remotes)
                        (try #$fp "remote-add" "--user" "--if-not-exists"
                             (car r) (cadr r))))
                    '#$remotes)
          (for-each
           (lambda (a)
             (let* ((id (car a)) (remote (cadr a)) (branch (caddr a))
                    (commit (cadddr a))
                    (ref (if branch (string-append id "//" branch) id)))
               (cond
                ((not (member id installed))
                 (apply try #$fp "install" "--user" "--noninteractive"
                        (append (if commit
                                    (list (string-append "--commit=" commit))
                                    '())
                                (list remote ref))))
                (commit
                 ;; Pinned and installed: converge to the exact commit
                 ;; (update --commit also downgrades).  No-op offline check.
                 (let ((deployed (run-lines #$fp "info" "--user" "-c" id)))
                   (unless (equal? deployed (list commit))
                     (try #$fp "update" "--user" "--noninteractive"
                          (string-append "--commit=" commit) id))))
                (else
                 ;; Unpinned and installed: pull the remote's latest.
                 (try #$fp "update" "--user" "--noninteractive" id)))))
           '#$apps)
          (when #$prune?
            (let ((declared (map car '#$apps)))
              (for-each (lambda (id)
                          (unless (member id declared)
                            (try #$fp "uninstall" "--user" "--noninteractive"
                                 id)))
                        installed)))))))

(define home-flatpak-service-type
  (service-type
   (name 'home-flatpak)
   (extensions
    (list (service-extension home-profile-service-type
                             home-flatpak-profile)
          (service-extension home-activation-service-type
                             home-flatpak-activation)))
   (default-value (home-flatpak-configuration))
   (description
    "Declaratively manage user flatpak remotes and applications: at home
activation, add missing remotes, converge commit-pinned apps to exactly the
declared OSTree commit (no network once converged), update unpinned apps to
the remote's latest, and optionally prune apps no longer declared.")))
