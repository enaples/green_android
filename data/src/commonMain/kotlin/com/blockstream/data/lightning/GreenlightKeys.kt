@file:OptIn(ExperimentalUnsignedTypes::class)

package com.blockstream.data.lightning

import com.blockstream.glsdk.DeveloperCert
import com.blockstream.glsdk.Network

class GreenlightKeys(
    val deviceKey: ByteArray?,
    val deviceCert: ByteArray?,
    // TESTNET when running against a self-hosted signet testserver
    val network: Network = Network.BITCOIN
) {
    val developerCert: DeveloperCert?
        get() = if (deviceKey != null && deviceCert != null) {
            DeveloperCert(cert = deviceCert, key = deviceKey)
        } else null
}
