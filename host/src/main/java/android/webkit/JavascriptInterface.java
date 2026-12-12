// SPDX-License-Identifier: MPL-2.0
// Shūkan: android.webkit.JavascriptInterface. Methods carrying it are what WebView.addJavascriptInterface
// makes callable from the page's JavaScript.
package android.webkit;

import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;

@Retention(RetentionPolicy.RUNTIME)
@Target({ElementType.METHOD})
public @interface JavascriptInterface {
}
