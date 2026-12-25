package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ForwardedActionStoreTest {
    @Test
    fun anActionIsFoundByItsTokenAndItsNotification() {
        val store = ForwardedActionStore<String>()
        store.replace("n1", listOf("t1" to "Reply", "t2" to "Archive"))
        assertEquals("Reply", store.find("n1", "t1"))
        assertEquals("Archive", store.find("n1", "t2"))
    }

    @Test
    fun aTokenOfAnotherNotificationFindsNothing() {
        val store = ForwardedActionStore<String>()
        store.replace("n1", listOf("t1" to "Reply"))
        assertNull(store.find("n2", "t1"))
        assertNull(store.find("n1", "unknown"))
    }

    @Test
    fun aNotificationsActionsAreReplacedAsASet() {
        val store = ForwardedActionStore<String>()
        store.replace("n1", listOf("t1" to "old", "t2" to "old2"))
        store.replace("n1", listOf("t3" to "new"))
        assertNull(store.find("n1", "t1"))
        assertNull(store.find("n1", "t2"))
        assertEquals("new", store.find("n1", "t3"))
        assertEquals(1, store.size)
    }

    @Test
    fun removingANotificationRemovesOnlyItsActions() {
        val store = ForwardedActionStore<String>()
        store.replace("n1", listOf("t1" to "a"))
        store.replace("n2", listOf("t2" to "b"))
        store.remove("n1")
        assertNull(store.find("n1", "t1"))
        assertEquals("b", store.find("n2", "t2"))
        store.remove("never-seen")
        assertEquals(1, store.size)
    }

    @Test
    fun anActionThatRanIsNotOfferedAgain() {
        val store = ForwardedActionStore<String>()
        store.replace("n1", listOf("t1" to "a", "t2" to "b"))
        store.used("t1")
        assertNull(store.find("n1", "t1"))
        assertEquals("b", store.find("n1", "t2"))
    }

    @Test
    fun whenFullTheOldestActionsGoFirst() {
        val store = ForwardedActionStore<Int>(capacity = 3)
        store.replace("n1", listOf("a" to 1, "b" to 2))
        store.replace("n2", listOf("c" to 3, "d" to 4))
        assertEquals(3, store.size)
        assertNull(store.find("n1", "a"))
        assertEquals(2, store.find("n1", "b"))
        assertEquals(4, store.find("n2", "d"))
    }
}

class ActionPlanTest {
    @Test
    fun aReplyToAnActionWithoutATextInputIsRefusedEvenForACall() {
        assertEquals(ActionPlan.REFUSED, planAction(isSystemCall = false, takesText = false, replyText = "hi"))
        assertEquals(ActionPlan.REFUSED, planAction(isSystemCall = true, takesText = false, replyText = "hi"))
    }

    @Test
    fun aCallActionGoesThroughTheCallController() {
        assertEquals(ActionPlan.SYSTEM_CALL, planAction(isSystemCall = true, takesText = false, replyText = null))
        assertEquals(ActionPlan.SYSTEM_CALL, planAction(isSystemCall = true, takesText = true, replyText = "hi"))
    }

    @Test
    fun textGoesThroughTheRemoteInput() {
        assertEquals(ActionPlan.REPLY, planAction(isSystemCall = false, takesText = true, replyText = "hi"))
    }

    @Test
    fun withoutTextTheActionIsTapped() {
        assertEquals(ActionPlan.TAP, planAction(isSystemCall = false, takesText = true, replyText = null))
        assertEquals(ActionPlan.TAP, planAction(isSystemCall = false, takesText = false, replyText = null))
    }
}
