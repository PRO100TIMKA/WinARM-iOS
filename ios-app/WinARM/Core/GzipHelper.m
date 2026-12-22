#import "GzipHelper.h"
#include <stdio.h>
#include <zlib.h>

BOOL winarm_gunzip_file(NSString *sourcePath, NSString *destinationPath, NSError **error) {
    gzFile gz = gzopen(sourcePath.fileSystemRepresentation, "rb");
    if (!gz) {
        if (error) {
            *error = [NSError errorWithDomain:@"WinARM" code:20
                                     userInfo:@{NSLocalizedDescriptionKey: @"Не удалось открыть архив прошивки .fd.gz"}];
        }
        return NO;
    }

    NSString *tmpPath = [destinationPath stringByAppendingString:@".tmp"];
    FILE *out = fopen(tmpPath.fileSystemRepresentation, "wb");
    if (!out) {
        gzclose(gz);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
                                     userInfo:@{NSLocalizedDescriptionKey: @"Не удалось создать файл прошивки UEFI"}];
        }
        return NO;
    }

    uint8_t buf[65536];
    int n;
    BOOL ok = YES;
    while ((n = gzread(gz, buf, sizeof(buf))) > 0) {
        if (fwrite(buf, 1, (size_t)n, out) != (size_t)n) {
            ok = NO;
            break;
        }
    }
    if (n < 0) {
        ok = NO;
    }
    fclose(out);
    gzclose(gz);

    if (!ok) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
        if (error) {
            *error = [NSError errorWithDomain:@"WinARM" code:21
                                     userInfo:@{NSLocalizedDescriptionKey: @"Ошибка распаковки прошивки UEFI"}];
        }
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:destinationPath error:nil];
    return [fm moveItemAtPath:tmpPath toPath:destinationPath error:error];
}
