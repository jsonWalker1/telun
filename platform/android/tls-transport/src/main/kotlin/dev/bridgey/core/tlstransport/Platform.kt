package dev.bridgey.core.tlstransport

import dev.bridgey.core.tlsauth.MonotonicClock
import dev.bridgey.core.tlsauth.TimerHandle
import dev.bridgey.core.tlsauth.TimerPort
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/** Monotonic seconds, never the wall clock. */
class SystemMonotonicClock : MonotonicClock { override fun nowSeconds(): Double = System.nanoTime() / 1e9 }

/** Timers on a scheduled executor: the core's deadlines never block a thread. */
class ExecutorTimerPort(private val executor: ScheduledExecutorService) : TimerPort {
    override fun schedule(afterSeconds: Double, fire: () -> Unit): TimerHandle {
        val future = executor.schedule({ fire() }, (afterSeconds * 1000).toLong(), TimeUnit.MILLISECONDS)
        return object : TimerHandle { override fun cancel() { future.cancel(false) } }
    }
}
