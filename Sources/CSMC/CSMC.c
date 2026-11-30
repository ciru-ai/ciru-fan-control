#include "CSMC.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <string.h>

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } version;
    struct { uint16_t version, length; uint32_t cpu, gpu, memory; } limit;
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, operation;
    uint32_t argument;
    uint8_t bytes[32];
} SMCMessage;

_Static_assert(sizeof(SMCMessage) == 80 && offsetof(SMCMessage, bytes) == 48,
               "AppleSMC selector 2 expects the native 80-byte structure");

enum { type_float = 0x666c7420, type_sp78 = 0x73703738, type_ui8 = 0x75693820 };

bool ciru_smc_decode(uint32_t type, const uint8_t *bytes, size_t size, float *value) {
    if (!bytes || !value) return false;
    if (type == type_float && size == sizeof(float)) {
        memcpy(value, bytes, sizeof(float));
        return isfinite(*value);
    }
    if (type == type_sp78 && size == 2) {
        *value = (int16_t)((uint16_t)bytes[0] << 8 | bytes[1]) / 256.0f;
        return true;
    }
    if (type == type_ui8 && size == 1) {
        *value = bytes[0];
        return true;
    }
    return false;
}

uint32_t ciru_smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                        IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t connection = 0;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? connection : 0;
}

void ciru_smc_close(uint32_t connection) {
    if (connection) IOServiceClose(connection);
}

static bool call(uint32_t *connection, SMCMessage *request, SMCMessage *reply) {
    if (!*connection) *connection = ciru_smc_open();
    if (!*connection) return false;
    size_t length = sizeof(*reply);
    memset(reply, 0, length);
    if (IOConnectCallStructMethod(*connection, 2, request, sizeof(*request), reply, &length)
        != KERN_SUCCESS) {
        ciru_smc_close(*connection);
        *connection = 0;
        return false;
    }
    return length == sizeof(*reply) && reply->result == 0;
}

static bool describe(uint32_t *connection, const char *key, SMCMessage *request) {
    if (!connection || !key || strlen(key) != 4) return false;
    for (int i = 0; i < 4; i++) request->key = (request->key << 8) | (uint8_t)key[i];
    request->operation = 9;
    SMCMessage reply;
    if (!call(connection, request, &reply) || reply.info.size > sizeof(reply.bytes)) return false;
    request->info = reply.info;
    return true;
}

bool ciru_smc_read(uint32_t *connection, const char *key, float *value) {
    SMCMessage request = {0}, reply;
    if (!describe(connection, key, &request)) return false;
    // Refuse a changed fan key layout before a caller can acquire manual control.
    if (key[0] == 'F') {
        bool mode_or_count = strcmp(key, "FNum") == 0 || strcmp(key + 2, "md") == 0;
        if (request.info.type != (mode_or_count ? type_ui8 : type_float)) return false;
    }
    request.operation = 5;
    return call(connection, &request, &reply)
        && ciru_smc_decode(request.info.type, reply.bytes, request.info.size, value);
}

bool ciru_smc_write_fan(uint32_t *connection, const char *key, float value) {
    if (!key || !isfinite(value)) return false;
    bool mode = !strcmp(key, "F0md") || !strcmp(key, "F1md");
    bool target = !strcmp(key, "F0Tg") || !strcmp(key, "F1Tg");
    if ((!mode && !target) || (mode && value != 0 && value != 1) || (target && value <= 0))
        return false;
    SMCMessage request = {0}, reply;
    if (!describe(connection, key, &request)) return false;
    if (mode) {
        if (request.info.type != type_ui8 || request.info.size != 1) return false;
        request.bytes[0] = (uint8_t)value;
    } else {
        if (request.info.type != type_float || request.info.size != sizeof(float)) return false;
        memcpy(request.bytes, &value, sizeof(value));
    }
    request.operation = 6;
    return call(connection, &request, &reply);
}

void ciru_product_name(char *buffer, size_t size) {
    if (!buffer || !size) return;
    buffer[0] = '\0';
    io_registry_entry_t entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product");
    if (!entry) return;
    CFTypeRef name = IORegistryEntryCreateCFProperty(entry, CFSTR("product-name"),
                                                      kCFAllocatorDefault, 0);
    IOObjectRelease(entry);
    if (!name) return;
    if (CFGetTypeID(name) == CFDataGetTypeID()) {
        size_t count = (size_t)CFDataGetLength((CFDataRef)name);
        if (count > 0 && count < size) {
            memcpy(buffer, CFDataGetBytePtr((CFDataRef)name), count);
            buffer[count] = '\0';
        }
    } else if (CFGetTypeID(name) == CFStringGetTypeID()) {
        if (!CFStringGetCString((CFStringRef)name, buffer, size, kCFStringEncodingUTF8))
            buffer[0] = '\0';
    }
    CFRelease(name);
}
