/*
 * MIT License
 *
 * Copyright (c) 2016-present, CriticalBlue Ltd.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import <Foundation/Foundation.h>

// The part of ApproovService that the Swift sources call, for the SwiftPM build only.
//
// SwiftPM does not allow Swift and Objective-C in one target, and the Objective-C target depends
// on the Swift one, so the Swift target cannot import ios/ApproovService.h. This target only
// declares the class, and the linker finds it in the Objective-C target. The linker does not check
// methods: one that ios/ApproovService.h does not have fails when it is called. A Jest test checks
// that the declarations match that header.
//
// The declaration has a name of its own, because a Swift file that also imports the Objective-C
// target would otherwise see two different ApproovService interfaces, which does not compile.
__attribute__((objc_runtime_name("ApproovService"))) NS_SWIFT_NAME(ApproovService)
@interface ApproovServiceInterface : NSObject

+ (BOOL)sharedUseApproovStatusIfNoToken;
+ (NSMutableSet<NSString *> * _Nullable)sharedExclusionURLRegexs;
+ (BOOL)sharedApproovEnabled;
+ (NSString * _Nullable)getInstallMessageSignature:(NSString * _Nonnull)message;
+ (NSString * _Nullable)getAccountMessageSignature:(NSString * _Nonnull)message;

@end
