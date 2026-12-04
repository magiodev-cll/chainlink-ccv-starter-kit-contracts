# BPS example. Targets that are specific to the BPS verifier and price adapters.
#
# Run from the repository root so the scripts and config paths resolve:
#   make -f examples/bps/Makefile <target> ...
#
# The generic kit targets stay in the root Makefile.

.DEFAULT_GOAL := help
.PHONY: help deploy-bps-committee-verifier deploy-bps-base-verifier deploy-price-adapter \
        apply-bps-config remove-price-adapter verify-bps drift-bps snapshot-bps validate-bps-config

CHAIN   ?=
TAG     ?=
TOKEN   ?=
RPC_URL ?=
OUTPUT_MODE ?=              # REQUIRED on configure targets: exactly EOA or SAFE
SAFE_ADDRESS ?=
SIGNER  ?= --aws

help:             ## list every target
	@grep -hE '^[a-zA-Z][a-zA-Z0-9_-]*:.*##' $(MAKEFILE_LIST) | awk -F':.*?## *' '{printf "  %-32s %s\n", $$1, $$2}'

define need-tag
	@test -n "$(TAG)" || { echo "TAG is required (bytes4 versionTag, e.g. TAG=0x00020001)"; exit 2; }
endef

define run-script-core
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@case "$(strip $(OUTPUT_MODE))" in \
	EOA) \
		FOUNDRY_PROFILE=default OUTPUT_MODE=EOA forge script $(1) --sig $(2) $(3) --rpc-url $(RPC_URL) --broadcast $(SIGNER);; \
	SAFE) \
		test -n "$(strip $(SAFE_ADDRESS))" || { echo "SAFE_ADDRESS is required with OUTPUT_MODE=SAFE (the executing Safe)"; exit 2; }; \
		FOUNDRY_PROFILE=default OUTPUT_MODE=SAFE SAFE_ADDRESS=$(strip $(SAFE_ADDRESS)) forge script $(1) --sig $(2) $(3) --rpc-url $(RPC_URL);; \
	*) \
		echo "OUTPUT_MODE must be exactly EOA or SAFE, got \"$(strip $(OUTPUT_MODE))\" (EOA broadcasts live, so it is an explicit opt-in)"; exit 2;; \
	esac
endef

define run-script
	@test -n "$(CHAIN)" || { echo "CHAIN is required, e.g. make $@ CHAIN=sepolia"; exit 2; }
	$(call run-script-core,$(1),$(2),$(3))
endef

deploy-bps-committee-verifier: ## BpsFeeCommitteeVerifier for TAG; same config + record as deploy-verifier | caller=deployer | mode=eoa
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make deploy-bps-committee-verifier CHAIN=sepolia TAG=0x00020001"; exit 2; }
	@test -n "$(TAG)"     || { echo "TAG is required (the verifier's bytes4 versionTag, e.g. TAG=0x00020001)"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@FOUNDRY_PROFILE=default OUTPUT_MODE=EOA forge script examples/bps/script/deploy/DeployBpsVerifier.s.sol --tc DeployBpsVerifier \
		--sig "run(string,bytes4)" $(CHAIN) $(TAG) --rpc-url $(RPC_URL) --broadcast $(SIGNER)

deploy-bps-base-verifier: ## BpsFeeBaseVerifier for TAG; verified-terms verifier, same config + record as deploy-verifier | caller=deployer | mode=eoa
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make deploy-bps-base-verifier CHAIN=sepolia TAG=0x00030001"; exit 2; }
	@test -n "$(TAG)"     || { echo "TAG is required (the verifier's bytes4 versionTag, e.g. TAG=0x00030001)"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@FOUNDRY_PROFILE=default OUTPUT_MODE=EOA forge script examples/bps/script/deploy/DeployBpsFeeBaseVerifier.s.sol \
		--sig "run(string,bytes4)" $(CHAIN) $(TAG) --rpc-url $(RPC_URL) --broadcast $(SIGNER)

deploy-price-adapter: ## price adapter declared for TOKEN in the operator file; appends to the deployment record | caller=deployer | mode=eoa
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make deploy-price-adapter CHAIN=sepolia TOKEN=0x..."; exit 2; }
	@test -n "$(TOKEN)"   || { echo "TOKEN is required (the token the adapter prices; its priceAdapters[] entry is read from config)"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@FOUNDRY_PROFILE=default OUTPUT_MODE=EOA forge script examples/bps/script/deploy/DeployPriceAdapter.s.sol --tc DeployPriceAdapter \
		--sig "run(string,address)" $(CHAIN) $(TOKEN) --rpc-url $(RPC_URL) --broadcast $(SIGNER)

apply-bps-config: ## bps verifier only: recorded price adapters, lane bpsFeeConfig, requireAllTokensPriced; after apply-remote-config | caller=owner | mode=eoa,safe
	$(need-tag)
	$(call run-script,examples/bps/script/configure/ApplyBpsFeeConfig.s.sol,"run(string,bytes4)",$(CHAIN) $(TAG))

remove-price-adapter: ## bps verifiers only: unregister TOKEN's adapter on every bps verifier, then drop its record entry | caller=owner | mode=eoa,safe
	@test -n "$(TOKEN)" || { echo "TOKEN is required (the token whose adapter to retire)"; exit 2; }
	$(call run-script,examples/bps/script/configure/RemovePriceAdapter.s.sol,"run(string,address)",$(CHAIN) $(TOKEN))

verify-bps:       ## source-verify the recorded BPS contracts | caller=deployer | mode=n/a
	@test -n "$(CHAIN)" || { echo "CHAIN is required, e.g. make verify-bps CHAIN=sepolia"; exit 2; }
	@CCV_VERIFY_EXTRA=examples/bps/script/deploy/verify-map.sh ./script/deploy/verify.sh $(CHAIN) $(if $(filter-out undefined,$(origin ONLY)),--only $(ONLY))

drift-bps:        ## BPS drift check: exit 0 clean / 1 drift / 2 rpc-unavailable | caller=any | mode=n/a
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make drift-bps CHAIN=sepolia"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is empty (is the chain's *_RPC_URL exported?)"; exit 2; }
	@./script/governance/drift-check.sh $(CHAIN) $(RPC_URL) examples/bps/script/governance/DriftCheckBps.s.sol

snapshot-bps:     ## write the BPS fields to out/governance/ (read-only) | caller=any | mode=n/a
	@test -n "$(CHAIN)"   || { echo "CHAIN is required, e.g. make snapshot-bps CHAIN=sepolia"; exit 2; }
	@test -n "$(RPC_URL)" || { echo "RPC_URL is required (that chain's endpoint)"; exit 2; }
	@forge script examples/bps/script/governance/SnapshotOperatorBps.s.sol \
		--sig "run(string)" $(CHAIN) --rpc-url $(RPC_URL)

validate-bps-config: ## parse the BPS keys under config/; no RPC | caller=any | mode=n/a
	forge script examples/bps/script/governance/ValidateBpsConfig.s.sol --tc ValidateBpsConfig --sig "run()"
