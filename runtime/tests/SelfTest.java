import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.channels.SelectionKey;
import java.nio.channels.Selector;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.IntStream;
import java.util.zip.CRC32;
import java.util.zip.Deflater;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;
import java.util.zip.Inflater;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * Checks that the Java runtime inside the app works, including the native parts of the
 * JDK (libjava, libzip, libnet, libnio) that are linked into the app executable.
 *
 * Run by the app through JNI: SelfTest.run(tmpDir) returns one line per check, "ok" or
 * "FAIL" followed by the name and a short detail. It uses no network beyond the loopback
 * address and writes only inside tmpDir.
 */
public final class SelfTest {
    private interface Check {
        String run() throws Exception;
    }

    private static StringBuilder report;
    private static int failures;

    private SelfTest() {
    }

    /** For running the test on the Mac: java -cp selftest.jar SelfTest [tmpDir]. */
    public static void main(String[] args) {
        System.out.print(run(args.length > 0 ? args[0] : System.getProperty("java.io.tmpdir")));
    }

    public static String run(String tmpDir) {
        report = new StringBuilder();
        failures = 0;
        long start = System.nanoTime();
        Path dir = Path.of(tmpDir);

        check("strings, collections, regex", SelfTest::basics);
        check("java.time and time zones", SelfTest::time);
        check("lambdas and string concatenation", SelfTest::lambdas);
        check("reflection", SelfTest::reflection);
        check("zip: CRC32, deflate, gzip", SelfTest::zip);
        check("files: java.io and java.nio", () -> files(dir));
        check("disk space left out, FileChannel.force", () -> diskSpace(dir));
        check("sockets on loopback (java.net)", SelfTest::sockets);
        check("channels on loopback (java.nio)", SelfTest::channels);
        check("crypto: SHA-256, AES", SelfTest::crypto);
        check("threads and locks", SelfTest::threads);
        check("interpreter speed", SelfTest::speed);

        long ms = (System.nanoTime() - start) / 1_000_000;
        report.append(failures == 0 ? "ALL OK" : failures + " FAILED").append(" in ").append(ms).append(" ms\n");
        return report.toString();
    }

    private static void check(String name, Check check) {
        try {
            report.append("ok    ").append(name).append(": ").append(check.run()).append('\n');
        } catch (Throwable t) {
            failures++;
            report.append("FAIL  ").append(name).append(": ").append(t).append('\n');
        }
    }

    private static void expect(boolean condition, String what) {
        if (!condition) {
            throw new IllegalStateException(what);
        }
    }

    private static String basics() {
        Map<String, Integer> counts = new TreeMap<>();
        for (String word : "the quick brown fox jumps over the lazy dog the end".split(" ")) {
            counts.merge(word, 1, Integer::sum);
        }
        expect(counts.get("the") == 3, "word count");
        Matcher matcher = Pattern.compile("(\\d{4})-(\\d{2})").matcher("on 2026-10 we ran");
        expect(matcher.find() && matcher.group(1).equals("2026"), "regex");
        String unicode = "週刊 Shūkan";
        expect(new String(unicode.getBytes(StandardCharsets.UTF_8), StandardCharsets.UTF_8).equals(unicode), "UTF-8");
        return counts.size() + " words, regex, UTF-8";
    }

    private static String time() {
        ZonedDateTime tokyo = ZonedDateTime.of(2026, 10, 9, 12, 0, 0, 0, ZoneId.of("Asia/Tokyo"));
        expect(tokyo.toInstant().equals(Instant.parse("2026-10-09T03:00:00Z")), "Tokyo offset");
        return tokyo.getOffset() + " in Asia/Tokyo";
    }

    private static String lambdas() {
        Function<Integer, Integer> twice = x -> x * 2;
        int sum = IntStream.range(0, 1000).map(twice::apply).sum();
        expect(sum == 999_000, "stream sum");
        String joined = "n=" + sum + ", ok=" + (sum > 0);
        return joined;
    }

    private static String reflection() throws Exception {
        Class<?> list = Class.forName("java.util.ArrayList");
        Object instance = list.getDeclaredConstructor().newInstance();
        list.getMethod("add", Object.class).invoke(instance, "x");
        expect(list.getMethod("size").invoke(instance).equals(1), "reflective call");
        return list.getDeclaredMethods().length + " methods on ArrayList";
    }

    private static String zip() throws IOException, java.util.zip.DataFormatException {
        CRC32 crc = new CRC32();
        crc.update("hello".getBytes(StandardCharsets.UTF_8));
        expect(crc.getValue() == 0x3610a686L, "CRC32 of hello");

        byte[] original = new byte[10_000];
        for (int i = 0; i < original.length; i++) {
            original[i] = (byte) (i % 61);
        }
        Deflater deflater = new Deflater();
        deflater.setInput(original);
        deflater.finish();
        byte[] packed = new byte[original.length];
        int packedLength = deflater.deflate(packed);
        deflater.end();
        Inflater inflater = new Inflater();
        inflater.setInput(packed, 0, packedLength);
        byte[] unpacked = new byte[original.length];
        int unpackedLength = inflater.inflate(unpacked);
        inflater.end();
        expect(unpackedLength == original.length && Arrays.equals(original, unpacked), "deflate round trip");

        ByteArrayOutputStream gz = new ByteArrayOutputStream();
        try (GZIPOutputStream out = new GZIPOutputStream(gz)) {
            out.write(original);
        }
        try (GZIPInputStream in = new GZIPInputStream(new java.io.ByteArrayInputStream(gz.toByteArray()))) {
            expect(Arrays.equals(in.readAllBytes(), original), "gzip round trip");
        }
        return "10000 bytes -> " + packedLength + " deflated";
    }

    private static String files(Path dir) throws IOException {
        Files.createDirectories(dir);
        Path file = Files.createTempFile(dir, "selftest", ".txt");
        try {
            byte[] data = "週刊 Shūkan\n".repeat(100).getBytes(StandardCharsets.UTF_8);
            try (OutputStream out = new java.io.FileOutputStream(file.toFile())) {
                out.write(data);
            }
            expect(Arrays.equals(Files.readAllBytes(file), data), "java.nio read of a java.io write");
            try (InputStream in = new java.io.FileInputStream(file.toFile())) {
                expect(Arrays.equals(in.readAllBytes(), data), "java.io read");
            }
            Files.writeString(file, "again");
            expect(Files.readString(file).equals("again"), "java.nio write");
            expect(Files.list(dir).anyMatch(p -> p.equals(file)), "directory listing");
            return data.length + " bytes in " + dir.getFileName();
        } finally {
            Files.deleteIfExists(file);
        }
    }

    /**
     * The app's privacy manifest declares no use of the disk-space APIs, so the runtime has them
     * removed on iOS (runtime/patches/jdk/0003): free-space queries answer 0 and file stores are
     * not available. FileChannel.force used to call fstatfs() when F_FULLFSYNC failed and now
     * falls back to fsync(); this checks it still works.
     */
    private static String diskSpace(Path dir) throws IOException {
        boolean ios = System.getProperty("java.home", "").contains("/Bundle/Application/");
        File folder = dir.toFile();
        long free = folder.getFreeSpace();
        long total = folder.getTotalSpace();
        if (ios) {
            expect(free == 0 && total == 0, "free space is reported as 0 on iOS, got " + free + " of " + total);
        }

        Files.createDirectories(dir);
        Path file = Files.createTempFile(dir, "force", ".bin");
        try (FileChannel channel = FileChannel.open(file, StandardOpenOption.WRITE)) {
            channel.write(ByteBuffer.wrap(new byte[] {1, 2, 3}));
            channel.force(true);
        } finally {
            Files.deleteIfExists(file);
        }

        String store;
        try {
            Files.getFileStore(dir).getUsableSpace();
            store = "file store available";
            expect(!ios, "file stores should not be available on iOS");
        } catch (IOException | RuntimeException e) {
            store = "file store not supported";
        }
        return (ios ? "iOS: " : "this platform: ") + "getFreeSpace() = " + free + ", " + store + ", force() ok";
    }

    private static String sockets() throws Exception {
        InetAddress loopback = InetAddress.getLoopbackAddress();
        expect(InetAddress.getByName("localhost").isLoopbackAddress(), "localhost resolves to loopback");
        try (ServerSocket server = new ServerSocket(0, 1, loopback)) {
            Thread echo = new Thread(() -> {
                try (Socket peer = server.accept()) {
                    byte[] buffer = new byte[64];
                    int n = peer.getInputStream().read(buffer);
                    String upper = new String(buffer, 0, n, StandardCharsets.UTF_8).toUpperCase(Locale.ROOT);
                    peer.getOutputStream().write(upper.getBytes(StandardCharsets.UTF_8));
                } catch (IOException e) {
                    throw new RuntimeException(e);
                }
            });
            echo.start();
            try (Socket client = new Socket(loopback, server.getLocalPort())) {
                client.setSoTimeout(5000);
                client.getOutputStream().write("ping".getBytes(StandardCharsets.UTF_8));
                byte[] answer = new byte[64];
                int n = client.getInputStream().read(answer);
                expect(new String(answer, 0, n, StandardCharsets.UTF_8).equals("PING"), "echo answer");
            }
            echo.join(5000);
            return "echoed on port " + server.getLocalPort();
        }
    }

    private static String channels() throws Exception {
        try (Selector selector = Selector.open();
             ServerSocketChannel server = ServerSocketChannel.open()) {
            server.bind(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0));
            server.configureBlocking(false);
            server.register(selector, SelectionKey.OP_ACCEPT);
            int port = ((InetSocketAddress) server.getLocalAddress()).getPort();

            try (SocketChannel client = SocketChannel.open(new InetSocketAddress(InetAddress.getLoopbackAddress(), port))) {
                client.write(ByteBuffer.wrap("nio".getBytes(StandardCharsets.UTF_8)));
                String received = null;
                SocketChannel accepted = null;
                for (int round = 0; round < 50 && received == null; round++) {
                    selector.select(100);
                    for (SelectionKey key : selector.selectedKeys()) {
                        if (key.isAcceptable()) {
                            accepted = server.accept();
                            accepted.configureBlocking(false);
                            accepted.register(selector, SelectionKey.OP_READ);
                        } else if (key.isReadable()) {
                            ByteBuffer buffer = ByteBuffer.allocate(16);
                            int n = ((SocketChannel) key.channel()).read(buffer);
                            if (n > 0) {
                                received = new String(buffer.array(), 0, n, StandardCharsets.UTF_8);
                            }
                        }
                    }
                    selector.selectedKeys().clear();
                }
                if (accepted != null) {
                    accepted.close();
                }
                expect("nio".equals(received), "selector delivered the bytes");
            }
            return "selector accepted and read on port " + port;
        }
    }

    private static String crypto() throws Exception {
        byte[] digest = MessageDigest.getInstance("SHA-256").digest("abc".getBytes(StandardCharsets.UTF_8));
        expect(HexFormat.of().formatHex(digest)
                .equals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"), "SHA-256 of abc");

        byte[] key = new byte[16];
        byte[] iv = new byte[16];
        SecureRandom random = new SecureRandom();
        random.nextBytes(key);
        random.nextBytes(iv);
        Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
        byte[] secret = cipher.doFinal("週刊 Shūkan".getBytes(StandardCharsets.UTF_8));
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
        expect(new String(cipher.doFinal(secret), StandardCharsets.UTF_8).equals("週刊 Shūkan"), "AES round trip");
        return "SHA-256 and AES-128-CBC round trip";
    }

    private static String threads() throws Exception {
        AtomicInteger atomic = new AtomicInteger();
        int[] locked = new int[1];
        Object lock = new Object();
        ExecutorService pool = Executors.newFixedThreadPool(4);
        CountDownLatch done = new CountDownLatch(4);
        for (int t = 0; t < 4; t++) {
            pool.execute(() -> {
                for (int i = 0; i < 5000; i++) {
                    atomic.incrementAndGet();
                    synchronized (lock) {
                        locked[0]++;
                    }
                }
                done.countDown();
            });
        }
        expect(done.await(20, java.util.concurrent.TimeUnit.SECONDS), "threads finished");
        pool.shutdown();
        expect(atomic.get() == 20_000 && locked[0] == 20_000, "counters");
        return "4 threads x 5000 increments";
    }

    private static String speed() throws Exception {
        byte[] block = new byte[1 << 20];
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        long start = System.nanoTime();
        for (int i = 0; i < 5; i++) {
            sha.update(block);
        }
        sha.digest();
        long ms = (System.nanoTime() - start) / 1_000_000;
        long loopStart = System.nanoTime();
        long sum = 0;
        for (int i = 0; i < 5_000_000; i++) {
            sum += i % 7;
        }
        long loopMs = (System.nanoTime() - loopStart) / 1_000_000;
        return "SHA-256 of 5 MB in " + ms + " ms, 5M-iteration loop in " + loopMs + " ms (sum " + sum + ")";
    }
}
