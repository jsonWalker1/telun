package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TransferNotificationTextTest {
    private fun row(id: String, active: Boolean, percent: Int? = null, outgoing: Boolean = true, succeeded: Boolean = false,
                    status: String = "", retryable: Boolean = false) =
        FileTransferState(id = id, name = "$id.pdf", status = status, active = active, progressPercent = percent,
                          startedAtMillis = id.hashCode().toLong(), retryable = retryable, deviceId = "mac",
                          peerName = "MacBook Pro", outgoing = outgoing, succeeded = succeeded)

    @Test
    fun oneFileNamesItAndThePeerWithoutArrows() {
        val (title, text) = TransferNotificationText.active(TransferBatch(listOf(row("a", true, 40, outgoing = false))))
        assertEquals("Receiving a.pdf", title)
        assertEquals("From MacBook Pro", text)
    }

    @Test
    fun aBatchCountsItsFilesAndWhereItIs() {
        val batch = TransferBatch(listOf(row("a", false, succeeded = true), row("b", true, 50), row("c", true)))
        assertEquals("Sending 3 files" to "To MacBook Pro · 2 of 3", TransferNotificationText.active(batch))
        assertEquals(50, batch.percent) // (100 + 50 + 0) / 3
        assertEquals("Sending 3 files · 50%", TransferNotificationText.publicTitle(batch))
    }

    @Test
    fun sentSaysSoAndReceivedLeavesItToItsOwnNotification() {
        assertEquals("Sent to MacBook Pro" to "a.pdf",
                     TransferNotificationText.ended(TransferBatch(listOf(row("a", false, succeeded = true)))))
        assertNull(TransferNotificationText.ended(TransferBatch(listOf(row("a", false, outgoing = false, succeeded = true)))))
    }

    @Test
    fun aFailureSaysWhyAndACancelSaysNothing() {
        val failed = TransferBatch(listOf(row("a", false, status = "MacBook Pro did not accept the file", retryable = true)))
        assertEquals("Couldn't send a.pdf" to "MacBook Pro did not accept the file", TransferNotificationText.ended(failed))
        assertTrue(failed.failed.single().retryable)
        assertNull(TransferNotificationText.ended(TransferBatch(listOf(row("a", false, status = "Transfer cancelled")))))
    }

    @Test
    fun batchesAreOnePerMacAndDirection() {
        val send = TransferBatchKey.of(row("a", true))
        val receive = TransferBatchKey.of(row("b", true, outgoing = false))
        assertTrue(send != receive && send.notificationId != receive.notificationId)
        assertEquals(send, TransferBatchKey.of(row("c", true)))
        // A finished batch's notice has its own id: the next batch doesn't overwrite "Couldn't send".
        assertTrue(send.endedNotificationId != send.notificationId && send.endedNotificationId !in 50_000..54_095)
    }

    @Test
    fun outboxNamesAreFileNamesOnly() {
        assertEquals("report.pdf", FileOutbox.safeName("../../report.pdf"))
        assertEquals("hidden", FileOutbox.safeName(".hidden"))
        assertEquals("file", FileOutbox.safeName(null))
        assertEquals("mac-1", FileOutbox.unhex(FileOutbox.hex("mac-1")))
    }
}
