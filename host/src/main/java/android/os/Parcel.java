// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.os.Parcel is Android's way of passing objects between processes. Uri and
// Parcelable mention it, but the host never sends anything between processes, so every
// method here refuses.
package android.os;

public final class Parcel {
    private Parcel() {
    }

    public int readInt() {
        throw new UnsupportedOperationException("Parcel is not supported");
    }

    public void writeInt(int value) {
        throw new UnsupportedOperationException("Parcel is not supported");
    }

    public String readString() {
        throw new UnsupportedOperationException("Parcel is not supported");
    }

    public void writeString(String value) {
        throw new UnsupportedOperationException("Parcel is not supported");
    }
}
