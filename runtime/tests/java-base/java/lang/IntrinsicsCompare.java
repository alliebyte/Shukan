// SPDX-License-Identifier: MPL-2.0
//
//  IntrinsicsCompare.java
//  Shukan
//
//  Calls every method of java.base for which the runtime's VM has a native version (the list in
//  FastIntrinsics.h, see runtime/patches/openj9/0006-fast-bytecode-loop.patch) with ordinary,
//  extreme and wrong arguments, and prints one checksum per group. Two Java VMs must print the same
//  text; 50-build-selftest.sh compares the runtime's own VM with the unmodified JDK that built it.
//  It is in java.lang, through --patch-module, because most of these methods are not public.
//

package java.lang;

import java.lang.ref.WeakReference;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Random;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReferenceArray;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import jdk.internal.misc.Unsafe;
import jdk.internal.util.Preconditions;

public final class IntrinsicsCompare {
    private IntrinsicsCompare() { }

    private static final int[] INDEXES = {-1, 0, 1, 2, 3, 5, 8, 15, 16, 17, 40, 299, 300, 301, 1 << 30, Integer.MAX_VALUE - 1, Integer.MAX_VALUE, Integer.MIN_VALUE};
    private static final int[] CHARS = {0, 8, 9, 10, 13, 14, 27, 28, 31, 32, '0', '9', ':', '@', 'A', 'I', 'Z', '[', '`', 'a', 'i', 'z', '{', 127, 128, 0x85, 0xA0, 0xAA, 0xB5, 0xC0, 0xD7, 0xDF, 0xE0, 0xF7, 0xFF,
        0x100, 0x130, 0x131, 0x141, 0x178, 0x3B1, 0x661, 0x2003, 0x3042, 0xD801, 0xDC00, 0xFFFF, 0x10000, 0x10400, 0x1D7CE, 0x10FFFF, 0x110000, -1, Integer.MIN_VALUE, 0x10041};
    private static final String[] STRINGS = {"", "a", "b", "A", "ab", "aB", "AB", "abc", "hello world", "Hello World", "HELLO WORLD", "hello worle", "aaaaaaab", "aab", "world", "\u00E9", "\u00C9", "caf\u00E9", "CAF\u00C9", "\u00FF", "\u00B5", "\u00DF",
        "\u3042", "a\u3042", "\u3042\u3044\u3046", "caf\u00E9\u3042", "hello world\u3042", "\u0131", "\uD801\uDC00", "Aa", "BB", "AaAa", "BBBB", "AaBB", "0123456789abcdef", "0123456789abcdef0", "0123456789abcde\u00FF", "0123456789abcdef\u0100",
        "x".repeat(299) + "y", "x".repeat(300), "X".repeat(300), "\u3042".repeat(150), "x".repeat(299) + "\u3042"};

    private static long hash;

    private static void add(long value) { hash = hash * 1000003 + value; }
    private static void add(boolean value) { add(value ? 1 : 0); }
    private static void add(byte[] value) { add(value.length); for (byte b : value) { add(b); } }
    private static void add(char[] value) { add(value.length); for (char c : value) { add(c); } }
    private static void add(String value) {
        if (value == null) { add(-77); return; }
        add(value.length());
        for (int i = 0; i < value.length(); i++) { add(value.charAt(i)); }
    }

    private interface Body { void run() throws Throwable; }

    /** Run the body, which may fail. */
    private static void check(Body body) {
        try {
            body.run();
        } catch (Throwable problem) {
            String name = problem.getClass().getName();
            /* Which of the two it is, differs between implementations of bounds checks. */
            add(name.endsWith("IndexOutOfBoundsException") ? "bounds" : name);
        }
    }

    private static List<String> wanted = List.of();

    private static void group(String name, Body body) {
        if (!wanted.isEmpty() && !wanted.contains(name)) { return; }
        hash = 17;
        check(body);
        System.out.println(name + " " + Long.toHexString(hash));
    }

    /** The bytes of a string as they are in it, but in an array of its own. */
    private static byte[] bytes(String text) { return text.value().clone(); }

    private static byte[][] latin1() {
        List<byte[]> all = new ArrayList<>();
        for (String text : STRINGS) { if (text.coder() == 0) { all.add(bytes(text)); } }
        return all.toArray(new byte[0][]);
    }

    /** UTF-16 bytes, some of them of text that would fit Latin-1. */
    private static byte[][] utf16() {
        byte[][] all = new byte[STRINGS.length][];
        for (int i = 0; i < all.length; i++) {
            char[] chars = STRINGS[i].toCharArray();
            all[i] = new byte[chars.length * 2];
            for (int j = 0; j < chars.length; j++) { StringUTF16.putChar(all[i], j, chars[j]); }
        }
        return all;
    }

    private static void strings() {
        for (String text : STRINGS) {
            add(text); add(text.isLatin1()); add(text.coder()); add(text.isEmpty());
            add(new String(text).hashCode()); add(text.hashCode()); add(text.hashCode());
            add(text.equals(null)); add(text.equals((Object) 5)); add(text.equals((Object) text.toCharArray()));
            add(text.toLowerCase()); add(text.toUpperCase()); add(text.toLowerCase(Locale.ROOT)); add(text.toLowerCase(new Locale("tr")) == text);
            add(text.toLowerCase(Locale.ROOT) == text);
            for (char c : new char[] {'a', 'x', 'l', '\u00E9', '\u3042'}) { add(text.replace(c, 'q')); add(text.replace(c, c) == text); add(text.replace(c, '\u3042')); }
            check(() -> text.startsWith(null)); check(() -> text.startsWith(null, 0)); check(() -> text.regionMatches(0, null, 0, 0)); check(() -> text.compareTo(null)); check(() -> text.toLowerCase(null));
            for (int index : INDEXES) { check(() -> add(text.charAt(index))); }
            for (String other : STRINGS) {
                add(text.equals(other)); add(text.equals(new String(other))); add(text.startsWith(other)); add(text.endsWith(other)); add(text.compareTo(other)); add(text.indexOf(other)); add(text.lastIndexOf(other)); add(text.contains(other));
                add(text.equalsIgnoreCase(other)); add(text.compareToIgnoreCase(other));
                for (int index : new int[] {-1, 0, 1, 2, 5, 300, Integer.MAX_VALUE, Integer.MIN_VALUE}) {
                    add(text.startsWith(other, index)); add(text.indexOf(other, index));
                    for (int length : new int[] {-1, 0, 1, 3, 300, Integer.MAX_VALUE, Integer.MIN_VALUE}) {
                        add(text.regionMatches(index, other, 1, length)); add(text.regionMatches(1, other, index, length)); add(text.regionMatches(true, index, other, 0, length));
                    }
                }
            }
            for (int c : CHARS) { for (int index : INDEXES) { add(text.indexOf(c, index)); add(text.lastIndexOf(c, index)); } }
        }
        String none = null;
        check(() -> none.length()); check(() -> none.charAt(0)); check(() -> none.equals("")); check(() -> none.hashCode()); check(() -> none.isEmpty()); check(() -> none.isLatin1());
    }

    @SuppressWarnings("deprecation")
    private static void latin1Bytes() {
        byte[][] all = latin1();
        for (int c : CHARS) { add(StringLatin1.canEncode(c)); }
        for (byte[] value : all) {
            for (int index : INDEXES) {
                check(() -> add(StringLatin1.charAt(value, index))); check(() -> add(StringLatin1.getChar(value, index)));
                for (int c : CHARS) { add(StringLatin1.indexOf(value, c, index)); add(StringLatin1.lastIndexOf(value, c, index)); }
            }
            String text = new String(value, 0);
            add(StringLatin1.toLowerCase(text, value, Locale.ROOT)); add(StringLatin1.toLowerCase(text, value, Locale.ROOT) == text);
            check(() -> StringLatin1.toLowerCase(text, value, null)); check(() -> StringLatin1.toLowerCase(null, value, Locale.ROOT));
            for (char c : new char[] {'x', 'a', '\u00E9', '\u3042'}) { add(StringLatin1.replace(value, c, 'q')); add(StringLatin1.replace(value, c, '\u3042')); }
            for (byte[] other : all) {
                add(StringLatin1.compareTo(value, other));
                for (int index : new int[] {0, 1, 2, 5}) {
                    if (other.length > 0) { add(StringLatin1.indexOf(value, value.length, other, other.length, index)); add(StringLatin1.indexOf(value, value.length / 2, other, 1, index)); }
                    for (int length : new int[] {-1, 0, 1, 5, 300, Integer.MAX_VALUE}) { check(() -> add(StringLatin1.regionMatchesCI(value, index, other, 1, length))); }
                }
            }
        }
        check(() -> StringLatin1.charAt(null, 0)); check(() -> StringLatin1.getChar(null, 0)); check(() -> StringLatin1.indexOf(null, 'a', 0)); check(() -> StringLatin1.lastIndexOf(null, 'a', 0)); check(() -> StringLatin1.lastIndexOf(null, 0x3042, 0));
        check(() -> StringLatin1.indexOf(null, 0x3042, 0)); check(() -> StringLatin1.compareTo(null, all[0])); check(() -> StringLatin1.compareTo(all[0], null)); check(() -> StringLatin1.replace(null, 'a', 'b'));
        check(() -> StringLatin1.indexOf(all[3], 1, null, 1, 0)); check(() -> StringLatin1.indexOf(null, 1, all[3], 1, 0)); check(() -> StringLatin1.regionMatchesCI(null, 0, all[3], 0, 1)); check(() -> StringLatin1.regionMatchesCI(all[3], 0, null, 0, 1));
    }

    private static void copies() {
        int[] starts = {-1, 0, 1, 3, 9, 299, 300, Integer.MAX_VALUE};
        int[] lengths = {-1, 0, 1, 7, 8, 9, 16, 17, 150, 300, Integer.MAX_VALUE};
        for (byte[] value : latin1()) {
            for (int from : starts) for (int to : starts) for (int length : lengths) {
                char[] chars = new char[40]; Arrays.fill(chars, '\u1234');
                check(() -> StringLatin1.inflate(value, from, chars, to, length)); add(chars);
                byte[] bytes = new byte[81]; Arrays.fill(bytes, (byte) 0x56);
                check(() -> StringLatin1.inflate(value, from, bytes, to, length)); add(bytes);
                check(() -> add(StringCoding.hasNegatives(value, from, length)));
            }
        }
        byte[][] all = utf16();
        for (int i = 0; i < all.length; i++) {
            byte[] value = all[i]; char[] text = STRINGS[i].toCharArray();
            for (int index : INDEXES) {
                check(() -> add(StringUTF16.charAt(value, index)));
                if (index >= 0 && index < text.length) { add(StringUTF16.getChar(value, index)); }
            }
            for (int from : starts) for (int to : starts) for (int length : lengths) {
                byte[] target = new byte[40]; Arrays.fill(target, (byte) 0x56);
                check(() -> add(StringUTF16.compress(text, from, target, to, length))); add(target);
                Arrays.fill(target, (byte) 0x57);
                check(() -> add(StringUTF16.compress(value, from, target, to, length))); add(target);
            }
        }
        check(() -> StringLatin1.inflate(null, 0, new char[1], 0, 1)); check(() -> StringLatin1.inflate(new byte[1], 0, (char[]) null, 0, 1)); check(() -> StringLatin1.inflate(new byte[1], 0, (char[]) null, 0, 0));
        check(() -> add(StringUTF16.compress((char[]) null, 0, new byte[1], 0, 1))); check(() -> add(StringUTF16.compress(new char[1], 0, null, 0, 1))); check(() -> add(StringCoding.hasNegatives(null, 0, 1))); check(() -> add(StringCoding.hasNegatives(null, 0, 0)));
        check(() -> StringUTF16.charAt(null, 0));
        byte[] big = new byte[1000];
        for (int i = 0; i < 64; i++) { big[i] = -1; for (int from = 0; from < 40; from++) { add(StringCoding.hasNegatives(big, from, 30)); add(StringCoding.hasNegatives(big, from, i + 1)); } big[i] = 0; }
    }

    private static final class Text implements CharSequence {
        public int length() { return 3; }
        public char charAt(int index) { return "x\u3042z".charAt(index); }
        public CharSequence subSequence(int start, int end) { return "sub"; }
    }

    private static void builders() {
        for (String first : STRINGS) {
            for (String second : STRINGS) {
                StringBuilder builder = new StringBuilder(first);
                add(builder.length()); add(builder.isLatin1());
                add(builder.append(second) == builder); add(builder.toString()); add(builder.isLatin1());
                builder.append('c').append('\u00E9').append(second).append('\u3042').append(second).append('c'); add(builder.toString()); add(builder.length());
                StringBuffer buffer = new StringBuffer(); buffer.append(first).append('x').append(second).append(second, 0, second.length()); add(buffer.toString()); add(buffer.length());
                for (int start : new int[] {-1, 0, 1, 2, 5}) for (int end : new int[] {-1, 0, 1, 2, 5, 300}) {
                    StringBuilder range = new StringBuilder(first); range.append("tail"); range.setLength(first.length());
                    check(() -> range.append((CharSequence) second, start, end)); add(range.toString());
                }
            }
            StringBuilder builder = new StringBuilder(first);
            check(() -> builder.append((String) null)); check(() -> builder.append((CharSequence) null, 0, 2)); check(() -> builder.append(new Text(), 0, 2)); check(() -> builder.append(new Text())); check(() -> builder.append(new StringBuilder("sb"), 0, 1)); add(builder.toString());
            for (int i = 0; i < 100; i++) { builder.append((char) ('a' + i % 26)); } add(builder.toString());
            for (int capacity : INDEXES) { if (capacity < 1000) { builder.ensureCapacity(capacity); add(builder.length()); } }
            builder.trimToSize(); builder.append('!'); add(builder.toString());
            builder.setLength(0); builder.append("again").append('!'); add(builder.toString()); add(builder.reverse().toString()); add(builder.indexOf("n")); add(builder.compareTo(new StringBuilder("again")));
        }
        StringBuilder none = null;
        check(() -> none.append('c')); check(() -> none.append("c")); check(() -> none.length());
    }

    private static void appendedBuilders() {
        for (String first : STRINGS) for (String second : STRINGS) {
            StringBuilder a = new StringBuilder(first); StringBuilder b = new StringBuilder(second);
            add(a.append(b) == a); add(a.toString()); add(b.toString());
            a.append((CharSequence) second).append((CharSequence) b).append(new StringBuffer(second)).append((CharSequence) new StringBuffer(first)); add(a.toString()); add(a.length());
            a.append(a); add(a.toString()); a.append((CharSequence) a); add(a.toString()); add(a.isLatin1());
            b.setLength(0); b.append(a); b.setLength(second.length() / 2); a.append(b); add(a.toString());
            StringBuffer buffer = new StringBuffer(first); buffer.append(new StringBuffer(second)).append((CharSequence) a).append(b); add(buffer.toString());
        }
        StringBuilder builder = new StringBuilder("x");
        check(() -> builder.append((CharSequence) null)); check(() -> builder.append((StringBuffer) null)); check(() -> builder.append((Object) builder)); check(() -> builder.append(new Text())); add(builder.toString());
    }

    private static final class Cell { volatile int number = 5; volatile long wide = 1L << 40; volatile Object object = "first"; static volatile Object shared = "shared"; static volatile int sharedNumber = 3; }

    private static void unsafe() throws Throwable {
        Unsafe unsafe = Unsafe.getUnsafe();
        long number = unsafe.objectFieldOffset(Cell.class, "number"); long wide = unsafe.objectFieldOffset(Cell.class, "wide"); long object = unsafe.objectFieldOffset(Cell.class, "object");
        Object base = unsafe.staticFieldBase(Cell.class.getDeclaredField("shared")); long shared = unsafe.staticFieldOffset(Cell.class.getDeclaredField("shared")); long sharedNumber = unsafe.staticFieldOffset(Cell.class.getDeclaredField("sharedNumber"));
        Object[] objects = new Object[9]; int[] ints = new int[9]; long[] longs = new long[9];
        for (int i = 0; i < 9; i++) {
            Cell cell = new Cell(); String text = "text" + i;
            add(unsafe.compareAndSetInt(cell, number, 5, -i)); add(cell.number); add(unsafe.compareAndSetInt(cell, number, 5, 7)); add(cell.number); add(unsafe.getInt(cell, number)); add(unsafe.getIntVolatile(cell, number));
            add(unsafe.compareAndSetLong(cell, wide, 1L << 40, -1L - i)); add(cell.wide); add(unsafe.compareAndSetLong(cell, wide, 1L << 40, 7)); add(cell.wide); add(unsafe.getLong(cell, wide)); add(unsafe.getLongVolatile(cell, wide));
            add(unsafe.compareAndSetReference(cell, object, "first", text)); add((String) cell.object); add(unsafe.compareAndSetReference(cell, object, "first", null)); add((String) unsafe.getReferenceVolatile(cell, object)); unsafe.putReferenceVolatile(cell, object, "put" + i); add((String) cell.object); add((String) unsafe.getReference(cell, object));
            long at = Unsafe.ARRAY_OBJECT_BASE_OFFSET + (long) i * Unsafe.ARRAY_OBJECT_INDEX_SCALE;
            add(unsafe.compareAndSetReference(objects, at, null, text)); add(unsafe.compareAndSetReference(objects, at, null, text)); add((String) unsafe.getReferenceVolatile(objects, at)); if (i % 2 == 0) { unsafe.putReferenceVolatile(objects, at, "even" + i); }
            add(unsafe.compareAndSetInt(ints, Unsafe.ARRAY_INT_BASE_OFFSET + (long) i * Unsafe.ARRAY_INT_INDEX_SCALE, 0, ~i)); add(unsafe.compareAndSetLong(longs, Unsafe.ARRAY_LONG_BASE_OFFSET + (long) i * Unsafe.ARRAY_LONG_INDEX_SCALE, 0, ~(long) i << 33));
            Cell.shared = "shared"; Cell.sharedNumber = 3;
            add(unsafe.compareAndSetReference(base, shared, "shared", text)); add((String) Cell.shared); add((String) unsafe.getReferenceVolatile(base, shared)); unsafe.putReferenceVolatile(base, shared, "again"); add((String) Cell.shared); add(unsafe.compareAndSetInt(base, sharedNumber, 3, i)); add(Cell.sharedNumber);
        }
        add(Arrays.toString(objects)); add(Arrays.toString(ints)); add(Arrays.toString(longs));
        /* New objects into old ones, with collections in between */
        AtomicReferenceArray<int[]> old = new AtomicReferenceArray<>(1000);
        for (int i = 0; i < 200000; i++) { int[] value = {i, i + 1}; int slot = i % 1000; if (i % 3 == 0) { old.set(slot, value); } else { int[] before = old.get(slot); add(old.compareAndSet(slot, before, value)); } }
        long sum = 0; for (int i = 0; i < 1000; i++) { sum += old.get(i)[0] * 31L + old.get(i)[1]; } add(sum);
        AtomicInteger counter = new AtomicInteger(); AtomicLong wideCounter = new AtomicLong(); ConcurrentHashMap<String, Integer> counts = new ConcurrentHashMap<>();
        Thread[] threads = new Thread[4];
        for (int t = 0; t < threads.length; t++) { threads[t] = new Thread(() -> { for (int i = 0; i < 20000; i++) { counter.incrementAndGet(); wideCounter.addAndGet(i); counts.merge("key" + i % 100, 1, Integer::sum); } }); threads[t].start(); }
        for (Thread thread : threads) { thread.join(); }
        add(counter.get()); add(wideCounter.get()); add(new TreeMap<>(counts).toString());
        ThreadLocal<String> local = ThreadLocal.withInitial(() -> "initial"); add(local.get()); local.set("set"); add(local.get()); local.remove(); add(local.get());
        WeakReference<Object> weak = new WeakReference<>(objects); add(weak.refersTo(objects)); add(weak.refersTo(ints)); add(weak.refersTo(null)); weak.clear(); add(weak.refersTo(null)); add(weak.refersTo(objects)); add(weak.get() == null);
        WeakReference<Object> none = null; check(() -> none.refersTo(null));
    }

    private static void identity() {
        Object[] objects = new Object[3000]; int[] codes = new int[objects.length];
        for (int i = 0; i < objects.length; i++) {
            objects[i] = i % 5 == 0 ? new int[i % 9] : i % 5 == 1 ? new Object() : i % 5 == 2 ? new Key(i) : i % 5 == 3 ? new Object[i % 7] : new Cell();
            codes[i] = System.identityHashCode(objects[i]);
        }
        for (int round = 0; round < 3; round++) {
            for (int i = 0; i < 20000; i++) { new Key(i); byte[] garbage = new byte[100]; garbage[0] = 1; }
            System.gc();
            boolean same = true;
            for (int i = 0; i < objects.length; i++) { same &= System.identityHashCode(objects[i]) == codes[i] && (objects[i] instanceof Key || objects[i].hashCode() == codes[i]); }
            add(same);
        }
        int distinct = (int) Arrays.stream(codes).distinct().count(); add(distinct > 2900);
        add(System.identityHashCode(null)); Object none = null; check(() -> none.hashCode()); add(new Key(7).hashCode());
    }

    private static void regex() {
        String text = "<a href=\"/x/1\">One</a> <a href='/y/22'>Two \u00E9</a> 2024-05-06, 12:30; \u3042\u3044 foo.bar@example ".repeat(20);
        for (String pattern : new String[] {"(<a)\\s+(href)=([\"'])(.*?)\\3>([^<]*)</a>", "(\\d{4})-(\\d\\d)-(\\d\\d)", "\\s+", "(?i)ONE|two", "(a)|(b)|(x)|(\\d+)", "^", "$", "(?<year>\\d+)(?=-)", "\\p{L}+", "[^\\x00-\\x7F]", "(((((((((((o)))))))))))", "(x+x+)+y", "nothing"}) {
            Matcher matcher = Pattern.compile(pattern).matcher(text);
            while (matcher.find()) { for (int i = 0; i <= matcher.groupCount(); i++) { add(matcher.group(i)); add(matcher.start(i)); add(matcher.end(i)); } }
            add(matcher.reset().replaceAll("[$0]")); add(matcher.replaceFirst("-")); add(matcher.matches()); add(matcher.lookingAt()); add(matcher.find(5)); add(matcher.hitEnd()); add(Pattern.compile(pattern).split(text).length);
            matcher.region(10, 60); add(matcher.find()); matcher.usePattern(Pattern.compile("(\\w)(\\w)")); add(matcher.find()); check(() -> add(matcher.group(2)));
        }
    }

    private static void characters() {
        List<Integer> all = new ArrayList<>();
        for (int c = 0; c < 0x300; c++) { all.add(c); }
        for (int c : CHARS) { all.add(c); }
        for (int c : all) {
            add(Character.toLowerCase(c)); add(Character.toUpperCase(c)); add(Character.isWhitespace(c)); add(Character.isDigit(c)); add(Character.isLetter(c)); add(Character.isLetterOrDigit(c));
            char d = (char) c;
            add(Character.toLowerCase(d)); add(Character.toUpperCase(d)); add(Character.isWhitespace(d)); add(Character.isDigit(d)); add(Character.isLetter(d)); add(Character.isLetterOrDigit(d));
            if (c >= 0 && c < 256) { CharacterData data = CharacterData.of(c); add(data.toLowerCase(c)); add(data.toUpperCase(c)); add(CharacterDataLatin1.instance.toLowerCase(c)); add(CharacterDataLatin1.instance.toUpperCase(c)); }
        }
    }

    private static void helpers() {
        for (int a : INDEXES) for (int b : INDEXES) {
            add(Math.min(a, b)); add(Math.max(a, b));
            check(() -> add(Objects.checkIndex(a, b))); check(() -> add(Preconditions.checkIndex(a, b, null)));
            check(() -> add(Preconditions.checkIndex(a, b, (kind, values) -> new IllegalStateException(kind + values))));
        }
        add(Objects.requireNonNull("text")); check(() -> Objects.requireNonNull(null));
    }

    private static class Named extends ArrayList<Object> {
        private static final long serialVersionUID = 1;
        final int size = 99; final Object[] elementData = {"mine"};
    }

    private static final class Key implements Comparable<Key> {
        final int value; Key(int value) { this.value = value; }
        @Override public int hashCode() { return value % 3; }
        @Override public boolean equals(Object other) { return other instanceof Key && ((Key) other).value == value; }
        @Override public int compareTo(Key other) { return Integer.compare(value, other.value); }
    }

    /** Strings with the same hash code: every combination of Aa and BB. */
    private static List<String> colliding(int pairs) {
        List<String> all = Collections.singletonList("");
        for (int i = 0; i < pairs; i++) { List<String> next = new ArrayList<>(); for (String text : all) { next.add(text + "Aa"); next.add(text + "BB"); } all = next; }
        return all;
    }

    private static void collections() {
        List<Object> named = new Named(); named.add("one"); check(() -> add((String) named.get(0))); check(() -> named.get(1)); check(() -> named.get(98));
        List<Object> list = new ArrayList<>(); check(() -> list.get(0));
        for (int i = 0; i < 50; i++) { list.add(i % 7 == 0 ? null : "item" + i); for (int index : INDEXES) { check(() -> add((String) list.get(index))); } }
        list.clear(); check(() -> list.get(0)); check(() -> list.get(-1));
        for (Map<Object, Object> map : List.of(new HashMap<Object, Object>(), new LinkedHashMap<Object, Object>(), new LinkedHashMap<Object, Object>(4, 0.75f, true))) {
            add(map.get("a") == null); add(map.containsKey(null));
            for (String key : STRINGS) { map.put(new String(key), key + "="); }
            for (String key : colliding(5)) { map.put(key, key + "="); }
            for (int i = 0; i < 60; i++) { map.put(new Key(i), "key" + i); map.put(i, "int" + i); map.put((long) i, "long" + i); }
            map.put(null, "null");
            for (String key : STRINGS) { add((String) map.get(key)); add((String) map.get(new String(key))); add(map.containsKey(key + "?")); }
            for (String key : colliding(5)) { add((String) map.get(key)); add((String) map.get(key + "Aa")); add((String) map.get(key.substring(2) + "Ab")); }
            for (int i = -1; i < 62; i++) { add((String) map.get(new Key(i))); add((String) map.get(i)); add((String) map.get((long) i)); }
            add((String) map.get(null)); add((String) map.getOrDefault("none", "default"));
            for (String key : colliding(5)) { map.remove(key); add(map.size()); add((String) map.get(key)); }
            /* The order of keys with the same hash code is not defined. */
            long sum = 0; for (Object key : map.keySet().toArray()) { sum += String.valueOf(map.get(key)).hashCode(); } add(sum);
            map.clear(); add(map.get("a") == null); add(map.get(null) == null);
        }
        /* Strings among keys of another kind with the same hash code */
        Map<Object, String> mixed = new HashMap<>();
        for (String key : colliding(2)) { int code = key.hashCode(); mixed.put(code, "number"); mixed.put(key, key); }
        for (String key : colliding(2)) { add(mixed.get(key)); add(mixed.get(key.hashCode())); }
    }

    private static void arrays() {
        for (int size : new int[] {0, 1, 2, 7, 8, 9, 31, 300}) {
            int[] ints = new int[size]; char[] chars = new char[size]; byte[] bytes = new byte[size]; boolean[] flags = new boolean[size]; float[] floats = new float[size]; short[] shorts = new short[size]; Object[] objects = new Object[size]; String[] texts = new String[size];
            for (int value : new int[] {0, -1, 5, Integer.MIN_VALUE, 0x12345678}) {
                Arrays.fill(ints, value); add(Arrays.hashCode(ints)); Arrays.fill(chars, (char) value); add(chars); Arrays.fill(bytes, (byte) value); add(bytes); add(Arrays.hashCode(bytes)); Arrays.fill(flags, (value & 1) == 1); add(Arrays.hashCode(flags));
                Arrays.fill(floats, value * 1.5f); add(Arrays.hashCode(floats)); Arrays.fill(shorts, (short) value); add(Arrays.hashCode(shorts));
                for (int from : INDEXES) for (int to : INDEXES) {
                    check(() -> Arrays.fill(ints, from, to, ~value)); check(() -> Arrays.fill(chars, from, to, (char) ~value)); check(() -> Arrays.fill(bytes, from, to, (byte) ~value));
                    add(Arrays.hashCode(ints)); add(Arrays.hashCode(chars)); add(Arrays.hashCode(bytes));
                }
            }
            Arrays.fill(objects, "x"); add(Arrays.hashCode(objects)); Arrays.fill(objects, null); add(Arrays.hashCode(objects)); Arrays.fill(texts, "y"); add(Arrays.hashCode(texts)); check(() -> Arrays.fill((Object[]) texts, 5)); add(Arrays.hashCode(texts)); Arrays.fill(texts, null); add(Arrays.hashCode(texts));
            for (int i = 0; i < size; i++) { ints[i] = i * 3 - 50; chars[i] = (char) (i * 3); bytes[i] = (byte) (i * 5); }
            add(Arrays.hashCode(bytes));
            for (int key = -60; key < 900; key += 1) { add(Arrays.binarySearch(ints, key)); add(Arrays.binarySearch(chars, (char) key)); }
            for (int from : INDEXES) for (int to : INDEXES) { check(() -> add(Arrays.binarySearch(ints, from, to, 1))); check(() -> add(Arrays.binarySearch(chars, from, to, 'c'))); }
            for (int i = 0; i <= size; i++) {
                int[] otherInts = ints.clone(); char[] otherChars = chars.clone(); byte[] otherBytes = bytes.clone();
                if (i < size) { otherInts[i] ^= 1 << 30; otherChars[i] ^= 1 << 14; otherBytes[i] ^= 1 << 7; }
                add(Arrays.equals(ints, otherInts)); add(Arrays.equals(chars, otherChars)); add(Arrays.equals(bytes, otherBytes));
            }
            add(Arrays.equals(ints, new int[size + 1])); add(Arrays.equals(ints, ints)); add(Arrays.equals(ints, null)); add(Arrays.equals(null, bytes)); add(Arrays.equals((char[]) null, null));
        }
        add(Arrays.hashCode((byte[]) null));
        check(() -> Arrays.fill((int[]) null, 1)); check(() -> Arrays.fill((Object[]) null, null)); check(() -> Arrays.fill((byte[]) null, 0, 0, (byte) 1)); check(() -> Arrays.fill((boolean[]) null, true)); check(() -> Arrays.binarySearch((int[]) null, 1));
    }

    private interface Get { Object get(); }
    private static class Fields implements Get {
        int number = -5; boolean flag = true; byte small = -3; char letter = '\uFFFE'; short middle = -300; float real = 1.5f; Object object = "object"; volatile int shared = 9; volatile Object sharedObject = "shared"; long wide = 1L << 40; double precise = 2.5;
        int number() { return number; } boolean flag() { return flag; } byte small() { return small; } char letter() { return letter; } short middle() { return middle; } float real() { return real; } public Object get() { return object; } int shared() { return shared; } Object sharedObject() { return sharedObject; } long wide() { return wide; } double precise() { return precise; }
        private int secret() { return number; } int viaSecret() { return secret(); }
        int numberAnd(int ignored) { return number; } Object objectAnd(long ignored, Object alsoIgnored) { return object; }
    }
    private static class Derived extends Fields { int number = 6; @Override int number() { return number; } int above() { return super.number(); } }

    private static void getters() throws Throwable {
        for (Fields fields : new Fields[] {new Fields(), new Derived(), new Fields()}) {
            for (int i = 0; i < 3; i++) {
                add(fields.number()); add(fields.flag()); add(fields.small()); add(fields.letter()); add(fields.middle()); add(Float.floatToIntBits(fields.real())); add((String) fields.get()); add((String) ((Get) fields).get()); add(fields.shared()); add((String) fields.sharedObject()); add(fields.wide()); add(Double.doubleToLongBits(fields.precise())); add(fields.viaSecret()); add(fields.numberAnd(4)); add((String) fields.objectAnd(5, null));
                fields.number--; fields.flag = !fields.flag; fields.object = "object" + i;
            }
        }
        add(new Derived().above());
        Fields none = null; check(() -> none.number()); check(() -> ((Get) none).get());
        CharSequence text = "sequence"; add(text.length()); add(text.charAt(2)); check(() -> text.charAt(8)); add(text.isEmpty());
        /* The same through reflection, method references and an interface */
        add((Integer) String.class.getMethod("length").invoke("four")); add((Boolean) String.class.getMethod("equals", Object.class).invoke("four", "four")); add((Character) String.class.getMethod("charAt", int.class).invoke("four", 1));
        Function<String, Integer> length = String::length; add(length.apply("three")); Function<Object, Integer> code = Object::hashCode; add(code.apply("three"));
        java.lang.invoke.MethodHandle at = java.lang.invoke.MethodHandles.lookup().findVirtual(String.class, "charAt", java.lang.invoke.MethodType.methodType(char.class, int.class)); add((char) at.invokeExact("three", 1)); check(() -> add((char) at.invokeExact("three", 9)));
        /* A long recursion that ends in one of the methods has to overflow the stack in an ordinary way. */
        for (int i = 0; i < 3; i++) { check(() -> deep("text", 0)); }
    }

    private static int deep(String text, int depth) { return text.charAt(depth & 3) + deep(text, depth + 1); }

    /** Random text, to reach combinations nobody thought of. */
    private static void random() {
        Random random = new Random(42);
        String alphabet = "abAB \u00E9\u00C9\u3042";
        for (int round = 0; round < 20000; round++) {
            int letters = random.nextInt(8) + 1;
            StringBuilder first = new StringBuilder(); StringBuilder second = new StringBuilder();
            for (int i = random.nextInt(20); i > 0; i--) { first.append(alphabet.charAt(random.nextInt(letters))); }
            for (int i = random.nextInt(4); i > 0; i--) { second.append(alphabet.charAt(random.nextInt(letters))); }
            String a = first.toString(); String b = second.toString();
            int index = random.nextInt(24) - 2;
            add(a.hashCode()); add(a.equals(b)); add(a.indexOf(b)); add(a.indexOf(b, index)); add(a.lastIndexOf(b)); add(a.compareTo(b)); add(a.startsWith(b, index)); add(a.regionMatches(index, b, 0, b.length())); add(a.regionMatches(true, index, b, 0, b.length())); add(a.toLowerCase()); add(a.replace('a', '\u3042')); add(a.replace(b, "-")); add(a.trim()); add(a.strip()); add(a.equalsIgnoreCase(b + a));
            add(a.split("a").length); check(() -> add(a.substring(index)));
        }
    }

    /** The arguments are the groups to run; none: all. */
    public static void main(String[] arguments) {
        wanted = Arrays.asList(arguments);
        for (int round = 0; round < 2; round++) {
            group("strings", IntrinsicsCompare::strings);
            group("latin-1 bytes", IntrinsicsCompare::latin1Bytes);
            group("copies", IntrinsicsCompare::copies);
            group("builders", IntrinsicsCompare::builders);
            group("appended builders", IntrinsicsCompare::appendedBuilders);
            group("unsafe", IntrinsicsCompare::unsafe);
            group("identity", IntrinsicsCompare::identity);
            group("regex", IntrinsicsCompare::regex);
            group("characters", IntrinsicsCompare::characters);
            group("helpers", IntrinsicsCompare::helpers);
            group("collections", IntrinsicsCompare::collections);
            group("arrays", IntrinsicsCompare::arrays);
            group("getters", IntrinsicsCompare::getters);
            group("random", IntrinsicsCompare::random);
        }
    }
}
