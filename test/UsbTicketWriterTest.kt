package com.eazy.pos

fun main() {
    val offsets = mutableListOf<Int>()
    writeUsbTicket(130, 64, {}) { offset, count ->
        check(count <= 64)
        offsets.add(offset)
        if (offset == 0) 32 else count
    }
    check(offsets == listOf(0, 32, 96))
    for (failure in listOf(-1, 0)) {
        var calls = 0
        check(runCatching {
            writeUsbTicket(128, 64, {}) { offset, _ ->
                check(offset == 0)
                calls++
                failure
            }
        }.isFailure)
        check(calls == if (failure == 0) 4 else 1)
    }
}
