#ifndef WINARM_GZIP_HELPER_H
#define WINARM_GZIP_HELPER_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL winarm_gunzip_file(NSString *sourcePath, NSString *destinationPath, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
