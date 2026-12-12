// SPDX-License-Identifier: MPL-2.0
package shukan.host

import android.content.Context
import android.content.SharedPreferences
import androidx.preference.PreferenceScreen

/**
 * Host-side attachment of a source settings screen to a SharedPreferences store.
 *
 * This is not part of the AndroidX API and extensions never call it: the host's
 * settings bridge (a later milestone) will call [attachSourcePreferences] with
 * `context.getSharedPreferences("source_" + sourceId, Context.MODE_PRIVATE)`, the
 * file a source's own code reads its settings from, so the values the screen shows
 * and writes are the values the source sees.
 */

/** Attaches [this] screen, recursively, to the store named for [sourceId]. */
fun PreferenceScreen.attachSourcePreferences(context: Context, sourceId: String) {
    setSharedPreferences(context.getSharedPreferences("source_" + sourceId, Context.MODE_PRIVATE))
}

/** Attaches [this] screen, recursively, to an already-resolved [preferences] store. */
fun PreferenceScreen.attachSourcePreferences(preferences: SharedPreferences) {
    setSharedPreferences(preferences)
}
