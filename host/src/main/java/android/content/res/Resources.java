// SPDX-License-Identifier: MPL-2.0
package android.content.res;

/** The subset of Android resources available to extensions in the host. */
public class Resources {
    private final Configuration configuration = new Configuration();

    public Configuration getConfiguration() {
        return configuration;
    }
}
