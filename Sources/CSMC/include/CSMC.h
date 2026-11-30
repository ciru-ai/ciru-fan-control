#ifndef CIRU_SMC_H
#define CIRU_SMC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

bool ciru_smc_decode(uint32_t type, const uint8_t *bytes, size_t size, float *value);
uint32_t ciru_smc_open(void);
void ciru_smc_close(uint32_t connection);
// A transport error invalidates the connection. The next call opens a fresh one.
bool ciru_smc_read(uint32_t *connection, const char *key, float *value);
bool ciru_smc_write_fan(uint32_t *connection, const char *key, float value);
void ciru_product_name(char *buffer, size_t size);

#endif
