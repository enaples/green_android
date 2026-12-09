package com.blockstream.data.data

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class CustomStackTest {

    private fun stack(
        scheduler: String? = "https://10.0.0.1:2601",
        bitcoinElectrum: String? = "",
        bitcoinExplorer: String? = "",
        liquidElectrum: String? = "",
        liquidPolicyAsset: String? = "",
        liquidGenesisHash: String? = "",
        liquidExplorer: String? = "",
    ) = CustomStack.from(
        greenlightSchedulerUrl = scheduler,
        greenlightCertsDir = "/certs",
        bitcoinElectrumUrl = bitcoinElectrum,
        bitcoinExplorerUrl = bitcoinExplorer,
        liquidElectrumUrl = liquidElectrum,
        liquidPolicyAsset = liquidPolicyAsset,
        liquidGenesisHash = liquidGenesisHash,
        liquidExplorerUrl = liquidExplorer,
    )

    @Test
    fun no_scheduler_means_no_stack() {
        assertNull(stack(scheduler = " "))
        assertNull(stack(scheduler = null))
    }

    @Test
    fun blank_chains_keep_public_testnet() {
        val stack = stack()!!

        assertNull(stack.bitcoin)
        assertNull(stack.liquid)
        assertEquals("/certs/ca.crt", stack.greenlightCaCrt)
    }

    @Test
    fun bitcoin_only_stack() {
        val stack = stack(bitcoinElectrum = "10.0.0.1:60501", bitcoinExplorer = "http://10.0.0.1:8080/")!!

        assertEquals(CustomStack.Backend("10.0.0.1:60501", "http://10.0.0.1:8080"), stack.bitcoin)
        assertNull(stack.liquid)
    }

    @Test
    fun complete_liquid_chain() {
        val stack = stack(
            liquidElectrum = "10.0.0.1:60701",
            liquidPolicyAsset = "aa",
            liquidGenesisHash = "bb",
        )!!

        assertEquals(
            CustomStack.ElementsChain(CustomStack.Backend("10.0.0.1:60701", null), "aa", "bb"),
            stack.liquid
        )
    }

    @Test
    fun partial_liquid_chain_is_rejected() {
        assertFailsWith<IllegalArgumentException> {
            stack(liquidElectrum = "10.0.0.1:60701", liquidPolicyAsset = "aa")
        }
    }
}
