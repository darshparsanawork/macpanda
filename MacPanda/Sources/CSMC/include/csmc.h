// Minimal AppleSMC client (System Management Controller): key info, read, write.
// Reading works for any user; writing requires root. Used only by the battery helper.
#ifndef CSMC_H
#define CSMC_H
#include <stdint.h>

/// Opens the SMC connection. Returns 0 on success.
int smc_open(void);
void smc_close(void);
/// Size in bytes of `key` (e.g. "CHIE"), or -1 if the key doesn't exist / isn't accessible.
int smc_key_size(const char *key);
/// Reads up to `len` bytes of `key` into `out`. Returns the number of bytes read, or -1.
int smc_read(const char *key, uint8_t *out, int len);
/// Writes exactly the key's size from `in`. Returns 0 on success, -1 on failure (e.g. not root).
int smc_write(const char *key, const uint8_t *in, int len);

#endif
