// SPDX-License-Identifier: MPL-2.0
// Shūkan: the conversions the org.json stand-ins share. A value of another type is converted as
// Android's classes convert it; null means it cannot be.
package org.json;

final class JSON {
    private JSON() {
    }

    static double checkDouble(double value) throws JSONException {
        if (Double.isNaN(value) || Double.isInfinite(value)) {
            throw new JSONException("Forbidden numeric value: " + value);
        }
        return value;
    }

    static void checkNumber(Object value) throws JSONException {
        if (value instanceof Number) {
            checkDouble(((Number) value).doubleValue());
        }
    }

    static Boolean toBoolean(Object value) {
        if (value instanceof Boolean) {
            return (Boolean) value;
        }
        if (value instanceof String) {
            if ("true".equalsIgnoreCase((String) value)) return Boolean.TRUE;
            if ("false".equalsIgnoreCase((String) value)) return Boolean.FALSE;
        }
        return null;
    }

    /** The value as a number. Android reads every string as a double, for int and long too. */
    static Number toNumber(Object value) {
        if (value instanceof Number) {
            return (Number) value;
        }
        if (value instanceof String) {
            try {
                return Double.valueOf((String) value);
            } catch (NumberFormatException e) {
                return null;
            }
        }
        return null;
    }

    static String toString(Object value) {
        return value == null ? null : value.toString();
    }

    static JSONException mismatch(Object indexOrName, Object actual, String type) {
        return new JSONException("Value " + actual + " at " + indexOrName + " of type "
                + actual.getClass().getName() + " cannot be converted to " + type);
    }

    static JSONException mismatch(Object actual, String type) {
        return new JSONException("Value " + actual + " of type " + actual.getClass().getName()
                + " cannot be converted to " + type);
    }
}
