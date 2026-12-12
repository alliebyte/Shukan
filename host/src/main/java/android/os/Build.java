// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.os.Build with fixed values. The host presents itself as Android 10 (API 29), the
// same as the User-Agent in NetworkHelper, so extensions that vary on the version stay on paths
// that need nothing but the standard Java library.
package android.os;

public class Build {
    public static final String UNKNOWN = "unknown";
    public static final String MANUFACTURER = "Google";
    public static final String BRAND = "google";
    public static final String MODEL = "K";
    public static final String DEVICE = "k";
    public static final String PRODUCT = "k";
    public static final String BOARD = "k";
    public static final String HARDWARE = "k";
    public static final String DISPLAY = "QP1A.190711.020";
    public static final String ID = "QP1A.190711.020";
    public static final String TYPE = "user";
    public static final String TAGS = "release-keys";
    public static final String FINGERPRINT = "google/k/k:10/QP1A.190711.020/1:user/release-keys";

    private Build() {
    }

    public static class VERSION {
        public static final int SDK_INT = 29;
        public static final String RELEASE = "10";
        public static final String CODENAME = "REL";
        public static final String INCREMENTAL = "1";
        public static final String SECURITY_PATCH = "2020-01-01";

        private VERSION() {
        }
    }

    public static class VERSION_CODES {
        public static final int LOLLIPOP = 21;
        public static final int M = 23;
        public static final int N = 24;
        public static final int O = 26;
        public static final int P = 28;
        public static final int Q = 29;
        public static final int R = 30;
        public static final int S = 31;
        public static final int TIRAMISU = 33;
        public static final int UPSIDE_DOWN_CAKE = 34;

        private VERSION_CODES() {
        }
    }
}
