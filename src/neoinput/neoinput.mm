// neoinput: DualSense helper for neogamectl. Adaptive triggers over IOKit HID, vibration from the game's own sound over CoreAudio.
//   neoinput status
//   neoinput run --pid N --exe Game.exe --triggers off|weapon|recoil|racing --haptics native|audio|off --gain 0.8
//   neoinput test [rumble|hd|triggers]
//   neoinput reset
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <IOKit/hid/IOHIDManager.h>
#import <Accelerate/Accelerate.h>
#include <atomic>
#include <string>
#include <vector>
#include <algorithm>
#include <cmath>
#include <libproc.h>
#include <mach/mach.h>
#include <signal.h>
#include <sys/sysctl.h>

static void say(const char *f, ...) __attribute__((format(printf, 1, 2)));
static void say(const char *f, ...) {
    va_list a; va_start(a, f); vprintf(f, a); va_end(a); putchar('\n'); fflush(stdout);
}

// ---------------------------------------------------------------- DualSense
struct Pad { IOHIDDeviceRef dev; bool bt, edge; uint8_t seq; };
static std::vector<Pad> pads;
static IOHIDManagerRef manager;
static std::string triggers = "off";

static uint32_t crc32(const uint8_t *p, size_t n) {          // seed byte 0xA2, as the controller expects for output reports
    uint32_t c = 0xFFFFFFFF;
    auto step = [&](uint8_t b) { c ^= b; for (int i = 0; i < 8; i++) c = (c >> 1) ^ (0xEDB88320 & -(c & 1)); };
    step(0xA2);
    while (n--) step(*p++);
    return ~c;
}

// The 47 bytes that USB and Bluetooth have in common.
enum { FLAG0, FLAG1, MOTOR_R, MOTOR_L, TRIG_R = 10, TRIG_L = 21, FLAG2 = 38, COMMON = 47 };

static bool sendReport(Pad &p, const uint8_t *common) {
    IOReturn r;
    if (p.bt) {
        uint8_t b[78] = {0x31, (uint8_t)(p.seq << 4), 0x10};
        p.seq = (p.seq + 1) & 15;
        memcpy(b + 3, common, COMMON);
        uint32_t c = crc32(b, 74);
        memcpy(b + 74, &c, 4);
        r = IOHIDDeviceSetReport(p.dev, kIOHIDReportTypeOutput, 0x31, b, sizeof b);
    } else {
        uint8_t b[1 + COMMON] = {0x02};
        memcpy(b + 1, common, COMMON);
        r = IOHIDDeviceSetReport(p.dev, kIOHIDReportTypeOutput, 0x02, b, sizeof b);
    }
    if (r != kIOReturnSuccess) say("controller refused a report: 0x%08x", r);
    return r == kIOReturnSuccess;
}

// --- trigger effects; `t` is one trigger's 11 bytes. Positions run 0 (released) .. 9 (pressed), strengths 1..8.
static void zones(uint8_t *t, const int s[10]) {
    uint16_t on = 0; uint32_t f = 0;
    for (int i = 0; i < 10; i++) if (s[i] > 0) { on |= 1 << i; f |= (uint32_t)((s[i] - 1) & 7) << (3 * i); }
    t[1] = on & 255; t[2] = on >> 8;
    for (int i = 0; i < 4; i++) t[3 + i] = f >> (8 * i);
}
static void fxOff(uint8_t *t) { t[0] = 0x05; }
static void fxFeedback(uint8_t *t, const int s[10]) { t[0] = 0x21; zones(t, s); }
static void fxWeapon(uint8_t *t, int from, int to, int strength) {
    uint16_t z = (1 << from) | (1 << to);
    t[0] = 0x25; t[1] = z & 255; t[2] = z >> 8; t[3] = strength - 1;
}
static void fxVibrate(uint8_t *t, int from, int strength, int hz) {
    int s[10]; for (int i = 0; i < 10; i++) s[i] = i >= from ? strength : 0;
    t[0] = 0x26; zones(t, s); t[9] = hz;
}
static void applyTriggers(Pad &p, const std::string &name) {
    uint8_t c[COMMON] = {0};
    c[FLAG0] = 0x04 | 0x08;                                   // only the triggers: rumble and lights stay whoever's they are
    uint8_t *L = c + TRIG_L, *R = c + TRIG_R;
    const int aim[10]   = {0, 0, 5, 5, 5, 5, 5, 5, 5, 5};
    const int brake[10] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 8};
    const int gas[10]   = {0, 1, 1, 2, 2, 3, 3, 4, 5, 6};
    if (name == "weapon")      { fxFeedback(L, aim);   fxWeapon(R, 2, 5, 8); }
    else if (name == "recoil") { fxFeedback(L, aim);   fxVibrate(R, 3, 7, 12); }
    else if (name == "racing") { fxFeedback(L, brake); fxFeedback(R, gas); }
    else                       { fxOff(L); fxOff(R); }
    sendReport(p, c);
}
static void rumble(Pad &p, uint8_t left, uint8_t right) {
    uint8_t c[COMMON] = {0};
    if (left || right) c[FLAG0] = 0x03;                       // classic vibration; without these bits the HD actuators listen to USB sound again
    c[FLAG0] |= 0x01; c[FLAG2] = 0x04;
    if (!left && !right) c[FLAG0] = 0x01;
    c[MOTOR_L] = left; c[MOTOR_R] = right;
    sendReport(p, c);
}
static void hdMode(Pad &p) { uint8_t c[COMMON] = {0}; sendReport(p, c); }

static bool strProp(IOHIDDeviceRef d, CFStringRef k, const char *want) {
    CFTypeRef v = IOHIDDeviceGetProperty(d, k);
    return v && CFGetTypeID(v) == CFStringGetTypeID() && [(__bridge NSString *)v isEqualToString:@(want)];
}
static bool quiet = false;
static void added(void *, IOReturn, void *, IOHIDDeviceRef d) {
    for (auto &p : pads) if (p.dev == d) return;
    Pad p = {d, !strProp(d, CFSTR(kIOHIDTransportKey), "USB"), [(__bridge NSNumber *)IOHIDDeviceGetProperty(d, CFSTR(kIOHIDProductIDKey)) intValue] == 0x0DF2, 0};
    pads.push_back(p);
    if (!quiet) { say("controller connected by %s", p.bt ? "Bluetooth" : "USB"); applyTriggers(pads.back(), triggers); }
}
static void removed(void *, IOReturn, void *, IOHIDDeviceRef d) {
    pads.erase(std::remove_if(pads.begin(), pads.end(), [&](Pad &p) { return p.dev == d; }), pads.end());
    if (!quiet) say("controller disconnected");
}
static void openPads() {
    manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    NSMutableArray *m = [NSMutableArray array];
    for (NSNumber *pid in @[@0x0CE6, @0x0DF2])
        [m addObject:@{@kIOHIDVendorIDKey: @0x054C, @kIOHIDProductIDKey: pid, @kIOHIDDeviceUsagePageKey: @1, @kIOHIDDeviceUsageKey: @5}];
    IOHIDManagerSetDeviceMatchingMultiple(manager, (__bridge CFArrayRef)m);
    IOHIDManagerRegisterDeviceMatchingCallback(manager, added, nullptr);
    IOHIDManagerRegisterDeviceRemovalCallback(manager, removed, nullptr);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    IOReturn r = IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
    if (r != kIOReturnSuccess) say("macOS did not open the controllers: 0x%08x", r);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
}
static void nap(double s) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, s, false); }

// ---------------------------------------------------------------- CoreAudio helpers
template <class T> static T prop(AudioObjectID o, AudioObjectPropertySelector s, T def, AudioObjectPropertyScope sc = kAudioObjectPropertyScopeGlobal) {
    AudioObjectPropertyAddress a = {s, sc, kAudioObjectPropertyElementMain};
    T v = def; UInt32 n = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, nullptr, &n, &v) == noErr ? v : def;
}
static NSString *text(AudioObjectID o, AudioObjectPropertySelector s) { return CFBridgingRelease(prop<CFStringRef>(o, s, nullptr)); }
static std::vector<AudioObjectID> list(AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = {s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 n = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, nullptr, &n)) return {};
    std::vector<AudioObjectID> v(n / sizeof(AudioObjectID));
    if (n && AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, nullptr, &n, v.data())) return {};
    v.resize(n / sizeof(AudioObjectID));
    return v;
}
static int channels(AudioObjectID d, AudioObjectPropertyScope sc) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyStreamConfiguration, sc, kAudioObjectPropertyElementMain};
    UInt32 n = 0;
    if (AudioObjectGetPropertyDataSize(d, &a, 0, nullptr, &n) || !n) return 0;
    std::vector<uint8_t> b(n);
    auto *l = (AudioBufferList *)b.data();
    if (AudioObjectGetPropertyData(d, &a, 0, nullptr, &n, l)) return 0;
    int c = 0; for (UInt32 i = 0; i < l->mNumberBuffers; i++) c += l->mBuffers[i].mNumberChannels;
    return c;
}
static AudioObjectID padAudio() {                             // the controller's 4-channel USB sound card
    for (auto d : list(kAudioHardwarePropertyDevices)) {
        NSString *n = text(d, kAudioObjectPropertyName);
        if ([n rangeOfString:@"DualSense" options:NSCaseInsensitiveSearch].location != NSNotFound && channels(d, kAudioObjectPropertyScopeOutput) >= 4) return d;
    }
    return kAudioObjectUnknown;
}
static AudioObjectID defaultOut() { return prop<AudioObjectID>(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectUnknown); }

// ---------------------------------------------------------------- vibration from sound
static float gain = 0.8f;
static std::string exeName;                                   // lower case; empty = everything that plays sound (for the test)
static AudioObjectID tapID = kAudioObjectUnknown, aggID = kAudioObjectUnknown;
static AudioDeviceIOProcID ioproc = nullptr;
static std::vector<AudioObjectID> tapped;
static AudioObjectID tappedOut = kAudioObjectUnknown;
static bool hd = false;
static std::atomic<float> levelL{0}, levelR{0}, loudest{0};
enum { SECTIONS = 3, MAXF = 8192 };
static vDSP_biquad_Setup filter = nullptr;
static float dl[2][2 * SECTIONS + 2], work[2][MAXF];

static void makeFilter(double fs) {                           // 20 Hz high-pass, then a 4th order 150 Hz low-pass
    double c[5 * SECTIONS];
    auto sec = [&](int i, bool low, double f, double q) {
        double w = 2 * M_PI * f / fs, cw = cos(w), al = sin(w) / (2 * q), a0 = 1 + al;
        double b1 = low ? 1 - cw : -(1 + cw), b0 = fabs(b1) / 2;
        double v[5] = {b0 / a0, b1 / a0, b0 / a0, -2 * cw / a0, (1 - al) / a0};
        memcpy(c + 5 * i, v, sizeof v);
    };
    sec(0, false, 20, 0.7071); sec(1, true, 150, 0.5412); sec(2, true, 150, 1.3066);
    if (filter) vDSP_biquad_DestroySetup(filter);
    filter = vDSP_biquad_CreateSetup(c, SECTIONS);
    memset(dl, 0, sizeof dl);
}

static OSStatus io(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *, AudioBufferList *out, const AudioTimeStamp *, void *) {
    if (!in || !in->mNumberBuffers) return noErr;
    const AudioBuffer &b = in->mBuffers[in->mNumberBuffers - 1];   // the tap comes after the device's own inputs
    int ch = b.mNumberChannels;
    if (!b.mData || ch < 1) return noErr;
    int n = std::min<int>(b.mDataByteSize / (4 * ch), MAXF);
    if (!n) return noErr;
    std::atomic<float> *lv[2] = {&levelL, &levelR};
    for (int k = 0; k < 2; k++) {
        float g = gain * 4, pk = 0, *w = work[k];
        vDSP_vsmul((const float *)b.mData + (ch > 1 ? k : 0), ch, &g, w, 1, n);
        vDSP_biquad(filter, dl[k], w, 1, w, 1, n);
        vvtanhf(w, w, &n);                                     // a soft ceiling instead of clipping
        vDSP_maxmgv(w, 1, &pk, n);
        if (pk > lv[k]->load(std::memory_order_relaxed)) lv[k]->store(pk, std::memory_order_relaxed);
    }
    if (hd && out) {
        int c = 0;
        for (UInt32 i = 0; i < out->mNumberBuffers; i++) {
            AudioBuffer &o = out->mBuffers[i];
            int oc = o.mNumberChannels, m = std::min<int>(n, oc ? o.mDataByteSize / (4 * oc) : 0);
            for (int j = 0; j < oc; j++, c++)
                if ((c == 2 || c == 3) && o.mData) vDSP_mmov(work[c - 2], (float *)o.mData + j, 1, m, 1, oc);
        }
    }
    return noErr;
}

static void stopAudio() {
    if (aggID) {
        if (ioproc) { AudioDeviceStop(aggID, ioproc); AudioDeviceDestroyIOProcID(aggID, ioproc); }
        AudioHardwareDestroyAggregateDevice(aggID);
    }
    if (tapID) AudioHardwareDestroyProcessTap(tapID);
    ioproc = nullptr; aggID = tapID = kAudioObjectUnknown; tapped.clear(); tappedOut = kAudioObjectUnknown; hd = false;
    levelL = levelR = 0;
}

static bool isGame(pid_t pid) {                                // Wine keeps the game's Windows path in the process arguments
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    static char buf[16384]; size_t n = sizeof buf;
    if (pid <= 0 || sysctl(mib, 3, buf, &n, nullptr, 0) || n < 8) return false;
    std::string s(buf + 4, std::min<size_t>(n, 4096) - 4);
    for (auto &c : s) c = (c == 0) ? '\n' : (c == '\\' ? '/' : tolower(c));
    size_t i = s.find("/" + exeName);
    return i != std::string::npos;
}
static std::vector<AudioObjectID> gameAudio() {
    std::vector<AudioObjectID> v;
    for (auto o : list(kAudioHardwarePropertyProcessObjectList)) {
        pid_t pid = prop<pid_t>(o, kAudioProcessPropertyPID, -1);
        if (pid == getpid()) continue;
        if (exeName.empty() ? prop<UInt32>(o, kAudioProcessPropertyIsRunningOutput, 0) != 0 : isGame(pid)) v.push_back(o);
    }
    std::sort(v.begin(), v.end());
    return v;
}

static void startAudio(const std::vector<AudioObjectID> &procs, AudioObjectID out, bool toPad) {
    NSMutableArray *ids = [NSMutableArray array];
    for (auto o : procs) [ids addObject:@(o)];
    CATapDescription *d = [[CATapDescription alloc] initStereoMixdownOfProcesses:ids];
    d.name = @"NeoGameRunner"; d.privateTap = YES; d.muteBehavior = CATapUnmuted;
    OSStatus e = AudioHardwareCreateProcessTap(d, &tapID);
    if (e) { say("macOS did not let me listen to the game: %d", (int)e); tapID = kAudioObjectUnknown; return; }
    NSString *uid = text(out, kAudioDevicePropertyDeviceUID);
    if (!uid) { stopAudio(); return; }
    NSDictionary *agg = @{
        @kAudioAggregateDeviceNameKey: @"NeoGameRunner haptics",
        @kAudioAggregateDeviceUIDKey: [NSString stringWithFormat:@"neogamerunner.%@", NSUUID.UUID.UUIDString],
        @kAudioAggregateDeviceIsPrivateKey: @1, @kAudioAggregateDeviceIsStackedKey: @0, @kAudioAggregateDeviceTapAutoStartKey: @0,
        @kAudioAggregateDeviceMainSubDeviceKey: uid,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{@kAudioSubDeviceUIDKey: uid}],
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey: d.UUID.UUIDString, @kAudioSubTapDriftCompensationKey: @1}]};
    e = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)agg, &aggID);
    if (e) { say("no aggregate device: %d", (int)e); aggID = kAudioObjectUnknown; stopAudio(); return; }
    UInt32 frames = 256;
    AudioObjectPropertyAddress fa = {kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectSetPropertyData(aggID, &fa, 0, nullptr, sizeof frames, &frames);
    makeFilter(prop<Float64>(aggID, kAudioDevicePropertyNominalSampleRate, 48000));
    hd = toPad;
    if ((e = AudioDeviceCreateIOProcID(aggID, io, nullptr, &ioproc)) || (e = AudioDeviceStart(aggID, ioproc))) { say("sound did not start: %d", (int)e); stopAudio(); return; }
    tapped = procs; tappedOut = out;
    if (hd) for (auto &p : pads) if (!p.bt) hdMode(p);
    say("listening to the game (%zu sound process%s), vibration by %s", procs.size(), procs.size() == 1 ? "" : "es", hd ? "HD actuators" : "motors");
}

// ---------------------------------------------------------------- commands
static std::string haptics = "off";
static std::string stateFile() { return std::string(getenv("HOME")) + "/Library/Caches/NeoGameCache/input-state.json"; }
static double memMB() {
    task_vm_info_data_t t; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&t, &n) ? 0 : t.phys_footprint / 1048576.0;
}
static void writeState() {
    FILE *f = fopen(stateFile().c_str(), "w");
    if (!f) return;
    fprintf(f, "{\"pid\": %d, \"exe\": \"%s\", \"triggers\": \"%s\", \"haptics\": \"%s\", \"gain\": %.2f, \"controllers\": %zu, \"route\": \"%s\", \"loudest\": %.3f, \"mb\": %.1f}\n",
            getpid(), exeName.c_str(), triggers.c_str(), haptics.c_str(), gain, pads.size(), !aggID ? "none" : hd ? "hd" : "motors", loudest.load(), memMB());
    fclose(f);
}
[[noreturn]] static void quit() {
    stopAudio();
    for (auto &p : pads) { rumble(p, 0, 0); applyTriggers(p, "off"); }
    unlink(stateFile().c_str());
    say("stopped, triggers released");
    exit(0);
}

static int cmdRun(pid_t pid) {
    if (pid > 0 && kill(pid, 0) && errno == ESRCH) return 0;
    for (int s : {SIGTERM, SIGINT, SIGHUP}) {
        signal(s, SIG_IGN);
        dispatch_source_t d = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, s, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(d, ^{ quit(); });
        dispatch_resume(d); CFBridgingRetain(d);
    }
    if (pid > 0) {
        dispatch_source_t d = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
        dispatch_source_set_event_handler(d, ^{ quit(); });
        dispatch_resume(d); CFBridgingRetain(d);
    }
    say("--- %s: triggers %s, haptics %s, gain %.2f", exeName.c_str(), triggers.c_str(), haptics.c_str(), gain);
    openPads();
    if (pads.empty()) say("no DualSense yet, waiting for one");
    __block int tick = 0;
    dispatch_source_t slow = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(slow, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 5);
    dispatch_source_set_event_handler(slow, ^{ @autoreleasepool {
        if (pid > 0 && kill(pid, 0) && errno == ESRCH) quit();
        if (haptics == "audio") {
            auto v = pads.empty() && !getenv("NEOINPUT_DRY") ? std::vector<AudioObjectID>() : gameAudio();
            bool usb = false; for (auto &p : pads) usb |= !p.bt;
            AudioObjectID pa = usb ? padAudio() : kAudioObjectUnknown, out = pa ? pa : defaultOut();
            if (v != tapped || (aggID && out != tappedOut)) {
                stopAudio();
                if (!v.empty() && out) startAudio(v, out, pa != 0);
            }
        }
        if (++tick % 5 == 0 && triggers != "off") for (auto &p : pads) applyTriggers(p, triggers);   // in case the game or Steam reset them
        writeState();
    }});
    dispatch_resume(slow); CFBridgingRetain(slow);
    if (haptics == "audio") {
        __block int sentL = 0, sentR = 0, idle = 0;
        dispatch_source_t fast = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(fast, DISPATCH_TIME_NOW, NSEC_PER_SEC / 40, NSEC_PER_SEC / 200);
        dispatch_source_set_event_handler(fast, ^{
            float l = levelL.exchange(0), r = levelR.exchange(0), m = std::max(l, r);
            if (m > loudest) loudest = m;
            if (hd || !aggID) { if (sentL || sentR) { for (auto &p : pads) rumble(p, 0, 0); sentL = sentR = 0; } return; }
            auto q = [](float x) { return x < 0.06f ? 0 : (int)lroundf(std::min(1.f, x) * 255); };
            int L = q(l), R = q(r);
            if (abs(L - sentL) < 8 && abs(R - sentR) < 8 && (L || R) == (sentL || sentR) && !((L || R) && ++idle >= 8)) return;
            idle = 0; sentL = L; sentR = R;
            for (auto &p : pads) rumble(p, L, R);
        });
        dispatch_resume(fast); CFBridgingRetain(fast);
    }
    CFRunLoopRun();
    return 0;
}

static int cmdStatus() {
    quiet = true; openPads();
    if (pads.empty()) say("DualSense: not connected");
    for (auto &p : pads) say("%s: connected by %s", p.edge ? "DualSense Edge" : "DualSense", p.bt ? "Bluetooth" : "USB");
    AudioObjectID a = padAudio();
    if (a) say("HD haptics: yes, \"%s\", %d channels, %.0f Hz", text(a, kAudioObjectPropertyName).UTF8String, channels(a, kAudioObjectPropertyScopeOutput), prop<Float64>(a, kAudioDevicePropertyNominalSampleRate, 0));
    else say("HD haptics: no, they need a USB-C cable (Bluetooth uses the ordinary motors)");
    if (a && a == defaultOut()) say("! the Mac's sound goes to the controller now. Choose the speakers in System Settings -> Sound.");
    return pads.empty() ? 1 : 0;
}

struct Tone { double ph, rate; int ch; };
static OSStatus toneIO(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *, const AudioTimeStamp *, AudioBufferList *out, const AudioTimeStamp *, void *u) {
    auto *t = (Tone *)u; int c = 0;
    for (UInt32 i = 0; i < out->mNumberBuffers; i++) {
        AudioBuffer &o = out->mBuffers[i]; int oc = o.mNumberChannels, n = oc ? o.mDataByteSize / (4 * oc) : 0;
        for (int j = 0; j < oc; j++, c++) if (c == t->ch) {
            double ph = t->ph;
            for (int k = 0; k < n; k++) { ((float *)o.mData)[k * oc + j] = 0.7f * sin(ph); ph += 2 * M_PI * 70 / t->rate; }
            t->ph = fmod(ph, 2 * M_PI);
        }
    }
    return noErr;
}
static int cmdTest(const std::string &what) {
    quiet = true; openPads();
    if (pads.empty()) { say("No DualSense. Plug it in with a cable or press its PS button, then try again."); return 1; }
    Pad &p = pads[0];
    signal(SIGINT, [](int) { if (!pads.empty()) { rumble(pads[0], 0, 0); applyTriggers(pads[0], "off"); } _exit(1); });
    if (what.empty() || what == "rumble") {
        say("Left motor...");  for (int i = 0; i < 5; i++) { rumble(p, 200, 0); nap(.2); } rumble(p, 0, 0); nap(.5);
        say("Right motor..."); for (int i = 0; i < 5; i++) { rumble(p, 0, 200); nap(.2); } rumble(p, 0, 0); nap(.5);
    }
    if (what.empty() || what == "hd") {
        AudioObjectID a = p.bt ? 0 : padAudio();
        if (!a) say("HD actuators: skipped, they need a USB-C cable");
        else {
            hdMode(p);
            for (int c = 2; c < 4; c++) {
                say("HD actuator, %s...", c == 2 ? "left" : "right");
                Tone t = {0, prop<Float64>(a, kAudioDevicePropertyNominalSampleRate, 48000), c};
                AudioDeviceIOProcID id;
                if (AudioDeviceCreateIOProcID(a, toneIO, &t, &id) || AudioDeviceStart(a, id)) { say("no sound"); continue; }
                nap(1.2); AudioDeviceStop(a, id); AudioDeviceDestroyIOProcID(a, id); nap(.4);
            }
        }
    }
    if (what.empty() || what == "triggers")
        for (const char *t : {"weapon", "recoil", "racing"}) { say("Triggers: %s. Press L2 and R2, 6 seconds...", t); applyTriggers(p, t); nap(6); }
    applyTriggers(p, "off"); rumble(p, 0, 0);
    say("Done, triggers released.");
    return 0;
}

int main(int c, char **v) { @autoreleasepool {
    std::string cmd = c > 1 ? v[1] : "status", log; pid_t pid = 0;
    for (int i = 2; i + 1 < c; i++) {
        std::string k = v[i], a = v[i + 1];
        if (k == "--pid") pid = atoi(a.c_str());
        else if (k == "--exe") { exeName = a; for (auto &x : exeName) x = tolower(x); }
        else if (k == "--triggers") triggers = a;
        else if (k == "--haptics") haptics = a;
        else if (k == "--gain") gain = std::clamp(strtof(a.c_str(), nullptr), 0.1f, 1.5f);
        else if (k == "--log") log = a;
    }
    if (!log.empty()) { freopen(log.c_str(), "a", stdout); freopen(log.c_str(), "a", stderr); }
    if (cmd == "run") return cmdRun(pid);
    if (cmd == "status") return cmdStatus();
    if (cmd == "test") return cmdTest(c > 2 ? v[2] : "");
    if (cmd == "reset") { quiet = true; openPads(); for (auto &p : pads) { rumble(p, 0, 0); applyTriggers(p, "off"); } return 0; }
    if (cmd == "crc") { uint8_t b[] = {'1','2','3'}; say("%08x", crc32(b, 3)); return 0; }
    say("neoinput status | run | test | reset"); return 1;
}}
