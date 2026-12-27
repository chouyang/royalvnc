// Modular exponentiation for Diffie-Hellman logins.
//
// Apple's screen sharing uses a 4096-bit prime. A general-purpose big integer
// library divides after every one of the ~6000 multiplications; Montgomery's
// method replaces those divisions with multiplications. It needs an odd
// modulus, which every Diffie-Hellman prime is.
//
// Numbers are arrays of `count` limbs, least significant first.

#include "modexp.h"

#include <stdlib.h>
#include <string.h>

#if defined(__SIZEOF_INT128__)
typedef uint64_t limb;
typedef unsigned __int128 wide;
#else
typedef uint32_t limb;
typedef uint64_t wide;
#endif

#define LIMB_BYTES (sizeof(limb))
#define LIMB_BITS (8 * LIMB_BYTES)

// The exponent is processed four bits at a time.
#define WINDOW_BITS 4
#define TABLE_SIZE (1 << WINDOW_BITS)

static void load(limb *out, size_t count, const uint8_t *bytes, size_t length) {
    memset(out, 0, count * LIMB_BYTES);

    for (size_t i = 0; i < length; i++) {
        size_t position = length - 1 - i;

        out[position / LIMB_BYTES] |= (limb)bytes[i] << (8 * (position % LIMB_BYTES));
    }
}

static void store(uint8_t *bytes, size_t length, const limb *in) {
    for (size_t i = 0; i < length; i++) {
        size_t position = length - 1 - i;

        bytes[i] = (uint8_t)(in[position / LIMB_BYTES] >> (8 * (position % LIMB_BYTES)));
    }
}

/// r = value mod n, for a value below 2n whose top bit is in `high`.
/// `r` and `value` must not overlap.
static void reduce_once(limb *r, const limb *value, limb high, const limb *n, size_t count) {
    limb borrow = 0;

    for (size_t i = 0; i < count; i++) {
        wide difference = (wide)value[i] - n[i] - borrow;

        r[i] = (limb)difference;
        borrow = (limb)(difference >> LIMB_BITS) & 1;
    }

    // The subtraction was one too many if it borrowed more than `high` holds.
    limb keep = (limb)0 - (limb)(borrow & (high ^ 1));

    for (size_t i = 0; i < count; i++) {
        r[i] = (value[i] & keep) | (r[i] & ~keep);
    }
}

/// a = 2a + bit (mod n), for a bit of 0 or 1.
static void double_and_add(limb *a, limb bit, const limb *n, size_t count, limb *scratch) {
    limb carry = bit;

    for (size_t i = 0; i < count; i++) {
        scratch[i] = (a[i] << 1) | carry;
        carry = a[i] >> (LIMB_BITS - 1);
    }

    reduce_once(a, scratch, carry, n, count);
}

/// r = a * b / 2^(LIMB_BITS * count) (mod n). `r` may be `a` or `b`.
/// `scratch` holds count + 2 limbs.
static void montgomery_multiply(limb *r, const limb *a, const limb *b,
                                const limb *n, limb n_inverse, size_t count, limb *scratch) {
    limb *t = scratch;

    memset(t, 0, (count + 2) * LIMB_BYTES);

    for (size_t i = 0; i < count; i++) {
        limb multiplier = b[i];
        limb carry = 0;

        for (size_t j = 0; j < count; j++) {
            wide sum = (wide)a[j] * multiplier + t[j] + carry;

            t[j] = (limb)sum;
            carry = (limb)(sum >> LIMB_BITS);
        }

        wide top = (wide)t[count] + carry;

        t[count] = (limb)top;
        t[count + 1] = (limb)(top >> LIMB_BITS);

        // Add the multiple of n that clears the lowest limb, then drop it.
        limb quotient = t[0] * n_inverse;

        carry = (limb)(((wide)quotient * n[0] + t[0]) >> LIMB_BITS);

        for (size_t j = 1; j < count; j++) {
            wide sum = (wide)quotient * n[j] + t[j] + carry;

            t[j - 1] = (limb)sum;
            carry = (limb)(sum >> LIMB_BITS);
        }

        top = (wide)t[count] + carry;
        t[count - 1] = (limb)top;
        t[count] = t[count + 1] + (limb)(top >> LIMB_BITS);
    }

    reduce_once(r, t, t[count], n, count);
}

/// out = table[index], reading every entry so the index leaves no trace in the cache.
static void select_entry(limb *out, const limb *table, size_t index, size_t count) {
    memset(out, 0, count * LIMB_BYTES);

    for (size_t entry = 0; entry < TABLE_SIZE; entry++) {
        limb difference = (limb)(entry ^ index);
        limb mask = ((difference | ((limb)0 - difference)) >> (LIMB_BITS - 1)) - 1;

        for (size_t i = 0; i < count; i++) {
            out[i] |= table[entry * count + i] & mask;
        }
    }
}

bool modexp(const uint8_t *base, size_t base_length,
            const uint8_t *exponent, size_t exponent_length,
            const uint8_t *modulus, size_t modulus_length,
            uint8_t *result) {
    // Leading zeros only cost time, but the caller expects them back.
    size_t padding = 0;

    while (modulus_length > 0 && modulus[0] == 0) {
        modulus++;
        modulus_length--;
        padding++;
    }

    if (modulus_length == 0 ||
        (modulus[modulus_length - 1] & 1) == 0 ||
        (modulus_length == 1 && modulus[0] == 1)) {
        return false;
    }

    size_t count = (modulus_length + LIMB_BYTES - 1) / LIMB_BYTES;
    // n, one, r_squared, power, entry, scratch (count + 2), then the table.
    limb *memory = calloc((6 + TABLE_SIZE) * count + 2, LIMB_BYTES);

    if (memory == NULL) {
        return false;
    }

    limb *n = memory;
    limb *one = n + count;
    limb *r_squared = one + count;
    limb *power = r_squared + count;
    limb *entry = power + count;
    limb *scratch = entry + count;
    limb *table = scratch + count + 2;

    load(n, count, modulus, modulus_length);

    // -1/n modulo 2^LIMB_BITS. Each round doubles the number of correct bits,
    // starting from the three that n itself provides.
    limb inverse = n[0];

    for (size_t bits = 3; bits < LIMB_BITS; bits *= 2) {
        inverse *= 2 - n[0] * inverse;
    }

    limb n_inverse = (limb)0 - inverse;

    // R = 2^(LIMB_BITS * count). A number times R mod n is in Montgomery form.
    one[0] = 1;

    for (size_t i = 0; i < LIMB_BITS * count; i++) {
        double_and_add(one, 0, n, count, scratch);
    }

    memcpy(r_squared, one, count * LIMB_BYTES);

    for (size_t i = 0; i < LIMB_BITS * count; i++) {
        double_and_add(r_squared, 0, n, count, scratch);
    }

    // The base may be larger than n, so bring it in one bit at a time.
    limb *first = table + count;

    for (size_t i = 0; i < 8 * base_length; i++) {
        double_and_add(first, (base[i / 8] >> (7 - i % 8)) & 1, n, count, scratch);
    }

    // table[i] = base^i
    memcpy(table, one, count * LIMB_BYTES);
    montgomery_multiply(first, first, r_squared, n, n_inverse, count, scratch);

    for (size_t i = 2; i < TABLE_SIZE; i++) {
        montgomery_multiply(table + i * count, table + (i - 1) * count, first, n, n_inverse, count, scratch);
    }

    memcpy(power, one, count * LIMB_BYTES);

    for (size_t i = 0; i < 2 * exponent_length; i++) {
        size_t window = (exponent[i / 2] >> (i % 2 == 0 ? 4 : 0)) & (TABLE_SIZE - 1);

        for (size_t bit = 0; bit < WINDOW_BITS; bit++) {
            montgomery_multiply(power, power, power, n, n_inverse, count, scratch);
        }

        select_entry(entry, table, window, count);
        montgomery_multiply(power, power, entry, n, n_inverse, count, scratch);
    }

    // Leave Montgomery form by multiplying with a plain 1.
    memset(entry, 0, count * LIMB_BYTES);
    entry[0] = 1;
    montgomery_multiply(power, power, entry, n, n_inverse, count, scratch);

    memset(result, 0, padding);
    store(result + padding, modulus_length, power);
    free(memory);

    return true;
}
