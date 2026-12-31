#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface NEConnection : NSObject
@property (nonatomic, assign) int proto;          // 6 = TCP, 17 = UDP
@property (nonatomic, assign) int32_t pid;        // -1 when unresolved
@property (nonatomic, copy) NSString *procName;
@property (nonatomic, assign) uint16_t localPort;
@property (nonatomic, assign) uint16_t remotePort;
@property (nonatomic, copy) NSString *localAddr;
@property (nonatomic, copy) NSString *remoteAddr;
@property (nonatomic, assign) int tcpState;       // -1 for UDP or unknown
@property (nonatomic, assign) uint64_t inpAddress;
@property (nonatomic, assign) uint64_t socketAddress;
@end

@interface NEResult : NSObject
@property (nonatomic, strong) NSArray<NEConnection *> *connections;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, assign) BOOL ok;
@end

/// Starts one read-only kernel enumeration pass.  Progress and completion
/// blocks are called on a background queue; dispatch UI updates to main.
FOUNDATION_EXPORT void NERunEnumeration(
    void (^ _Nullable progress)(NSString *stage),
    void (^ _Nullable completion)(NEResult *result));

NS_ASSUME_NONNULL_END
