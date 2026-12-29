#ifndef KRW_REMOTECALL_LAYOUT_H
#define KRW_REMOTECALL_LAYOUT_H

#import "../demo_target.h"

typedef RCDemoLayout KRWDuoRemoteCallOffsets;

static inline const KRWDuoRemoteCallOffsets *
KRWDuoRemoteCallOffsetsForCurrentTarget(void)
{
    return RCDemoCurrentTarget() == RCDemoTargetDuo ?
        RCDemoCurrentLayout() : NULL;
}

#define kKRWDuoRemoteCallOffsetsCurrent \
    (*KRWDuoRemoteCallOffsetsForCurrentTarget())

#endif
