// SPDX-License-Identifier: MPL-2.0
//
//  BytecodeCompare.java
//  Shukan
//
//  Uses every kind of bytecode with ordinary and extreme values, and with everything that can go
//  wrong, and prints one checksum per group. Two Java VMs must print the same text.
//  50-build-selftest.sh compares the runtime's own VM, whose common bytecodes have a loop of their
//  own (runtime/patches/openj9/0006-fast-bytecode-loop.patch), with the unmodified JDK that built it.
//

import java.lang.invoke.MethodHandle;
import java.lang.invoke.MethodHandles;
import java.lang.invoke.MethodType;
import java.lang.invoke.VarHandle;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.TreeMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Function;
import java.util.function.IntBinaryOperator;
import java.util.function.Supplier;

public final class BytecodeCompare {
    private static final int[] INTS = {0, 1, -1, 2, -2, 7, 31, 32, 33, 63, 64, 127, 128, -128, -129, 255, 256, 32767, 32768, -32768, 65535, 65536,
        Integer.MAX_VALUE, Integer.MIN_VALUE, Integer.MIN_VALUE + 1, 0x12345678, 0xDEADBEEF};
    private static final long[] LONGS = {0, 1, -1, 2, -2, 31, 63, 64, 65, 1L << 31, 1L << 32, -(1L << 31), -(1L << 32), Long.MAX_VALUE, Long.MIN_VALUE,
        Long.MIN_VALUE + 1, 0x123456789ABCDEFL, 0xDEADBEEFCAFEBABEL};
    private static final float[] FLOATS = {0f, -0f, 1f, -1f, 0.1f, 1e10f, -1e10f, 1e30f, Float.MIN_VALUE, Float.MAX_VALUE, Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY};
    private static final double[] DOUBLES = {0d, -0d, 1d, -1d, 0.1d, 1e10d, -1e10d, 1e300d, Double.MIN_VALUE, Double.MAX_VALUE, Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY};

    private static long hash;

    private static void add(long value) {
        hash = hash * 1000003 + value;
    }

    private static void add(Object value) {
        add(String.valueOf(value).hashCode());
    }

    private interface Body {
        void run() throws Throwable;
    }

    private static void group(String name, Body body) {
        hash = 17;
        try {
            body.run();
        } catch (Throwable problem) {
            add(problem.getClass().getName());
        }
        System.out.println(name + " " + Long.toHexString(hash));
    }

    /** The kind of exception of the body, and where in this file it was thrown. */
    private static void fails(Body body) {
        try {
            body.run();
            add("nothing");
        } catch (Throwable problem) {
            add(problem.getClass().getName());
            for (StackTraceElement element : problem.getStackTrace()) {
                if (element.getClassName().startsWith("BytecodeCompare")) {
                    add(element.getLineNumber());
                    break;
                }
            }
        }
    }

    // Numbers

    private static void ints() {
        for (int a : INTS) {
            add(-a); add(~a); add((byte) a); add((char) a); add((short) a); add((long) a); add((float) a); add((double) a);
            int counter = a;
            counter++; add(counter); counter += 100; add(counter); counter -= 128; add(counter); counter += 30000; add(counter); counter -= 32768; add(counter);
            for (int b : INTS) {
                add(a + b); add(a - b); add(a * b); add(a & b); add(a | b); add(a ^ b); add(a << b); add(a >> b); add(a >>> b);
                if (b != 0) { add(a / b); add(a % b); }
                add((a < b ? 1 : 0) + (a <= b ? 2 : 0) + (a > b ? 4 : 0) + (a >= b ? 8 : 0) + (a == b ? 16 : 0) + (a != b ? 32 : 0));
            }
            add((a < 0 ? 1 : 0) + (a <= 0 ? 2 : 0) + (a > 0 ? 4 : 0) + (a >= 0 ? 8 : 0) + (a == 0 ? 16 : 0) + (a != 0 ? 32 : 0));
        }
        for (int b : new int[] {0}) { fails(() -> add(1 / b)); fails(() -> add(1 % b)); }
    }

    private static void longs() {
        for (long a : LONGS) {
            add(-a); add(~a); add((int) a); add((byte) a); add((float) a); add((double) a);
            for (int b : INTS) { add(a << b); add(a >> b); add(a >>> b); }
            for (long b : LONGS) {
                add(a + b); add(a - b); add(a * b); add(a & b); add(a | b); add(a ^ b); add(Long.compare(a, b));
                if (b != 0) { add(a / b); add(a % b); }
                add((a < b ? 1 : 0) + (a <= b ? 2 : 0) + (a > b ? 4 : 0) + (a >= b ? 8 : 0) + (a == b ? 16 : 0));
            }
        }
        for (long b : new long[] {0}) { fails(() -> add(1 / b)); fails(() -> add(1 % b)); }
    }

    private static void floats() {
        for (float a : FLOATS) {
            add((int) a); add((long) a); add(Double.doubleToLongBits(a)); add(Float.floatToIntBits(-a));
            for (float b : FLOATS) {
                add(Float.floatToIntBits(a + b)); add(Float.floatToIntBits(a - b)); add(Float.floatToIntBits(a * b)); add(Float.floatToIntBits(a / b)); add(Float.floatToIntBits(a % b));
                add((a < b ? 1 : 0) + (a <= b ? 2 : 0) + (a > b ? 4 : 0) + (a >= b ? 8 : 0) + (a == b ? 16 : 0));
            }
        }
        for (double a : DOUBLES) {
            add((int) a); add((long) a); add(Float.floatToIntBits((float) a));
            for (double b : DOUBLES) {
                add(Double.doubleToLongBits(a + b)); add(Double.doubleToLongBits(a - b)); add(Double.doubleToLongBits(a * b)); add(Double.doubleToLongBits(a / b)); add(Double.doubleToLongBits(a % b));
                add((a < b ? 1 : 0) + (a <= b ? 2 : 0) + (a > b ? 4 : 0) + (a >= b ? 8 : 0) + (a == b ? 16 : 0));
            }
        }
    }

    private static int dense(int value) {
        switch (value) { case -2: return 5; case -1: return 6; case 0: return 7; case 1: return 8; case 2: return 9; case 4: return 10; default: return 11; }
    }

    private static int low(int value) {
        switch (value) { case Integer.MIN_VALUE: return 1; case Integer.MIN_VALUE + 1: return 2; case Integer.MIN_VALUE + 2: return 3; default: return 4; }
    }

    private static int high(int value) {
        switch (value) { case Integer.MAX_VALUE: return 1; case Integer.MAX_VALUE - 1: return 2; case Integer.MAX_VALUE - 2: return 3; default: return 4; }
    }

    private static int sparse(int value) {
        switch (value) { case Integer.MIN_VALUE: return 1; case -1000: return 2; case -1: return 3; case 0: return 4; case 255: return 5; case 65536: return 6; case Integer.MAX_VALUE: return 7; default: return 8; }
    }

    private static int single(int value) {
        switch (value) { case 77777: return 1; default: return 2; }
    }

    private static int text(String value) {
        switch (value) { case "one": return 1; case "two": return 2; case "Aa": return 3; case "BB": return 4; case "": return 5; default: return 6; }
    }

    private enum Color { RED, GREEN, BLUE }

    private static void switches() {
        for (int value = -300; value < 300; value++) { add(dense(value)); add(sparse(value)); add(single(value)); }
        for (int value : INTS) for (int near = -3; near <= 3; near++) { add(dense(value + near)); add(low(value + near)); add(high(value + near)); add(sparse(value + near)); add(single(value + near)); }
        add(single(77777)); add(sparse(-1000)); add(sparse(-1001)); add(sparse(-999));
        for (String value : new String[] {"one", "two", "three", "Aa", "BB", "C#", ""}) add(text(value));
        fails(() -> text(null));
        for (Color color : Color.values()) {
            switch (color) { case RED: add(1); break; case BLUE: add(2); break; default: add(3); }
        }
    }

    // Fields

    private static class Fields {
        boolean flag; byte small; char letter; short half; int whole; long wide; float real; double big; Object object; int[] array;
        volatile boolean vflag; volatile byte vsmall; volatile char vletter; volatile short vhalf; volatile int vwhole; volatile long vwide; volatile float vreal; volatile double vbig; volatile Object vobject;
        static boolean sflag; static byte ssmall; static char sletter; static short shalf; static int swhole; static long swide; static float sreal; static double sbig; static Object sobject;
        static volatile int vswhole; static volatile long vswide; static volatile Object vsobject; static volatile double vsbig;
        final int fixed;
        Fields(int fixed) { this.fixed = fixed; }

        void set(int value) {
            flag = (value & 1) != 0; small = (byte) value; letter = (char) value; half = (short) value; whole = value; wide = value * 0x100000001L; real = value; big = value / 3.0; object = "o" + value; array = new int[] {value};
            vflag = !flag; vsmall = small; vletter = letter; vhalf = half; vwhole = whole; vwide = wide; vreal = real; vbig = big; vobject = object;
            sflag = flag; ssmall = small; sletter = letter; shalf = half; swhole = whole; swide = wide; sreal = real; sbig = big; sobject = object;
            vswhole = whole; vswide = wide; vsobject = object; vsbig = big;
        }

        void read() {
            add(flag ? 1 : 0); add(small); add(letter); add(half); add(whole); add(wide); add(Float.floatToIntBits(real)); add(Double.doubleToLongBits(big)); add(object); add(array[0]);
            add(vflag ? 1 : 0); add(vsmall); add(vletter); add(vhalf); add(vwhole); add(vwide); add(Float.floatToIntBits(vreal)); add(Double.doubleToLongBits(vbig)); add(vobject);
            add(sflag ? 1 : 0); add(ssmall); add(sletter); add(shalf); add(swhole); add(swide); add(Float.floatToIntBits(sreal)); add(Double.doubleToLongBits(sbig)); add(sobject);
            add(vswhole); add(vswide); add(vsobject); add(Double.doubleToLongBits(vsbig)); add(fixed);
        }
    }

    private static class Failing {
        static int value = Integer.parseInt("not a number");
    }

    private static void fields() {
        Fields fields = new Fields(9);
        fields.read();
        for (int value : INTS) { fields.set(value); fields.read(); fields.whole++; fields.small += 100; fields.letter--; fields.wide *= 3; Fields.swhole--; fields.vwhole++; fields.read(); }
        Fields none = fields.whole == 12345 ? fields : null;
        fails(() -> add(none.whole)); fails(() -> add(none.wide)); fails(() -> add(none.object)); fails(() -> none.whole = 1); fails(() -> none.wide = 1); fails(() -> none.object = ""); fails(() -> add(none.vwhole)); fails(() -> none.vwide++);
        fails(() -> add(Failing.value)); fails(() -> add(Failing.value));
    }

    // Arrays

    private static void arrays() {
        for (int length : new int[] {0, 1, 7, 100}) {
            boolean[] flags = new boolean[length]; byte[] bytes = new byte[length]; char[] chars = new char[length]; short[] shorts = new short[length];
            int[] ints = new int[length]; long[] longs = new long[length]; float[] floats = new float[length]; double[] doubles = new double[length]; Object[] objects = new Object[length]; String[][] strings = new String[length][2];
            add(flags.length + bytes.length + chars.length + shorts.length + ints.length + longs.length + floats.length + doubles.length + objects.length + strings.length);
            for (int i = 0; i < length; i++) {
                int value = i * 77777 - 1000000;
                flags[i] = (value & 1) != 0; bytes[i] = (byte) value; chars[i] = (char) value; shorts[i] = (short) value; ints[i] = value; longs[i] = value * 99999999L; floats[i] = value; doubles[i] = value / 7.0; objects[i] = i % 3 == 0 ? null : "v" + value; strings[i][1] = "s" + i;
                bytes[i] += 3; chars[i]++; shorts[i] *= 3; ints[i] <<= 3; longs[i] ^= value;
            }
            add(Arrays.hashCode(flags)); add(Arrays.hashCode(bytes)); add(Arrays.hashCode(chars)); add(Arrays.hashCode(shorts)); add(Arrays.hashCode(ints)); add(Arrays.hashCode(longs)); add(Arrays.hashCode(floats)); add(Arrays.hashCode(doubles)); add(Arrays.hashCode(objects)); add(Arrays.deepHashCode(strings));
            for (int index : new int[] {-1, length, Integer.MAX_VALUE, Integer.MIN_VALUE}) {
                fails(() -> add(flags[index] ? 1 : 0)); fails(() -> add(bytes[index])); fails(() -> add(chars[index])); fails(() -> add(shorts[index])); fails(() -> add(ints[index])); fails(() -> add(longs[index])); fails(() -> add(Float.floatToIntBits(floats[index]))); fails(() -> add(Double.doubleToLongBits(doubles[index]))); fails(() -> add(objects[index]));
                fails(() -> flags[index] = true); fails(() -> bytes[index] = 1); fails(() -> chars[index] = 1); fails(() -> shorts[index] = 1); fails(() -> ints[index] = 1); fails(() -> longs[index] = 1); fails(() -> floats[index] = 1); fails(() -> doubles[index] = 1); fails(() -> objects[index] = ""); fails(() -> objects[index] = null);
            }
        }
        int[] none = INTS.length == 0 ? INTS : null; Object[] noObjects = INTS.length == 0 ? new Object[0] : null;
        fails(() -> add(none.length)); fails(() -> add(none[0])); fails(() -> none[0] = 1); fails(() -> noObjects[0] = "");
        for (int size : new int[] {-1, Integer.MIN_VALUE}) { fails(() -> add(new int[size].length)); fails(() -> add(new String[size].length)); fails(() -> add(new int[2][size].length)); }
        Object[] numbers = new Integer[3]; numbers[0] = 5; numbers[1] = null; fails(() -> numbers[2] = "text"); fails(() -> numbers[2] = new Object()); add(Arrays.toString(numbers));
        Object[] sequences = new CharSequence[2]; sequences[0] = "a"; sequences[1] = new StringBuilder("b"); fails(() -> sequences[0] = 1); add(Arrays.toString(sequences));
        Object[] nested = new Object[][] {new String[] {"x"}, new Integer[] {1}}; fails(() -> nested[0] = "y"); fails(() -> nested[0] = new int[1]); nested[0] = new int[1][]; add(nested.length);
        int[][][] cube = new int[3][4][5]; cube[2][3][4] = 6; add(Arrays.deepHashCode(cube)); add(new int[2][3][].length);
    }

    private static void copies() {
        int[] ints = new int[50]; for (int i = 0; i < 50; i++) ints[i] = i * i;
        for (int from = 0; from < 20; from += 3) for (int to = 0; to < 20; to += 4) for (int length : new int[] {0, 1, 5, 17}) {
            int[] copy = ints.clone(); System.arraycopy(copy, from, copy, to, length); add(Arrays.hashCode(copy));
            byte[] bytes = new byte[50]; new Random(from).nextBytes(bytes); System.arraycopy(bytes, from, bytes, to, length); add(Arrays.hashCode(bytes));
            String[] strings = new String[50]; for (int i = 0; i < 50; i++) strings[i] = "" + i; System.arraycopy(strings, from, strings, to, length); add(Arrays.hashCode(strings));
            Object[] objects = new Object[50]; System.arraycopy(strings, from, objects, to, length); add(Arrays.hashCode(objects));
            long[] longs = new long[50]; longs[from] = from; System.arraycopy(longs, from, longs, to, length); add(Arrays.hashCode(longs));
        }
        Object[] mixed = {"a", "b", 1, "c"}; String[] target = new String[4]; fails(() -> System.arraycopy(mixed, 0, target, 0, 4)); add(Arrays.toString(target));
        fails(() -> System.arraycopy(ints, 0, new long[50], 0, 1)); fails(() -> System.arraycopy(ints, 0, mixed, 0, 1)); fails(() -> System.arraycopy("text", 0, ints, 0, 1)); fails(() -> System.arraycopy(ints, 0, "text", 0, 1));
        fails(() -> System.arraycopy(null, 0, ints, 0, 1)); fails(() -> System.arraycopy(ints, 0, null, 0, 1));
        for (int[] bad : new int[][] {{-1, 0, 1}, {0, -1, 1}, {0, 0, -1}, {50, 0, 1}, {0, 50, 1}, {49, 0, 2}, {0, 49, 2}, {1, 1, Integer.MAX_VALUE}, {Integer.MAX_VALUE, 0, 1}}) {
            fails(() -> System.arraycopy(ints, bad[0], ints, bad[1], bad[2])); fails(() -> System.arraycopy(mixed, bad[0], mixed, bad[1], bad[2]));
        }
        System.arraycopy(ints, 50, ints, 50, 0); System.arraycopy(mixed, 4, mixed, 4, 0);
        add(Arrays.hashCode(Arrays.copyOf(mixed, 6))); add(Arrays.hashCode(ints));
    }

    // Classes and calls

    private interface Shape { int area(); default int twice() { return 2 * helper(); } private int helper() { return area() + 1; } static Shape of(int side) { return () -> side; } }
    private interface Named { default String name() { return "named " + hashCodeText(); } String hashCodeText(); }
    private abstract static class Base implements Shape { protected int side; Base(int side) { this.side = side; init(); } void init() { side++; } abstract int extra(); public int area() { return side * side + extra(); } }
    private static class Square extends Base implements Named { int count; Square(int side) { super(side); count += 5; } int extra() { return count; } void init() { super.init(); count = 100; } public String hashCodeText() { return "square"; } }
    private static final class Unit extends Square { Unit() { super(0); } @Override public int area() { return super.area() + 1; } @Override public String name() { return super.name() + "!"; } }
    private static class Circle implements Shape, Comparable<Circle> { final int radius; Circle(int radius) { this.radius = radius; } public int area() { return 3 * radius * radius; } public int twice() { return -Shape.super.twice(); } public int compareTo(Circle other) { return radius - other.radius; } private int secret() { return radius ^ 0x55; } }

    private static long many(int a, long b, double c, Object d, byte e, long f, float g, short h, boolean i, char j) {
        long sum = a + b + (long) c + d.hashCode() + e; { long x = f; int y = (int) g; sum += x * y; } { double x = h; sum += (long) x; } return i ? sum + j : sum - j;
    }

    private static byte narrowByte(int value) { return (byte) value; }
    private static char narrowChar(int value) { return (char) value; }
    private static short narrowShort(int value) { return (short) value; }
    private static boolean odd(int value) { return (value & 1) == 1; }

    private static void calls() {
        List<Shape> shapes = List.of(new Square(3), new Unit(), new Circle(4), Shape.of(7), new Circle(-5));
        for (int round = 0; round < 50; round++) for (Shape shape : shapes) { add(shape.area()); add(shape.twice()); if (shape instanceof Named) add(((Named) shape).name()); if (shape instanceof Circle) { add(((Circle) shape).secret()); add(((Circle) shape).compareTo(new Circle(round))); } }
        for (int value : INTS) { add(narrowByte(value)); add(narrowChar(value)); add(narrowShort(value)); add(odd(value) ? 1 : 0); add(many(value, value * 5L, value / 2.0, "d" + value, (byte) value, value, value, (short) value, odd(value), (char) value)); }
        Shape noShape = INTS.length == 0 ? shapes.get(0) : null; Circle noCircle = null; Square noSquare = null;
        fails(() -> noShape.area()); fails(() -> noCircle.area()); fails(() -> noCircle.secret()); fails(() -> noSquare.extra()); fails(() -> noShape.equals(null)); fails(() -> noShape.getClass());
        Object[] things = {"text", 1, 2L, new int[0], new String[0], new Object[0], new int[0][], new Square(1), new Circle(1), new ArrayList<>(), null, Color.RED, new StringBuilder()};
        for (Object thing : things) {
            add((thing instanceof String ? 1 : 0) + (thing instanceof Number ? 2 : 0) + (thing instanceof int[] ? 4 : 0) + (thing instanceof Object[] ? 8 : 0) + (thing instanceof Shape ? 16 : 0) + (thing instanceof Comparable ? 32 : 0) + (thing instanceof Cloneable ? 64 : 0) + (thing instanceof CharSequence[] ? 128 : 0) + (thing instanceof Base ? 256 : 0) + (thing instanceof List ? 512 : 0));
            for (int again = 0; again < 2; again++) { fails(() -> add(((Shape) thing).area())); fails(() -> add(((String) thing).length())); fails(() -> add(((Object[]) thing).length)); fails(() -> add(((Base) thing).side)); fails(() -> add(((Comparable<?>) thing).getClass().getName())); fails(() -> add(((CharSequence[]) thing).length)); }
            if (thing != null) { add(thing.getClass().getName()); add(thing.getClass().isArray() ? 1 : 0); add(thing.getClass().getComponentType()); add(thing.getClass().isInstance("x") ? 1 : 0); add(String.class.isInstance(thing) ? 1 : 0); add(Shape.class.isInstance(thing) ? 1 : 0); add(thing.getClass().getSuperclass()); }
        }
        add(String.class.isInstance(null) ? 1 : 0); add(int.class.isPrimitive() ? 1 : 0); add(int[].class.getName()); add(void.class.getName());
        fails(() -> deep(0)); add(recursive(500));
        Object same = new Object(); add(same.hashCode() == System.identityHashCode(same) ? 1 : 0); int before = same.hashCode(); System.gc(); add(before == same.hashCode() ? 1 : 0);
    }

    private static int recursive(int depth) { return depth == 0 ? 1 : (recursive(depth - 1) * 31 + depth); }
    private static int deep(int depth) { return deep(depth + 1) + 1; }

    // Exceptions

    private static int unwind(int kind) throws Exception {
        int state = 1;
        try {
            try { state *= 3; if (kind == 1) throw new IllegalStateException("one"); if (kind == 2) throw new java.io.IOException("two"); if (kind == 3) add(INTS[INTS.length]); if (kind == 4) return state; state *= 5; }
            catch (IllegalStateException problem) { state *= 7; add(problem.getMessage()); if (kind == 1) throw new RuntimeException(problem); }
            finally { state *= 11; add(state); }
        } catch (ArrayIndexOutOfBoundsException problem) { state *= 13; }
        finally { add(state + 1); }
        return state;
    }

    private static void exceptions() {
        for (int round = 0; round < 30; round++) for (int kind = 0; kind < 6; kind++) { int k = kind; fails(() -> add(unwind(k))); }
        try { try { throw new Error("a"); } finally { add(1); } } catch (Error error) { add(error.getMessage()); add(error.getStackTrace()[0].getMethodName()); }
        fails(() -> { throw null; });
    }

    // Locks

    private static final class Counter {
        private int count; private static int total; private long wide;
        synchronized void increment() { count++; }
        synchronized int get() { return count; }
        synchronized long wide() { return wide += 3; }
        synchronized int nested(int depth) { return depth == 0 ? count : nested(depth - 1) + 1; }
        synchronized void fail() { throw new IllegalStateException(); }
        static synchronized int next() { return ++total; }
        void block(int times) { for (int i = 0; i < times; i++) synchronized (this) { count += 2; synchronized (this) { count--; } } }
        int leave(boolean early) { synchronized (this) { if (early) return count; count++; } return -count; }
    }

    private static void locks() throws Exception {
        Counter counter = new Counter();
        for (int i = 0; i < 100; i++) { counter.increment(); add(counter.nested(5)); add(counter.wide()); add(Counter.next()); add(counter.leave(i % 2 == 0)); fails(counter::fail); }
        add(Thread.holdsLock(counter) ? 1 : 0);
        fails(counter::notify); fails(() -> counter.wait(1)); Counter none = null; fails(() -> { synchronized (none) { add(1); } }); fails(none::increment);
        Thread[] threads = new Thread[4]; Counter shared = new Counter(); CountDownLatch start = new CountDownLatch(1);
        for (int i = 0; i < threads.length; i++) { threads[i] = new Thread(() -> { try { start.await(); } catch (InterruptedException e) { return; } for (int n = 0; n < 5000; n++) { shared.increment(); shared.block(2); Counter.next(); } }); threads[i].start(); }
        start.countDown(); for (Thread thread : threads) thread.join();
        add(shared.get()); add(Counter.next());
        // A waiting thread and a waking one, in turn.
        int[] turn = {0};
        Thread other = new Thread(() -> { for (int i = 0; i < 200; i++) synchronized (turn) { while (turn[0] % 2 == 0) try { turn.wait(); } catch (InterruptedException e) { return; } turn[0]++; turn.notifyAll(); } });
        other.start();
        for (int i = 0; i < 200; i++) synchronized (turn) { while (turn[0] % 2 == 1) turn.wait(); turn[0]++; turn.notifyAll(); }
        other.join(); add(turn[0]);
    }

    // The collector: objects that move, old objects that point to new ones, races for memory

    private static final class Node { Node left, right; int value; Object[] extra; Node(int value) { this.value = value; } }

    private static long sum(Node node) { return node == null ? 1 : node.value + 3 * sum(node.left) + 7 * sum(node.right) + (node.extra == null ? 0 : node.extra.length + ((String) node.extra[0]).length()); }

    private static Node tree(int depth, Random random) { Node node = new Node(random.nextInt()); if (depth > 0) { node.left = tree(depth - 1, random); node.right = tree(depth - 1, random); } if (depth % 3 == 0) { node.extra = new Object[random.nextInt(5) + 1]; node.extra[0] = "e" + node.value; } return node; }

    private static final Object[] old = new Object[2000];
    private static final AtomicInteger finalized = new AtomicInteger();

    @SuppressWarnings({"deprecation", "removal"})
    private static final class Finalized { @Override protected void finalize() { finalized.incrementAndGet(); } }

    private static void memory() throws Exception {
        Random random = new Random(5);
        Node kept = tree(10, random); System.gc(); System.gc();
        for (int round = 0; round < 40; round++) {
            Node fresh = tree(9, random); Node at = kept; while (at.left != null && random.nextInt(8) != 0) at = random.nextBoolean() ? at.left : at.right; at.left = fresh.left; at.value ^= round;
            for (int i = 0; i < 500; i++) old[random.nextInt(old.length)] = new int[] {i, round};
            Object[] copy = new Object[200]; System.arraycopy(old, 100, copy, 0, 200); System.arraycopy(copy, 0, old, 700, 200); Object[] clone = old.clone(); System.arraycopy(clone, 0, old, 0, 1000);
            long total = 0; for (Object item : old) if (item != null) total = total * 31 + ((int[]) item)[0] + ((int[]) item)[1]; add(total); add(sum(kept));
        }
        for (int i = 0; i < 300; i++) new Finalized();
        for (int i = 0; i < 100 && finalized.get() < 300; i++) { System.gc(); System.runFinalization(); Thread.sleep(5); }
        add(finalized.get() >= 299 ? 1 : 0);
        long[] sums = new long[4]; Thread[] threads = new Thread[4];
        for (int t = 0; t < 4; t++) { int id = t; threads[t] = new Thread(() -> { Random own = new Random(id); for (int i = 0; i < 30; i++) sums[id] = sums[id] * 31 + sum(tree(9, own)); }); threads[t].start(); }
        for (int t = 0; t < 4; t++) { threads[t].join(); add(sums[t]); }
        try { add(new long[Integer.MAX_VALUE].length); } catch (OutOfMemoryError error) { add("too large"); }
    }

    // Calls of every kind while another thread keeps stopping this one for the collector

    private static long busy(int id) throws Throwable {
        MethodHandle area = MethodHandles.lookup().findVirtual(Shape.class, "area", MethodType.methodType(int.class)); Counter counter = new Counter(); Shape[] shapes = {new Square(id), new Circle(id), Shape.of(id)}; long total = id;
        for (int i = 0; i < 6000; i++) {
            Shape shape = shapes[i % 3]; int captured = i; IntBinaryOperator operator = (a, b) -> a * captured + b;
            total = total * 31 + operator.applyAsInt(id, i) + (int) area.invokeExact(shape) + shape.twice() + ("n" + i + '/' + total).length();
            counter.increment(); total += counter.nested(3) + counter.wide() + recursive(4) + sparse(i) + dense(i % 7);
        }
        return total;
    }

    private static void races() throws Exception {
        long[] totals = new long[4]; Thread[] threads = new Thread[4]; AtomicInteger running = new AtomicInteger(threads.length);
        for (int t = 0; t < threads.length; t++) { int id = t; threads[t] = new Thread(() -> { try { totals[id] = busy(id); } catch (Throwable problem) { totals[id] = -1; } finally { running.decrementAndGet(); } }); threads[t].start(); }
        while (running.get() > 0) { System.gc(); Thread.sleep(1); }
        for (int t = 0; t < threads.length; t++) { threads[t].join(); add(totals[t]); }
    }

    // Lambdas, method handles, strings, collections

    private int handled; private static volatile long shared;

    private static void dynamic() throws Throwable {
        IntBinaryOperator plus = Integer::sum; int captured = 5; IntBinaryOperator more = (a, b) -> a * b + captured; Supplier<List<String>> maker = ArrayList::new; Function<Object, String> show = Object::toString;
        for (int a : INTS) { add(plus.applyAsInt(a, 3)); add(more.applyAsInt(a, a)); add(show.apply(a)); long wide = a; double real = a; Supplier<String> text = () -> wide + "/" + real + captured; add(text.get()); }
        add(maker.get().size()); fails(() -> show.apply(null));
        MethodHandles.Lookup lookup = MethodHandles.lookup();
        MethodHandle length = lookup.findVirtual(String.class, "length", MethodType.methodType(int.class)); MethodHandle max = lookup.findStatic(Math.class, "max", MethodType.methodType(long.class, long.class, long.class)); MethodHandle area = lookup.findVirtual(Shape.class, "area", MethodType.methodType(int.class)); MethodHandle make = lookup.findConstructor(Circle.class, MethodType.methodType(void.class, int.class));
        for (int i = 0; i < 40; i++) { add((int) length.invokeExact("x".repeat(i))); add((long) max.invokeExact((long) i, 20L)); Shape circle = (Circle) make.invokeExact(i); add((int) area.invokeExact(circle)); add(length.invoke((Object) ("y" + i))); }
        fails(() -> length.invoke(5)); fails(() -> add((int) length.invokeExact((String) null))); fails(() -> length.invokeExact(5));
        VarHandle handle = lookup.findVarHandle(BytecodeCompare.class, "handled", int.class); VarHandle wide = lookup.findStaticVarHandle(BytecodeCompare.class, "shared", long.class); BytecodeCompare target = new BytecodeCompare();
        for (int i = 0; i < 40; i++) { handle.set(target, i); add(handle.compareAndSet(target, i, i + 7) ? 1 : 0); add(handle.compareAndSet(target, i, 1) ? 1 : 0); add((int) handle.getAndAdd(target, 3)); add((int) handle.getVolatile(target)); add((long) wide.getAndAdd(5L)); wide.setVolatile(shared * 2); add(shared); }
        ThreadLocal<int[]> local = ThreadLocal.withInitial(() -> new int[1]); for (int i = 0; i < 50; i++) add(++local.get()[0]);
        StringBuilder builder = new StringBuilder(); for (int i = 0; i < 300; i++) builder.append(i).append((char) (0x3040 + i)).append(i * 0.5).append(i % 2 == 0).append((Object) null); add(builder.toString()); add(builder.reverse().toString()); add(builder.indexOf("lun")); add("a\u3042b".toUpperCase()); add(String.format("%05d|%-6s|%.3f", 42, "ab", Math.PI)); add("x,y,,z".split(",").length); add("aXbXc".replace("X", "--")); add(Object.class); add(MethodType.methodType(int.class));
        Map<String, Integer> map = new HashMap<>(); Map<Integer, String> tree = new TreeMap<>(); Map<Object, Object> linked = new LinkedHashMap<>(16, 0.75f, true); Random random = new Random(1);
        for (int i = 0; i < 2000; i++) { int key = random.nextInt(500); map.merge("k" + key, i, Integer::sum); tree.put(key, "t" + i); linked.put(key, i); if (i % 5 == 0) { map.remove("k" + (key / 2)); tree.remove(key / 3); linked.get(key / 4); } }
        add(new TreeMap<>(map)); add(tree); add(linked); add(map.values().stream().mapToInt(Integer::intValue).filter(v -> v % 3 == 0).sorted().limit(50).sum());
        List<String> sorted = new ArrayList<>(map.keySet()); sorted.sort(null); add(sorted); fails(() -> { for (String key : map.keySet()) map.remove(key + "x", 1); for (String key : map.keySet()) map.put(key + "new", 1); });
    }

    public static void main(String[] arguments) {
        // Several rounds, because the first use of a field, class or method takes a path of its own.
        for (int round = 1; round <= 3; round++) {
            group("ints", BytecodeCompare::ints); group("longs", BytecodeCompare::longs); group("floats", BytecodeCompare::floats); group("switches", BytecodeCompare::switches);
            group("fields", BytecodeCompare::fields); group("arrays", BytecodeCompare::arrays); group("copies", BytecodeCompare::copies); group("calls", BytecodeCompare::calls);
            group("exceptions", BytecodeCompare::exceptions); group("locks", BytecodeCompare::locks); group("memory", BytecodeCompare::memory); group("races", BytecodeCompare::races); group("dynamic", BytecodeCompare::dynamic);
        }
    }
}
