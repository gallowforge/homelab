# One command proves this copy: make verify
#
#   make verify   static checks, then the test suite
#   make lint     static checks only (ci/lint.sh)
#   make test     the test suite only (tests/run.sh)
#   make demo     run the README's terminal sessions here, on synthetic data
#   make shots    capture those sessions and render the README images
#
# None of these needs root, Docker or a network, and none touches the system.

.PHONY: verify lint test demo shots

verify: lint test

lint:
	@ci/lint.sh

test:
	@tests/run.sh

demo:
	@scripts/readme-demo.sh --show

shots:
	@scripts/readme-demo.sh
	@scripts/readme-visuals.sh
