// SPDX-License-Identifier: MPL-2.0
//
//  CryptoCompare.java
//  Shukan
//
//  Runs java.base's cryptography on made-up input and prints one checksum per group. The numbers
//  depend only on the seeds below, so two Java VMs must print the same text. 50-build-selftest.sh
//  compares the runtime's own VM, whose inner loops are in runtime/natives/shukan_crypto.c, with
//  the unmodified JDK that built it. Where the right answer is known (a published test vector, a
//  message that must be refused), a wrong one stops the test on either VM.
//

import java.lang.reflect.Constructor;
import java.lang.reflect.Method;
import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.AlgorithmParameters;
import java.security.GeneralSecurityException;
import java.security.InvalidParameterException;
import java.security.Key;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.Signature;
import java.security.spec.AlgorithmParameterSpec;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPrivateKeySpec;
import java.security.spec.ECPublicKeySpec;
import java.security.spec.NamedParameterSpec;
import java.security.spec.XECPrivateKeySpec;
import java.security.spec.XECPublicKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Random;
import java.util.zip.CRC32;
import javax.crypto.AEADBadTagException;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.ChaCha20ParameterSpec;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;
import sun.security.ec.ECOperations;
import sun.security.ec.XECOperations;
import sun.security.ec.XECParameters;
import sun.security.ec.point.AffinePoint;
import sun.security.ec.point.MutablePoint;
import sun.security.util.math.IntegerFieldModuloP;
import sun.security.util.math.IntegerModuloP;
import sun.security.util.math.MutableIntegerModuloP;
import sun.security.util.math.intpoly.IntegerPolynomial25519;
import sun.security.util.math.intpoly.IntegerPolynomialP256;
import sun.security.util.math.intpoly.IntegerPolynomialP384;

public final class CryptoCompare {
    private static final CRC32 checksum = new CRC32();

    /** Repeatable "randomness", for key generation and signatures. */
    private static final class Seeded extends SecureRandom {
        private static final long serialVersionUID = 1;
        private final Random random;

        Seeded(long seed) {
            super(null, null);
            random = new Random(seed);
        }

        @Override
        public void nextBytes(byte[] bytes) {
            random.nextBytes(bytes);
        }
    }

    private static byte[] bytes(Random random, int length) {
        byte[] result = new byte[length];
        random.nextBytes(result);
        return result;
    }

    private static void add(byte[] bytes) {
        checksum.update(bytes.length);
        checksum.update(bytes);
    }

    private static void add(BigInteger number) {
        add(number.toByteArray());
    }

    private static void group(String name) {
        System.out.println(name + " " + Long.toHexString(checksum.getValue()));
        checksum.reset();
    }

    private static void digests() throws Exception {
        for (String name : new String[] {"MD5", "SHA-1", "SHA-224", "SHA-256", "SHA-384", "SHA-512", "SHA-512/256"}) {
            Random random = new Random(1);
            MessageDigest digest = MessageDigest.getInstance(name);
            for (int length = 0; length < 300; length++) add(digest.digest(bytes(random, length)));
            for (int round = 0; round < 100; round++) {
                byte[] data = bytes(random, random.nextInt(4000));
                int at = 0;
                while (at < data.length) {
                    int count = Math.min(data.length - at, random.nextInt(400));
                    digest.update(data, at, count);
                    at += count;
                    if (random.nextInt(8) == 0) add(((MessageDigest) digest.clone()).digest());
                }
                add(digest.digest());
            }
            group(name);
        }
        Random random = new Random(2);
        for (String name : new String[] {"HmacMD5", "HmacSHA1", "HmacSHA256", "HmacSHA512"}) {
            Mac mac = Mac.getInstance(name);
            for (int round = 0; round < 60; round++) {
                mac.init(new SecretKeySpec(bytes(random, 1 + random.nextInt(200)), name));
                add(mac.doFinal(bytes(random, random.nextInt(500))));
            }
        }
        for (String name : new String[] {"PBKDF2WithHmacSHA1", "PBKDF2WithHmacSHA256"}) {
            add(SecretKeyFactory.getInstance(name)
                    .generateSecret(new PBEKeySpec("password".toCharArray(), bytes(random, 16), 50, 384)).getEncoded());
        }
        group("mac");
    }

    private static AlgorithmParameterSpec parameters(String mode, Random random, int round) {
        byte[] iv = bytes(random, 16);
        switch (mode) {
            case "ECB": return null;
            case "GCM": return new GCMParameterSpec(128 - (8 * (round % 4)), bytes(random, (round % 5 == 0) ? 1 + random.nextInt(40) : 12));
            case "CTR":
                /* Now and then a counter that overflows within the data. */
                if (round % 3 == 0) Arrays.fill(iv, round % 2, 16, (byte) 0xff);
                return new IvParameterSpec(iv);
            default: return new IvParameterSpec(iv);
        }
    }

    /** Feeds `data` in pieces, sometimes in place and sometimes through buffers. */
    private static byte[] run(Cipher cipher, byte[] data, Random random) throws Exception {
        int offset = random.nextInt(20);
        byte[] output = new byte[offset + data.length + 64];
        int at = 0;
        int made = 0;
        switch (random.nextInt(4)) {
            case 0: return cipher.doFinal(data);
            case 1:
                System.arraycopy(data, 0, output, offset, data.length);
                made = cipher.doFinal(output, offset, data.length, output, offset);
                break;
            case 2:
                while (at < data.length) {
                    int count = Math.min(data.length - at, random.nextInt(300));
                    made += cipher.update(data, at, count, output, offset + made);
                    at += count;
                }
                made += cipher.doFinal(output, offset + made);
                break;
            default:
                ByteBuffer in = ByteBuffer.allocateDirect(data.length);
                ByteBuffer out = random.nextBoolean() ? ByteBuffer.allocateDirect(output.length) : ByteBuffer.allocate(output.length);
                in.put(data).flip();
                cipher.doFinal(in, out);
                out.flip();
                made = out.remaining();
                out.get(output, offset, made);
        }
        return Arrays.copyOfRange(output, offset, offset + made);
    }

    private static void ciphers() throws Exception {
        for (String mode : new String[] {"ECB", "CBC", "CTR", "CFB", "OFB", "GCM"}) {
            Random random = new Random(3);
            boolean stream = mode.equals("CTR") || mode.equals("GCM");
            Cipher cipher = Cipher.getInstance("AES/" + mode + (stream ? "/NoPadding" : "/PKCS5Padding"));
            for (int round = 0; round < 600; round++) {
                SecretKeySpec key = new SecretKeySpec(bytes(random, 16 + (8 * (round % 3))), "AES");
                AlgorithmParameterSpec spec = parameters(mode, random, round);
                byte[] data = bytes(random, (round % 50 == 0) ? random.nextInt(100_000) : random.nextInt(700));
                byte[] extra = bytes(random, random.nextInt(60));
                cipher.init(Cipher.ENCRYPT_MODE, key, spec);
                if (mode.equals("GCM")) cipher.updateAAD(extra);
                byte[] sealed = run(cipher, data, random);
                add(sealed);
                cipher.init(Cipher.DECRYPT_MODE, key, spec);
                if (mode.equals("GCM")) cipher.updateAAD(extra);
                if (!Arrays.equals(data, run(cipher, sealed, random))) throw new AssertionError(mode + " round trip " + round);
                if (round % 10 == 0 && !stream || mode.equals("GCM") && round % 10 == 0) {
                    /* Damaged input must fail in the same way. */
                    sealed[random.nextInt(sealed.length)] ^= 1;
                    cipher.init(Cipher.DECRYPT_MODE, key, spec);
                    if (mode.equals("GCM")) cipher.updateAAD(extra);
                    try {
                        add(cipher.doFinal(sealed));
                    } catch (java.security.GeneralSecurityException error) {
                        add(error.getClass().getName().getBytes());
                    }
                }
            }
            group("AES/" + mode);
        }
    }

    /** ChaCha20, alone (also where its counter starts again at zero) and with Poly1305. */
    private static void chacha() throws Exception {
        Random random = new Random(8);
        for (int round = 0; round < 1500; round++) {
            boolean alone = round % 4 == 0;
            Cipher cipher = Cipher.getInstance(alone ? "ChaCha20" : "ChaCha20-Poly1305");
            Cipher back = Cipher.getInstance(cipher.getAlgorithm());
            SecretKeySpec key = new SecretKeySpec(bytes(random, 32), "ChaCha20");
            byte[] nonce = bytes(random, 12);
            AlgorithmParameterSpec spec = !alone ? new IvParameterSpec(nonce)
                : new ChaCha20ParameterSpec(nonce, (round % 8 == 0) ? -1 - random.nextInt(12) : random.nextInt());
            byte[] data = bytes(random, (round % 50 == 0) ? random.nextInt(100_000) : random.nextInt(900));
            byte[] extra = bytes(random, random.nextInt(60));
            cipher.init(Cipher.ENCRYPT_MODE, key, spec);
            back.init(Cipher.DECRYPT_MODE, key, spec);
            if (!alone) {
                /* The unmodified JDK reads this data in the wrong order from a big-endian buffer; ours does not. */
                if (round % 3 == 0) cipher.updateAAD(ByteBuffer.wrap(extra).order(ByteOrder.LITTLE_ENDIAN)); else cipher.updateAAD(extra);
                back.updateAAD(extra);
            }
            byte[] sealed = run(cipher, data, random);
            add(sealed);
            if (round % 10 == 1) {
                sealed[random.nextInt(sealed.length)] ^= 1;
                try {
                    add(back.doFinal(sealed));
                } catch (java.security.GeneralSecurityException error) {
                    add(error.getClass().getName().getBytes());
                }
            } else if (!Arrays.equals(data, run(back, sealed, random))) {
                throw new AssertionError("ChaCha20 round trip " + round);
            }
        }
        /* Keys and data of ones and zeros make the largest and smallest numbers in Poly1305. */
        for (int round = 0; round < 64; round++) {
            Cipher cipher = Cipher.getInstance("ChaCha20-Poly1305");
            byte[] key = new byte[32];
            Arrays.fill(key, (byte) ((round % 2 == 0) ? 0 : -1));
            byte[] nonce = new byte[12];
            nonce[0] = (byte) round;
            cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "ChaCha20"), new IvParameterSpec(nonce));
            byte[] extra = new byte[16 * round + (round % 16)];
            Arrays.fill(extra, (byte) -1);
            cipher.updateAAD(extra);
            add(cipher.doFinal());
        }
        group("ChaCha20");
    }

    private static BigInteger number(Random random, int bits) {
        switch (random.nextInt(12)) {
            case 0: return BigInteger.ONE.shiftLeft(bits).subtract(BigInteger.ONE);
            case 1: return BigInteger.ONE.shiftLeft(bits);
            case 2: return BigInteger.ONE.shiftLeft(bits).subtract(BigInteger.ONE.shiftLeft(bits / 2));
            default: return new BigInteger(bits, random);
        }
    }

    private static void numbers() {
        Random random = new Random(4);
        for (int round = 0; round < 4000; round++) {
            BigInteger a = number(random, random.nextInt(3000));
            BigInteger b = number(random, random.nextInt(3000));
            add(a.multiply(b));
            add(a.multiply(a));
            add(a.pow(3));
            if (round % 2 == 0) add(a.negate().multiply(b));
        }
        for (int round = 0; round < 10; round++) add(number(random, 40_000).multiply(number(random, 30_000)));
        group("BigInteger.multiply");
        for (int round = 0; round < 700; round++) {
            int bits = 2 + random.nextInt((round % 20 == 0) ? 2200 : 700);
            BigInteger modulus = number(random, bits).setBit(bits);
            if (round % 8 != 0) modulus = modulus.setBit(0);
            BigInteger base = (round % 9 == 0) ? modulus.subtract(BigInteger.ONE) : number(random, bits + random.nextInt(80));
            add(base.modPow(number(random, 1 + random.nextInt(200)), modulus));
        }
        /* Around the size where BigInteger stops using these loops (512 words). */
        for (int bits : new int[] {16_352, 16_383, 16_384, 16_416, 17_000}) {
            BigInteger modulus = new BigInteger(bits, random).setBit(bits - 1).setBit(0);
            add(new BigInteger(bits, random).modPow(BigInteger.valueOf(65_537), modulus));
        }
        group("BigInteger.modPow");
    }

    private static void fields() {
        for (IntegerFieldModuloP field : new IntegerFieldModuloP[] {
                new IntegerPolynomialP256(), new IntegerPolynomialP384(), new IntegerPolynomial25519()}) {
            Random random = new Random(5);
            BigInteger p = field.getSize();
            for (int round = 0; round < 4000; round++) {
                BigInteger x = (round % 7 == 0) ? p.subtract(BigInteger.valueOf(random.nextInt(3))) : number(random, p.bitLength() - 1);
                BigInteger y = (round % 11 == 0) ? p.subtract(BigInteger.ONE) : number(random, p.bitLength() - 1);
                BigInteger expected = x.mod(p);
                IntegerModuloP b = field.getElement(y.mod(p));
                MutableIntegerModuloP a = field.getElement(expected).mutable();
                /* Limbs grow between products; these are the largest sums the elliptic-curve code makes. */
                for (int step = 0; step < 8; step++) {
                    switch (random.nextInt(4)) {
                        case 0: a.setSum(a).setProduct(b); expected = expected.add(expected).multiply(y); break;
                        case 1: a.setDifference(b).setSquare(); expected = expected.subtract(y).pow(2); break;
                        case 2: a.setAdditiveInverse().setProduct(b); expected = expected.negate().multiply(y); break;
                        default: a.setSquare(); expected = expected.pow(2);
                    }
                    expected = expected.mod(p);
                }
                if (!a.asBigInteger().equals(expected)) throw new AssertionError(field.getClass() + " " + round);
                add(expected);
            }
            group(field.getClass().getSimpleName());
        }
    }

    /** Whole scalar multiplications, also with the scalars and points where a formula could go wrong. */
    private static void points() throws Exception {
        for (String curve : new String[] {"secp256r1", "secp384r1", "secp521r1"}) {
            Random random = new Random(12);
            AlgorithmParameters parameters = AlgorithmParameters.getInstance("EC");
            parameters.init(new ECGenParameterSpec(curve));
            ECParameterSpec spec = parameters.getParameterSpec(ECParameterSpec.class);
            ECOperations operations = ECOperations.forParameters(spec).get();
            IntegerFieldModuloP field = operations.getField();
            BigInteger order = spec.getOrder();
            AffinePoint point = new AffinePoint(field.getElement(spec.getGenerator().getAffineX()),
                    field.getElement(spec.getGenerator().getAffineY()));
            BigInteger[] special = {BigInteger.ZERO, BigInteger.ONE, BigInteger.TWO, BigInteger.valueOf(15),
                BigInteger.valueOf(16), order.subtract(BigInteger.TWO), order.subtract(BigInteger.ONE), order,
                order.add(BigInteger.ONE), field.getSize(), BigInteger.ONE.shiftLeft(order.bitLength()).subtract(BigInteger.ONE)};
            for (int round = 0; round < (curve.equals("secp521r1") ? 20 : 400); round++) {
                BigInteger number = (round < special.length) ? special[round]
                        : (round % 5 == 0) ? order.subtract(BigInteger.valueOf(random.nextInt(40)))
                        : (round % 7 == 0) ? number(random, order.bitLength() - 1) : new BigInteger(order.bitLength(), random);
                byte[] scalar = new byte[(order.bitLength() + 7) / 8 + (round % 3)];
                byte[] big = number.toByteArray();
                for (int i = 0; i < Math.min(big.length, scalar.length); i++) scalar[i] = big[big.length - 1 - i];
                MutablePoint product = operations.multiply(point, scalar);
                add(new byte[] {(byte) (operations.isNeutral(product) ? 1 : 0)});
                AffinePoint affine = product.asAffine();
                add(affine.getX().asBigInteger());
                add(affine.getY().asBigInteger());
                /* Sums that follow a product, as in the check of a signature. */
                operations.setSum(product, point);
                AffinePoint sum = product.asAffine();
                add(sum.getX().asBigInteger());
                add(sum.getY().asBigInteger());
                if (!operations.isNeutral(product) && round >= special.length) {
                    point = new AffinePoint(field.getElement(sum.getX().asBigInteger()), field.getElement(sum.getY().asBigInteger()));
                }
            }
            group("points of " + curve);
        }
        Random random = new Random(13);
        XECOperations operations = new XECOperations(XECParameters.get(InvalidParameterException::new, NamedParameterSpec.X25519));
        BigInteger p = new IntegerPolynomial25519().getSize();
        BigInteger[] special = {BigInteger.ZERO, BigInteger.ONE, BigInteger.TWO, BigInteger.valueOf(9), p.subtract(BigInteger.ONE)};
        for (int round = 0; round < 600; round++) {
            byte[] scalar = bytes(random, 32);
            if (round % 50 == 1) Arrays.fill(scalar, (byte) (round % 100 == 1 ? 0 : 0xff));
            add(operations.computePublic(scalar.clone()));
            add(operations.encodedPointMultiply(scalar.clone(), (round < special.length) ? special[round] : number(random, 254)));
            byte[] encoded = bytes(random, 32);
            if (round % 20 == 2) Arrays.fill(encoded, (byte) 0xff);
            add(operations.encodedPointMultiply(scalar, encoded));
        }
        group("points of X25519");
    }

    private static void keys() throws Exception {
        byte[] message = bytes(new Random(6), 1000);
        for (String curve : new String[] {"secp256r1", "secp384r1", "secp521r1"}) {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
            generator.initialize(new ECGenParameterSpec(curve), new Seeded(7));
            for (int round = 0; round < 6; round++) {
                KeyPair mine = generator.generateKeyPair();
                KeyPair theirs = generator.generateKeyPair();
                add(mine.getPublic().getEncoded());
                KeyAgreement agreement = KeyAgreement.getInstance("ECDH");
                agreement.init(mine.getPrivate());
                agreement.doPhase(theirs.getPublic(), true);
                add(agreement.generateSecret());
                sign("SHA256withECDSA", mine, message);
            }
            group(curve);
        }
        for (String curve : new String[] {"X25519", "X448"}) {
            KeyPairGenerator generator = KeyPairGenerator.getInstance(curve);
            generator.initialize(new NamedParameterSpec(curve), new Seeded(8));
            for (int round = 0; round < 6; round++) {
                KeyPair mine = generator.generateKeyPair();
                KeyPair theirs = generator.generateKeyPair();
                KeyAgreement agreement = KeyAgreement.getInstance(curve);
                agreement.init(mine.getPrivate());
                agreement.doPhase(theirs.getPublic(), true);
                add(mine.getPublic().getEncoded());
                add(agreement.generateSecret());
            }
            group(curve);
        }
        KeyPairGenerator edwards = KeyPairGenerator.getInstance("Ed25519");
        edwards.initialize(new NamedParameterSpec("Ed25519"), new Seeded(9));
        for (int round = 0; round < 6; round++) sign("Ed25519", edwards.generateKeyPair(), message);
        group("Ed25519");
        for (int bits : new int[] {1024, 2048}) {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
            generator.initialize(bits, new Seeded(10));
            KeyPair pair = generator.generateKeyPair();
            add(pair.getPublic().getEncoded());
            for (String name : new String[] {"SHA1withRSA", "SHA256withRSA", "SHA512withRSA"}) sign(name, pair, message);
        }
        group("RSA");
    }

    private static void sign(String algorithm, KeyPair pair, byte[] message) throws Exception {
        Signature signature = Signature.getInstance(algorithm);
        signature.initSign(pair.getPrivate(), new Seeded(11));
        signature.update(message);
        byte[] signed = signature.sign();
        add(signed);
        signature.initVerify(pair.getPublic());
        signature.update(message);
        if (!signature.verify(signed)) throw new AssertionError(algorithm + " rejects its own signature");
        message[0] ^= 1;
        signature.initVerify(pair.getPublic());
        signature.update(message);
        message[0] ^= 1;
        if (signature.verify(signed)) throw new AssertionError(algorithm + " accepts a wrong message");
    }

    private static byte[] hex(String text) {
        return HexFormat.of().parseHex(text);
    }

    private static byte[] ones(int length) {
        byte[] result = new byte[length];
        Arrays.fill(result, (byte) 0xff);
        return result;
    }

    /** A number of `count` 32-bit words, all ones. */
    private static BigInteger allOnes(int count) {
        return BigInteger.ONE.shiftLeft(32 * count).subtract(BigInteger.ONE);
    }

    private static void failed(Exception error) {
        add(error.getClass().getName().getBytes());
    }

    private static Cipher cipher(String name, int mode, SecretKeySpec key, AlgorithmParameterSpec spec) throws Exception {
        Cipher cipher = Cipher.getInstance(name);
        cipher.init(mode, key, spec);
        return cipher;
    }

    /** A changed message must be refused, and none of its text may be written before that. */
    private static void forgeries() throws Exception {
        for (String name : new String[] {"AES/GCM/NoPadding", "ChaCha20-Poly1305"}) {
            Random random = new Random(14);
            boolean aes = name.startsWith("AES");
            for (int length = 0; length < 1100; length += (length < 70) ? 1 : 147) {
                for (int extraLength : new int[] {0, 1, 16, 17, 100}) {
                    SecretKeySpec key = new SecretKeySpec(bytes(random, 32), aes ? "AES" : "ChaCha20");
                    byte[] nonce = bytes(random, 12);
                    AlgorithmParameterSpec spec = aes ? new GCMParameterSpec(128, nonce) : new IvParameterSpec(nonce);
                    byte[] extra = bytes(random, extraLength);
                    Cipher cipher = cipher(name, Cipher.ENCRYPT_MODE, key, spec);
                    cipher.updateAAD(extra);
                    byte[] sealed = cipher.doFinal(bytes(random, length));
                    add(sealed);
                    for (String part : new String[] {"tag", "text", "extra data"}) {
                        byte[] text = sealed.clone();
                        byte[] data = extra.clone();
                        byte bit = (byte) (1 << random.nextInt(8));
                        switch (part) {
                            case "tag": text[length + random.nextInt(16)] ^= bit; break;
                            case "text": if (length == 0) continue; text[random.nextInt(length)] ^= bit; break;
                            default: if (extraLength == 0) continue; data[random.nextInt(extraLength)] ^= bit;
                        }
                        String what = name + " of " + length + " bytes with a changed " + part;
                        byte[] output = new byte[text.length + 32];
                        Arrays.fill(output, (byte) 0x5a);
                        byte[] untouched = output.clone();
                        int cut = random.nextInt(text.length + 1);
                        cipher = cipher(name, Cipher.DECRYPT_MODE, key, spec);
                        cipher.updateAAD(data);
                        try {
                            int made = cipher.update(text, 0, cut, output, 0);
                            cipher.doFinal(text, cut, text.length - cut, output, made);
                            throw new AssertionError("accepted " + what);
                        } catch (AEADBadTagException error) {
                            failed(error);
                        }
                        if (!Arrays.equals(output, untouched)) throw new AssertionError("wrote the text of " + what);
                    }
                }
            }
            group("forged " + name);
        }
    }

    /** Poly1305 by itself, with keys and data (RFC 8439, appendix A.3) that make its sums wrap around. */
    private static void poly1305() throws Exception {
        Class<?> type = Class.forName("com.sun.crypto.provider.Poly1305");
        Constructor<?> create = type.getDeclaredConstructor();
        Method init = type.getDeclaredMethod("engineInit", Key.class, AlgorithmParameterSpec.class);
        Method update = type.getDeclaredMethod("engineUpdate", byte[].class, int.class, int.class);
        Method finish = type.getDeclaredMethod("engineDoFinal");
        create.setAccessible(true);
        init.setAccessible(true);
        update.setAccessible(true);
        finish.setAccessible(true);

        String full = "ff".repeat(16);
        String zero = "00".repeat(16);
        String one = "01" + "00".repeat(15);
        String two = "02" + "00".repeat(15);
        String high = "01000000000000000400000000000000";
        String carry = "e33594d7505e43b900000000000000003394d7505e4379cd0100000000000000" + zero;
        String[][] vectors = { // r, s, data, tag
            {two, zero, full, "03" + "00".repeat(15)},
            {two, full, two, "03" + "00".repeat(15)},
            {one, zero, full + "f0" + "ff".repeat(15) + "11" + "00".repeat(15), "05" + "00".repeat(15)},
            {one, zero, full + "fb" + "fe".repeat(15) + "01".repeat(16), zero},
            {two, zero, "fd" + "ff".repeat(15), "fa" + "ff".repeat(15)},
            {high, zero, carry + one, "14000000000000005500000000000000"},
            {high, zero, carry, "13" + "00".repeat(15)},
        };
        List<byte[]> messages = new ArrayList<>();
        for (String[] vector : vectors) messages.add(hex(vector[2]));
        for (int length = 0; length < 100; length++) messages.add(ones(length));

        Random random = new Random(15);
        for (String r : new String[] {full, one, two, high}) {
            for (String s : new String[] {zero, full}) {
                Object poly = create.newInstance();
                for (byte[] message : messages) {
                    init.invoke(poly, new SecretKeySpec(hex(r + s), "Poly1305"), null);
                    int cut = random.nextInt(message.length + 1);
                    update.invoke(poly, message, 0, cut);
                    update.invoke(poly, message, cut, message.length - cut);
                    byte[] tag = (byte[]) finish.invoke(poly);
                    add(tag);
                    for (String[] vector : vectors) {
                        if (vector[0].equals(r) && vector[1].equals(s) && Arrays.equals(hex(vector[2]), message)
                                && !Arrays.equals(hex(vector[3]), tag)) {
                            throw new AssertionError("Poly1305 of " + vector[2]);
                        }
                    }
                }
            }
        }
        group("Poly1305");
    }

    /** Counters that wrap around within the data: all 128 bits in CTR, only the last 32 in GCM. */
    private static void counters() throws Exception {
        SecretKeySpec key = new SecretKeySpec(new byte[16], "AES");
        for (int full = 1; full <= 16; full++) {
            for (int before = 0; before < 7; before++) {
                byte[] iv = new byte[16];
                Arrays.fill(iv, 16 - full, 16, (byte) 0xff);
                iv[15] -= (byte) before;
                for (int length : new int[] {16, 17, 64, 65, 200, 1000}) {
                    Cipher cipher = cipher("AES/CTR/NoPadding", Cipher.ENCRYPT_MODE, key, new IvParameterSpec(iv));
                    byte[] output = new byte[2 * length];
                    int made = cipher.update(new byte[length], 0, length / 3, output, 0);
                    made += cipher.update(new byte[length], 0, length - (length / 3), output, made);
                    cipher.doFinal(new byte[length], 0, length, output, made);
                    add(output);
                }
            }
        }
        group("AES/CTR at the end of its counter");

        /* With this key, these IVs make first counter blocks of twelve ff bytes and then the number. */
        String[][] starts = {
            {"50529259833448f277373f1ec85c4891", "ffffffff"},
            {"4b1221df219f37c401effb2284e50a5e", "fffffffe"},
            {"7d9346d264c9c9a8ec5e735a1d978fc0", "fffffffc"},
            {"ca9414fdfb3fccc281fb42494ab89284", "fffffff0"},
            {"4aa5bdeb2e3814f6815e891738545452", "ffffff80"},
        };
        Random random = new Random(16);
        Cipher block = cipher("AES/ECB/NoPadding", Cipher.ENCRYPT_MODE, key, null);
        for (String[] start : starts) {
            GCMParameterSpec spec = new GCMParameterSpec(128, hex(start[0]));
            /* The tag of nothing is the first counter block, encrypted: check that the IV does what it says. */
            if (!Arrays.equals(cipher("AES/GCM/NoPadding", Cipher.ENCRYPT_MODE, key, spec).doFinal(),
                    block.doFinal(hex("ff".repeat(12) + start[1])))) {
                throw new AssertionError("GCM counter " + start[1]);
            }
            for (int length : new int[] {16, 17, 48, 64, 65, 80, 300, 2100, 20_005}) {
                byte[] data = bytes(random, length);
                byte[] sealed = cipher("AES/GCM/NoPadding", Cipher.ENCRYPT_MODE, key, spec).doFinal(data);
                add(sealed);
                if (!Arrays.equals(data, cipher("AES/GCM/NoPadding", Cipher.DECRYPT_MODE, key, spec).doFinal(sealed))) {
                    throw new AssertionError("GCM round trip at counter " + start[1]);
                }
            }
        }
        group("AES/GCM at the end of its counter");
    }

    /** Input and output in one array, at every small distance from each other. */
    private static void overlaps() throws Exception {
        for (String name : new String[] {"AES/ECB/NoPadding", "AES/CBC/NoPadding", "AES/CTR/NoPadding",
                "AES/GCM/NoPadding", "ChaCha20", "ChaCha20-Poly1305"}) {
            Random random = new Random(17);
            boolean aes = name.startsWith("AES");
            boolean tagged = name.contains("GCM") || name.contains("Poly1305");
            /* Where ChaCha20's output starts after its input, the unmodified JDK overwrites input it has yet to read. */
            for (int distance = -70; distance <= (aes ? 70 : 0); distance++) {
                for (int length : new int[] {16, 64, 80, 272}) {
                    SecretKeySpec key = new SecretKeySpec(bytes(random, aes ? 16 : 32), aes ? "AES" : "ChaCha20");
                    byte[] iv = bytes(random, (tagged || !aes) ? 12 : 16);
                    AlgorithmParameterSpec spec = name.contains("ECB") ? null : name.contains("GCM") ? new GCMParameterSpec(128, iv)
                        : name.equals("ChaCha20") ? new ChaCha20ParameterSpec(iv, 7) : new IvParameterSpec(iv);
                    byte[] data = bytes(random, length);
                    byte[] sealed = cipher(name, Cipher.ENCRYPT_MODE, key, spec).doFinal(data);
                    for (int mode : new int[] {Cipher.ENCRYPT_MODE, Cipher.DECRYPT_MODE}) {
                        byte[] input = (mode == Cipher.ENCRYPT_MODE) ? data : sealed;
                        byte[] array = new byte[100 + input.length + 100];
                        System.arraycopy(input, 0, array, 100, input.length);
                        add(new byte[] {(byte) cipher(name, mode, key, spec).doFinal(array, 100, input.length, array, 100 + distance)});
                        add(array);
                        if (tagged) continue;
                        /* In two pieces, the first of which ends within a block. */
                        System.arraycopy(input, 0, array, 100, input.length);
                        Cipher cipher = cipher(name, mode, key, spec);
                        int cut = Math.min(40, input.length);
                        int made = cipher.update(array, 100, cut, array, 100 + distance);
                        cipher.doFinal(array, 100 + cut, input.length - cut, array, 100 + distance + made);
                        add(array);
                    }
                }
            }
            group("overlapping " + name);
        }
    }

    /** The DER form of a signature, whose numbers may be larger than the curve's order. */
    private static byte[] signature(BigInteger r, BigInteger s) {
        byte[] first = r.toByteArray();
        byte[] second = s.toByteArray();
        return ByteBuffer.allocate(6 + first.length + second.length).put((byte) 0x30).put((byte) (4 + first.length + second.length))
            .put((byte) 2).put((byte) first.length).put(first).put((byte) 2).put((byte) second.length).put(second).array();
    }

    /** Points, keys and signatures an attacker would send. */
    private static void hostileCurves() throws Exception {
        KeyFactory factory = KeyFactory.getInstance("EC");
        for (String curve : new String[] {"secp256r1", "secp384r1"}) {
            AlgorithmParameters parameters = AlgorithmParameters.getInstance("EC");
            parameters.init(new ECGenParameterSpec(curve));
            ECParameterSpec spec = parameters.getParameterSpec(ECParameterSpec.class);
            BigInteger p = ECOperations.forParameters(spec).get().getField().getSize();
            BigInteger n = spec.getOrder();
            BigInteger x = spec.getGenerator().getAffineX();
            BigInteger y = spec.getGenerator().getAffineY();
            BigInteger one = BigInteger.ONE;
            BigInteger zero = BigInteger.ZERO;
            BigInteger rootOfB = spec.getCurve().getB().modPow(p.add(one).shiftRight(2), p);
            BigInteger[][] points = {{x, y}, {x, p.subtract(y)}, {zero, rootOfB}, /* off the curve: */ {x, y.add(one)}, {zero, zero},
                {zero, one}, {one, one}, {p.subtract(one), one}, /* too large: */ {x.add(p), y}, {x, y.add(p)}, {p, p}, {p, rootOfB}};
            for (BigInteger number : new BigInteger[] {one, BigInteger.TWO, n.subtract(one), n.subtract(BigInteger.TWO), zero, n, n.add(one)}) {
                for (BigInteger[] point : points) {
                    try {
                        KeyAgreement agreement = KeyAgreement.getInstance("ECDH");
                        agreement.init(factory.generatePrivate(new ECPrivateKeySpec(number, spec)));
                        agreement.doPhase(factory.generatePublic(new ECPublicKeySpec(new ECPoint(point[0], point[1]), spec)), true);
                        add(agreement.generateSecret());
                    } catch (GeneralSecurityException | RuntimeException error) {
                        failed(error);
                    }
                }
            }
            group("hostile ECDH on " + curve);

            KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
            generator.initialize(spec, new Seeded(18));
            KeyPair pair = generator.generateKeyPair();
            byte[] message = bytes(new Random(19), 100);
            Signature signature = Signature.getInstance("SHA256withECDSAinP1363Format");
            signature.initSign(pair.getPrivate(), new Seeded(20));
            signature.update(message);
            byte[] signed = signature.sign();
            BigInteger r = new BigInteger(1, signed, 0, signed.length / 2);
            BigInteger s = new BigInteger(1, signed, signed.length / 2, signed.length / 2);
            BigInteger[][] signatures = {{r, s}, {r, n.subtract(s)}, {r.add(n), s}, {r, s.add(n)}, {zero, s}, {r, zero}, {zero, zero},
                {n, s}, {r, n}, {n, n}, {one, one}, {one, s}, {r, one}, {n.subtract(one), n.subtract(one)}, {x.mod(n), one}, {p, s}};
            for (int i = 0; i < signatures.length; i++) {
                boolean valid = false;
                signature = Signature.getInstance("SHA256withECDSA");
                signature.initVerify(pair.getPublic());
                signature.update(message);
                try {
                    valid = signature.verify(signature(signatures[i][0], signatures[i][1]));
                    add(new byte[] {(byte) (valid ? 1 : 0)});
                } catch (GeneralSecurityException error) {
                    failed(error);
                }
                /* Only the first two are valid: (r, -s) signs the same message as (r, s). */
                if (valid != (i < 2)) throw new AssertionError(curve + (valid ? " accepts" : " rejects") + " signature " + i);
            }
            group("hostile ECDSA on " + curve);
        }
    }

    private static byte[] agree(byte[] scalar, BigInteger u) throws Exception {
        KeyFactory factory = KeyFactory.getInstance("X25519");
        PrivateKey mine = factory.generatePrivate(new XECPrivateKeySpec(NamedParameterSpec.X25519, scalar));
        PublicKey theirs = factory.generatePublic(new XECPublicKeySpec(NamedParameterSpec.X25519, u));
        KeyAgreement agreement = KeyAgreement.getInstance("X25519");
        agreement.init(mine);
        agreement.doPhase(theirs, true);
        return agreement.generateSecret();
    }

    /** A number stored with its lowest byte first. */
    private static BigInteger little(byte[] bytes) {
        byte[] reversed = new byte[bytes.length];
        for (int i = 0; i < bytes.length; i++) reversed[i] = bytes[bytes.length - 1 - i];
        return new BigInteger(1, reversed);
    }

    private static void hostileX25519() throws Exception {
        BigInteger top = BigInteger.ONE.shiftLeft(255);
        BigInteger p = top.subtract(BigInteger.valueOf(19));
        BigInteger[] points = {
            BigInteger.valueOf(9), BigInteger.TWO, p.add(BigInteger.TWO), top.subtract(BigInteger.ONE),
            /* With the top bit set, which the JDK does not ignore here but reduces like the rest of the number. */
            top, top.add(BigInteger.valueOf(9)), top.add(p), allOnes(8),
            /* From here on of small order: the secret would be zero, whoever chose the scalar. */
            BigInteger.ZERO, BigInteger.ONE, p.subtract(BigInteger.ONE), p, p.add(BigInteger.ONE),
            little(hex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800")),
            little(hex("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157")),
        };
        for (byte[] scalar : new byte[][] {new byte[32], ones(32), bytes(new Random(21), 32), bytes(new Random(22), 32)}) {
            for (int i = 0; i < points.length; i++) {
                try {
                    add(agree(scalar, points[i]));
                    if (i >= 8) throw new AssertionError("X25519 accepts the point " + points[i].toString(16));
                } catch (GeneralSecurityException | RuntimeException error) {
                    failed(error);
                }
            }
        }
        /* RFC 7748, section 5.2, 1,000 iterations. */
        byte[] k = new byte[32];
        k[0] = 9;
        byte[] u = k;
        for (int i = 0; i < 1000; i++) {
            byte[] next = agree(k, little(u));
            u = k;
            k = next;
        }
        if (!Arrays.equals(k, hex("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51"))) {
            throw new AssertionError("X25519 iterations");
        }
        group("hostile X25519");
    }

    /** Words of all ones make the largest carries. */
    private static void largestNumbers() {
        for (int words = 1; words <= 70; words++) {
            BigInteger all = allOnes(words);
            for (int other : new int[] {1, 2, 3, 4, 7, 8, 31, 69}) {
                add(all.multiply(allOnes(other)));
                add(all.multiply(allOnes(other).shiftRight(7)));
            }
            add(all.multiply(allOnes(words)));
            add(all.multiply(all));
            add(all.pow(5));
        }
        group("BigInteger.multiply, all ones");
        Random random = new Random(23);
        for (int words = 1; words <= 70; words++) {
            BigInteger all = allOnes(words);
            BigInteger top = BigInteger.ONE.shiftLeft((32 * words) - 1);
            /* The last one is even, which takes another way through modPow. */
            for (BigInteger modulus : new BigInteger[] {all, all.subtract(BigInteger.TWO), top.add(BigInteger.ONE),
                    new BigInteger(32 * words, random).or(top).setBit(0), all.subtract(BigInteger.ONE)}) {
                for (BigInteger base : new BigInteger[] {BigInteger.ZERO, BigInteger.ONE, modulus.subtract(BigInteger.ONE), modulus,
                        modulus.add(BigInteger.ONE), modulus.subtract(BigInteger.TWO), all.shiftLeft(40), new BigInteger(32 * words, random)}) {
                    add(base.modPow(BigInteger.valueOf(65_537), modulus));
                    add(base.modPow(BigInteger.valueOf(0x7ffff), modulus));
                }
            }
        }
        /* BigInteger uses these loops for up to 512 words. */
        for (int words : new int[] {510, 511, 512, 513, 514}) {
            BigInteger all = allOnes(words);
            add(all.subtract(BigInteger.TWO).modPow(BigInteger.valueOf(65_537), all));
            add(new BigInteger(32 * words, random).modPow(BigInteger.valueOf(65_537), all));
        }
        group("BigInteger.modPow, all ones");
    }

    public static void main(String[] arguments) throws Exception {
        digests();
        ciphers();
        chacha();
        numbers();
        fields();
        points();
        keys();
        forgeries();
        poly1305();
        counters();
        overlaps();
        hostileCurves();
        hostileX25519();
        largestNumbers();
    }
}
