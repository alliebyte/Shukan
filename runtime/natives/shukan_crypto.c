// SPDX-License-Identifier: MPL-2.0
//
//  shukan_crypto.c
//  Shukan
//
//  The inner loops of java.base's cryptography in native code: AES (ECB, CBC, CTR), GHASH, ChaCha20,
//  Poly1305, SHA-1, SHA-2, MD5, the BigInteger products behind RSA, and the field products and point multiplications of
//  P-256, P-384 and X25519. On a VM with a JIT, HotSpot replaces the same methods with intrinsics; here everything is
//  interpreted, which made each of these loops 50 to 1000 times slower than the processor needs.
//
//  runtime/env.sh copies this file into the JDK's libjava before it is built, and
//  runtime/patches/jdk/0004, 0008 and 0009 declare the methods. The Java callers keep all of their argument checks,
//  as they do for the intrinsics, so nothing is checked again here. The AES and hash code uses the
//  ARMv8 cryptography instructions, which every 64-bit iPhone and Apple-silicon Mac has; they run in
//  constant time, unlike the table lookups they replace. The field products have no branches or table
//  lookups that depend on the values either.
//

#include <jni.h>
#include <arm_neon.h>
#include <stdint.h>
#include <string.h>

#define CRYPTO __attribute__((target("aes,sha2")))
#define INLINE static inline __attribute__((always_inline))

typedef unsigned __int128 u128;

/* Arrays are used in place. JNI allows no other JNI call from the first LOCK to the last UNLOCK of a function:
 * one could let the garbage collector in while the arrays are in use. */
#define LOCK(array) ((*env)->GetPrimitiveArrayCritical(env, (array), NULL))
#define UNLOCK(array, pointer, mode) ((*env)->ReleasePrimitiveArrayCritical(env, (array), (pointer), (mode)))

/// Clears key material in a way the compiler may not drop.
INLINE void wipe(void *bytes, size_t size)
{
	memset(bytes, 0, size);
	__asm__ volatile("" : : "r"(bytes) : "memory");
}

/* ---- AES ------------------------------------------------------------------------------------- */

/* AESCrypt keeps round keys as big-endian words. Encryption keys are in order; decryption keys (for the
 * equivalent inverse cipher) have the last one used, the cipher key itself, first. */

typedef struct {
	uint8x16_t key[15];
	int rounds;
} AESKey;

/// Puts the round keys in the order they are used.
INLINE CRYPTO void loadKey(AESKey *aes, const jint *words, jsize count, int decrypt)
{
	aes->rounds = (count / 4) - 1;
	for (int i = 0; i <= aes->rounds; i++) {
		int from = decrypt ? ((i == aes->rounds) ? 0 : i + 1) : i;
		aes->key[i] = vrev32q_u8(vreinterpretq_u8_s32(vld1q_s32(words + (4 * from))));
	}
}

INLINE CRYPTO uint8x16_t encryptOne(const AESKey *aes, uint8x16_t x)
{
	int last = aes->rounds - 1;

	for (int i = 0; i < last; i++) x = vaesmcq_u8(vaeseq_u8(x, aes->key[i]));
	return veorq_u8(vaeseq_u8(x, aes->key[last]), aes->key[last + 1]);
}

INLINE CRYPTO uint8x16_t decryptOne(const AESKey *aes, uint8x16_t x)
{
	int last = aes->rounds - 1;

	for (int i = 0; i < last; i++) x = vaesimcq_u8(vaesdq_u8(x, aes->key[i]));
	return veorq_u8(vaesdq_u8(x, aes->key[last]), aes->key[last + 1]);
}

INLINE CRYPTO void encryptFour(const AESKey *aes, uint8x16_t *x)
{
	int last = aes->rounds - 1;

	for (int i = 0; i < last; i++) {
		for (int j = 0; j < 4; j++) x[j] = vaesmcq_u8(vaeseq_u8(x[j], aes->key[i]));
	}
	for (int j = 0; j < 4; j++) x[j] = veorq_u8(vaeseq_u8(x[j], aes->key[last]), aes->key[last + 1]);
}

INLINE CRYPTO void decryptFour(const AESKey *aes, uint8x16_t *x)
{
	int last = aes->rounds - 1;

	for (int i = 0; i < last; i++) {
		for (int j = 0; j < 4; j++) x[j] = vaesimcq_u8(vaesdq_u8(x[j], aes->key[i]));
	}
	for (int j = 0; j < 4; j++) x[j] = veorq_u8(vaesdq_u8(x[j], aes->key[last]), aes->key[last + 1]);
}

/// AES's SubWord, with the instruction's own S-box (its ShiftRows does nothing to four equal columns).
INLINE CRYPTO uint32_t subWord(uint32_t word)
{
	return vgetq_lane_u32(vreinterpretq_u32_u8(vaeseq_u8(vreinterpretq_u8_u32(vdupq_n_u32(word)), vdupq_n_u8(0))), 0);
}

/// void expandKey(byte[] key, int[] encrypt, int[] decrypt)
JNIEXPORT CRYPTO void JNICALL
Java_com_sun_crypto_provider_AESCrypt_expandKey(JNIEnv *env, jclass type, jbyteArray key, jintArray encrypt, jintArray decrypt)
{
	uint32_t w[60];
	uint32_t inverse[60];
	uint8_t bytes[32];
	jsize length = (*env)->GetArrayLength(env, key);
	int words = length / 4;
	int total = (words + 7) * 4;
	uint32_t constant = 1;

	(void)type;
	(*env)->GetByteArrayRegion(env, key, 0, length, (jbyte *)bytes);
	for (int i = 0; i < words; i++) {
		uint32_t word;
		memcpy(&word, bytes + (4 * i), 4);
		w[i] = __builtin_bswap32(word);
	}
	for (int i = words; i < total; i++) {
		uint32_t t = w[i - 1];
		if (0 == (i % words)) {
			t = subWord((t << 8) | (t >> 24)) ^ (constant << 24);
			constant = (constant << 1) ^ ((constant >> 7) * 0x11b);
		} else if ((words > 6) && (4 == (i % words))) {
			t = subWord(t);
		}
		w[i] = w[i - words] ^ t;
	}
	for (int i = 0; i < total; i += 4) {
		/* The cipher key stays first; the others go from last to first, all but the last through InvMixColumns. */
		int to = (0 == i) ? 0 : total - i;
		uint8x16_t round = vrev32q_u8(vreinterpretq_u8_u32(vld1q_u32(w + i)));
		if ((0 != i) && (total - 4 != i)) round = vaesimcq_u8(round);
		vst1q_u32(inverse + to, vreinterpretq_u32_u8(vrev32q_u8(round)));
	}
	(*env)->SetIntArrayRegion(env, encrypt, 0, total, (const jint *)w);
	(*env)->SetIntArrayRegion(env, decrypt, 0, total, (const jint *)inverse);
	wipe(w, sizeof(w));
	wipe(inverse, sizeof(inverse));
	wipe(bytes, sizeof(bytes));
}

/// void cryptBlocks(int[] key, boolean decrypt, byte[] in, int inOffset, int length, byte[] out, int outOffset)
JNIEXPORT CRYPTO void JNICALL
Java_com_sun_crypto_provider_AESCrypt_cryptBlocks(JNIEnv *env, jclass type, jintArray key, jboolean decrypt,
	jbyteArray in, jint inOffset, jint length, jbyteArray out, jint outOffset)
{
	AESKey aes;
	jsize count = (*env)->GetArrayLength(env, key);
	jint *k = LOCK(key);
	uint8_t *source = LOCK(in);
	uint8_t *target = LOCK(out);

	(void)type;
	if ((NULL != k) && (NULL != source) && (NULL != target)) {
		const uint8_t *from = source + inOffset;
		uint8_t *to = target + outOffset;

		loadKey(&aes, k, count, decrypt);
		for (; length >= 64; length -= 64, from += 64, to += 64) {
			uint8x16_t x[4] = { vld1q_u8(from), vld1q_u8(from + 16), vld1q_u8(from + 32), vld1q_u8(from + 48) };
			if (decrypt) decryptFour(&aes, x); else encryptFour(&aes, x);
			for (int j = 0; j < 4; j++) vst1q_u8(to + (16 * j), x[j]);
		}
		for (; length >= 16; length -= 16, from += 16, to += 16) {
			uint8x16_t x = vld1q_u8(from);
			vst1q_u8(to, decrypt ? decryptOne(&aes, x) : encryptOne(&aes, x));
		}
	}
	if (NULL != target) UNLOCK(out, target, 0);
	if (NULL != source) UNLOCK(in, source, JNI_ABORT);
	if (NULL != k) UNLOCK(key, k, JNI_ABORT);
}

/// void cbc(int[] key, boolean decrypt, byte[] iv, byte[] in, int inOffset, int length, byte[] out, int outOffset)
/// `iv` holds the last ciphertext block afterwards.
JNIEXPORT CRYPTO void JNICALL
Java_com_sun_crypto_provider_AESCrypt_cbc(JNIEnv *env, jclass type, jintArray key, jboolean decrypt, jbyteArray iv,
	jbyteArray in, jint inOffset, jint length, jbyteArray out, jint outOffset)
{
	AESKey aes;
	jsize count = (*env)->GetArrayLength(env, key);
	jint *k = LOCK(key);
	uint8_t *chain = LOCK(iv);
	uint8_t *source = LOCK(in);
	uint8_t *target = LOCK(out);

	(void)type;
	if ((NULL != k) && (NULL != chain) && (NULL != source) && (NULL != target)) {
		const uint8_t *from = source + inOffset;
		uint8_t *to = target + outOffset;
		uint8x16_t previous = vld1q_u8(chain);

		loadKey(&aes, k, count, decrypt);
		if (decrypt) {
			for (; length >= 64; length -= 64, from += 64, to += 64) {
				uint8x16_t c[4] = { vld1q_u8(from), vld1q_u8(from + 16), vld1q_u8(from + 32), vld1q_u8(from + 48) };
				uint8x16_t x[4] = { c[0], c[1], c[2], c[3] };
				decryptFour(&aes, x);
				vst1q_u8(to, veorq_u8(x[0], previous));
				for (int j = 1; j < 4; j++) vst1q_u8(to + (16 * j), veorq_u8(x[j], c[j - 1]));
				previous = c[3];
			}
			for (; length >= 16; length -= 16, from += 16, to += 16) {
				uint8x16_t c = vld1q_u8(from);
				vst1q_u8(to, veorq_u8(decryptOne(&aes, c), previous));
				previous = c;
			}
		} else {
			for (; length >= 16; length -= 16, from += 16, to += 16) {
				previous = encryptOne(&aes, veorq_u8(vld1q_u8(from), previous));
				vst1q_u8(to, previous);
			}
		}
		vst1q_u8(chain, previous);
	}
	if (NULL != target) UNLOCK(out, target, 0);
	if (NULL != source) UNLOCK(in, source, JNI_ABORT);
	if (NULL != chain) UNLOCK(iv, chain, 0);
	if (NULL != k) UNLOCK(key, k, JNI_ABORT);
}

INLINE uint8x16_t counterBlock(u128 counter)
{
	uint64_t halves[2] = { __builtin_bswap64((uint64_t)(counter >> 64)), __builtin_bswap64((uint64_t)counter) };
	return vreinterpretq_u8_u64(vld1q_u64(halves));
}

/// int ctr(int[] key, byte[] counter, byte[] keystream, int used, byte[] in, int inOffset, int length, byte[] out, int outOffset)
/// `keystream` is the current block, of which `used` bytes are spent. Returns the new `used`.
JNIEXPORT CRYPTO jint JNICALL
Java_com_sun_crypto_provider_AESCrypt_ctr(JNIEnv *env, jclass type, jintArray key, jbyteArray counter, jbyteArray keystream,
	jint used, jbyteArray in, jint inOffset, jint length, jbyteArray out, jint outOffset)
{
	AESKey aes;
	jsize count = (*env)->GetArrayLength(env, key);
	jint *k;
	uint8_t *source;
	uint8_t *target;
	uint8_t block[16];
	uint8_t stream[16];

	(void)type;
	(*env)->GetByteArrayRegion(env, counter, 0, 16, (jbyte *)block);
	(*env)->GetByteArrayRegion(env, keystream, 0, 16, (jbyte *)stream);
	k = LOCK(key);
	source = LOCK(in);
	target = LOCK(out);
	if ((NULL != k) && (NULL != source) && (NULL != target)) {
		const uint8_t *from = source + inOffset;
		uint8_t *to = target + outOffset;
		uint64_t halves[2];
		u128 next;

		memcpy(halves, block, 16);
		next = ((u128)__builtin_bswap64(halves[0]) << 64) | __builtin_bswap64(halves[1]);
		loadKey(&aes, k, count, 0);
		for (; (length > 0) && (used < 16); length--) *to++ = *from++ ^ stream[used++];
		for (; length >= 64; length -= 64, from += 64, to += 64, next += 4) {
			uint8x16_t x[4] = { counterBlock(next), counterBlock(next + 1), counterBlock(next + 2), counterBlock(next + 3) };
			encryptFour(&aes, x);
			for (int j = 0; j < 4; j++) vst1q_u8(to + (16 * j), veorq_u8(vld1q_u8(from + (16 * j)), x[j]));
		}
		for (; length >= 16; length -= 16, from += 16, to += 16, next++) {
			vst1q_u8(to, veorq_u8(vld1q_u8(from), encryptOne(&aes, counterBlock(next))));
		}
		if (length > 0) {
			vst1q_u8(stream, encryptOne(&aes, counterBlock(next)));
			next++;
			for (used = 0; length > 0; length--) *to++ = *from++ ^ stream[used++];
		}
		vst1q_u8(block, counterBlock(next));
	}
	if (NULL != target) UNLOCK(out, target, 0);
	if (NULL != source) UNLOCK(in, source, JNI_ABORT);
	if (NULL != k) UNLOCK(key, k, JNI_ABORT);
	(*env)->SetByteArrayRegion(env, counter, 0, 16, (const jbyte *)block);
	(*env)->SetByteArrayRegion(env, keystream, 0, 16, (const jbyte *)stream);
	wipe(stream, sizeof(stream));
	return used;
}

/* ---- GHASH ----------------------------------------------------------------------------------- */

/* GCM numbers the bits of a byte from the top. With the bits of every byte reversed, a block is an
 * ordinary polynomial with x^0 in bit 0, so it can be multiplied and reduced directly. */

typedef struct { uint64x2_t low, middle, high; } Product;

INLINE CRYPTO uint64x2_t pmull(uint64_t a, uint64_t b)
{
	return vreinterpretq_u64_p128(vmull_p64((poly64_t)a, (poly64_t)b));
}

INLINE CRYPTO void multiplyAdd(Product *sum, uint64x2_t a, uint64x2_t b)
{
	uint64_t a0 = vgetq_lane_u64(a, 0), a1 = vgetq_lane_u64(a, 1);
	uint64_t b0 = vgetq_lane_u64(b, 0), b1 = vgetq_lane_u64(b, 1);

	sum->low = veorq_u64(sum->low, pmull(a0, b0));
	sum->high = veorq_u64(sum->high, pmull(a1, b1));
	sum->middle = veorq_u64(sum->middle, veorq_u64(pmull(a0, b1), pmull(a1, b0)));
}

/// The product modulo x^128 + x^7 + x^2 + x + 1.
INLINE CRYPTO uint64x2_t reduceProduct(Product p)
{
	uint64_t r0 = vgetq_lane_u64(p.low, 0);
	uint64_t r1 = vgetq_lane_u64(p.low, 1) ^ vgetq_lane_u64(p.middle, 0);
	uint64_t r2 = vgetq_lane_u64(p.high, 0) ^ vgetq_lane_u64(p.middle, 1);
	uint64_t r3 = vgetq_lane_u64(p.high, 1);
	uint64x2_t fold = pmull(r3, 0x87);

	r1 ^= vgetq_lane_u64(fold, 0);
	r2 ^= vgetq_lane_u64(fold, 1);
	fold = pmull(r2, 0x87);
	r0 ^= vgetq_lane_u64(fold, 0);
	r1 ^= vgetq_lane_u64(fold, 1);
	return vcombine_u64(vcreate_u64(r0), vcreate_u64(r1));
}

INLINE CRYPTO uint64x2_t multiplyReduce(uint64x2_t a, uint64x2_t b)
{
	Product p = { vdupq_n_u64(0), vdupq_n_u64(0), vdupq_n_u64(0) };

	multiplyAdd(&p, a, b);
	return reduceProduct(p);
}

INLINE uint64x2_t reflectLongs(const jlong *longs)
{
	return vreinterpretq_u64_u8(vrbitq_u8(vrev64q_u8(vreinterpretq_u8_s64(vld1q_s64((const int64_t *)longs)))));
}

INLINE uint64x2_t reflectBlock(const uint8_t *data)
{
	return vreinterpretq_u64_u8(vrbitq_u8(vld1q_u8(data)));
}

/// void processBlocks(byte[] data, int offset, int blocks, long[] state, long[] subkey)
JNIEXPORT CRYPTO void JNICALL
Java_com_sun_crypto_provider_GHASH_processBlocks(JNIEnv *env, jclass type, jbyteArray data, jint offset, jint blocks,
	jlongArray state, jlongArray subkey)
{
	jlong s[2];
	jlong h[2];
	uint8_t *bytes;

	(void)type;
	(*env)->GetLongArrayRegion(env, state, 0, 2, s);
	(*env)->GetLongArrayRegion(env, subkey, 0, 2, h);
	bytes = LOCK(data);
	if (NULL == bytes) return;
	{
		const uint8_t *from = bytes + offset;
		uint64x2_t x = reflectLongs(s);
		uint64x2_t h1 = reflectLongs(h);

		if (blocks >= 8) {
			uint64x2_t h2 = multiplyReduce(h1, h1);
			uint64x2_t h3 = multiplyReduce(h2, h1);
			uint64x2_t h4 = multiplyReduce(h2, h2);

			for (; blocks >= 4; blocks -= 4, from += 64) {
				Product p = { vdupq_n_u64(0), vdupq_n_u64(0), vdupq_n_u64(0) };
				multiplyAdd(&p, veorq_u64(x, reflectBlock(from)), h4);
				multiplyAdd(&p, reflectBlock(from + 16), h3);
				multiplyAdd(&p, reflectBlock(from + 32), h2);
				multiplyAdd(&p, reflectBlock(from + 48), h1);
				x = reduceProduct(p);
			}
		}
		for (; blocks > 0; blocks--, from += 16) x = multiplyReduce(veorq_u64(x, reflectBlock(from)), h1);
		vst1q_s64((int64_t *)s, vreinterpretq_s64_u8(vrev64q_u8(vrbitq_u8(vreinterpretq_u8_u64(x)))));
	}
	UNLOCK(data, bytes, JNI_ABORT);
	(*env)->SetLongArrayRegion(env, state, 0, 2, s);
}

/* ---- ChaCha20 and Poly1305 ------------------------------------------------------------------- */

#define ROTATE_WORDS(x, by) vsriq_n_u32(vshlq_n_u32((x), (by)), (x), 32 - (by))
#define QUARTER(a, b, c, d) \
	a = vaddq_u32(a, b); d = vreinterpretq_u32_u16(vrev32q_u16(vreinterpretq_u16_u32(veorq_u32(d, a)))); \
	c = vaddq_u32(c, d); b = veorq_u32(b, c); b = ROTATE_WORDS(b, 12); \
	a = vaddq_u32(a, b); d = veorq_u32(d, a); d = ROTATE_WORDS(d, 8); \
	c = vaddq_u32(c, d); b = veorq_u32(b, c); b = ROTATE_WORDS(b, 7)

/// Four blocks of keystream, for the counter and the three after it.
static void chachaBlocks(const uint32_t *state, uint32_t counter, uint8_t *stream)
{
	static const uint32_t steps[4] = { 0, 1, 2, 3 };
	uint32x4_t start[16];
	uint32x4_t x[16];

	for (int i = 0; i < 16; i++) start[i] = vdupq_n_u32(state[i]);
	start[12] = vaddq_u32(vdupq_n_u32(counter), vld1q_u32(steps));
	memcpy(x, start, sizeof(x));
	for (int round = 0; round < 10; round++) {
		QUARTER(x[0], x[4], x[8], x[12]);
		QUARTER(x[1], x[5], x[9], x[13]);
		QUARTER(x[2], x[6], x[10], x[14]);
		QUARTER(x[3], x[7], x[11], x[15]);
		QUARTER(x[0], x[5], x[10], x[15]);
		QUARTER(x[1], x[6], x[11], x[12]);
		QUARTER(x[2], x[7], x[8], x[13]);
		QUARTER(x[3], x[4], x[9], x[14]);
	}
	/* x[i] holds word i of all four blocks. */
	for (int i = 0; i < 16; i += 4) {
		uint32x4x2_t low = vzipq_u32(vaddq_u32(x[i], start[i]), vaddq_u32(x[i + 2], start[i + 2]));
		uint32x4x2_t high = vzipq_u32(vaddq_u32(x[i + 1], start[i + 1]), vaddq_u32(x[i + 3], start[i + 3]));
		uint32x4x2_t first = vzipq_u32(low.val[0], high.val[0]);
		uint32x4x2_t last = vzipq_u32(low.val[1], high.val[1]);

		vst1q_u8(stream + (4 * i), vreinterpretq_u8_u32(first.val[0]));
		vst1q_u8(stream + 64 + (4 * i), vreinterpretq_u8_u32(first.val[1]));
		vst1q_u8(stream + 128 + (4 * i), vreinterpretq_u8_u32(last.val[0]));
		vst1q_u8(stream + 192 + (4 * i), vreinterpretq_u8_u32(last.val[1]));
	}
	wipe(start, sizeof(start));
	wipe(x, sizeof(x));
}

/// void chaCha20Blocks(int[] state, int counter, byte[] in, int inOffset, int blocks, byte[] out, int outOffset)
JNIEXPORT void JNICALL
Java_com_sun_crypto_provider_ChaCha20Cipher_chaCha20Blocks(JNIEnv *env, jclass type, jintArray state, jint counter,
	jbyteArray in, jint inOffset, jint blocks, jbyteArray out, jint outOffset)
{
	/* The constant words; Java's state has them too, but its block function did not read them. */
	uint32_t start[16];
	uint8_t stream[256];
	uint8_t *from = NULL;
	uint8_t *to;

	(void)type;
	(*env)->GetIntArrayRegion(env, state, 0, 16, (jint *)start);
	start[0] = 0x61707865;
	start[1] = 0x3320646e;
	start[2] = 0x79622d32;
	start[3] = 0x6b206574;
	to = LOCK(out);
	if (NULL != in) from = LOCK(in);
	if ((NULL != to) && ((NULL == in) || (NULL != from))) {
		uint32_t next = (uint32_t)counter;
		const uint8_t *source = from + ((NULL != in) ? inOffset : 0);
		uint8_t *target = to + outOffset;

		for (int left = blocks * 64; left > 0; left -= 256, next += 4) {
			int count = (left < 256) ? left : 256;

			chachaBlocks(start, next, stream);
			for (int i = 0; i < count; i += 16) {
				uint8x16_t piece = vld1q_u8(stream + i);
				vst1q_u8(target + i, (NULL != in) ? veorq_u8(piece, vld1q_u8(source + i)) : piece);
			}
			source += (NULL != in) ? count : 0;
			target += count;
		}
	}
	if (NULL != from) UNLOCK(in, from, JNI_ABORT);
	if (NULL != to) UNLOCK(out, to, 0);
	wipe(start, sizeof(start));
	wipe(stream, sizeof(stream));
}

/// h = (h + block + 2^128 * top) * r mod 2^130 - 5, not fully reduced.
INLINE void polyBlock(uint64_t h[3], const uint64_t r[2], const uint8_t *block, uint64_t top)
{
	uint64_t s1 = r[1] + (r[1] >> 2); /* r1 is a multiple of 4: r1 * 2^128 = 5 * r1 / 4 */
	uint64_t m[2];
	u128 low;
	u128 high;
	uint64_t carry;

	memcpy(m, block, 16);
	low = (u128)h[0] + m[0];
	h[0] = (uint64_t)low;
	low = (u128)h[1] + m[1] + (uint64_t)(low >> 64);
	h[1] = (uint64_t)low;
	h[2] += (uint64_t)(low >> 64) + top;

	low = ((u128)h[0] * r[0]) + ((u128)h[1] * s1);
	high = ((u128)h[0] * r[1]) + ((u128)h[1] * r[0]) + (h[2] * s1) + (uint64_t)(low >> 64);
	h[2] = (h[2] * r[0]) + (uint64_t)(high >> 64);

	carry = (h[2] >> 2) + (h[2] & ~(uint64_t)3); /* what is above 2^130, times 5 */
	h[2] &= 3;
	low = (u128)(uint64_t)low + carry;
	h[0] = (uint64_t)low;
	low = (u128)(uint64_t)high + (uint64_t)(low >> 64);
	h[1] = (uint64_t)low;
	h[2] += (uint64_t)(low >> 64);
}

INLINE void polyKey(JNIEnv *env, jbyteArray key, uint64_t words[4])
{
	(*env)->GetByteArrayRegion(env, key, 0, 32, (jbyte *)words);
	words[0] &= 0x0ffffffc0fffffff;
	words[1] &= 0x0ffffffc0ffffffc;
}

/// void processBlocks(byte[] data, int offset, int blocks, byte[] key, long[] accumulator)
JNIEXPORT void JNICALL
Java_com_sun_crypto_provider_Poly1305_processBlocks(JNIEnv *env, jclass type, jbyteArray data, jint offset, jint blocks,
	jbyteArray key, jlongArray accumulator)
{
	uint64_t words[4];
	uint64_t h[3];
	uint8_t *bytes;

	(void)type;
	polyKey(env, key, words);
	(*env)->GetLongArrayRegion(env, accumulator, 0, 3, (jlong *)h);
	bytes = LOCK(data);
	if (NULL != bytes) {
		for (int i = 0; i < blocks; i++) polyBlock(h, words, bytes + offset + (16 * (size_t)i), 1);
		UNLOCK(data, bytes, JNI_ABORT);
	}
	(*env)->SetLongArrayRegion(env, accumulator, 0, 3, (const jlong *)h);
	wipe(words, sizeof(words));
}

/// void finish(byte[] rest, int length, byte[] key, long[] accumulator, byte[] tag)
JNIEXPORT void JNICALL
Java_com_sun_crypto_provider_Poly1305_finish(JNIEnv *env, jclass type, jbyteArray rest, jint length, jbyteArray key,
	jlongArray accumulator, jbyteArray tag)
{
	uint64_t words[4];
	uint64_t h[3];
	uint64_t g[2];
	uint64_t above;
	uint64_t keep;
	u128 sum;

	(void)type;
	polyKey(env, key, words);
	(*env)->GetLongArrayRegion(env, accumulator, 0, 3, (jlong *)h);
	if (length > 0) {
		uint8_t block[17] = { 0 };

		(*env)->GetByteArrayRegion(env, rest, 0, length, (jbyte *)block);
		block[length] = 1;
		polyBlock(h, words, block, 0);
	}
	/* Subtract the prime (add 5 and drop 2^130) if that does not go below zero. */
	sum = (u128)h[0] + 5;
	g[0] = (uint64_t)sum;
	sum = (u128)h[1] + (uint64_t)(sum >> 64);
	g[1] = (uint64_t)sum;
	above = (h[2] + (uint64_t)(sum >> 64)) >> 2;
	keep = above - 1; /* all ones if h was below the prime */
	h[0] = (h[0] & keep) | (g[0] & ~keep);
	h[1] = (h[1] & keep) | (g[1] & ~keep);

	sum = (u128)h[0] + words[2];
	h[0] = (uint64_t)sum;
	h[1] += words[3] + (uint64_t)(sum >> 64);
	(*env)->SetByteArrayRegion(env, tag, 0, 16, (const jbyte *)h);
	wipe(words, sizeof(words));
}

/* ---- Hashes ---------------------------------------------------------------------------------- */

/* Each is: static native void compress(int[] or long[] state, byte[] data, int offset, int blocks) */

#define HASH(symbol, element, words, blockFunction) \
JNIEXPORT void JNICALL \
symbol(JNIEnv *env, jclass type, j##element##Array state, jbyteArray data, jint offset, jint blocks) \
{ \
	j##element s[words]; \
	uint8_t *bytes = LOCK(state); \
	(void)type; \
	if (NULL == bytes) return; \
	memcpy(s, bytes, sizeof(s)); \
	UNLOCK(state, bytes, JNI_ABORT); \
	bytes = LOCK(data); \
	if (NULL == bytes) return; \
	blockFunction((void *)s, bytes + offset, blocks); \
	UNLOCK(data, bytes, JNI_ABORT); \
	bytes = LOCK(state); \
	if (NULL == bytes) return; \
	memcpy(bytes, s, sizeof(s)); \
	UNLOCK(state, bytes, 0); \
}

static CRYPTO void sha1Blocks(uint32_t *state, const uint8_t *data, int blocks)
{
	uint32x4_t abcd = vld1q_u32(state);
	uint32_t e = state[4];

	for (; blocks > 0; blocks--, data += 64) {
		uint32x4_t savedABCD = abcd;
		uint32_t savedE = e;
		uint32x4_t w[4];

		for (int i = 0; i < 4; i++) w[i] = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + (16 * i))));
		for (int i = 0; i < 20; i++) {
			static const uint32_t constants[4] = { 0x5a827999, 0x6ed9eba1, 0x8f1bbcdc, 0xca62c1d6 };
			uint32x4_t now = w[i & 3];
			uint32x4_t input = vaddq_u32(now, vdupq_n_u32(constants[i / 5]));
			uint32_t nextE = vsha1h_u32(vgetq_lane_u32(abcd, 0));

			if (i < 5) abcd = vsha1cq_u32(abcd, e, input);
			else if ((i >= 10) && (i < 15)) abcd = vsha1mq_u32(abcd, e, input);
			else abcd = vsha1pq_u32(abcd, e, input);
			e = nextE;
			w[i & 3] = vsha1su1q_u32(vsha1su0q_u32(now, w[(i + 1) & 3], w[(i + 2) & 3]), w[(i + 3) & 3]);
		}
		abcd = vaddq_u32(abcd, savedABCD);
		e += savedE;
	}
	vst1q_u32(state, abcd);
	state[4] = e;
}

static const uint32_t sha256Constants[64] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static CRYPTO void sha256Blocks(uint32_t *state, const uint8_t *data, int blocks)
{
	uint32x4_t abcd = vld1q_u32(state);
	uint32x4_t efgh = vld1q_u32(state + 4);

	for (; blocks > 0; blocks--, data += 64) {
		uint32x4_t savedABCD = abcd;
		uint32x4_t savedEFGH = efgh;
		uint32x4_t w[4];

		for (int i = 0; i < 4; i++) w[i] = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(data + (16 * i))));
		for (int i = 0; i < 16; i++) {
			uint32x4_t now = w[i & 3];
			uint32x4_t input = vaddq_u32(now, vld1q_u32(sha256Constants + (4 * i)));
			uint32x4_t before = abcd;

			abcd = vsha256hq_u32(abcd, efgh, input);
			efgh = vsha256h2q_u32(efgh, before, input);
			w[i & 3] = vsha256su1q_u32(vsha256su0q_u32(now, w[(i + 1) & 3]), w[(i + 2) & 3], w[(i + 3) & 3]);
		}
		abcd = vaddq_u32(abcd, savedABCD);
		efgh = vaddq_u32(efgh, savedEFGH);
	}
	vst1q_u32(state, abcd);
	vst1q_u32(state + 4, efgh);
}

static const uint64_t sha512Constants[80] = {
	0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc, 0x3956c25bf348b538,
	0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118, 0xd807aa98a3030242, 0x12835b0145706fbe,
	0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2, 0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235,
	0xc19bf174cf692694, 0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
	0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5, 0x983e5152ee66dfab,
	0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725,
	0x06ca6351e003826f, 0x142929670a0e6e70, 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed,
	0x53380d139d95b3df, 0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
	0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218,
	0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8, 0x19a4c116b8d2d0c8, 0x1e376c085141ab53,
	0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373,
	0x682e6ff3d6b2b8a3, 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
	0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b, 0xca273eceea26619c,
	0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba, 0x0a637dc5a2c898a6,
	0x113f9804bef90dae, 0x1b710b35131c471b, 0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc,
	0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
};

/* In plain C: the oldest iPads that run iOS 26 lack the SHA-512 instructions. */
static void sha512Blocks(uint64_t *state, const uint8_t *data, int blocks)
{
#define ROTATE(x, n) __builtin_rotateright64((x), (n))
	for (; blocks > 0; blocks--, data += 128) {
		uint64_t w[16];
		uint64_t s[8];

		memcpy(w, data, sizeof(w));
		memcpy(s, state, sizeof(s));
		for (int i = 0; i < 16; i++) w[i] = __builtin_bswap64(w[i]);
		for (int i = 0; i < 80; i++) {
			if (i >= 16) {
				uint64_t x = w[(i + 1) & 15], y = w[(i + 14) & 15];
				w[i & 15] += (ROTATE(x, 1) ^ ROTATE(x, 8) ^ (x >> 7)) + w[(i + 9) & 15] +
					(ROTATE(y, 19) ^ ROTATE(y, 61) ^ (y >> 6));
			}
			uint64_t t1 = s[7] + (ROTATE(s[4], 14) ^ ROTATE(s[4], 18) ^ ROTATE(s[4], 41)) +
				((s[4] & s[5]) ^ (~s[4] & s[6])) + sha512Constants[i] + w[i & 15];
			uint64_t t2 = (ROTATE(s[0], 28) ^ ROTATE(s[0], 34) ^ ROTATE(s[0], 39)) +
				((s[0] & s[1]) ^ (s[0] & s[2]) ^ (s[1] & s[2]));
			s[7] = s[6]; s[6] = s[5]; s[5] = s[4]; s[4] = s[3] + t1;
			s[3] = s[2]; s[2] = s[1]; s[1] = s[0]; s[0] = t1 + t2;
		}
		for (int i = 0; i < 8; i++) state[i] += s[i];
	}
#undef ROTATE
}

static void md5Blocks(uint32_t *state, const uint8_t *data, int blocks)
{
	static const uint32_t constants[64] = {
		0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
		0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
		0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
		0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
		0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
		0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
		0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
		0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
	};
	static const uint8_t shifts[4][4] = { { 7, 12, 17, 22 }, { 5, 9, 14, 20 }, { 4, 11, 16, 23 }, { 6, 10, 15, 21 } };

	for (; blocks > 0; blocks--, data += 64) {
		uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
		uint32_t x[16];

		memcpy(x, data, sizeof(x));
		for (int i = 0; i < 64; i++) {
			uint32_t f;
			int word;

			switch (i / 16) {
			case 0: f = (b & c) | (~b & d); word = i; break;
			case 1: f = (b & d) | (c & ~d); word = ((5 * i) + 1) & 15; break;
			case 2: f = b ^ c ^ d; word = ((3 * i) + 5) & 15; break;
			default: f = c ^ (b | ~d); word = (7 * i) & 15; break;
			}
			f += a + constants[i] + x[word];
			a = d; d = c; c = b;
			b += __builtin_rotateleft32(f, shifts[i / 16][i & 3]);
		}
		state[0] += a; state[1] += b; state[2] += c; state[3] += d;
	}
}

HASH(Java_sun_security_provider_SHA_compress, int, 5, sha1Blocks)
HASH(Java_sun_security_provider_SHA2_compress, int, 8, sha256Blocks)
HASH(Java_sun_security_provider_SHA5_compress, long, 8, sha512Blocks)
HASH(Java_sun_security_provider_MD5_compress, int, 4, md5Blocks)

/* ---- BigInteger ------------------------------------------------------------------------------ */

/* Numbers are int arrays with the most significant word first. */

/// void multiplyWords(int[] x, int xlen, int[] y, int ylen, int[] z): z[0, xlen + ylen) = x * y
JNIEXPORT void JNICALL
Java_java_math_BigInteger_multiplyWords(JNIEnv *env, jclass type, jintArray x, jint xlen, jintArray y, jint ylen, jintArray z)
{
	uint32_t *a = LOCK(x);
	uint32_t *b = LOCK(y);
	uint32_t *result = LOCK(z);

	(void)type;
	if ((NULL != a) && (NULL != b) && (NULL != result)) {
		memset(result, 0, (size_t)(xlen + ylen) * sizeof(*result));
		for (int i = xlen - 1; i >= 0; i--) {
			uint64_t carry = 0, factor = a[i];
			for (int j = ylen - 1; j >= 0; j--) {
				uint64_t sum = (b[j] * factor) + result[i + j + 1] + carry;
				result[i + j + 1] = (uint32_t)sum;
				carry = sum >> 32;
			}
			result[i] = (uint32_t)carry;
		}
	}
	if (NULL != result) UNLOCK(z, result, 0);
	if (NULL != b) UNLOCK(y, b, JNI_ABORT);
	if (NULL != a) UNLOCK(x, a, JNI_ABORT);
}

#define MAX_MONTGOMERY 256 /* 64-bit words: BigInteger's MONTGOMERY_INTRINSIC_THRESHOLD is 512 ints */

INLINE void loadWords(uint64_t *to, const uint32_t *from, int words)
{
	for (int i = 0; i < words; i++) to[i] = ((uint64_t)from[(2 * (words - i)) - 2] << 32) | from[(2 * (words - i)) - 1];
}

/// void montgomeryWords(int[] a, int[] b, int[] n, int len, long inv, int[] product)
/// product[0, len) = a * b / 2^(32 * len) mod n, for a and b below n, an odd n and an even len.
JNIEXPORT void JNICALL
Java_java_math_BigInteger_montgomeryWords(JNIEnv *env, jclass type, jintArray a, jintArray b, jintArray n, jint len,
	jlong inv, jintArray product)
{
	uint64_t x[MAX_MONTGOMERY], y[MAX_MONTGOMERY], m[MAX_MONTGOMERY], t[MAX_MONTGOMERY + 2], u[MAX_MONTGOMERY];
	int words = len / 2;
	uint32_t *p;
	uint64_t borrow = 0, keep;

	(void)type;
	if (NULL == (p = LOCK(a))) return;
	loadWords(x, p, words);
	UNLOCK(a, p, JNI_ABORT);
	if (NULL == (p = LOCK(b))) return;
	loadWords(y, p, words);
	UNLOCK(b, p, JNI_ABORT);
	if (NULL == (p = LOCK(n))) return;
	loadWords(m, p, words);
	UNLOCK(n, p, JNI_ABORT);

	memset(t, 0, (size_t)(words + 2) * sizeof(*t));
	for (int i = 0; i < words; i++) {
		uint64_t carry = 0, q;
		u128 sum;

		for (int j = 0; j < words; j++) {
			sum = ((u128)x[j] * y[i]) + t[j] + carry;
			t[j] = (uint64_t)sum;
			carry = (uint64_t)(sum >> 64);
		}
		sum = (u128)t[words] + carry;
		t[words] = (uint64_t)sum;
		t[words + 1] = (uint64_t)(sum >> 64);

		q = t[0] * (uint64_t)inv;
		carry = (uint64_t)((((u128)q * m[0]) + t[0]) >> 64);
		for (int j = 1; j < words; j++) {
			sum = ((u128)q * m[j]) + t[j] + carry;
			t[j - 1] = (uint64_t)sum;
			carry = (uint64_t)(sum >> 64);
		}
		sum = (u128)t[words] + carry;
		t[words - 1] = (uint64_t)sum;
		t[words] = t[words + 1] + (uint64_t)(sum >> 64);
	}
	/* Take n off once if the result is not below it, without branching on the value. */
	for (int j = 0; j < words; j++) {
		u128 difference = (u128)t[j] - m[j] - borrow;
		u[j] = (uint64_t)difference;
		borrow = (uint64_t)(difference >> 64) & 1;
	}
	keep = 0 - (uint64_t)(t[words] < borrow);
	if (NULL == (p = LOCK(product))) return;
	for (int j = 0; j < words; j++) {
		uint64_t word = (t[j] & keep) | (u[j] & ~keep);
		p[len - 1 - (2 * j)] = (uint32_t)word;
		p[len - 2 - (2 * j)] = (uint32_t)(word >> 32);
	}
	UNLOCK(product, p, 0);
}

/// int mulAddWords(int[] out, int[] in, int offset, int len, int k), as BigInteger.implMulAdd
JNIEXPORT jint JNICALL
Java_java_math_BigInteger_mulAddWords(JNIEnv *env, jclass type, jintArray out, jintArray in, jint offset, jint len, jint k)
{
	jsize outLength = (*env)->GetArrayLength(env, out);
	uint32_t *target = LOCK(out);
	uint32_t *source = LOCK(in);
	uint64_t carry = 0, factor = (uint32_t)k;

	(void)type;
	if ((NULL != target) && (NULL != source)) {
		uint32_t *to = target + (outLength - offset - 1);
		for (int j = len - 1; j >= 0; j--) {
			uint64_t sum = (source[j] * factor) + *to + carry;
			*to-- = (uint32_t)sum;
			carry = sum >> 32;
		}
	}
	if (NULL != source) UNLOCK(in, source, JNI_ABORT);
	if (NULL != target) UNLOCK(out, target, 0);
	return (jint)carry;
}

/* ---- Elliptic-curve fields ------------------------------------------------------------------- */

/* sun.security.util.math.intpoly keeps a field element as signed limbs of `bits` bits, least significant
 * first, which may grow a little between products. A product is made the same way as in Java: multiply
 * limb by limb, then replace the limbs above 2^(bits * limbs) using what that power is worth modulo the
 * prime (`terms`), and carry until every limb is small again. The result can differ from the Java code's
 * limbs but is the same number modulo the prime, within the same limits. */

typedef struct { int power, factor; } Term;
typedef struct { int bits, limbs, size, count; Term terms[5]; } Field;

/* The prime is 2^size minus the sum of factor * 2^power. */
static const Field fieldP256 = { 26, 10, 256, 4, { { 224, 1 }, { 192, -1 }, { 96, -1 }, { 0, 1 } } };
static const Field fieldP384 = { 28, 14, 384, 4, { { 128, 1 }, { 96, 1 }, { 32, -1 }, { 0, 1 } } };
static const Field field25519 = { 26, 10, 255, 1, { { 0, 19 } } };

#define MAX_LIMBS 14

INLINE void carryLimb(int64_t *c, int i, int bits)
{
	int64_t carry = (c[i] + ((int64_t)1 << (bits - 1))) >> bits;

	c[i] -= carry * ((int64_t)1 << bits);
	c[i + 1] += carry;
}

INLINE void reduceLimb(const Field *f, int64_t *c, int i)
{
	for (int j = 0; j < f->count; j++) {
		int power = ((i - f->limbs) * f->bits) + (f->bits * f->limbs) - f->size + f->terms[j].power;
		c[power / f->bits] += c[i] * f->terms[j].factor * ((int64_t)1 << (power % f->bits));
	}
	c[i] = 0;
}

INLINE void multiplyField(const Field *f, const int64_t *a, const int64_t *b, int64_t *r)
{
	int64_t c[(2 * MAX_LIMBS) + 1] = { 0 };
	int n = f->limbs;

	for (int i = 0; i < n; i++) {
		for (int j = 0; j < n; j++) c[i + j] += a[i] * b[j];
	}
	/* All limbs small first, so that no sum below can come near 64 bits. */
	for (int i = 0; i < (2 * n) - 1; i++) carryLimb(c, i, f->bits);
	/* From the top: a term can land above the limit again, but only below the limb it came from. */
	for (int i = (2 * n) - 1; i >= n; i--) {
		reduceLimb(f, c, i);
		if (i > n) carryLimb(c, i - 2, f->bits);
	}
	for (int i = 0; i < n; i++) carryLimb(c, i, f->bits);
	reduceLimb(f, c, n);
	for (int i = 0; i < n; i++) carryLimb(c, i, f->bits);
	reduceLimb(f, c, n);
	for (int i = 0; i < n - 1; i++) carryLimb(c, i, f->bits);
	memcpy(r, c, (size_t)n * sizeof(*r));
}

#define FIELD(name, field) \
JNIEXPORT void JNICALL \
Java_sun_security_util_math_intpoly_##name##_mult(JNIEnv *env, jobject self, jlongArray a, jlongArray b, jlongArray r) \
{ \
	int64_t x[MAX_LIMBS], y[MAX_LIMBS], z[MAX_LIMBS]; \
	(void)self; \
	(*env)->GetLongArrayRegion(env, a, 0, field.limbs, (jlong *)x); \
	(*env)->GetLongArrayRegion(env, b, 0, field.limbs, (jlong *)y); \
	multiplyField(&field, x, y, z); \
	(*env)->SetLongArrayRegion(env, r, 0, field.limbs, (const jlong *)z); \
} \
JNIEXPORT void JNICALL \
Java_sun_security_util_math_intpoly_##name##_square(JNIEnv *env, jobject self, jlongArray a, jlongArray r) \
{ \
	int64_t x[MAX_LIMBS], z[MAX_LIMBS]; \
	(void)self; \
	(*env)->GetLongArrayRegion(env, a, 0, field.limbs, (jlong *)x); \
	multiplyField(&field, x, x, z); \
	(*env)->SetLongArrayRegion(env, r, 0, field.limbs, (const jlong *)z); \
}

FIELD(IntegerPolynomialP256, fieldP256)
FIELD(IntegerPolynomialP384, fieldP384)
FIELD(IntegerPolynomial25519, field25519)

/* ---- Elliptic-curve points -------------------------------------------------------------------- */

/* The scalar multiplications behind ECDSA, ECDH and X25519, whole: ECOperations.multiply for P-256 and
 * P-384 and XECOperations.pointMultiply for X25519, with the same formulas in the same order. Sums are not
 * reduced, so each reduce() stands where the Java code has setReduced(). Like there, nothing branches on or
 * looks up memory by the scalar. */

typedef struct { int64_t limb[MAX_LIMBS]; } Element;
typedef struct { Element x, y, z; } Point;

#define PRODUCT(name, field) \
static __attribute__((noinline)) void name(Element *r, const Element *a, const Element *b) \
{ \
	multiplyField(&field, a->limb, b->limb, r->limb); \
}

PRODUCT(multiplyP256, fieldP256)
PRODUCT(multiplyP384, fieldP384)
PRODUCT(multiply25519, field25519)

INLINE void multiply(const Field *f, Element *r, const Element *a, const Element *b)
{
	if (f == &fieldP256) multiplyP256(r, a, b);
	else if (f == &fieldP384) multiplyP384(r, a, b);
	else multiply25519(r, a, b);
}

INLINE void add(const Field *f, Element *r, const Element *a, const Element *b)
{
	for (int i = 0; i < f->limbs; i++) r->limb[i] = a->limb[i] + b->limb[i];
}

INLINE void subtract(const Field *f, Element *r, const Element *a, const Element *b)
{
	for (int i = 0; i < f->limbs; i++) r->limb[i] = a->limb[i] - b->limb[i];
}

INLINE void reduce(const Field *f, Element *a)
{
	int64_t c[MAX_LIMBS + 1] = { 0 };
	int n = f->limbs;

	memcpy(c, a->limb, (size_t)n * sizeof(*c));
	carryLimb(c, n - 2, f->bits);
	carryLimb(c, n - 1, f->bits);
	reduceLimb(f, c, n);
	for (int i = 0; i < n - 1; i++) carryLimb(c, i, f->bits);
	memcpy(a->limb, c, (size_t)n * sizeof(*c));
}

INLINE void scale(const Field *f, Element *r, const Element *a, int factor)
{
	for (int i = 0; i < f->limbs; i++) r->limb[i] = a->limb[i] * factor;
	reduce(f, r);
}

#define MUL(r, a, b) multiply(f, &(r), &(a), &(b))
#define ADD(r, a, b) add(f, &(r), &(a), &(b))
#define SUB(r, a, b) subtract(f, &(r), &(a), &(b))
#define TIMES(r, a, k) scale(f, &(r), &(a), (k))
#define REDUCE(r) reduce(f, &(r))

/// ECOperations.setDouble
INLINE void doublePoint(const Field *f, const Element *b, Point *p)
{
	Element t0, t1, t2, t3, t4;

	MUL(t0, p->x, p->x);
	MUL(t1, p->y, p->y);
	MUL(t2, p->z, p->z);
	MUL(t3, p->x, p->y);
	MUL(t4, p->y, p->z);

	ADD(t3, t3, t3);
	MUL(p->z, p->z, p->x);
	TIMES(p->z, p->z, 2);

	MUL(p->y, t2, *b);
	SUB(p->y, p->y, p->z);

	TIMES(p->x, p->y, 2);
	ADD(p->y, p->y, p->x);
	REDUCE(p->y);
	SUB(p->x, t1, p->y);

	ADD(p->y, p->y, t1);
	MUL(p->y, p->y, p->x);
	MUL(p->x, p->x, t3);

	TIMES(t3, t2, 2);
	ADD(t2, t2, t3);
	MUL(p->z, p->z, *b);

	REDUCE(t2);
	SUB(p->z, p->z, t2);
	SUB(p->z, p->z, t0);
	TIMES(t3, p->z, 2);
	REDUCE(p->z);
	ADD(p->z, p->z, t3);
	TIMES(t0, t0, 3);

	SUB(t0, t0, t2);
	MUL(t0, t0, p->z);
	ADD(p->y, p->y, t0);

	ADD(t4, t4, t4);
	MUL(p->z, p->z, t4);

	SUB(p->x, p->x, p->z);
	MUL(p->z, t4, t1);
	TIMES(p->z, p->z, 4);
}

/// ECOperations.setSum with an affine point
INLINE void addAffine(const Field *f, const Element *b, Point *p, const Element *x2, const Element *y2)
{
	Element t0, t1, t2, t3, t4;

	MUL(t0, p->x, *x2);
	MUL(t1, p->y, *y2);
	ADD(t3, *x2, *y2);
	ADD(t4, p->x, p->y);
	REDUCE(p->x);
	MUL(t3, t3, t4);
	ADD(t4, t0, t1);

	SUB(t3, t3, t4);
	MUL(t4, *y2, p->z);
	ADD(t4, t4, p->y);

	MUL(p->y, *x2, p->z);
	ADD(p->y, p->y, p->x);
	t2 = p->z;
	MUL(p->z, p->z, *b);

	SUB(p->x, p->y, p->z);
	REDUCE(p->x);
	TIMES(p->z, p->x, 2);
	ADD(p->x, p->x, p->z);

	SUB(p->z, t1, p->x);
	ADD(p->x, p->x, t1);
	MUL(p->y, p->y, *b);

	TIMES(t1, t2, 2);
	ADD(t2, t2, t1);
	REDUCE(t2);
	SUB(p->y, p->y, t2);

	SUB(p->y, p->y, t0);
	REDUCE(p->y);
	TIMES(t1, p->y, 2);
	ADD(p->y, p->y, t1);

	TIMES(t1, t0, 2);
	ADD(t0, t0, t1);
	SUB(t0, t0, t2);

	MUL(t1, t4, p->y);
	MUL(t2, t0, p->y);
	MUL(p->y, p->x, p->z);

	ADD(p->y, p->y, t2);
	MUL(p->x, p->x, t3);
	SUB(p->x, p->x, t1);

	MUL(p->z, p->z, t4);
	MUL(t1, t3, t0);
	ADD(p->z, p->z, t1);
}

/// ECOperations.setSum with a projective point
INLINE void addPoint(const Field *f, const Element *b, Point *p, const Point *p2)
{
	Element t0, t1, t2, t3, t4;

	MUL(t0, p->x, p2->x);
	MUL(t1, p->y, p2->y);
	MUL(t2, p->z, p2->z);

	ADD(t3, p->x, p->y);
	ADD(t4, p2->x, p2->y);
	MUL(t3, t3, t4);

	ADD(t4, t0, t1);
	SUB(t3, t3, t4);
	ADD(t4, p->y, p->z);

	ADD(p->y, p2->y, p2->z);
	MUL(t4, t4, p->y);
	ADD(p->y, t1, t2);

	SUB(t4, t4, p->y);
	ADD(p->x, p->x, p->z);
	ADD(p->y, p2->x, p2->z);

	MUL(p->x, p->x, p->y);
	ADD(p->y, t0, t2);
	SUB(p->y, p->x, p->y);
	REDUCE(p->y);

	MUL(p->z, t2, *b);
	SUB(p->x, p->y, p->z);
	TIMES(p->z, p->x, 2);

	ADD(p->x, p->x, p->z);
	REDUCE(p->x);
	SUB(p->z, t1, p->x);
	ADD(p->x, p->x, t1);

	MUL(p->y, p->y, *b);
	ADD(t1, t2, t2);
	ADD(t2, t2, t1);
	REDUCE(t2);

	SUB(p->y, p->y, t2);
	SUB(p->y, p->y, t0);
	REDUCE(p->y);
	ADD(t1, p->y, p->y);

	ADD(p->y, p->y, t1);
	TIMES(t1, t0, 2);
	ADD(t0, t0, t1);

	SUB(t0, t0, t2);
	MUL(t1, t4, p->y);
	MUL(t2, t0, p->y);

	MUL(p->y, p->x, p->z);
	ADD(p->y, p->y, t2);
	MUL(p->x, p->x, t3);

	SUB(p->x, p->x, t1);
	MUL(p->z, p->z, t4);
	MUL(t1, t3, t0);
	ADD(p->z, p->z, t1);
}

/// result = multiples[index], reading all of them
INLINE void lookUp(const Field *f, Point *result, const Point *multiples, unsigned index)
{
	memset(result, 0, sizeof(*result));
	for (unsigned i = 0; i < 16; i++) {
		int64_t mask = ((int64_t)(i ^ index) - 1) >> 63;

		for (int j = 0; j < f->limbs; j++) {
			result->x.limb[j] |= multiples[i].x.limb[j] & mask;
			result->y.limb[j] |= multiples[i].y.limb[j] & mask;
			result->z.limb[j] |= multiples[i].z.limb[j] & mask;
		}
	}
}

/// ECOperations.multiply: four bits of the scalar (least significant byte first) at a time
INLINE void multiplyPoint(const Field *f, const Element *b, const Element *x, const Element *y,
                          const uint8_t *scalar, int length, Point *result)
{
	Point multiples[16], found;

	memset(multiples, 0, 2 * sizeof(*multiples));
	multiples[0].y.limb[0] = 1;
	multiples[1].x = *x;
	multiples[1].y = *y;
	multiples[1].z.limb[0] = 1;
	for (int i = 2; i < 16; i++) {
		multiples[i] = multiples[i - 1];
		addAffine(f, b, &multiples[i], x, y);
	}
	*result = multiples[0];
	for (int i = (2 * length) - 1; i >= 0; i--) {
		for (int j = 0; j < 4; j++) doublePoint(f, b, result);
		lookUp(f, &found, multiples, (scalar[i / 2] >> (4 * (i % 2))) & 15u);
		addPoint(f, b, result, &found);
	}
	reduce(f, &result->x);
	reduce(f, &result->y);
	reduce(f, &result->z);
	wipe(multiples, sizeof(multiples));
	wipe(&found, sizeof(found));
}

#define CURVE(name, field) \
static __attribute__((noinline)) void name(const Element *b, const Element *x, const Element *y, \
                                           const uint8_t *scalar, int length, Point *result) \
{ \
	multiplyPoint(&field, b, x, y, scalar, length, result); \
}

CURVE(multiplyPointP256, fieldP256)
CURVE(multiplyPointP384, fieldP384)

#define MAX_SCALAR 64

/// void multiplyPoint(int size, long[] b, long[] x, long[] y, byte[] scalar, long[] rx, long[] ry, long[] rz)
/// for the curve over the prime with `size` bits; the caller checks that the scalar has at most 64 bytes.
JNIEXPORT void JNICALL
Java_sun_security_util_math_intpoly_IntegerPolynomial_multiplyPoint(JNIEnv *env, jclass type, jint size, jlongArray b,
	jlongArray x, jlongArray y, jbyteArray scalar, jlongArray rx, jlongArray ry, jlongArray rz)
{
	const Field *f = (256 == size) ? &fieldP256 : &fieldP384;
	jsize length = (*env)->GetArrayLength(env, scalar);
	uint8_t bytes[MAX_SCALAR];
	Element eb, ex, ey;
	Point result;

	(void)type;
	(*env)->GetLongArrayRegion(env, b, 0, f->limbs, (jlong *)eb.limb);
	(*env)->GetLongArrayRegion(env, x, 0, f->limbs, (jlong *)ex.limb);
	(*env)->GetLongArrayRegion(env, y, 0, f->limbs, (jlong *)ey.limb);
	(*env)->GetByteArrayRegion(env, scalar, 0, length, (jbyte *)bytes);
	if ((*env)->ExceptionCheck(env)) return;
	if (f == &fieldP256) multiplyPointP256(&eb, &ex, &ey, bytes, length, &result);
	else multiplyPointP384(&eb, &ex, &ey, bytes, length, &result);
	(*env)->SetLongArrayRegion(env, rx, 0, f->limbs, (const jlong *)result.x.limb);
	(*env)->SetLongArrayRegion(env, ry, 0, f->limbs, (const jlong *)result.y.limb);
	(*env)->SetLongArrayRegion(env, rz, 0, f->limbs, (const jlong *)result.z.limb);
	wipe(bytes, sizeof(bytes));
	wipe(&result, sizeof(result));
}

INLINE void swapElements(const Field *f, int64_t mask, Element *a, Element *b)
{
	for (int i = 0; i < f->limbs; i++) {
		int64_t changed = mask & (a->limb[i] ^ b->limb[i]);
		a->limb[i] ^= changed;
		b->limb[i] ^= changed;
	}
}

/// void multiplyX25519(byte[] k, long[] u, long[] result): the ladder of RFC 7748, for a scalar of 32 bytes
JNIEXPORT void JNICALL
Java_sun_security_util_math_intpoly_IntegerPolynomial_multiplyX25519(JNIEnv *env, jclass type, jbyteArray k,
	jlongArray u, jlongArray result)
{
	const Field *f = &field25519;
	uint8_t bytes[32];
	struct { Element x1, x2, z2, x3, z3, a, da, e, scaled; } s;
	int64_t swap = 0;

	(void)type;
	memset(&s, 0, sizeof(s));
	(*env)->GetByteArrayRegion(env, k, 0, 32, (jbyte *)bytes);
	(*env)->GetLongArrayRegion(env, u, 0, f->limbs, (jlong *)s.x1.limb);
	if ((*env)->ExceptionCheck(env)) return;
	s.x2.limb[0] = 1;
	s.x3 = s.x1;
	s.z3.limb[0] = 1;
	for (int t = 254; t >= 0; t--) {
		int64_t bit = (bytes[t / 8] >> (t % 8)) & 1;

		swapElements(f, -(swap ^ bit), &s.x2, &s.x3);
		swapElements(f, -(swap ^ bit), &s.z2, &s.z3);
		swap = bit;

		ADD(s.a, s.x2, s.z2);
		SUB(s.da, s.x3, s.z3);
		MUL(s.da, s.da, s.a);
		MUL(s.a, s.a, s.a);        /* AA */
		SUB(s.x2, s.x2, s.z2);     /* B */
		ADD(s.x3, s.x3, s.z3);
		MUL(s.x3, s.x3, s.x2);     /* CB */
		MUL(s.x2, s.x2, s.x2);     /* BB */
		SUB(s.e, s.a, s.x2);
		TIMES(s.scaled, s.e, 121665);
		MUL(s.x2, s.x2, s.a);
		ADD(s.z2, s.a, s.scaled);
		MUL(s.z2, s.z2, s.e);
		SUB(s.z3, s.da, s.x3);
		MUL(s.z3, s.z3, s.z3);
		MUL(s.z3, s.z3, s.x1);
		ADD(s.x3, s.x3, s.da);
		MUL(s.x3, s.x3, s.x3);
	}
	swapElements(f, -swap, &s.x2, &s.x3);
	swapElements(f, -swap, &s.z2, &s.z3);
	/* x2 / z2: z2^(p - 2), where p - 2 = 2^255 - 21 has every bit set but the third and the fifth. */
	s.a = s.z2;
	for (int i = 253; i >= 0; i--) {
		MUL(s.a, s.a, s.a);
		if ((2 != i) && (4 != i)) MUL(s.a, s.a, s.z2);
	}
	MUL(s.x2, s.x2, s.a);
	(*env)->SetLongArrayRegion(env, result, 0, f->limbs, (const jlong *)s.x2.limb);
	wipe(bytes, sizeof(bytes));
	wipe(&s, sizeof(s));
}
