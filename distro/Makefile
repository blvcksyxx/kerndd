.DEFAULT_GOAL := help

.PHONY: help check clean

help:
	@printf '%s\n' \
	  'kerndd bootstrap targets:' \
	  '  help   Show available targets' \
	  '  check  Check host tools needed for the current bootstrap stage' \
	  '  clean  Remove generated build and output directories'

check:
	@./scripts/check-deps.sh

clean:
	@rm -rf -- build output
	@printf '%s\n' 'Removed build/ and output/.'
