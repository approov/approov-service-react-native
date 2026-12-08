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

#import "ApproovUtils.h"
#import <Foundation/Foundation.h>
#import <os/log.h>

// Default log level
static int sApproovLogLevel = APPROOV_INFO;

// receives each log line that passes the level gate, with its level, for tests only; the
// layer never sets it, and no public header declares it, so a test declares it itself
void (^_Nullable ApproovLogSinkForTesting)(int level, NSString *line) = nil;

static void ApproovLogWithType(int level, os_log_type_t type, NSString *prefix,
                               NSString *fmt, va_list args) {
  NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
  NSString *fullMessage = [NSString stringWithFormat:@"%@%@", prefix, msg];
  void (^sink)(int, NSString *) = ApproovLogSinkForTesting;
  if (sink != nil)
    sink(level, fullMessage);
  os_log_with_type(OS_LOG_DEFAULT, type, "%{public}@", fullMessage);
}

int getApproovLogLevel(void) { return sApproovLogLevel; }

void setApproovLogLevel(int level) { sApproovLogLevel = level; }

void ApproovLog(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_INFO) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_INFO, OS_LOG_TYPE_DEFAULT, @"ApproovService: ", fmt, vargs);
    va_end(vargs);
  }
}

void ApproovLogX(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_EXTREME) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_EXTREME, OS_LOG_TYPE_DEBUG, @"ApproovService EXTREME: ", fmt,
                       vargs);
    va_end(vargs);
  }
}

void ApproovLogD(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_DEBUG) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_DEBUG, OS_LOG_TYPE_DEBUG, @"ApproovService DEBUG: ", fmt,
                       vargs);
    va_end(vargs);
  }
}

void ApproovLogI(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_INFO) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_INFO, OS_LOG_TYPE_DEFAULT, @"ApproovService INFO: ", fmt, vargs);
    va_end(vargs);
  }
}

void ApproovLogW(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_WARN) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_WARN, OS_LOG_TYPE_ERROR, @"ApproovService WARN: ", fmt, vargs);
    va_end(vargs);
  }
}

void ApproovLogE(NSString *fmt, ...) {
  if (sApproovLogLevel <= APPROOV_ERROR) {
    va_list vargs;
    va_start(vargs, fmt);
    ApproovLogWithType(APPROOV_ERROR, OS_LOG_TYPE_ERROR, @"ApproovService ERROR: ", fmt,
                       vargs);
    va_end(vargs);
  }
}

NSError *ApproovRNError(NSInteger code, NSString *fmt, ...) {
  va_list vargs;
  va_start(vargs, fmt);
  NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:vargs];
  va_end(vargs);

  NSDictionary *userInfo = @{
    NSLocalizedDescriptionKey : NSLocalizedString(msg, nil),
    NSLocalizedFailureReasonErrorKey : NSLocalizedString(msg, nil),
    NSLocalizedRecoverySuggestionErrorKey : NSLocalizedString(msg, nil)
  };
  NSError *error =
      [[NSError alloc] initWithDomain:[[NSBundle mainBundle] bundleIdentifier]
                                 code:code
                             userInfo:userInfo];
  return error;
}

@implementation NSString (NSString_Extended)

/**
 * URL encodes a string.
 *
 * @return encoded string
 */
- (NSString *)urlEncode {
  NSMutableString *output = [NSMutableString string];
  const unsigned char *source = (const unsigned char *)[self UTF8String];
  long unsigned sourceLen = strlen((const char *)source);
  for (int i = 0; i < sourceLen; ++i) {
    const unsigned char thisChar = source[i];
    if (thisChar == ' ') {
      [output appendString:@"+"];
    } else if (thisChar == '.' || thisChar == '-' || thisChar == '_' ||
               thisChar == '~' || (thisChar >= 'a' && thisChar <= 'z') ||
               (thisChar >= 'A' && thisChar <= 'Z') ||
               (thisChar >= '0' && thisChar <= '9')) {
      [output appendFormat:@"%c", thisChar];
    } else {
      [output appendFormat:@"%%%02X", thisChar];
    }
  }
  return output;
}

/**
 * Decodes a URL encoded string.
 *
 * @return decoded string
 */
- (NSString *)urlDecode {
  return [self stringByRemovingPercentEncoding];
}

@end
