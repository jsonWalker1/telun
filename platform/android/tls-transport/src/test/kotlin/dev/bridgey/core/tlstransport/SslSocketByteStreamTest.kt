package dev.bridgey.core.tlstransport

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class SslSocketByteStreamTest {
    @Test fun carriesBytesBothWaysAndReportsCloseExactlyOnce() {
        TlsPair.connect()!!.use { pair ->
            val server = SslSocketByteStream(pair.server); val client = SslSocketByteStream(pair.client)
            val gotServer = java.io.ByteArrayOutputStream(); val gotClient = java.io.ByteArrayOutputStream()
            val serverDone = CountDownLatch(1); val clientDone = CountDownLatch(1); val closed = CountDownLatch(1); val closedCount = AtomicInteger()
            server.onBytes = { synchronized(gotServer) { gotServer.write(it); if (gotServer.size() >= 5) serverDone.countDown() } }
            client.onBytes = { synchronized(gotClient) { gotClient.write(it); if (gotClient.size() >= 3) clientDone.countDown() } }
            server.onClosed = { closedCount.incrementAndGet(); closed.countDown() }
            client.write("hello".toByteArray()); server.write("hey".toByteArray())
            assertTrue(serverDone.await(5, TimeUnit.SECONDS)); assertTrue(clientDone.await(5, TimeUnit.SECONDS))
            assertArrayEquals("hello".toByteArray(), gotServer.toByteArray()); assertArrayEquals("hey".toByteArray(), gotClient.toByteArray())
            client.close()
            assertTrue(closed.await(5, TimeUnit.SECONDS)); Thread.sleep(300)
            assertEquals("close is reported once", 1, closedCount.get())
        }
    }

    @Test fun replacingTheReceiverDuringACallbackLosesNoBytes() {
        TlsPair.connect()!!.use { pair ->
            val server = SslSocketByteStream(pair.server); val client = SslSocketByteStream(pair.client)
            val first = java.io.ByteArrayOutputStream(); val second = java.io.ByteArrayOutputStream(); val done = CountDownLatch(1)
            server.onBytes = { synchronized(first) { first.write(it) }; server.onBytes = { synchronized(second) { second.write(it) }; done.countDown() } }   // what a SecureChannel does
            client.write("one".toByteArray()); Thread.sleep(300); client.write("two".toByteArray())
            assertTrue(done.await(5, TimeUnit.SECONDS))
            assertArrayEquals("one".toByteArray(), first.toByteArray()); assertArrayEquals("two".toByteArray(), second.toByteArray())
        }
    }

    @Test fun aLocalCloseIsNotReportedBack() {
        TlsPair.connect()!!.use { pair ->
            val local = SslSocketByteStream(pair.client); val reported = AtomicInteger(); local.onClosed = { reported.incrementAndGet() }
            local.onBytes = { }
            local.close(); Thread.sleep(300)
            assertEquals(0, reported.get())
        }
    }
}
