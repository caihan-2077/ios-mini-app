#import <Foundation/Foundation.h>

#import "hwx_layout.h"
#import "target.h"

typedef struct {
    const char *name;
    BOOL uses39BitAddresses;
    uint32_t subtype;
    BOOL redirectGeometry;
} KRWPlanCase;

static void Fail(const KRWPlanCase *test, NSString *step, NSString *reason) {
    fprintf(stderr, "%s: %s: %s\n", test ? test->name : "shared",
            step.UTF8String, reason.UTF8String);
    exit(1);
}

static KRWKernelLayout LayoutForCase(const KRWPlanCase *test) {
    const uint64_t base = test->uses39BitAddresses
        ? UINT64_C(0xfffffff00700c000)
        : UINT64_C(0xfffffe000700c000);
    KRWKernelLayout layout = {
        .staticKernelBase = base,
        .imageSize = 0x5000000,
        .traceRingBase = base + 0x100000,
        .traceRingCounter = base + 0x118000,
        .scratchBase = base + 0x200000,
        .scratchSize = 0x3000,
        .hostVMInfo64ControlBase = base + 0x300000,
        .hostVMInfo64DataBase = base + 0x310000,
        .hostVMInfo64Size = 0x1a0,
        .bulkReadControlBase = base + 0x3000f0,
        .bulkReadDataBase = base + 0x320000,
        .bulkReadAckControlBase = base + 0x300028,
        .bulkReadAckDataBase = base + 0x330000,
        .aneGeneration = test->subtype <= 6
            ? KRWANEGenerationH11 : KRWANEGenerationH16,
        .readPostObjectLinkOffset = test->redirectGeometry ? 0x2710 : 0,
        .readSinkLowPlane = test->redirectGeometry ? 237 : 235,
        .readSinkHighPlane = test->redirectGeometry ? 238 : 236,
        .writeLowPlane = test->redirectGeometry ? 93 : 91,
        .writeHighPlane = test->redirectGeometry ? 94 : 92,
    };
    layout.socketPIDHashDescriptor = base + 0x340000;
    layout.socketApertureCountPointer = base + 0x350000;
    layout.socketApertureTablePointer = base + 0x360000;
    layout.socketDebug = base + 0x370000;
    return layout;
}

static NSMutableData *LoadTemplate(NSString *directory,
                                   const char *name,
                                   size_t expectedSize,
                                   uint32_t subtype,
                                   const KRWPlanCase *test) {
    NSString *file = [[NSString stringWithUTF8String:name]
        stringByAppendingPathExtension:@"hwx"];
    NSData *source = [NSData dataWithContentsOfFile:
        [directory stringByAppendingPathComponent:file]];
    if (source.length != expectedSize) {
        Fail(test, @"load", [NSString stringWithFormat:
            @"%s has %lu bytes, expected %zu", name,
            (unsigned long)source.length, expectedSize]);
    }
    NSMutableData *data = [source mutableCopy];
    [data replaceBytesInRange:NSMakeRange(8, sizeof(subtype))
                    withBytes:&subtype];
    return data;
}

static void RequireRejected(BOOL result, const KRWPlanCase *test,
                            NSString *step) {
    if (result) Fail(test, step, @"corrupted model was accepted");
}

static void TestPlan(NSString *resources, const KRWPlanCase *test) {
    KRWKernelLayout layout = LayoutForCase(test);
    KRWTarget target = {0};
    NSString *error = nil;
    if (!KRWTargetConfigure(&layout, test->subtype, &target, &error)) {
        Fail(test, @"target", error ?: @"configuration failed");
    }
    if (!target.socketCompatible) {
        Fail(test, @"target", @"socket compatibility is wrong");
    }

    NSMutableData *read = LoadTemplate(resources, target.readTemplate,
        target.readTemplateSize, test->subtype, test);
    error = nil;
    if (target.readCarrierKind == KRWReadCarrierNative) {
        const uint32_t planes[KRWHWXNativeReadMapCount] = {
            target.readSinkLowPlane, 251, target.readSinkHighPlane, 252,
        };
        KRWHWXNativeReadLayout resolved = {0};
        if (!KRWHWXResolveNativeReadLayout(read, planes, &resolved, &error)) {
            Fail(test, @"native read", error ?: @"resolution failed");
        }
        uint32_t zero = 0;
        [read replaceBytesInRange:NSMakeRange(
            resolved.mapFileOffsets[0] + 0x24, sizeof(zero)) withBytes:&zero];
        RequireRejected(KRWHWXResolveNativeReadLayout(
            read, planes, &resolved, nil), test, @"native read rejection");
    } else {
        const uint32_t planes[KRWHWXGenericReadPlaneCount] = {
            target.readSinkLowPlane, target.readSinkHighPlane, 251, 252,
        };
        KRWHWXGenericReadLayout resolved = {0};
        if (!KRWHWXResolveGenericReadLayout(read, planes, &resolved, &error)) {
            Fail(test, @"generic read", error ?: @"resolution failed");
        }
        uint32_t zero = 0;
        [read replaceBytesInRange:NSMakeRange(
            resolved.commonMapFileOffsets[0] + 0x24, sizeof(zero))
                        withBytes:&zero];
        RequireRejected(KRWHWXResolveGenericReadLayout(
            read, planes, &resolved, nil), test, @"generic read rejection");
    }

    NSMutableData *zero = LoadTemplate(resources, target.zeroTemplate,
        target.zeroTemplateSize, test->subtype, test);
    KRWHWXZeroMapLayout zeroLayout = {0};
    error = nil;
    if (!KRWHWXResolveZeroMapLayout(
            zero, target.zeroMapCount, &zeroLayout, &error)) {
        Fail(test, @"zero write", error ?: @"resolution failed");
    }
    uint32_t invalidPlane = UINT32_MAX;
    [zero replaceBytesInRange:NSMakeRange(
        zeroLayout.lowMapFileOffsets[0] + 0x64, sizeof(invalidPlane))
                    withBytes:&invalidPlane];
    RequireRejected(KRWHWXResolveZeroMapLayout(
        zero, target.zeroMapCount, &zeroLayout, nil),
        test, @"zero write rejection");
}

static void TestSharedWrites(NSString *resources) {
    const KRWPlanCase test = {"shared writes", YES, 3, NO};
    KRWKernelLayout layout = LayoutForCase(&test);
    KRWTarget target = {0};
    if (!KRWTargetConfigure(&layout, test.subtype, &target, nil)) {
        Fail(&test, @"target", @"configuration failed");
    }

    NSMutableData *maximum = LoadTemplate(resources, target.writeTemplate,
        target.writeTemplateSize, test.subtype, &test);
    KRWHWXMaximumWriteLayout maximumLayout = {0};
    if (!KRWHWXResolveMaximumWriteLayout(
            maximum, &maximumLayout, nil)) {
        Fail(&test, @"maximum write", @"resolution failed");
    }
    uint64_t zero = 0;
    [maximum replaceBytesInRange:NSMakeRange(
        maximumLayout.loadControlFileOffset, sizeof(zero)) withBytes:&zero];
    RequireRejected(KRWHWXResolveMaximumWriteLayout(
        maximum, &maximumLayout, nil), &test, @"maximum write rejection");

    NSMutableData *exact = LoadTemplate(resources, target.exactWriteTemplate,
        target.exactWriteTemplateSize, test.subtype, &test);
    KRWHWXExactWriteLayout exactLayout = {0};
    if (!KRWHWXResolveExactWriteLayout(exact, &exactLayout, nil)) {
        Fail(&test, @"exact write", @"resolution failed");
    }
    [exact replaceBytesInRange:NSMakeRange(
        exactLayout.loadControlFileOffset, sizeof(zero)) withBytes:&zero];
    RequireRejected(KRWHWXResolveExactWriteLayout(
        exact, &exactLayout, nil), &test, @"exact write rejection");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 64;
        NSString *resources = [NSString stringWithUTF8String:argv[1]];
        // Exercise every address-band, subtype, and carrier-geometry branch
        // selected by the runtime planner. No machine or build value enters
        // target selection.
        const KRWPlanCase cases[] = {
            {"39/3/legacy", YES, 3, NO},
            {"39/4/legacy", YES, 4, NO},
            {"39/4/redirect", YES, 4, YES},
            {"39/5/legacy", YES, 5, NO},
            {"39/5/redirect", YES, 5, YES},
            {"39/6/legacy", YES, 6, NO},
            {"39/6/redirect", YES, 6, YES},
            {"39/7/legacy", YES, 7, NO},
            {"39/7/redirect", YES, 7, YES},
            {"39/9/legacy", YES, 9, NO},
            {"39/9/redirect", YES, 9, YES},
            {"42/5/redirect", NO, 5, YES},
            {"42/10/legacy", NO, 10, NO},
            {"42/10/redirect", NO, 10, YES},
            {"42/11/legacy", NO, 11, NO},
            {"42/11/redirect", NO, 11, YES},
        };
        for (NSUInteger index = 0;
             index < sizeof(cases) / sizeof(cases[0]); ++index) {
            TestPlan(resources, &cases[index]);
        }
        TestSharedWrites(resources);
    }
    puts("RUNTIME LAYOUT PASS");
    return 0;
}
