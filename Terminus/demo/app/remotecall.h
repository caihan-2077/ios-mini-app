#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the RemoteCall overlay demo against SpringBoard.
/// stage 0 = finding SpringBoard, 1 = session established (calls starting).
/// Returns 0 on success.
int rc_run(void (^ _Nullable progress)(NSInteger stage));
BOOL rc_session_unsafe(void);

/// Read-only inspection of the caller's own thread / thread_ro and the live
/// RemoteCall stack layout. Returns YES when all expected fields are readable.
/// It performs no kernel writes and does not access any other process.
BOOL RCLegacyProbe(NSString * _Nullable * _Nullable report);

NS_ASSUME_NONNULL_END
