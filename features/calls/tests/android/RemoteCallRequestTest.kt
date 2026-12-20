package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RemoteCallRequestTest {
    @Test fun `usual formatting is stripped`() {
        assertEquals("+79991234567", normalizedPhoneNumber(" +7 (999) 123-45-67 "))
        assertEquals("12345", normalizedPhoneNumber("12345"))
        assertEquals("602123456", normalizedPhoneNumber("602.123.456"))
        assertEquals("+420602123456", normalizedPhoneNumber("\n+420 602 123 456\t"))
    }

    @Test fun `codes and letters are not numbers`() {
        assertNull(normalizedPhoneNumber("*100#"))
        assertNull(normalizedPhoneNumber("+1 555 CALL-NOW"))
        assertNull(normalizedPhoneNumber("123;456"))
        assertNull(normalizedPhoneNumber("123,456"))
    }

    @Test fun `the length is three to fifteen digits`() {
        assertNull(normalizedPhoneNumber("12"))
        assertEquals("123", normalizedPhoneNumber("123"))
        assertEquals("123456789012345", normalizedPhoneNumber("123456789012345"))
        assertNull(normalizedPhoneNumber("1234567890123456"))
        assertNull(normalizedPhoneNumber(""))
    }

    @Test fun `the plus belongs only at the start`() {
        assertNull(normalizedPhoneNumber("7 +999 123"))
        assertNull(normalizedPhoneNumber("++420602123456"))
        assertNull(normalizedPhoneNumber("420+602123456"))
    }

    @Test fun `only ASCII digits count`() {
        assertNull(normalizedPhoneNumber("١٢٣٤٥"))
        assertNull(normalizedPhoneNumber("１２３４５"))
    }

    @Test fun `the reply kinds are the documented calls v1 ones`() {
        assertEquals("calls.started", RemoteCallResult.STARTED.wireKind)
        assertEquals("calls.confirmation_required", RemoteCallResult.CONFIRMATION_REQUIRED.wireKind)
        assertEquals("calls.rejected", RemoteCallResult.REJECTED.wireKind)
    }
}
