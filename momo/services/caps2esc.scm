;;; caps2esc — CapsLock as Escape on tap, Control on hold, system-wide.
;;;
;;; A Guix System service replicating caps2esc using interception-tools'
;;; `udevmon' plus the `dual-function-keys' plugin (both by the original
;;; caps2esc author).  udevmon watches evdev keyboards and pipes their events
;;; through:  intercept -> dual-function-keys -> uinput
;;;
;;; Wire it into an operating-system config with:
;;;   (use-modules ... (momo services caps2esc))
;;;   (services (append (list ... (service caps2esc-service-type)) ...))
;;;
;;; Override the defaults if desired, e.g. to remap a different key:
;;;   (service caps2esc-service-type
;;;            (caps2esc-configuration (key "KEY_ENTER") (hold "KEY_RIGHTCTRL")))
;;;

(define-module (momo services caps2esc)
  #:use-module (gnu services)
  #:use-module (gnu services shepherd)
  #:use-module (gnu services linux)
  #:use-module (gnu packages linux)
  #:use-module (gnu packages bash)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:export (caps2esc-configuration
            caps2esc-configuration?
            caps2esc-service-type))

(define-record-type* <caps2esc-configuration>
  caps2esc-configuration make-caps2esc-configuration
  caps2esc-configuration?
  (interception-tools caps2esc-configuration-interception-tools  ;file-like
                      (default interception-tools))
  (dual-function-keys caps2esc-configuration-dual-function-keys  ;file-like
                      (default interception-dual-function-keys))
  (key  caps2esc-configuration-key  (default "KEY_CAPSLOCK"))    ;the key to remap
  (tap  caps2esc-configuration-tap  (default "KEY_ESC"))         ;output when tapped
  (hold caps2esc-configuration-hold (default "KEY_LEFTCTRL")))   ;output when held

(define (caps2esc-dfk-config config)
  "The dual-function-keys mapping file for CONFIG."
  (plain-file "dual-function-keys.yaml"
              (string-append
               "MAPPINGS:\n"
               "  - KEY: "   (caps2esc-configuration-key config)  "\n"
               "    TAP: "   (caps2esc-configuration-tap config)  "\n"
               "    HOLD: "  (caps2esc-configuration-hold config) "\n")))

(define (caps2esc-udevmon-config config)
  "The udevmon job file for CONFIG.  Absolute store paths are baked into the
JOB so udevmon's child shell needs no PATH set up."
  (let ((tools (caps2esc-configuration-interception-tools config))
        (dfk   (caps2esc-configuration-dual-function-keys config)))
    (mixed-text-file
     "udevmon.yaml"
     ;; udevmon execs each JOB via execvpe() with an EMPTY environment (no PATH),
     ;; so the shell must be named by ABSOLUTE path or it fails with ENOENT.
     ;; SHELL lives in a leading settings document, separated from the job
     ;; sequence by "---".
     "SHELL: [" (file-append bash "/bin/sh") ", -c]\n"
     "---\n"
     "- JOB: \"" tools "/bin/intercept -g $DEVNODE | "
                 dfk "/bin/dual-function-keys -c "
                 (caps2esc-dfk-config config) " | "
                 tools "/bin/uinput -d $DEVNODE\"\n"
     "  DEVICE:\n"
     "    EVENTS:\n"
     ;; Match every keyboard exposing the remapped key (built-in + USB).
     "      EV_KEY: [" (caps2esc-configuration-key config) "]\n")))

(define (caps2esc-shepherd-service config)
  (list (shepherd-service
         (documentation "CapsLock: Escape on tap, Control on hold (udevmon).")
         (provision '(caps2esc udevmon))
         (requirement '(udev user-processes))
         (start #~(make-forkexec-constructor
                   (list #$(file-append
                            (caps2esc-configuration-interception-tools config)
                            "/bin/udevmon")
                         "-c" #$(caps2esc-udevmon-config config))
                   #:log-file "/var/log/caps2esc.log"))
         (stop #~(make-kill-destructor)))))

(define caps2esc-service-type
  (service-type
   (name 'caps2esc)
   (description
    "Run interception-tools' @command{udevmon} so that CapsLock acts as
Escape when tapped and Control when held (a system-wide caps2esc replacement
built on the @code{dual-function-keys} plugin).")
   (extensions
    (list (service-extension shepherd-root-service-type
                             caps2esc-shepherd-service)
          ;; dual-function-keys emits its synthetic events through uinput.
          (service-extension kernel-module-loader-service-type
                             (const '("uinput")))))
   (default-value (caps2esc-configuration))))
