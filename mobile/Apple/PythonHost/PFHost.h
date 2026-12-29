#import <Foundation/Foundation.h>

// All functions are confined to the same dedicated thread. Output is copied;
// no PyObject or borrowed Python storage crosses the bridge.
NS_ASSUME_NONNULL_BEGIN
BOOL PFStart(NSString *resources, NSError **error);
NSData * _Nullable PFPlan(NSString *path, int split, int fps, double start, int track, double length, NSError **error);
BOOL PFFrame(int frame, int width, int height, int style, BOOL score,
             void *params, size_t paramsSize, void *mesh, size_t meshSize, NSError **error);
BOOL PFTranscribe(NSString *model, NSString *pcm, NSString *output, double peak,
                  BOOL (^progress)(double), NSError **error);
NS_ASSUME_NONNULL_END
