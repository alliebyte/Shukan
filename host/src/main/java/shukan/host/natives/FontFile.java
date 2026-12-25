// SPDX-License-Identifier: MPL-2.0
package shukan.host.natives;

/**
 * A font file opened once, as Android opens it: it stays usable when the file is deleted or replaced
 * (extensions unpack fonts into temporary files). The native side reads {@link #font} from the object
 * itself, so it cannot be collected while a call uses it.
 */
public final class FontFile {
    /** A CGFontRef, or 0 if the file is not a font: text is then in the system font. */
    private final long font;

    public FontFile(String path) {
        font = Natives.fontOpen(path);
        if (font != 0) {
            Natives.Leftovers.CLEANER.register(this, closing(font));
        }
    }

    private static Runnable closing(long font) {
        return () -> Natives.fontClose(font);
    }
}
