package com.eazy.pos

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

internal class SunmiPrintConfirmation {
    private val completed = CountDownLatch(1)
    private val result = AtomicReference<Boolean>()

    fun finish(success: Boolean) {
        if (result.compareAndSet(null, success)) completed.countDown()
    }

    fun await(timeoutMs: Long = 10000) {
        check(completed.await(timeoutMs, TimeUnit.MILLISECONDS) && result.get() == true) {
            "SUNMI did not confirm printing. Check the paper before reprinting."
        }
    }
}

class SunmiNotReady(val status: Int) : IllegalStateException(
    when (status) {
        4 -> "No paper detected. Reseat the roll with paper extending past the lid."
        6 -> "Close the printer cover firmly on both sides."
        5 -> "Let the printer cool down."
        7 -> "Check the printer cutter."
        9 -> "Check the paper and black mark settings."
        else -> "Check the SUNMI printer (status $status)."
    } + " Job not sent. Reprint from the saved order once ready."
)

// Only repeat status reads. Once submitted, the printer may already own the job.
internal fun submitWhenReady(
    status: () -> Int,
    pause: () -> Unit = { Thread.sleep(250) },
    submit: () -> Unit
) {
    var retries = 6
    while (true) {
        val state = status()
        when (state) {
            2, 3, 4, 6, 7, 505 -> {
                if (retries-- == 0) throw SunmiNotReady(state)
                pause()
            }
            5, 9, 507 -> throw SunmiNotReady(state)
            // Ready, cutter recovered, or legacy firmware without status support.
            else -> return submit()
        }
    }
}
