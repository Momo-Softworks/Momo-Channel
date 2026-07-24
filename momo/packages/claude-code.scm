;;; claude-code.scm — Anthropic's Claude Code CLI as a Guix package.
;;;
;;; Claude Code 2.x ships as a single self-contained ELF executable (a Bun
;;; single-executable bundle, ~233 MB) dynamically linked against *only* glibc
;;; and using the FHS loader /lib64/ld-linux-x86-64.so.2, which does not exist
;;; on Guix System by default.
;;;
;;; Why NOT wrap it with an explicit loader call
;;; (exec ld-linux --library-path … <claude>):
;;;   That starts fine, but the kernel's running executable then *is* the
;;;   loader, so Bun reports process.execPath = …/ld-linux-x86-64.so.2 and
;;;   Claude Code exports that as CLAUDE_CODE_EXECPATH.  Every feature that
;;;   re-invokes "itself" (the bundled ripgrep/ugrep `grep` shell shim,
;;;   sub-process spawns, …) then runs `ld-linux <toolflags>` and dies with
;;;   "error while loading shared libraries".  This was the original bug.
;;;
;;; Why NOT patchelf --set-interpreter:
;;;   Rewriting the interpreter to a long /gnu/store/… path shifts the file and
;;;   invalidates the offset Bun uses to find its appended JS payload -> the
;;;   patched binary segfaults on startup (verified: exit 139).
;;;
;;; What we DO (verified 2026-06):
;;;   * Leave the ELF interpreter as /lib64/ld-linux-x86-64.so.2 UNCHANGED, and
;;;     have the SYSTEM config provide that path via `extra-special-file'
;;;     pointing at Guix's glibc loader (see REQUIRES below).  The binary is then
;;;     directly executable, so process.execPath is the real binary and Claude
;;;     Code's self-re-exec features work.
;;;   * patchelf --set-rpath <glibc>/lib (interpreter untouched) so the loader
;;;     resolves glibc from the binary's own RUNPATH — no LD_LIBRARY_PATH, hence
;;;     no library-path pollution of the many subprocesses Claude spawns.
;;;     --set-rpath alone does NOT shift the payload and was verified to run.
;;;   * Route searching to a Guix `ripgrep' on PATH (USE_BUILTIN_RIPGREP=0) so
;;;     grep/ripgrep never re-spawn the 233 MB binary for every search.
;;;
;;; REQUIRES a companion service in the consumer's operating-system config:
;;;   (extra-special-file "/lib64/ld-linux-x86-64.so.2"
;;;                       (file-append glibc "/lib/ld-linux-x86-64.so.2"))
;;; Without it the binary cannot start (no interpreter at that path).
;;;
;;; Distribution layout (verified 2026-06):
;;;   base    = https://downloads.claude.ai/claude-code-releases
;;;   latest  = <base>/latest                 (plain-text version string)
;;;   manifest= <base>/<version>/manifest.json (sha256 checksums per platform)
;;;   binary  = <base>/<version>/<platform>/claude   (platform = linux-x64, …)
;;;
;;; To bump: change `version', then read the new linux-x64 checksum from
;;;   <base>/<version>/manifest.json  and convert with `guix hash'.
;;;
;;; Usage (with the momo channel pulled, or a checkout on the load path):
;;;   guix build   claude-code
;;;   guix shell   claude-code -- claude --version
;;;   guix install claude-code               ;; or add to a manifest/home config

(define-module (momo packages claude-code)
  #:use-module (guix packages)
  #:use-module (guix download)
  #:use-module (guix gexp)
  #:use-module (guix build-system trivial)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (gnu packages base)            ; glibc
  #:use-module (gnu packages bash)            ; bash-minimal
  #:use-module (gnu packages elf)             ; patchelf
  #:use-module (gnu packages rust-apps))      ; ripgrep


(define-public claude-code
  (package
    (name "claude-code")
    (version "2.1.218")
    (source
     (origin
       (method url-fetch)
       (uri (string-append
             "https://downloads.claude.ai/claude-code-releases/"
             version "/linux-x64/claude"))
       ;; sha256 = e12071751a9336b8af1012c103358ff04ac18f9aaff4a738cff7ba5cdfaf63f2
       ;; (matches the 2.1.218 linux-x64 checksum in upstream manifest.json)
       (sha256
        (base32 "1wk3mzgmrfpprwwagx5gka7w2jphiwsh7h8j22pvhdlk39sp2871"))))
    (build-system trivial-build-system)
    (arguments
     (list
      #:modules '((guix build utils))
      #:builder
      #~(begin
          (use-modules (guix build utils))
          (let* ((out      #$output)
                 (libexec  (string-append out "/libexec/claude-code"))
                 (real     (string-append libexec "/claude"))
                 (wrapper  (string-append out "/bin/claude"))
                 (glibclib #$(file-append glibc "/lib"))
                 (rgbin    #$(file-append ripgrep "/bin"))
                 (patchelf #$(file-append patchelf "/bin/patchelf"))
                 (sh       #$(file-append bash-minimal "/bin/sh")))
            ;; Install the upstream binary and set ONLY its RUNPATH.  The ELF
            ;; interpreter stays /lib64/ld-linux (provided by the system's
            ;; extra-special-file), so the file is not shifted and Bun's
            ;; appended payload offset stays valid.
            (mkdir-p libexec)
            (copy-file #$source real)
            (chmod real #o644)                 ; writable for patchelf
            (invoke patchelf "--set-rpath" glibclib real)
            (chmod real #o555)
            ;; Wrapper: run the binary DIRECTLY (the kernel uses the ELF
            ;; interpreter), so process.execPath is the real binary and Claude
            ;; Code's self-re-exec works.  No explicit loader, no
            ;; LD_LIBRARY_PATH.
            (mkdir-p (string-append out "/bin"))
            (call-with-output-file wrapper
              (lambda (port)
                (format port "#!~a~%" sh)
                ;; The built-in auto-updater would download a fresh FHS-linked
                ;; binary that cannot run on Guix System; keep it off.
                (format port "export DISABLE_AUTOUPDATER=1~%")
                ;; Use the Guix ripgrep on PATH instead of re-spawning ourselves.
                (format port "export USE_BUILTIN_RIPGREP=0~%")
                (format port "export PATH=~a:$PATH~%" rgbin)
                (format port "exec ~a \"$@\"~%" real)))
            (chmod wrapper #o555)))))
    (inputs (list glibc bash-minimal ripgrep))
    (native-inputs (list patchelf))
    (supported-systems '("x86_64-linux"))
    (home-page "https://docs.claude.com/en/docs/claude-code")
    (synopsis "Anthropic's Claude Code agentic CLI (prebuilt binary)")
    (description
     "Claude Code is Anthropic's agentic command-line coding tool.  This package
wraps the upstream self-contained @code{linux-x64} release binary so it runs on
Guix System, which has no FHS loader.  It sets the binary's RUNPATH to Guix's
glibc (leaving the ELF interpreter untouched) and relies on a companion
@code{extra-special-file} that provides @file{/lib64/ld-linux-x86-64.so.2}; the
binary is then directly executable, which keeps @code{process.execPath} correct
so Claude Code's self-re-exec features work.

Runtime notes: @env{DISABLE_AUTOUPDATER=1} (the built-in updater fetches a fresh
FHS-linked binary that will not run); @env{USE_BUILTIN_RIPGREP=0} with a Guix
@code{ripgrep} on PATH; and CA certificates via @code{nss-certs} for HTTPS to
the Anthropic API.")
    (license (license:non-copyleft
              "https://www.anthropic.com/legal/commercial-terms"
              "Proprietary; Anthropic commercial terms of service"))))
