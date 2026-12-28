#hasheq(
 (version . 1)
 ;; Executable acceptance contract. Packaging is proven by release.yml +
 ;; ci.yml package-smoke; the UI journeys run in the REAL glaze window on
 ;; every platform (web-ui kind). scripts/acceptance/run-suites.rkt
 ;; executes the suites for the current platform and archives evidence
 ;; under .glaze/acceptance/. Every declared output must be regenerated
 ;; by its own suite. The runner decodes each PNG before accepting it.
 (requirements
  . (#hasheq((kind . contract) (platforms . (windows macos linux)))
     #hasheq((kind . bridge) (platforms . (windows macos linux)))
     #hasheq((kind . glaze-build) (platforms . (windows macos linux)))
     #hasheq((kind . web-ui) (platforms . (windows macos linux)))
     #hasheq((kind . release) (platforms . (windows macos linux)))))
 (suites
  . (#hasheq((id . core-contract)
             (kind . contract)
             (platforms . (windows macos linux))
             (command . ("raco" "test"
                         "racket/tests/updater-test.rkt"
                         "racket/tests/planning-session-test.rkt"
                         "racket/tests/planning-cli-test.rkt"))
             (timeout-seconds . 600))
     #hasheq((id . bridge-contract)
             (kind . bridge)
             (platforms . (windows macos linux))
             (command . ("raco" "test" "backend/tests/planning-candidate-test.rkt"))
             (timeout-seconds . 300))
     #hasheq((id . adapter-contract)
             (kind . contract)
             (platforms . (windows macos linux))
             (command . ("raco" "glaze" "schema" "check" "--json"))
             (timeout-seconds . 300))
     #hasheq((id . rpc-surface)
             (kind . contract)
             (platforms . (windows macos linux))
             (command . ("python3" "scripts/check-rpc-surface.py"))
             (timeout-seconds . 120))
     #hasheq((id . glaze-build)
             (kind . glaze-build)
             (platforms . (windows macos linux))
             (command . ("raco" "glaze" "build"
                         "--entry" "backend/main.rkt"
                         "--name" "Taskly"
                         "--version" "@VERSION@"
                         "--identifier" "app.taskly.Taskly"
                         "--out" ".glaze/acceptance/build"))
             (timeout-seconds . 1800))
     #hasheq((id . planning-exclusive)
             (kind . web-ui)
             (platforms . (windows macos linux))
             (command . ("racket" "verify-planning-exclusive.rkt"))
             (timeout-seconds . 300)
             (evidence . (".glaze/verify/taskly-exclusive-workspace.png")))
     #hasheq((id . planning-recovery)
             (kind . web-ui)
             (platforms . (windows macos linux))
             (command . ("racket" "verify-planning-recovery.rkt"))
             (timeout-seconds . 480)
             (evidence . (".glaze/verify/taskly-recovery-invalid.png"
                          ".glaze/verify/taskly-recovery-new.png"
                          ".glaze/verify/taskly-recovery-restored.png")))
     #hasheq((id . release-update)
             (kind . release)
             (platforms . (windows macos linux))
             (command . ("racket" "scripts/acceptance/release-update.rkt"))
             (timeout-seconds . 900)
             (evidence . (".glaze/acceptance/release-update.json"))))))
