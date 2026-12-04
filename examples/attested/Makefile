# Attested verifier example. Run from the repository root.
#
#   make -f examples/attested/Makefile test
#   make -f examples/attested/Makefile deploy-attested-verifier CHAIN=... TAG=... RPC_URL=... MOVER=...
#
# The generic kit targets stay in the root Makefile.

.DEFAULT_GOAL := help
.PHONY: help test deploy-attested-verifier verify-attested

CHAIN   ?=
TAG     ?=
RPC_URL ?=
MOVER   ?=
SIGNER  ?= --aws

help:             ## list every target
	@grep -hE '^[a-zA-Z][a-zA-Z0-9_-]*:.*##' $(MAKEFILE_LIST) | awk -F':.*?## *' '{printf "  %-30s %s\n", $$1, $$2}'

test:             ## run the attested example tests
	FOUNDRY_PROFILE=attested forge test -vvv

verify-attested:  ## source-verify the recorded attested verifier | caller=deployer | mode=n/a
	@test -n "$(CHAIN)" || { echo "CHAIN is required, e.g. make verify-attested CHAIN=sepolia"; exit 2; }
	@CCV_VERIFY_EXTRA=examples/attested/script/deploy/verify-map.sh ./script/deploy/verify.sh $(CHAIN) $(if $(filter-out undefined,$(origin ONLY)),--only $(ONLY))

deploy-attested-verifier: ## AttestedVerifier for TAG; MOVER is the issuer token mover | caller=deployer | mode=eoa
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make deploy-attested-verifier CHAIN=sepolia TAG=0x00030001"; exit 2; }
	@test -n "$(TAG)"     || { echo "TAG is required (the verifier's bytes4 versionTag)"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@test -n "$(MOVER)"   || { echo "MOVER is required (the issuer token mover address)"; exit 2; }
	@FOUNDRY_PROFILE=default MOVER=$(MOVER) OUTPUT_MODE=EOA forge script examples/attested/script/deploy/DeployAttestedVerifier.s.sol \
		--sig "run(string,bytes4)" $(CHAIN) $(TAG) --rpc-url $(RPC_URL) --broadcast $(SIGNER)
