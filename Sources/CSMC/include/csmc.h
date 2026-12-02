#ifndef CSMC_H
#define CSMC_H
#include <stdint.h>
#include <stdbool.h>
#include <IOKit/IOKitLib.h>

typedef struct {
    uint32_t key;
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  bytes[32];
} SMCVal;

kern_return_t smc_open(io_connect_t *conn);
void smc_close(io_connect_t conn);
kern_return_t smc_read(io_connect_t conn, uint32_t key, SMCVal *out);
kern_return_t smc_write(io_connect_t conn, uint32_t key, const uint8_t *bytes, uint32_t size);
uint32_t smc_key_count(io_connect_t conn);
kern_return_t smc_key_at_index(io_connect_t conn, uint32_t index, uint32_t *key);
#endif
