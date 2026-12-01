#ifndef LumaDock_DisplayBridge_h
#define LumaDock_DisplayBridge_h
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

typedef struct LDConnection LDConnection;
LDConnection *LDOpenDisplay(uint32_t display);
void LDCloseDisplay(LDConnection *connection);
uint64_t LDConnectionID(const LDConnection *connection);
bool LDIsHDMI(const LDConnection *connection);
bool LDGetAppleBrightness(uint32_t display, float *value);
bool LDSetAppleBrightness(uint32_t display, float value);
bool LDGetVCP(LDConnection *connection, uint8_t code, uint16_t *current, uint16_t *maximum);
bool LDSetVCP(LDConnection *connection, uint8_t code, uint16_t value);
bool LDReadCapabilities(LDConnection *connection, char *buffer, size_t capacity);
#endif
