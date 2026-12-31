package com.eazy.pos

fun main() {
    val confirmed = SunmiPrintConfirmation()
    confirmed.finish(true)
    confirmed.finish(false)
    confirmed.await(0)
    val failed = SunmiPrintConfirmation()
    failed.finish(false)
    failed.finish(true)
    check(runCatching { failed.await(0) }.isFailure)
    check(runCatching { SunmiPrintConfirmation().await(0) }.isFailure)
    var sends = 0
    val recovery = listOf(6, 4, 2, 1).iterator()
    submitWhenReady(recovery::next, {}) { sends++ }
    check(sends == 1)
    for (state in listOf(4, 6, 5, 7, 505, 507)) {
        var pauses = 0
        val failure = runCatching {
            submitWhenReady({ state }, { check(++pauses <= 6) }) { sends++ }
        }.exceptionOrNull()
        check(failure is SunmiNotReady && failure.status == state)
        check(sends == 1)
    }
    submitWhenReady({ 0 }, {}) { sends++ }
    check(sends == 2)
    val failure = runCatching {
        submitWhenReady({ 1 }, {}) { sends++; error("Lost response") }
    }.exceptionOrNull()
    check(failure != null && sends == 3)
}
