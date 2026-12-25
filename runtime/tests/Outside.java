// SPDX-License-Identifier: MPL-2.0
//
//  Outside.java
//  Shukan
//
//  Runs code that is not on the class path. The class cache (runtime/56-class-cache.sh) is made and
//  used fastest with exactly the app's class path, so the tests that fill it, and the workloads of
//  tools/java-bench, stay off it and come in through here.
//

import java.io.File;
import java.lang.reflect.InvocationTargetException;
import java.net.URL;
import java.net.URLClassLoader;
import java.util.Arrays;

public final class Outside {
    private static ClassLoader loader;

    /** Outside <class path> <main class> <arguments>... */
    public static void main(String[] arguments) throws Throwable {
        run(arguments[0], arguments[1], "main", (Object) Arrays.copyOfRange(arguments, 2, arguments.length));
    }

    /** "class path|class|static method(String)|argument"; returns what the method returns. */
    public static String call(String text) throws Throwable {
        String[] parts = text.split("\\|", 4);
        return (String) run(parts[0], parts[1], parts[2], parts[3]);
    }

    private static synchronized ClassLoader loader(String classPath) throws Exception {
        if (loader == null) {
            String[] paths = classPath.split(File.pathSeparator);
            URL[] urls = new URL[paths.length];
            for (int i = 0; i < paths.length; i++) urls[i] = new File(paths[i]).toURI().toURL();
            loader = new URLClassLoader(urls, Outside.class.getClassLoader());
        }
        return loader;
    }

    private static Object run(String classPath, String type, String method, Object argument) throws Throwable {
        ClassLoader classes = loader(classPath);
        Thread.currentThread().setContextClassLoader(classes);
        try {
            return Class.forName(type.replace('/', '.'), true, classes).getMethod(method, argument.getClass()).invoke(null, argument);
        } catch (InvocationTargetException error) {
            throw error.getCause();
        }
    }
}
