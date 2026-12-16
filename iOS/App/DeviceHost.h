#include <stdint.h>
#include <stddef.h>

int32_t bd_device(const uint8_t *bytes, size_t length, const char *owner, const char *channel,
                  uint64_t job, void (*stage)(uint64_t, int32_t));
void bd_cancel(uint64_t job);
