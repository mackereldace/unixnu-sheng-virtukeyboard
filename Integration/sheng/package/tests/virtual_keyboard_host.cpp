// SPDX-License-Identifier: BSD-2-Clause-Patent
#include <cassert>
#include "../ShengVirtualHid.cpp"
int main() {
    IOService resource;
    for (int i = 0; i < 3; i++) {
        resetFailureCounters();
        failGateAdd = i == 0; failCapacity = i == 1; failSuperStart = i == 2;
        auto *bad = sheng_vhid_allocate();
        assert(sheng_vhid_report(1) == -1);
        assert(!bad->start(&resource));
        bad->release();
        assert(sheng_vhid_report(1) == -1 && liveObjects == 1);
    }
    resetFailureCounters();
    auto *kb = static_cast<IOHIDDevice *>(sheng_vhid_allocate());
    assert(kb->start(&resource));
    using Bytes = std::vector<uint8_t>;
    auto expect = [](uint64_t word, Bytes bytes) {
        const auto n = reports.size();
        assert(sheng_vhid_report(word) == 0 && reports.size() == n+1 && reports.back() == bytes);
    };
    expect(0x040001, {1,0,0,4,0,0,0,0,0});
    expect(0x0908070605040a01ULL, {1,10,0,4,5,6,7,8,9});
    expect(1, {1,0,0,0,0,0,0,0,0});
    expect(0xe902, {2,0xe9,0}); expect(2, {2,0,0});
    expect(0x103, {3,1}); expect(3, {3,0});
    for (auto word: {0,4,0x203,0x030002,0x660001}) assert(sheng_vhid_report(word) == -2);
    reportCallback = [] { assert(sheng_vhid_report(1) == -3); };
    expect(0x2b0801, {1,8,0,0x2b,0,0,0,0,0});
    reportCallback = nullptr;
    uint8_t bytes[] = {1,1};
    auto *out = IOBufferMemoryDescriptor::withBytes(bytes, 2, 0);
    assert(kb->setReport(out, kIOHIDReportTypeOutput, 0) == 0 && sheng_vhid_leds == 1);
    // Real devices also deliver an LED byte with the report ID in options.
    out->setLength(1);
    out->data[0] = 0;
    assert(kb->setReport(out, kIOHIDReportTypeOutput, 1) == kIOReturnSuccess && sheng_vhid_leds == 0);
    out->data[0] = 1;
    assert(kb->setReport(out, kIOHIDReportTypeOutput, 0) == kIOReturnUnsupported && sheng_vhid_leds == 0);
    assert(kb->setReport(out, kIOHIDReportTypeOutput, 1) == kIOReturnSuccess && sheng_vhid_leds == 1);
    out->setLength(0);
    assert(kb->setReport(out, kIOHIDReportTypeOutput, 1) == kIOReturnUnsupported && sheng_vhid_leds == 1);
    out->release();
    kb->stop(&resource); kb->release();
    assert(sheng_vhid_report(1) == -1 && liveObjects == 1);
    puts("PASS virtual HID lifecycle, 6KRO, consumer, DND, rejection, reentry, LED");
}
