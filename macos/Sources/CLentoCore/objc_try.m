#import "include/lento_core.h"

BOOL lento_objc_try(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable outError) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (outError != NULL) {
            NSString *reason = exception.reason.length > 0 ? exception.reason : exception.name;
            *outError = [NSError errorWithDomain:@"LentoObjCException"
                                            code:1
                                        userInfo:@{NSLocalizedDescriptionKey: reason ?: @"Objective-C exception"}];
        }
        return NO;
    }
}
