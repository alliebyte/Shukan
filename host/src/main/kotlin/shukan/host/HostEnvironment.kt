// SPDX-License-Identifier: MPL-2.0
package shukan.host

import android.app.Application
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.serialization.json.Json
import kotlinx.serialization.protobuf.ProtoBuf
import org.koin.core.context.startKoin
import org.koin.dsl.module
import java.io.File

/**
 * Registers the services a Mihon extension expects the app to provide. Extensions look
 * them up through Injekt (`Injekt.get<NetworkHelper>()`); the Injekt fork we use is backed
 * by Koin, so this starts Koin with the services in a module.
 */
object HostEnvironment {
    @Volatile
    private var started = false

    @Synchronized
    fun start(dataDirectory: File) {
        if (started) return
        AndroidSystemProperties.install()
        val application = HostApplication(dataDirectory)
        startKoin {
            modules(
                module {
                    single<Application> { application }
                    single<NetworkHelper> { NetworkHelper() }
                    // Mihon's Injekt module also provides a ProtoBuf; protobuf-based extensions ask for it.
                    single<ProtoBuf> { ProtoBuf }
                    single<Json> {
                        Json {
                            ignoreUnknownKeys = true
                            explicitNulls = false
                        }
                    }
                },
            )
        }
        started = true
    }
}
