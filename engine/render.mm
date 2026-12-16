#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
static id<MTLDevice> device;
static id<MTLComputePipelineState> kernel;
static id<MTLCommandQueue> q;
static id<MTLBuffer> params, target, score, vertices, indices;
static id<MTLTexture> geometry, zbuf;
static id<MTLRenderPipelineState> pipeline;
static id<MTLDepthStencilState> depth;
static int vc, ic, width, height;
static bool ready, hasSheet;
extern "C" int setup(int w, int h, int count, int tris, void *faces) {
  @autoreleasepool {
    ready = hasSheet = false;
    if (!faces || count <= 0 || tris <= 0 || w < 320 || w > 7680 || w % 2 || h < 320 || h > 4320 || h % 2)
      return 1;
    width = w;
    height = h;
    device = MTLCreateSystemDefaultDevice();
    if (!device) {
      NSLog(@"A Metal device is required");
      return 1;
    }
    NSError *err = nil;
    NSString *source = [NSString stringWithContentsOfFile:@"piano.metal"
                                                 encoding:NSUTF8StringEncoding
                                                    error:&err];
    if (!source) {
      NSLog(@"%@", err);
      return 1;
    }
    auto lib = [device newLibraryWithSource:source options:nil error:&err];
    if (!lib) {
      NSLog(@"%@", err);
      return 1;
    }
    kernel = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"draw"]
                                                   error:&err];
    if (!kernel) {
      NSLog(@"%@", err);
      return 1;
    }
    q = [device newCommandQueue];
    vc = count;
    ic = tris;
    vertices = [device newBufferWithLength:count * 32 options:MTLResourceStorageModeShared];
    indices = [device newBufferWithBytes:faces
                                  length:tris * 4
                                 options:MTLResourceStorageModeShared];
    params = [device newBufferWithLength:32768 options:MTLResourceStorageModeShared];
    target = [device newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    score = [device newBufferWithLength:w * h * 2 options:MTLResourceStorageModeShared];
    auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                 width:w
                                                                height:h
                                                             mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    geometry = [device newTextureWithDescriptor:td];
    td.pixelFormat = MTLPixelFormatDepth32Float;
    td.usage = MTLTextureUsageRenderTarget;
    zbuf = [device newTextureWithDescriptor:td];
    if (!q || !params || !target || !vertices || !indices || !score || !geometry || !zbuf) {
      NSLog(@"Metal allocation failed");
      return 1;
    }
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [lib newFunctionWithName:@"transform"];
    desc.fragmentFunction = [lib newFunctionWithName:@"surface"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
    desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!pipeline) {
      NSLog(@"%@", err);
      return 1;
    }
    auto ds = [MTLDepthStencilDescriptor new];
    ds.depthWriteEnabled = YES;
    ds.depthCompareFunction = MTLCompareFunctionLess;
    depth = [device newDepthStencilStateWithDescriptor:ds];
    if (!depth)
      return 1;
    ready = true;
    return 0;
  }
}
extern "C" int frame(int w, int h, void *p, void *dest, void *sheet, void *mesh) {
  @autoreleasepool {
    if (!ready || !p || !dest || !mesh || (!sheet && !hasSheet) || w != width || h != height)
      return 1;
    const float *cam = static_cast<const float *>(p);
    if (cam[0] != width || cam[1] != height)
      return 1;
    memcpy(params.contents, p, 32768);
    memcpy(vertices.contents, mesh, vc * 32);
    if (sheet)
      memcpy(score.contents, sheet, w * h * 2);
    hasSheet = true;
    auto cb = [q commandBuffer];
    if (!cb)
      return 1;
    auto rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = geometry;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    rp.depthAttachment.texture = zbuf;
    rp.depthAttachment.loadAction = MTLLoadActionClear;
    rp.depthAttachment.storeAction = MTLStoreActionDontCare;
    rp.depthAttachment.clearDepth = 1.;
    auto re = [cb renderCommandEncoderWithDescriptor:rp];
    if (!re)
      return 1;
    [re setRenderPipelineState:pipeline];
    [re setDepthStencilState:depth];
    [re setVertexBuffer:vertices offset:0 atIndex:0];
    [re setVertexBuffer:params offset:0 atIndex:1];
    [re drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                   indexCount:ic
                    indexType:MTLIndexTypeUInt32
                  indexBuffer:indices
            indexBufferOffset:0];
    [re endEncoding];
    auto en = [cb computeCommandEncoder];
    if (!en)
      return 1;
    [en setComputePipelineState:kernel];
    [en setBuffer:params offset:0 atIndex:0];
    [en setBuffer:target offset:0 atIndex:1];
    [en setBuffer:score offset:0 atIndex:2];
    [en setTexture:geometry atIndex:0];
    [en dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(16, 8, 1)];
    [en endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.error) {
      NSLog(@"%@", cb.error);
      return 1;
    }
    memcpy(dest, target.contents, w * h * 4);
    return 0;
  }
}
