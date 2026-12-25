// SPDX-License-Identifier: MPL-2.0
//
//  shukan_crypto.c
//  Shukan
//
//  The inner loops of java.base's cryptography in native code: AES (ECB, CBC, CTR), GHASH, SHA-1,
//  SHA-2, MD5, the BigInteger products behind RSA, and the field products behind P-256, P-384 and
//  X25519. On a VM with a JIT, HotSpot replaces the same methods with intrinsics; here everything is
//  interpreted, which made each of these loops 50 to 1000 times slower than the processor needs.
//
//  runtime/env.sh copies this file into the JDK's libjava before it is built, and
//  runtime/patches/jdk/0004 declares the methods. The Java callers keep all of their argument checks,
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

/* Arrays are used in place: no Java code runs and nothing blocks between lock and unlock. */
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
	jint *k = LOCK(key);
	uint8_t *source = LOCK(in);
	uint8_t *target = LOCK(out);
	uint8_t block[16];
	uint8_t stream[16];

	(void)type;
	(*env)->GetByteArrayRegion(env, counter, 0, 16, (jbyte *)block);
	(*env)->GetByteArrayRegion(env, keystream, 0, 16, (jbyte *)stream);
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
