#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// Computes `base` to the power of `exponent`, modulo `modulus`.
///
/// All numbers are big endian and may have leading zeros. `result` receives
/// exactly `modulus_length` bytes, padded with leading zeros.
///
/// The time taken depends on the lengths, not on the value of the exponent.
///
/// Returns false, leaving `result` untouched, if the modulus is even or less
/// than 3, or if there is no memory.
bool modexp(const uint8_t *base, size_t base_length,
            const uint8_t *exponent, size_t exponent_length,
            const uint8_t *modulus, size_t modulus_length,
            uint8_t *result);
