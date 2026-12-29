// A hardened host with the game's bundle id (built like the smoke host): after the library's boot work has run, the
// dispatch type of a compute encoder made by this (main executable) code is printed and checked against argv[1].
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) return 2;
        const char *want = argv[1];  // "concurrent" or "serial"
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { printf("host_compute: no Metal device\n"); return 3; }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, false);  // the library starts its Metal work on the main queue
        id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        const char *got = enc.dispatchType == MTLDispatchTypeConcurrent ? "concurrent" : "serial";
        [enc endEncoding];
        printf("host_compute: dispatchType %s (want %s)\n", got, want);
        return strcmp(got, want) ? 1 : 0;
    }
}
