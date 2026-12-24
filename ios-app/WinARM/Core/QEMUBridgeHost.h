#ifndef WINARM_QEMU_BRIDGE_HOST_H
#define WINARM_QEMU_BRIDGE_HOST_H

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurfaceRef.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^WinARMDisplaySwitchBlock)(int width, int height);
typedef void (^WinARMDisplayUpdateBlock)(const uint8_t *bgraData,
                                         int fullWidth, int fullHeight,
                                         int stride,
                                         int x, int y, int w, int h);
typedef void (^WinARMGLMetalScanoutBlock)(id<MTLTexture> _Nullable texture,
                                          uint32_t backingWidth, uint32_t backingHeight,
                                          uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                          bool y0Top);
typedef void (^WinARMGLIOSurfaceScanoutBlock)(IOSurfaceRef _Nullable surface,
                                              uint32_t backingWidth, uint32_t backingHeight,
                                              uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                              bool y0Top);
typedef void (^WinARMGLUpdateBlock)(uint32_t x, uint32_t y, uint32_t w, uint32_t h);
typedef void (^WinARMCursorDefineBlock)(const uint32_t *argbData,
                                        int width, int height,
                                        int hotX, int hotY);
typedef void (^WinARMCursorMoveBlock)(int x, int y, bool visible);
typedef void (^WinARMAudioPCMBlock)(const void *data, size_t numBytes,
                                    int sampleRate, int channels,
                                    int bitsPerSample, bool isFloat, bool isSigned);
typedef void (^WinARMLogBlock)(NSString *line);
typedef void (^WinARMExitBlock)(int exitCode);
typedef void (^WinARMHMPResponseBlock)(uint64_t requestId, NSString *response);

@interface WinARMQEMUBridgeHost : NSObject

@property (nonatomic, copy, nullable) WinARMDisplaySwitchBlock onDisplaySwitch;
@property (nonatomic, copy, nullable) WinARMDisplayUpdateBlock onDisplayUpdate;
@property (nonatomic, copy, nullable) WinARMGLMetalScanoutBlock onGLMetalScanout;
@property (nonatomic, copy, nullable) WinARMGLIOSurfaceScanoutBlock onGLIOSurfaceScanout;
@property (nonatomic, copy, nullable) WinARMGLUpdateBlock onGLUpdate;
@property (nonatomic, copy, nullable) WinARMCursorDefineBlock onCursorDefine;
@property (nonatomic, copy, nullable) WinARMCursorMoveBlock onCursorMove;
@property (nonatomic, copy, nullable) WinARMAudioPCMBlock onAudioPCM;
@property (nonatomic, copy, nullable) WinARMLogBlock onLog;
@property (nonatomic, copy, nullable) WinARMExitBlock onExit;
@property (nonatomic, copy, nullable) WinARMHMPResponseBlock onHMPResponse;

@property (nonatomic, readonly) BOOL isLoaded;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) BOOL hasDXMTBackend;
@property (nonatomic, readonly) BOOL hasMoltenVKICD;
@property (nonatomic, readonly, nullable) NSString *lastLoadError;

+ (BOOL)hasRunQEMUInCurrentProcess;
- (BOOL)loadQEMULibraryIfNeeded;
- (BOOL)startWithArguments:(NSArray<NSString *> *)arguments
                 targetFPS:(int)targetFPS
                  enable3D:(BOOL)enable3D
                     error:(NSError * _Nullable * _Nullable)error;
- (void)notifyGLFrameDone;
- (void)setGLPaused:(BOOL)paused;
- (void)setRefreshHz:(int)targetFPS;
- (void)sendKeyQCode:(int)qcode down:(BOOL)down;
- (void)sendMouseAbsX:(int)x y:(int)y width:(int)width height:(int)height;
- (void)sendMouseRelDX:(int)dx dy:(int)dy;
- (void)sendMouseButton:(int)button down:(BOOL)down;
- (void)sendScroll:(int)delta;
- (void)requestPowerdown;
- (void)requestReset;
- (void)requestQuit;
- (void)sendHMPAsync:(uint64_t)requestId command:(NSString *)command;

@end

NS_ASSUME_NONNULL_END

#endif
