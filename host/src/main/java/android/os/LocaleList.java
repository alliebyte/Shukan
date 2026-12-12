// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.os.LocaleList, an ordered list of locales. The default list is the JVM's default
// locale. Only what extensions read is here.
package android.os;

import java.util.Locale;

public final class LocaleList {
    private final Locale[] locales;

    private LocaleList(Locale... locales) {
        this.locales = locales;
    }

    public static LocaleList getDefault() {
        return new LocaleList(Locale.getDefault());
    }

    public Locale get(int index) {
        return (index >= 0 && index < locales.length) ? locales[index] : null;
    }

    public int size() {
        return locales.length;
    }
}
