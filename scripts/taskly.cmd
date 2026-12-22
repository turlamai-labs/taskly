@echo off
rem Development wrapper: run the planning command line from the checkout.
racket "%~dp0..\racket\taskly\planning-cli.rkt" %*
