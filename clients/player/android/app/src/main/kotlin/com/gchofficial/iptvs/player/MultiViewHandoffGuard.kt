package com.gchofficial.iptvs.player

/** Keeps one MultiView close request tied to the native media session that started it. */
class MultiViewHandoffGuard {
    private var pendingOpenId: Long? = null

    val isPending: Boolean get() = pendingOpenId != null

    fun begin(openId: Long, allowed: Boolean): Boolean {
        if (!allowed || openId <= 0L || pendingOpenId != null) return false
        pendingOpenId = openId
        return true
    }

    fun mayComplete(
        openId: Long,
        currentOpenId: Long,
        inactivityReset: Boolean,
        finishing: Boolean,
    ): Boolean = pendingOpenId == openId && currentOpenId == openId && !inactivityReset && !finishing

    fun cancel() {
        pendingOpenId = null
    }
}
