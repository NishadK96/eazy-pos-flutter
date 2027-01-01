package com.eazy.pos

internal fun writeUsbTicket(
    size: Int,
    packetSize: Int,
    pause: (Long) -> Unit = { Thread.sleep(it) },
    transfer: (offset: Int, count: Int) -> Int,
) {
    // A short write can hide partial delivery if a larger burst times out.
    val packet = packetSize.coerceIn(1, 512)
    var offset = 0
    var stalls = 0
    while (offset < size) {
        val count = minOf(packet, size - offset)
        val written = transfer(offset, count)
        if (written == 0 && stalls < 3) {
            pause(100L shl stalls++)
            continue
        }
        // A negative result can include bytes already received. Never replay it.
        check(written in 1..count) {
            "USB transfer interrupted after $offset of $size bytes " +
                "(result $written, packet $packet bytes). Check the ticket and printer before retrying."
        }
        stalls = 0
        offset += written
        // Preserve the previous pacing for each 512 bytes.
        if (offset < size && offset / 512 > (offset - written) / 512) pause(8)
    }
}
