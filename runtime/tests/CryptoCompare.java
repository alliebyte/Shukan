// SPDX-License-Identifier: MPL-2.0
//
//  CryptoCompare.java
//  Shukan
//
//  Runs java.base's cryptography on made-up input and prints one checksum per group. The numbers
//  depend only on the seeds below, so two Java VMs must print the same text. 50-build-selftest.sh
//  compares the runtime's own VM, whose inner loops are in runtime/natives/shukan_crypto.c, with
//  the unmodified JDK that built it.
//

import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.AlgorithmParameters;
import java.security.InvalidParameterException;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.security.Signature;
import java.security.spec.AlgorithmParameterSpec;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.NamedParameterSpec;
import java.util.Arrays;
import java.util.Random;
import java.util.zip.CRC32;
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

    public static void main(String[] arguments) throws Exception {
        digests();
        ciphers();
        chacha();
        numbers();
        fields();
        points();
        keys();
    }
}
