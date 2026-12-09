package com.blockstream.data.data

/**
 * Self-hosted backend for development: a Greenlight testserver on a custom signet, and
 * optionally an Electrum server for that signet and a custom Elements chain replacing Liquid
 * testnet. Testnet wallets use it instead of Blockstream's.
 *
 * Each chain is optional: a chain left out keeps Blockstream's public testnet servers.
 */
data class CustomStack(
    // e.g. https://10.113.157.184:2601
    val greenlightSchedulerUrl: String,
    // Holds ca.crt, nobody.crt and nobody-key.pem from the testserver
    val greenlightCertsDir: String,
    val bitcoin: Backend? = null,
    val liquid: ElementsChain? = null,
) {
    val greenlightCaCrt get() = "$greenlightCertsDir/ca.crt"
    val greenlightNobodyCrt get() = "$greenlightCertsDir/nobody.crt"
    val greenlightNobodyKey get() = "$greenlightCertsDir/nobody-key.pem"

    data class Backend(
        // host:port of a plain TCP Electrum server
        val electrumUrl: String,
        // Esplora base URL, transactions are at <explorerUrl>/tx/<txid>
        val explorerUrl: String? = null,
    )

    // The chain must use the Liquid testnet address prefixes (tex/tlq, 36/19/23)
    data class ElementsChain(
        val backend: Backend,
        val policyAsset: String,
        val genesisHash: String,
    )

    companion object {
        /** Builds a [CustomStack] from raw settings, a blank value meaning unset. */
        fun from(
            greenlightSchedulerUrl: String?,
            greenlightCertsDir: String,
            bitcoinElectrumUrl: String?,
            bitcoinExplorerUrl: String?,
            liquidElectrumUrl: String?,
            liquidPolicyAsset: String?,
            liquidGenesisHash: String?,
            liquidExplorerUrl: String?,
        ): CustomStack? {
            val scheduler = greenlightSchedulerUrl.orNullIfBlank() ?: return null

            val bitcoin = bitcoinElectrumUrl.orNullIfBlank()?.let {
                Backend(electrumUrl = it, explorerUrl = bitcoinExplorerUrl.orNullIfBlank()?.trimEnd('/'))
            }

            val liquidSettings = listOf(liquidElectrumUrl, liquidPolicyAsset, liquidGenesisHash).map { it.orNullIfBlank() }
            val liquid = when {
                liquidSettings.all { it == null } -> null
                // A partial chain would mix the custom policy asset with Blockstream's servers
                liquidSettings.any { it == null } -> throw IllegalArgumentException(
                    "The custom Liquid chain needs its Electrum URL, policy asset and genesis hash, or none of them"
                )

                else -> ElementsChain(
                    backend = Backend(
                        electrumUrl = liquidSettings[0]!!,
                        explorerUrl = liquidExplorerUrl.orNullIfBlank()?.trimEnd('/')
                    ),
                    policyAsset = liquidSettings[1]!!,
                    genesisHash = liquidSettings[2]!!,
                )
            }

            return CustomStack(
                greenlightSchedulerUrl = scheduler,
                greenlightCertsDir = greenlightCertsDir,
                bitcoin = bitcoin,
                liquid = liquid,
            )
        }

        private fun String?.orNullIfBlank() = this?.trim()?.takeIf { it.isNotEmpty() }
    }
}
