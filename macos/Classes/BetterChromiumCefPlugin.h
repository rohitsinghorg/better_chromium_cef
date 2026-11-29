#import <FlutterMacOS/FlutterMacOS.h>

@interface BetterChromiumCefPlugin : NSObject <FlutterPlugin>
- (void)emitJson:(NSString*)json;
@end
