#include "DisplayBridge.h"
#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/i2c/IOI2CInterface.h>
#include <dlfcn.h>
#include <math.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct LDConnection {
    CFTypeRef av;
    IOI2CConnectRef bus;
    uint64_t registryID;
    uint32_t replyType;
    bool hdmi;
};

static int32_t (*getBrightness)(uint32_t, float *);
static int32_t (*setBrightness)(uint32_t, float);
static bool (*canChangeBrightness)(uint32_t);
static CFDictionaryRef (*displayInfo)(uint32_t);
static CFTypeRef (*createAV)(CFAllocatorRef, io_service_t);
static IOReturn (*avRead)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
static IOReturn (*avWrite)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
static pthread_once_t loadOnce = PTHREAD_ONCE_INIT;

static void loadAPIs(void) {
    void *ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL);
    if (ds) {
        getBrightness = dlsym(ds, "DisplayServicesGetBrightness");
        setBrightness = dlsym(ds, "DisplayServicesSetBrightness");
        canChangeBrightness = dlsym(ds, "DisplayServicesCanChangeBrightness");
    }
    void *cd = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_LOCAL);
    if (cd) displayInfo = dlsym(cd, "CoreDisplay_DisplayCreateInfoDictionary");
    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    if (io) {
        createAV = dlsym(io, "IOAVServiceCreateWithService");
        avRead = dlsym(io, "IOAVServiceReadI2C");
        avWrite = dlsym(io, "IOAVServiceWriteI2C");
    }
}

bool LDGetAppleBrightness(uint32_t display, float *value) {
    pthread_once(&loadOnce, loadAPIs);
    return value && getBrightness && setBrightness && canChangeBrightness && canChangeBrightness(display)
        && getBrightness(display, value) == 0 && isfinite(*value) && *value >= 0 && *value <= 1;
}

bool LDSetAppleBrightness(uint32_t display, float value) {
    pthread_once(&loadOnce, loadAPIs);
    return canChangeBrightness && canChangeBrightness(display) && setBrightness && value >= 0 && value <= 1
        && setBrightness(display, value) == 0;
}

static bool boolProperty(CFDictionaryRef info, CFStringRef key) {
    CFTypeRef value = info ? CFDictionaryGetValue(info, key) : NULL;
    if (!value) return false;
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) return CFBooleanGetValue(value);
    int number = 0;
    return CFGetTypeID(value) == CFNumberGetTypeID() && CFNumberGetValue(value, kCFNumberIntType, &number) && number != 0;
}

// Apple Silicon's framebuffer and AV proxy are on different IORegistry branches.
// Their shared, port-specific display controller name identifies the connector
// even when two screens report identical model/serial numbers. Never pick by order.
static CFTypeRef copyAVForFramebuffer(io_service_t framebuffer, uint64_t *registryID) {
    if (!createAV || !avRead || !avWrite || !framebuffer) return NULL;
    io_registry_entry_t parent = 0;
    io_name_t connector;
    if (IORegistryEntryGetParentEntry(framebuffer, kIOServicePlane, &parent) != KERN_SUCCESS) return NULL;
    kern_return_t named = IORegistryEntryGetName(parent, connector);
    IOObjectRelease(parent);
    if (named != KERN_SUCCESS || strncmp(connector, "disp", 4) != 0) return NULL;

    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) != KERN_SUCCESS) return NULL;
    CFTypeRef selected = NULL;
    unsigned matches = 0;
    size_t length = strlen(connector);
    io_service_t proxy;
    while ((proxy = IOIteratorNext(iterator))) {
        CFTypeRef location = IORegistryEntryCreateCFProperty(proxy, CFSTR("Location"), NULL, 0);
        io_registry_entry_t endpoint = 0;
        if (location && CFEqual(location, CFSTR("External"))
            && IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &endpoint) == KERN_SUCCESS) {
            io_name_t name;
            if (IORegistryEntryGetName(endpoint, name) == KERN_SUCCESS
                && strncmp(name, connector, length) == 0 && name[length] == ':') {
                matches++;
                if (!selected) {
                    selected = createAV(kCFAllocatorDefault, proxy);
                    if (selected) IORegistryEntryGetRegistryEntryID(proxy, registryID);
                }
            }
            IOObjectRelease(endpoint);
        }
        if (location) CFRelease(location);
        IOObjectRelease(proxy);
    }
    IOObjectRelease(iterator);
    if (matches == 1) return selected;
    if (selected) CFRelease(selected);
    return NULL;
}

static void openFramebufferBus(io_service_t framebuffer, LDConnection *connection) {
    IOItemCount count = 0;
    io_service_t interface = 0;
    if (!framebuffer || IOFBGetI2CInterfaceCount(framebuffer, &count) != KERN_SUCCESS || count != 1
        || IOFBCopyI2CInterfaceForBus(framebuffer, 0, &interface) != KERN_SUCCESS) return;
    int types = 0;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(interface, CFSTR(kIOI2CTransactionTypesKey), NULL, 0);
    if (prop && CFGetTypeID(prop) == CFNumberGetTypeID()) CFNumberGetValue(prop, kCFNumberIntType, &types);
    if (prop) CFRelease(prop);
    connection->replyType = (types & (1 << kIOI2CDDCciReplyTransactionType)) ? kIOI2CDDCciReplyTransactionType : kIOI2CSimpleTransactionType;
    if (IOI2CInterfaceOpen(interface, 0, &connection->bus) == KERN_SUCCESS)
        IORegistryEntryGetRegistryEntryID(interface, &connection->registryID);
    IOObjectRelease(interface);
}

LDConnection *LDOpenDisplay(uint32_t display) {
    if (CGDisplayIsBuiltin(display) || !CGDisplayIsOnline(display)) return NULL;
    pthread_once(&loadOnce, loadAPIs);
    LDConnection *connection = calloc(1, sizeof(*connection));
    if (!connection) return NULL;
    CFDictionaryRef info = displayInfo ? displayInfo(display) : NULL;
    connection->hdmi = boolProperty(info, CFSTR("IODisplayIsHDMISink"));
    CFStringRef loc = info ? CFDictionaryGetValue(info, CFSTR("IODisplayLocation")) : NULL;
    io_string_t path;
    if (loc && CFGetTypeID(loc) == CFStringGetTypeID() && CFStringGetCString(loc, path, sizeof(path), kCFStringEncodingUTF8)) {
        io_service_t fb = IORegistryEntryFromPath(kIOMainPortDefault, path);
        if (fb) {
            connection->av = copyAVForFramebuffer(fb, &connection->registryID);
            CFTypeRef transport = IORegistryEntryCreateCFProperty(fb, CFSTR("Transport"), NULL, 0);
            if (transport && CFGetTypeID(transport) == CFDictionaryGetTypeID()) {
                CFTypeRef downstream = CFDictionaryGetValue(transport, CFSTR("Downstream"));
                if (downstream && CFEqual(downstream, CFSTR("HDMI"))) connection->hdmi = true;
            }
            if (transport) CFRelease(transport);
            IOObjectRelease(fb);
        }
    }
    if (info) CFRelease(info);
    if (!connection->av) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        openFramebufferBus(CGDisplayIOServicePort(display), connection);
#pragma clang diagnostic pop
    }
    if (connection->av || connection->bus) return connection;
    free(connection);
    return NULL;
}

void LDCloseDisplay(LDConnection *connection) {
    if (!connection) return;
    if (connection->av) CFRelease(connection->av);
    if (connection->bus) IOI2CInterfaceClose(connection->bus, 0);
    free(connection);
}

uint64_t LDConnectionID(const LDConnection *connection) { return connection ? connection->registryID : 0; }

bool LDIsHDMI(const LDConnection *connection) { return connection && connection->hdmi; }

static uint8_t checksum(const uint8_t *bytes, size_t count, uint8_t seed) {
    for (size_t i = 0; i < count; i++) seed ^= bytes[i];
    return seed;
}

static bool transaction(LDConnection *connection, const uint8_t *body, size_t length, uint8_t *reply, size_t replySize) {
    if (!connection || length > 4) return false;
    uint8_t packet[7] = { 0x51, (uint8_t)(0x80 | length) };
    memcpy(packet + 2, body, length);
    packet[length + 2] = checksum(packet, length + 2, 0x6e);
    size_t packetSize = length + 3;
    bool ok = false;
    if (connection->av) {
        // IOAV supplies the first (subaddress) byte; IOFramebuffer takes the full packet.
        ok = avWrite(connection->av, 0x37, packet[0], packet + 1, (uint32_t)packetSize - 1) == kIOReturnSuccess;
        if (ok && reply) {
            // Some DP adapters acknowledge the first request but leave the monitor
            // asleep. Repeat only the read query, never a VCP setting change.
            if (!connection->hdmi) {
                usleep(10000);
                avWrite(connection->av, 0x37, packet[0], packet + 1, (uint32_t)packetSize - 1);
            }
            for (unsigned attempt = 0; attempt < 3; attempt++) {
                usleep(80000);
                ok = avRead(connection->av, 0x37, 0, reply, (uint32_t)replySize) == kIOReturnSuccess;
                // A valid DDC/CI null message means the monitor has no reply ready.
                if (!ok || reply[0] != 0x6e || reply[1] != 0x80 || reply[2] != 0xbe) break;
            }
        }
    } else if (connection->bus) {
        IOI2CRequest request = {0};
        request.sendTransactionType = kIOI2CSimpleTransactionType;
        request.sendAddress = 0x6e;
        request.sendBuffer = (vm_address_t)packet;
        request.sendBytes = (uint32_t)packetSize;
        if (reply) {
            mach_timebase_info_data_t timebase;
            mach_timebase_info(&timebase);
            request.minReplyDelay = (uint64_t)50000000 * timebase.denom / timebase.numer;
            request.replyTransactionType = connection->replyType;
            request.replyAddress = 0x6f;
            request.replyBytes = (uint32_t)replySize;
            request.replyBuffer = (vm_address_t)reply;
        }
        ok = IOI2CSendRequest(connection->bus, 0, &request) == kIOReturnSuccess && request.result == kIOReturnSuccess;
        if (ok && reply) replySize = request.replyBytes;
    }
    usleep(connection->hdmi ? 100000 : 40000);
    if (!ok || !reply) return ok;
    if (replySize < 3 || reply[0] != 0x6e || !(reply[1] & 0x80)) return false;
    size_t frameSize = (reply[1] & 0x7f) + 3;
    return frameSize <= replySize && checksum(reply, frameSize, 0x50) == 0;
}

bool LDGetVCP(LDConnection *connection, uint8_t code, uint16_t *current, uint16_t *maximum) {
    uint8_t body[] = {0x01, code}, reply[11] = {0};
    if (!current || !maximum || !transaction(connection, body, sizeof(body), reply, sizeof(reply))
        || reply[1] != 0x88 || reply[2] != 0x02 || reply[3] != 0 || reply[4] != code) return false;
    *current = ((uint16_t)reply[8] << 8) | reply[9];
    *maximum = ((uint16_t)reply[6] << 8) | reply[7];
    return true;
}

bool LDSetVCP(LDConnection *connection, uint8_t code, uint16_t value) {
    uint8_t body[] = {0x03, code, (uint8_t)(value >> 8), (uint8_t)value};
    return transaction(connection, body, sizeof(body), NULL, 0);
}

bool LDReadCapabilities(LDConnection *connection, char *buffer, size_t capacity) {
    if (!buffer || !capacity || capacity > 65536) return false;
    size_t offset = 0;
    for (unsigned fragment = 0; offset < capacity && fragment < 96; fragment++) {
        uint8_t body[] = {0xf3, (uint8_t)(offset >> 8), (uint8_t)offset}, reply[38] = {0};
        if (!transaction(connection, body, sizeof(body), reply, sizeof(reply)) || reply[2] != 0xe3
            || (reply[1] & 0x7f) < 3 || reply[3] != body[1] || reply[4] != body[2]) return false;
        size_t count = (reply[1] & 0x7f) - 3;
        if (offset + count >= capacity) return false;
        memcpy(buffer + offset, reply + 5, count);
        if (count == 0 || memchr(reply + 5, 0, count)) {
            buffer[offset + count] = '\0';
            return offset + count > 0;
        }
        offset += count;
    }
    return false;
}
