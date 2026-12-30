// SPDX-License-Identifier: BSD-2-Clause-Patent
// UniXNU virtual keyboard: a kernel IOHIDDevice fed from user space through the
// kern.unixnu_vhid sysctl (BootDiagExport.c).  The report descriptor carries
// keyboard (0x07), consumer (0x0C) and Generic Desktop Do Not Disturb (0x01/0x9B)
// collections. The driver owns the reserved byte in the keyboard input report.
#include <IOKit/hid/IOHIDDevice.h>
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOCommandGate.h>
#include <libkern/c++/OSNumber.h>
#include <libkern/c++/OSString.h>

namespace {
const uint8_t kVirtualDescriptor[] = {
    // Report 1: keyboard - 8 modifier bits, a reserved byte, 6-key rollover; Caps Lock LED output.
    0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
    0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x08, 0x81, 0x03,
    0x05, 0x08, 0x19, 0x02, 0x29, 0x02, 0x95, 0x01, 0x75, 0x01, 0x91, 0x02,
    0x75, 0x07, 0x91, 0x03,
    0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x95, 0x06, 0x75, 0x08, 0x81, 0x00,
    0xC0,
    // Report 2: Consumer Control - one 16-bit usage (brightness, playback, volume).
    0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x02,
    0x19, 0x00, 0x2A, 0xFF, 0x02, 0x15, 0x00, 0x26, 0xFF, 0x02, 0x75, 0x10, 0x95, 0x01, 0x81, 0x00,
    0xC0,
    // Report 3: Generic Desktop - System Do Not Disturb (toggle Focus).
    0x05, 0x01, 0x09, 0x9B, 0xA1, 0x01, 0x85, 0x03,
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
    0x95, 0x07, 0x81, 0x03,
    0xC0,
};
constexpr uint32_t kLongestReport = 9;
}  // namespace

extern "C" {volatile uint8_t sheng_vhid_leds;}
class ShengVirtualKeyboard;
// HidInputProbe keeps the initial reference for the lifetime of the boot.
// Never expose an unstarted (or failed and subsequently freed) device to sysctl.
namespace {ShengVirtualKeyboard *gVirtualKeyboard = nullptr;}
class ShengVirtualKeyboard : public IOHIDDevice {
    OSDeclareDefaultStructors(ShengVirtualKeyboard)
    IOWorkLoop *inputLoop = nullptr;
    IOCommandGate *gate = nullptr;
    IOBufferMemoryDescriptor *inputReport = nullptr;
    bool gateAdded = false, stopping = false, reporting = false;

    static IOReturn submitAction(OSObject *owner, void *bytes, void *length, void *, void *) {
        ShengVirtualKeyboard *self = OSDynamicCast(ShengVirtualKeyboard, owner);
        if (!self) return kIOReturnBadArgument;
        const uintptr_t count = reinterpret_cast<uintptr_t>(length);
        if (self->stopping || self->reporting) return kIOReturnNotReady;
        if (!self->inputReport || !count || count > kLongestReport) return kIOReturnBadArgument;
        self->reporting = true;
        self->inputReport->setLength(count);
        const IOReturn result = self->inputReport->writeBytes(0, bytes, count) == count
            ? self->handleReport(self->inputReport, kIOHIDReportTypeInput, 0) : kIOReturnNoSpace;
        self->reporting = false;
        return result;
    }

public:
    using IOHIDDevice::getReport;
    using IOHIDDevice::setReport;
    IOReturn submit(const uint8_t *bytes, uint32_t length) {
        if (!gate || !bytes || !length || length > kLongestReport) return kIOReturnBadArgument;
        uint8_t copy[kLongestReport];
        memcpy(copy, bytes, length);
        return gate->runAction(&ShengVirtualKeyboard::submitAction, copy, reinterpret_cast<void *>(uintptr_t(length)));
    }

    IOWorkLoop *getWorkLoop() const override {return inputLoop;}
    OSString *newTransportString() const override {return OSString::withCString("Virtual");}
    OSString *newProductString() const override {return OSString::withCString("UniXNU Virtual Keyboard");}
    OSNumber *newVendorIDNumber() const override {return OSNumber::withNumber(0x1209ULL, 32);}
    OSNumber *newProductIDNumber() const override {return OSNumber::withNumber(0x0001ULL, 32);}
    IOReturn newReportDescriptor(IOMemoryDescriptor **out) const override {
        if (!out) return kIOReturnBadArgument;
        *out = IOBufferMemoryDescriptor::withBytes(kVirtualDescriptor, sizeof kVirtualDescriptor, kIODirectionNone);
        return *out ? kIOReturnSuccess : kIOReturnNoMemory;
    }
    IOReturn getReport(IOMemoryDescriptor *report, IOHIDReportType type, IOOptionBits) override {
        if (!report || type != kIOHIDReportTypeFeature) return kIOReturnUnsupported;
        return kIOReturnUnsupported;
    }
    IOReturn setReport(IOMemoryDescriptor *report, IOHIDReportType type, IOOptionBits options) override {
        if (!report || type != kIOHIDReportTypeOutput) return kIOReturnUnsupported;
        uint8_t bytes[8] = {0};
        // Output reports are 1 or 2 bytes (report ID + LED byte); never ask for
        // more than the descriptor's length or readBytes asserts in the kernel.
        const IOByteCount capacity = report->getLength();
        const IOByteCount request = capacity < sizeof bytes ? capacity : sizeof bytes;
        const IOByteCount length = report->readBytes(0, bytes, request);
        uint8_t leds;
        if (length >= 2 && bytes[0] == 0x01) leds = bytes[1];
        else if (length == 1 && (options & 0xff) == 0x01) leds = bytes[0];
        else return kIOReturnUnsupported;
        __atomic_store_n(&sheng_vhid_leds, leds & 1, __ATOMIC_RELEASE);
        return kIOReturnSuccess;
    }
    bool start(IOService *provider) override {
        inputLoop = IOWorkLoop::workLoop();
        if (!inputLoop) return false;
        gate = IOCommandGate::commandGate(this);
        if (!gate || inputLoop->addEventSource(gate) != kIOReturnSuccess) return false;
        gateAdded = true;
        inputReport = IOBufferMemoryDescriptor::withCapacity(kLongestReport, kIODirectionNone);
        if (!inputReport) return false;
        if (!setProperty("HIDDefaultBehavior", true)) return false;
        if (!IOHIDDevice::start(provider)) return false;
        __atomic_store_n(&gVirtualKeyboard, this, __ATOMIC_RELEASE);
        return true;
    }
    void stop(IOService *provider) override {
        __atomic_store_n(&gVirtualKeyboard, nullptr, __ATOMIC_RELEASE);
        if (gateAdded) gate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
            static_cast<ShengVirtualKeyboard *>(owner)->stopping = true;
            return kIOReturnSuccess;
        });
        IOHIDDevice::stop(provider);
    }
    void free() override {
        if (gateAdded) inputLoop->removeEventSource(gate);
        OSSafeReleaseNULL(inputReport);
        OSSafeReleaseNULL(gate);
        OSSafeReleaseNULL(inputLoop);
        IOHIDDevice::free();
    }
};
OSDefineMetaClassAndStructors(ShengVirtualKeyboard, IOHIDDevice)

extern "C" IOService *sheng_vhid_allocate(void) {return new ShengVirtualKeyboard;}

// The sysctl word is little-endian [1, modifiers, key0..5]. HID additionally
// requires a constant byte between the modifier bitmap and the six key slots.
extern "C" int sheng_vhid_report(uint64_t packed) {
    ShengVirtualKeyboard *kb = __atomic_load_n(&gVirtualKeyboard, __ATOMIC_ACQUIRE);
    if (!kb) return -1;
    uint8_t report[kLongestReport] = {static_cast<uint8_t>(packed)};
    uint32_t length;
    switch (report[0]) {
    case 1:
        report[1] = static_cast<uint8_t>(packed >> 8);
        for (unsigned i = 0; i < 6; ++i) {
            report[3 + i] = static_cast<uint8_t>(packed >> (16 + 8 * i));
            if (report[3 + i] > 0x65) return -2;
        }
        length = 9;
        break;
    case 2:
        if ((packed >> 8) > 0x2ff) return -2;
        report[1] = static_cast<uint8_t>(packed >> 8);
        report[2] = static_cast<uint8_t>(packed >> 16);
        length = 3;
        break;
    case 3:
        if ((packed >> 8) > 1) return -2;
        report[1] = static_cast<uint8_t>(packed >> 8);
        length = 2;
        break;
    default:
        return -2;
    }
    return kb->submit(report, length) == kIOReturnSuccess ? 0 : -3;
}
