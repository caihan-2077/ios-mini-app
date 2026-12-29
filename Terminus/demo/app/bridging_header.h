#import <Foundation/Foundation.h>

// UI phases reported to SwiftUI. Keep in sync with content_view.swift.
typedef NS_ENUM(NSInteger, DemoPhase) {
    DemoPhaseIdle = 0,
    DemoPhaseKASLR = 1,
    DemoPhaseExploit = 2,
    DemoPhaseFind = 3,
    DemoPhaseRemoteCall = 4,   // remotecall'ing... (1/3)
    DemoPhaseDone = 5,
    DemoPhaseFailed = 6,
    DemoPhaseRemoteCall2 = 7,  // remotecall'ing... (2/3)
    DemoPhaseRemoteCall3 = 8,  // remotecall'ing... (3/3)
};

/// Runs KASLR + the kernel exploit (via the KRW engine) and then the RemoteCall
/// overlay demo.  Executes on a background queue; the block is called on that
/// queue and must hop to the main queue itself.
void RemoteCallRun(void (^phase)(DemoPhase phase));

/// Initializes KRW, proves the live RemoteCall layout, verifies that runtime
/// reads use the socket carrier, then restores all KRW-owned kernel state.
void KRWSelfTestRun(void (^completion)(BOOL passed));

/// Runs one SpringBoard getpid RemoteCall without creating the overlay. The
/// test restores the target and KRW state before reporting completion.
void RCGetPIDSelfTestRun(void (^completion)(BOOL passed));

/// Read-only compatibility probe for the legacy (39-bit) RemoteCall path.
/// Initializes KRW, resolves the live layout, logs device/kernel/ANE and
/// RemoteCall stack-layout facts to Documents/Demo.log, then restores KRW.
/// It never touches SpringBoard and performs no kernel writes.
void RCLegacyProbeRun(void (^completion)(BOOL passed));
