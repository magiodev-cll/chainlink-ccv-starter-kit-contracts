#!/usr/bin/env bash
# Contract -> source map for the BPS example. Sourced by script/deploy/verify.sh when
# CCV_VERIFY_EXTRA points here.

bps_verifier_src() {
    case "$1" in
        BpsFeeCommitteeVerifier) echo "examples/bps/src/components/BpsFeeCommitteeVerifier.sol:BpsFeeCommitteeVerifier" ;;
        BpsFeeBaseVerifier) echo "examples/bps/src/components/BpsFeeBaseVerifier.sol:BpsFeeBaseVerifier" ;;
        *) return 1 ;;
    esac
}

bps_adapter_src() {
    case "$1" in
        WstETHUSDPriceAdapter) echo "examples/bps/src/components/WstETHUSDPriceAdapter.sol:WstETHUSDPriceAdapter" ;;
        WstETHUSDL2PriceAdapter) echo "examples/bps/src/components/WstETHUSDL2PriceAdapter.sol:WstETHUSDL2PriceAdapter" ;;
        *) return 1 ;;
    esac
}

EXTRA_VERIFIER_SRC=bps_verifier_src
EXTRA_ADAPTER_SRC=bps_adapter_src
