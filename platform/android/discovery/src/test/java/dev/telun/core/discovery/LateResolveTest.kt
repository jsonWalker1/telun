package dev.telun.core.discovery

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Audit C-19 (source pin; NsdManager needs a device): a resolve of an old cycle or after stop() never brings a peer back. */
class LateResolveTest {
    private val source = File("src/main/java/dev/telun/core/discovery/NsdDiscoveryService.kt").readText()

    @Test fun aLateResolveOfAnOldCycleIsDropped() {
        assertTrue(source.contains("acceptIfCurrent(serviceInfo, gen)"))
        assertTrue(source.contains("if (!running || gen != generation) {"))
    }

    @Test fun aRetryOfAnOldCycleIsDropped() {
        assertTrue(source.contains("handler.postDelayed({ if (running && gen == generation) resolve(info) }"))
    }
}
