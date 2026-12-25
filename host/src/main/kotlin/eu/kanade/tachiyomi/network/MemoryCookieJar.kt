package eu.kanade.tachiyomi.network

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl

// Shūkan: the host's one cookie jar (shukan.host.HostCookies), shared by every extension client, the
// android.webkit.CookieManager stand-in and the app's web views. It tells a listener when it changes so
// HostCookies can keep it on disk.
class MemoryCookieJar : CookieJar {
    private val cache = mutableSetOf<WrappedCookie>()

    /** Called after every change, outside the jar's lock. */
    @Volatile
    var onChange: (() -> Unit)? = null

    @Synchronized
    override fun loadForRequest(url: HttpUrl): List<Cookie> {
        val cookiesToRemove = mutableSetOf<WrappedCookie>()
        val validCookies = mutableSetOf<WrappedCookie>()

        cache.forEach { cookie ->
            if (cookie.isExpired()) {
                cookiesToRemove.add(cookie)
            } else if (cookie.matches(url)) {
                validCookies.add(cookie)
            }
        }

        cache.removeAll(cookiesToRemove)

        // The most specific path first, as browsers send them: many servers read only the first of a name.
        return validCookies.map(WrappedCookie::unwrap).sortedByDescending { it.path.length }
    }

    override fun saveFromResponse(
        url: HttpUrl,
        cookies: List<Cookie>,
    ) {
        if (cookies.isEmpty()) return
        addAll(cookies)
    }

    /** Stores cookies whose domain is already set (from the app's web views or the file on disk). */
    fun addAll(cookies: List<Cookie>) {
        if (cookies.isEmpty()) return
        synchronized(this) {
            // One by one, so of two with the same name in one answer the later counts.
            for (cookie in cookies.map { WrappedCookie.wrap(it) }) {
                cache.remove(cookie)
                // A cookie that arrives already expired deletes the one it names, as in a browser.
                if (!cookie.isExpired()) cache.add(cookie)
            }
        }
        onChange?.invoke()
    }

    /** Every cookie that has not expired, in no particular order. */
    @Synchronized
    fun all(): List<Cookie> = cache.filterNot { it.isExpired() }.map(WrappedCookie::unwrap)

    /** Removes the cookies sent to [url] that [predicate] accepts; returns how many. */
    fun removeMatching(
        url: HttpUrl,
        predicate: (Cookie) -> Boolean,
    ): Int {
        val removed =
            synchronized(this) {
                val doomed = cache.filter { it.matches(url) && predicate(it.cookie) }
                cache.removeAll(doomed.toSet())
                doomed.size
            }
        if (removed > 0) onChange?.invoke()
        return removed
    }

    /** Removes every cookie [predicate] accepts; returns how many. */
    fun removeAll(predicate: (Cookie) -> Boolean): Int {
        val removed =
            synchronized(this) {
                val doomed = cache.filter { predicate(it.cookie) }
                cache.removeAll(doomed.toSet())
                doomed.size
            }
        if (removed > 0) onChange?.invoke()
        return removed
    }

    @Synchronized
    fun hasAny(): Boolean = cache.any { !it.isExpired() }

    fun clear() {
        synchronized(this) { cache.clear() }
        onChange?.invoke()
    }
}

class WrappedCookie private constructor(
    val cookie: Cookie,
) {
    fun unwrap() = cookie

    fun isExpired() = cookie.expiresAt < System.currentTimeMillis()

    fun matches(url: HttpUrl) = cookie.matches(url)

    // What tells cookies apart in a browser. Not the Secure flag: a site that sets or deletes its cookie
    // with another flag means the same cookie.
    override fun equals(other: Any?): Boolean {
        if (other !is WrappedCookie) return false

        return other.cookie.name == cookie.name &&
            other.cookie.domain == cookie.domain &&
            other.cookie.path == cookie.path &&
            other.cookie.hostOnly == cookie.hostOnly
    }

    override fun hashCode(): Int {
        var hash = 17
        hash = 31 * hash + cookie.name.hashCode()
        hash = 31 * hash + cookie.domain.hashCode()
        hash = 31 * hash + cookie.path.hashCode()
        hash = 31 * hash + if (cookie.hostOnly) 0 else 1
        return hash
    }

    companion object {
        fun wrap(cookie: Cookie) = WrappedCookie(cookie)
    }
}
