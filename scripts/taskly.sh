#!/bin/sh
# Development wrapper: run the planning command line from the checkout.
exec racket "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)/racket/taskly/planning-cli.rkt" "$@"
